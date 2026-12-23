import Combine
import SwiftUI
import UIKit

struct TimelineView: UIViewRepresentable {
    @ObservedObject var model: EditorModel
    let onAdd: () -> Void
    let onCut: (Clip) -> Void

    func makeUIView(context: Context) -> TimelineUIView { TimelineUIView(model: model) }

    func updateUIView(_ view: TimelineUIView, context: Context) {
        view.onAdd = onAdd
        view.onCut = onCut
        view.reload()
    }
}

private enum Look {
    static let ruler: CGFloat = 22
    static let main: CGFloat = 58
    static let lane: CGFloat = 34
    static let gap: CGFloat = 5
    static let handle: CGFloat = 18

    static func color(_ clip: Clip, captions: Bool) -> UIColor {
        switch clip.kind {
        case .audio, .soundLayer: return UIColor(red: 0.13, green: 0.40, blue: 0.72, alpha: 1)
        case .text: return captions ? UIColor(red: 0.62, green: 0.42, blue: 0.12, alpha: 1) : UIColor(red: 0.74, green: 0.36, blue: 0.22, alpha: 1)
        case .shape: return UIColor(red: 0.65, green: 0.28, blue: 0.45, alpha: 1)
        case .layer: return UIColor(red: 0.42, green: 0.30, blue: 0.72, alpha: 1)
        default: return UIColor(white: 0.2, alpha: 1)
        }
    }
}

/// The edit sliding under a line that stands still in the middle: a drag
/// scrubs, a pinch zooms, a tap selects, the selected clip's ends pull, and
/// a long press picks a clip up.
final class TimelineUIView: UIView, UIScrollViewDelegate, UIGestureRecognizerDelegate {
    var onAdd: () -> Void = {}
    var onCut: (Clip) -> Void = { _ in }

    private let model: EditorModel
    private let scroll = UIScrollView()
    private let canvas = OpenView()
    private let ruler = RulerView()
    private let line = UIView()
    private let plus = UIButton(type: .system)
    private let mute = UIButton(type: .system)
    private let leftHandle = HandleView(left: true)
    private let rightHandle = HandleView(left: false)
    private let guide = UIView()

    private var boxes: [String: ClipBox] = [:]
    private var cuts: [UIButton] = []
    private var cutClips: [Clip] = []
    private var lanes: [String] = []
    private var pps: CGFloat = 60
    private var pinchStart: (pps: CGFloat, time: Double) = (60, 0)
    private var listening: Set<AnyCancellable> = []
    private var steering = false
    private var lastWidth: CGFloat = 0

    private struct Trim {
        let clip: Clip
        let start: Bool
        let ripple: Bool
        let offset: CGFloat
        var shift: CGFloat = 0
        var snapped = false
    }
    private var trim: Trim?

    private struct Lift {
        let clip: Clip
        let box: ClipBox
        let grab: CGPoint
        var start: Double
        var row: Int
        var snapped = false
    }
    private var lift: Lift?
    private var order: ReorderView?
    private var glide: DisplayLink?
    private var finger = CGPoint.zero

    init(model: EditorModel) {
        self.model = model
        super.init(frame: .zero)
        clipsToBounds = true
        backgroundColor = Theme.uiBack

        scroll.delegate = self
        scroll.showsHorizontalScrollIndicator = false
        scroll.showsVerticalScrollIndicator = false
        scroll.isDirectionalLockEnabled = true
        scroll.alwaysBounceHorizontal = true
        scroll.contentInsetAdjustmentBehavior = .never
        scroll.decelerationRate = .fast
        addSubview(scroll)
        scroll.addSubview(canvas)
        ruler.isUserInteractionEnabled = false
        scroll.addSubview(ruler)

        for handle in [leftHandle, rightHandle] {
            handle.isHidden = true
            let pan = UIPanGestureRecognizer(target: self, action: #selector(trimmed))
            pan.delegate = self
            handle.addGestureRecognizer(pan)
            canvas.addSubview(handle)
        }

        mute.tintColor = .white
        mute.titleLabel?.font = .systemFont(ofSize: 9, weight: .medium)
        mute.addAction(UIAction { [weak self] _ in self?.model.toggleMainSound() }, for: .touchUpInside)
        canvas.addSubview(mute)

        guide.backgroundColor = Theme.uiAccent
        guide.isHidden = true
        canvas.addSubview(guide)

        line.backgroundColor = .white
        line.layer.cornerRadius = 1
        line.layer.shadowOpacity = 0.6
        line.layer.shadowRadius = 2
        line.layer.shadowOffset = .zero
        line.isUserInteractionEnabled = false
        addSubview(line)

        var look = UIButton.Configuration.filled()
        look.image = UIImage(systemName: "plus", withConfiguration: UIImage.SymbolConfiguration(pointSize: 17, weight: .bold))
        look.baseBackgroundColor = .white
        look.baseForegroundColor = .black
        look.cornerStyle = .medium
        plus.configuration = look
        plus.accessibilityLabel = "Добавить видео или фото"
        plus.addAction(UIAction { [weak self] _ in self?.onAdd() }, for: .touchUpInside)
        addSubview(plus)

        canvas.addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(tapped)))
        let press = UILongPressGestureRecognizer(target: self, action: #selector(pressed))
        press.minimumPressDuration = 0.32
        canvas.addGestureRecognizer(press)
        addGestureRecognizer(UIPinchGestureRecognizer(target: self, action: #selector(pinched)))

        model.jumps.sink { [weak self] time in self?.steer(to: time) }.store(in: &listening)
        NotificationCenter.default.publisher(for: Thumbs.didLoad)
            .sink { [weak self] _ in self?.paint() }.store(in: &listening)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    // MARK: layout

    override func layoutSubviews() {
        super.layoutSubviews()
        scroll.frame = bounds
        line.frame = CGRect(x: bounds.midX - 1, y: Look.ruler - 4, width: 2, height: bounds.height - Look.ruler)
        plus.frame = CGRect(x: bounds.maxX - 46, y: Look.ruler + (Look.main - 38) / 2, width: 38, height: 38)
        if bounds.width != lastWidth {
            lastWidth = bounds.width
            scroll.contentInset = UIEdgeInsets(top: 0, left: bounds.midX, bottom: 0, right: bounds.midX)
            reload()
            steer(to: model.playhead.time)
        }
    }

    private func x(_ time: Double) -> CGFloat { CGFloat(time) * pps }
    private var centreTime: Double { Double((scroll.contentOffset.x + bounds.midX) / pps) }

    private func steer(to time: Double) {
        guard trim == nil, lift == nil, order == nil else { return }
        if scroll.isDragging || scroll.isDecelerating { return }
        steering = true
        scroll.contentOffset.x = x(time) - bounds.midX
        steering = false
        paint()
    }

    private func rowY(_ row: Int) -> CGFloat {
        row < 0 ? Look.ruler : Look.ruler + Look.main + 10 + CGFloat(row) * (Look.lane + Look.gap)
    }

    /// Everything put where the edit now says.
    func reload() {
        guard bounds.width > 0 else { return }
        let view = model.view
        let main = view.mainTrack
        let shown = view.clips.filter { $0.kind != .transition }
        let filled = Set(shown.map(\.trackId))
        let sound = Set(shown.filter { $0.kind.isSound }.map(\.trackId))
        let others = view.tracks.map(\.id).filter { $0 != main && filled.contains($0) }
        lanes = others.filter { !sound.contains($0) } + others.filter { sound.contains($0) }
        let captioned = Set(view.tracks.filter { $0.captions != nil }.map(\.id))

        let ids = Set(shown.map(\.id))
        for (id, box) in boxes where !ids.contains(id) {
            box.removeFromSuperview()
            boxes[id] = nil
        }
        for clip in shown {
            let box = boxes[clip.id] ?? {
                let new = ClipBox()
                boxes[clip.id] = new
                canvas.insertSubview(new, at: 0)
                return new
            }()
            let onMain = clip.trackId == main
            let row = onMain ? -1 : (lanes.firstIndex(of: clip.trackId) ?? 0)
            if lift?.clip.id != clip.id {
                box.frame = CGRect(x: x(clip.start), y: rowY(row), width: max(4, x(clip.duration) - 1.5),
                                   height: onMain ? Look.main : Look.lane)
            }
            box.set(clip, media: view.media[clip.mediaId], main: onMain, project: model.path,
                    color: Look.color(clip, captions: captioned.contains(clip.trackId)), selected: clip.id == model.selected)
        }

        let height = max(bounds.height, rowY(lanes.count) + 24)
        let size = CGSize(width: x(view.duration), height: height)
        if scroll.contentSize != size {
            steering = true
            scroll.contentSize = size
            canvas.frame = CGRect(origin: .zero, size: size)
            steering = false
        }
        placeHandles()
        placeCuts()

        let main0 = view.mainClips.filter { $0.kind == .video }
        mute.isHidden = main0.isEmpty
        let silent = !main0.isEmpty && main0.allSatisfy(\.muted)
        mute.setImage(UIImage(systemName: silent ? "speaker.slash.fill" : "speaker.wave.2.fill"), for: .normal)
        mute.accessibilityLabel = silent ? "Включить звук клипов" : "Выключить звук клипов"
        mute.frame = CGRect(x: -58, y: Look.ruler + 7, width: 44, height: 44)

        if let trim, let now = view.clip(trim.clip.id) {
            steering = true
            if trim.start && trim.ripple {
                // The clip's far end stands still, so the end pulled follows
                // the finger though the engine keeps the start where it was.
                scroll.contentOffset.x = trim.offset + x(now.duration - trim.clip.duration)
            }
            steering = false
            model.show(trim.start ? now.start : max(now.start, now.end - 1.2 / view.fps))
        } else if !scroll.isDragging && !scroll.isDecelerating {
            steer(to: model.playhead.time)
        }
        paint()
    }

    private func placeHandles() {
        guard let clip = model.clip, let box = boxes[clip.id], lift == nil, order == nil else {
            leftHandle.isHidden = true
            rightHandle.isHidden = true
            return
        }
        let frame = box.frame
        leftHandle.isHidden = false
        rightHandle.isHidden = false
        // Wide enough to catch a thumb, drawn slim.
        leftHandle.frame = CGRect(x: frame.minX - Look.handle - 8, y: frame.minY, width: Look.handle + 8, height: frame.height)
        rightHandle.frame = CGRect(x: frame.maxX, y: frame.minY, width: Look.handle + 8, height: frame.height)
        canvas.bringSubviewToFront(leftHandle)
        canvas.bringSubviewToFront(rightHandle)
    }

    private func placeCuts() {
        let main = model.view.mainClips
        cutClips = zip(main, main.dropFirst()).filter { abs($0.end - $1.start) < 0.05 }.map(\.1)
        while cuts.count < cutClips.count {
            let button = UIButton(type: .custom)
            button.layer.cornerRadius = 6
            button.layer.shadowOpacity = 0.35
            button.layer.shadowRadius = 2
            button.layer.shadowOffset = .zero
            let index = cuts.count
            button.addAction(UIAction { [weak self] _ in
                guard let self, self.cutClips.indices.contains(index) else { return }
                self.onCut(self.cutClips[index])
            }, for: .touchUpInside)
            canvas.addSubview(button)
            cuts.append(button)
        }
        for (index, button) in cuts.enumerated() {
            guard index < cutClips.count, trim == nil else {
                button.isHidden = true
                continue
            }
            let clip = cutClips[index]
            button.isHidden = x(clip.duration) < 20 || model.selected != nil
            let used = model.view.transition(before: clip) != nil
            button.backgroundColor = used ? Theme.uiAccent : .white
            let sign = UIImage.SymbolConfiguration(pointSize: 11, weight: .bold)
            button.setImage(UIImage(systemName: used ? "arrow.left.arrow.right" : "plus", withConfiguration: sign), for: .normal)
            button.tintColor = used ? .white : .black
            button.accessibilityLabel = "Переход"
            button.frame = CGRect(x: x(clip.start) - 12, y: Look.ruler + (Look.main - 24) / 2, width: 24, height: 24)
            canvas.bringSubviewToFront(button)
        }
    }

    /// Fills in only what is on screen.
    private func paint() {
        let visible = CGRect(origin: scroll.contentOffset, size: bounds.size).insetBy(dx: -60, dy: -20)
        for box in boxes.values where box.frame.intersects(visible) {
            box.paint(visible.offsetBy(dx: -box.frame.minX, dy: 0), pps: pps)
        }
        ruler.frame = CGRect(x: scroll.contentOffset.x, y: scroll.contentOffset.y, width: bounds.width, height: Look.ruler)
        ruler.show(from: scroll.contentOffset.x, pps: pps)
        scroll.bringSubviewToFront(ruler)
    }

    // MARK: scrubbing and zoom

    func scrollViewWillBeginDragging(_ scrollView: UIScrollView) { model.pause() }

    func scrollViewDidScroll(_ scrollView: UIScrollView) {
        paint()
        guard !steering, trim == nil, lift == nil, scroll.isDragging || scroll.isDecelerating else { return }
        model.scrub(centreTime)
    }

    @objc private func pinched(_ pinch: UIPinchGestureRecognizer) {
        switch pinch.state {
        case .began:
            model.pause()
            scroll.panGestureRecognizer.isEnabled = false
            pinchStart = (pps, model.playhead.time)
        case .changed:
            let next = min(480, max(3, pinchStart.pps * pinch.scale))
            guard next != pps else { return }
            pps = next
            reload()
            steering = true
            scroll.contentOffset.x = x(pinchStart.time) - bounds.midX
            steering = false
            paint()
        default:
            scroll.panGestureRecognizer.isEnabled = true
        }
    }

    // MARK: selecting

    private func box(at point: CGPoint) -> ClipBox? {
        boxes.values.first { $0.frame.insetBy(dx: 0, dy: -2).contains(point) }
    }

    @objc private func tapped(_ tap: UITapGestureRecognizer) {
        let hit = box(at: tap.location(in: canvas))?.clip
        Haptic.tick()
        model.selected = hit?.id == model.selected ? nil : hit?.id
        model.pause()
    }

    // MARK: snapping

    private func snap(_ times: [Double], ignoring id: String) -> (shift: Double, at: Double)? {
        guard Prefs.shared.snapping else { return nil }
        let reach = Prefs.shared.snapDistance / Double(pps)
        var best: (shift: Double, at: Double)?
        var marks = [0, model.playhead.time]
        for clip in model.view.clips where clip.id != id && clip.kind != .transition { marks += [clip.start, clip.end] }
        for time in times {
            for mark in marks where abs(mark - time) < min(reach, abs(best?.shift ?? .infinity)) {
                best = (mark - time, mark)
            }
        }
        return best
    }

    private func showGuide(_ time: Double?) {
        guide.isHidden = time == nil
        guard let time else { return }
        guide.frame = CGRect(x: x(time) - 0.75, y: Look.ruler, width: 1.5, height: canvas.bounds.height)
        canvas.bringSubviewToFront(guide)
    }

    // MARK: pulling an end

    func gestureRecognizer(_ gesture: UIGestureRecognizer, shouldBeRequiredToFailBy other: UIGestureRecognizer) -> Bool {
        other === scroll.panGestureRecognizer || other is UILongPressGestureRecognizer
    }

    @objc private func trimmed(_ pan: UIPanGestureRecognizer) {
        switch pan.state {
        case .began:
            guard let clip = model.clip else { return }
            model.pause()
            Haptic.tick()
            trim = Trim(clip: clip, start: pan.view === leftHandle,
                        ripple: Prefs.shared.magnet && clip.trackId == model.view.mainTrack, offset: scroll.contentOffset.x)
            placeCuts()
        case .changed:
            guard var now = trim else { return }
            now.shift = pan.translation(in: self).x
            var delta = Double(now.shift / pps)
            var mark: Double?
            if !now.ripple || !now.start {
                let edge = (now.start ? now.clip.start : now.clip.end) + delta
                if let found = snap([edge], ignoring: now.clip.id), !now.ripple || abs(found.at - model.playhead.time) < 1e-6 {
                    delta += found.shift
                    mark = found.at
                }
            }
            if mark != nil && !now.snapped { Haptic.tick() }
            now.snapped = mark != nil
            trim = now
            showGuide(mark)
            model.live(Do.trim(now.clip.id, edge: now.start ? "start" : "end", delta: delta, ripple: now.ripple))
        default:
            guard trim != nil else { return }
            showGuide(nil)
            model.endLive()
            let time = centreTime
            trim = nil
            model.scrub(time)
            reload()
        }
    }

    // MARK: picking a clip up

    @objc private func pressed(_ press: UILongPressGestureRecognizer) {
        finger = press.location(in: self)
        switch press.state {
        case .began:
            guard let box = box(at: press.location(in: canvas)), let clip = box.clip else { return }
            model.pause()
            Haptic.bump()
            if clip.trackId == model.view.mainTrack {
                guard model.view.mainClips.count > 1 else { return }
                startOrder(clip)
            } else {
                let grab = press.location(in: box)
                lift = Lift(clip: clip, box: box, grab: grab, start: clip.start, row: lanes.firstIndex(of: clip.trackId) ?? 0)
                placeHandles()
                canvas.bringSubviewToFront(box)
                box.alpha = 0.85
                box.transform = CGAffineTransform(scaleX: 1.02, y: 1.08)
                glide = DisplayLink { [weak self] in self?.drift() }
            }
        case .changed:
            order?.move(to: finger.x)
            drag()
        default:
            let cancelled = press.state != .ended
            if let order {
                let result = order.order
                order.removeFromSuperview()
                self.order = nil
                scroll.alpha = 1
                if !cancelled { model.reorder(result) }
                reload()
            }
            drop(cancelled: cancelled)
        }
    }

    private func startOrder(_ clip: Clip) {
        let view = ReorderView(clips: model.view.mainClips, held: clip.id, from: finger.x,
                               frame: CGRect(x: 0, y: Look.ruler, width: bounds.width, height: Look.main),
                               pictures: { [weak self] clip in self?.boxes[clip.id]?.picture })
        scroll.alpha = 0.12
        addSubview(view)
        order = view
        leftHandle.isHidden = true
        rightHandle.isHidden = true
    }

    /// The timeline runs under a clip held near its edge.
    private func drift() {
        guard lift != nil else { return }
        let edge: CGFloat = 44
        var step: CGFloat = 0
        if finger.x < edge { step = -(edge - finger.x) / 5 }
        if finger.x > bounds.width - edge { step = (finger.x - bounds.width + edge) / 5 }
        guard step != 0 else { return }
        steering = true
        scroll.contentOffset.x = min(max(-bounds.midX, scroll.contentOffset.x + step), scroll.contentSize.width + bounds.midX)
        steering = false
        drag()
        paint()
    }

    private func drag() {
        guard var now = lift else { return }
        let point = convert(finger, to: canvas)
        var start = max(0, Double((point.x - now.grab.x) / pps))
        var mark: Double?
        if let found = snap([start, start + now.clip.duration], ignoring: now.clip.id) {
            start = max(0, start + found.shift)
            mark = found.at
        }
        if mark != nil && !now.snapped { Haptic.tick() }
        now.snapped = mark != nil
        now.start = start
        let row = Int(((point.y - rowY(0)) / (Look.lane + Look.gap)).rounded(.down))
        now.row = min(max(0, row), lanes.count)
        lift = now
        showGuide(mark)
        now.box.center = CGPoint(x: x(start) + now.box.bounds.width / 2, y: point.y)
    }

    private func drop(cancelled: Bool) {
        glide = nil
        guard let done = lift else { return }
        lift = nil
        showGuide(nil)
        done.box.alpha = 1
        done.box.transform = .identity
        let track = lanes.indices.contains(done.row) ? lanes[done.row] : nil
        if !cancelled, abs(done.start - done.clip.start) > 1e-4 || track != done.clip.trackId {
            model.move(done.clip, to: done.start, track: track)
        }
        model.scrub(centreTime)
        reload()
    }
}

/// A view whose children answer touches outside its bounds: the ends of the
/// first and the last clip lie there.
private final class OpenView: UIView {
    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool { true }
}

private final class HandleView: UIView {
    private let left: Bool
    init(left: Bool) {
        self.left = left
        super.init(frame: .zero)
        isOpaque = false
        contentMode = .redraw
        accessibilityLabel = left ? "Начало клипа" : "Конец клипа"
    }
    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func draw(_ rect: CGRect) {
        let body = CGRect(x: left ? bounds.width - Look.handle : 0, y: 0, width: Look.handle, height: bounds.height)
        UIColor.white.setFill()
        UIBezierPath(roundedRect: body, byRoundingCorners: left ? [.topLeft, .bottomLeft] : [.topRight, .bottomRight],
                     cornerRadii: CGSize(width: 7, height: 7)).fill()
        UIColor(white: 0.25, alpha: 1).setFill()
        UIBezierPath(roundedRect: CGRect(x: body.midX - 1, y: body.midY - 8, width: 2, height: 16), cornerRadius: 1).fill()
    }
}

/// Seconds along the top.
private final class RulerView: UIView {
    private var from: CGFloat = 0
    private var pps: CGFloat = 60

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = Theme.uiBack
        contentMode = .redraw
    }
    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    func show(from: CGFloat, pps: CGFloat) {
        guard from != self.from || pps != self.pps else { return }
        self.from = from
        self.pps = pps
        setNeedsDisplay()
    }

    override func draw(_ rect: CGRect) {
        let steps: [Double] = [0.5, 1, 2, 5, 10, 15, 30, 60, 120, 300, 600]
        let step = steps.first { CGFloat($0) * pps >= 64 } ?? 1200
        let attributes: [NSAttributedString.Key: Any] = [
            .font: UIFont.monospacedDigitSystemFont(ofSize: 9, weight: .medium), .foregroundColor: UIColor(white: 0.55, alpha: 1)]
        UIColor(white: 0.35, alpha: 1).setFill()
        var index = max(0, Int((Double(from / pps) / step).rounded(.down)))
        while true {
            let time = Double(index) * step
            let at = CGFloat(time) * pps - from
            if at > bounds.width + 40 { break }
            let text = (step < 1 && index % 2 == 1 ? String(format: "%.1f", time) : Clock.short(time)) as NSString
            let size = text.size(withAttributes: attributes)
            text.draw(at: CGPoint(x: at - size.width / 2, y: 5), withAttributes: attributes)
            UIBezierPath(ovalIn: CGRect(x: at + CGFloat(step) * pps / 2 - 1, y: 10, width: 2, height: 2)).fill()
            index += 1
        }
    }
}

/// One clip on its lane.
private final class ClipBox: UIView {
    private(set) var clip: Clip?
    private var media: Media?
    private var project = ""
    private var tiles: [CALayer] = []
    private let wave = CAShapeLayer()
    private let label = UILabel()
    private let badge = UILabel()
    private let badges = UIImageView()
    private var main = false

    /// What the clip looks like in small, for a reorder.
    var picture: UIImage? {
        guard let clip, let media else { return nil }
        return Thumbs.shared.frame(media.path, at: clip.sourceStart, still: clip.kind == .image, step: 1)
    }

    init() {
        super.init(frame: .zero)
        layer.cornerRadius = 6
        layer.masksToBounds = true
        isUserInteractionEnabled = false
        wave.fillColor = UIColor(white: 1, alpha: 0.55).cgColor
        layer.addSublayer(wave)
        label.font = .systemFont(ofSize: 11, weight: .medium)
        label.textColor = .white
        addSubview(label)
        badge.font = .monospacedDigitSystemFont(ofSize: 10, weight: .semibold)
        badge.textColor = .white
        badge.textAlignment = .center
        badge.backgroundColor = UIColor(white: 0, alpha: 0.6)
        badge.layer.cornerRadius = 4
        badge.layer.masksToBounds = true
        addSubview(badge)
        badges.tintColor = .white
        badges.contentMode = .scaleAspectFit
        addSubview(badges)
    }
    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    func set(_ clip: Clip, media: Media?, main: Bool, project: String, color: UIColor, selected: Bool) {
        self.clip = clip
        self.media = media
        self.main = main
        self.project = project
        backgroundColor = color
        layer.borderWidth = selected ? 2 : 0
        layer.borderColor = UIColor.white.cgColor
        let pictured = clip.kind == .video || clip.kind == .image
        label.isHidden = pictured
        switch clip.kind {
        case .text: label.text = clip.text.str("content").replacingOccurrences(of: "\n", with: " ")
        case .layer: label.text = "✦ " + Names.package(clip.effects.first?.id ?? "", clip.name)
        case .audio: label.text = "♪ " + clip.name
        default: label.text = clip.name
        }
        badge.isHidden = !selected && abs(clip.speed - 1) < 0.01
        let length = Clock.seconds(clip.duration)
        badge.text = abs(clip.speed - 1) < 0.01 ? length : (selected ? "\(length) · " : "") + Clock.speed(clip.speed)
        let silent = main && clip.kind == .video && clip.muted
        badges.isHidden = !silent
        badges.image = silent ? UIImage(systemName: "speaker.slash.fill") : nil
        if !pictured {
            tiles.forEach { $0.removeFromSuperlayer() }
            tiles = []
        }
        wave.isHidden = clip.kind != .audio
    }

    func paint(_ visible: CGRect, pps: CGFloat) {
        guard let clip else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }

        let from = max(0, visible.minX)
        let to = min(bounds.width, visible.maxX)
        let inset = max(6, from + (from > 0 ? 66 : 6))
        label.frame = CGRect(x: inset, y: clip.kind == .audio ? 2 : 0, width: max(0, bounds.width - inset - 4),
                             height: clip.kind == .audio ? 14 : bounds.height)
        let wide = badge.intrinsicContentSize.width + 8
        badge.frame = CGRect(x: max(4, min(bounds.width - wide - 4, from + (from > 0 ? 66 : 4))), y: bounds.height - 18, width: wide, height: 14)
        badge.alpha = bounds.width > wide + 8 ? 1 : 0
        badges.frame = CGRect(x: 5, y: 5, width: 12, height: 12)
        guard to > from, let media else { return }

        if clip.kind == .audio {
            guard let outline = Thumbs.shared.outline(project: project, file: media.path) else { return }
            let path = CGMutablePath()
            let base = bounds.height - 2
            let tall = bounds.height - 14
            var at = (from / 3).rounded(.down) * 3
            while at < to {
                let time = clip.sourceStart + Double(at / pps) * clip.speed
                let slot = Int(time * Double(Thumbs.perSecond))
                if outline.indices.contains(slot) {
                    let high = max(1, min(1, CGFloat(outline[slot]) * CGFloat(clip.volume)) * tall)
                    path.addRect(CGRect(x: at, y: base - high, width: 2, height: high))
                }
                at += 3
            }
            wave.path = path
            return
        }
        guard clip.kind == .video || clip.kind == .image else { return }
        let side = bounds.height
        let first = Int(from / side)
        let last = Int(max(from, to - 0.01) / side)
        while tiles.count < last - first + 1 {
            let tile = CALayer()
            tile.contentsGravity = .resizeAspectFill
            tile.masksToBounds = true
            layer.insertSublayer(tile, at: 0)
            tiles.append(tile)
        }
        let seconds = Double(side / pps) * clip.speed
        let step = pow(2, (log2(max(0.1, seconds))).rounded(.down))
        for (offset, tile) in tiles.enumerated() {
            let index = first + offset
            tile.isHidden = index > last
            guard index <= last else { continue }
            tile.frame = CGRect(x: CGFloat(index) * side, y: 0, width: side, height: side)
            let time = clip.sourceStart + (Double(index) + 0.5) * seconds
            let limit = media.duration.map { max(0, $0 - 0.1) } ?? time
            if let image = Thumbs.shared.frame(media.path, at: min(time, limit), still: clip.kind == .image, step: step) {
                tile.contents = image.cgImage
            }
        }
    }
}

/// The main lane folded into squares while one of them is carried.
private final class ReorderView: UIView {
    private(set) var order: [String]
    private let held: String
    private var squares: [String: UIImageView] = [:]
    private let side: CGFloat
    private let pitch: CGFloat
    private let left: CGFloat

    init(clips: [Clip], held: String, from x: CGFloat, frame: CGRect, pictures: (Clip) -> UIImage?) {
        order = clips.map(\.id)
        self.held = held
        let room = (frame.width - 16) / CGFloat(max(1, clips.count))
        pitch = min(frame.height + 6, room)
        side = min(frame.height, max(8, pitch - 4))
        let index = CGFloat(order.firstIndex(of: held) ?? 0)
        let whole = pitch * CGFloat(clips.count)
        left = min(max(8, x - pitch * (index + 0.5)), max(8, frame.width - 8 - whole))
        super.init(frame: frame)
        for clip in clips {
            let square = UIImageView(image: pictures(clip))
            square.backgroundColor = UIColor(white: 0.25, alpha: 1)
            square.contentMode = .scaleAspectFill
            square.clipsToBounds = true
            square.layer.cornerRadius = 8
            square.layer.borderColor = UIColor.white.cgColor
            square.layer.borderWidth = clip.id == held ? 2 : 0
            square.bounds = CGRect(x: 0, y: 0, width: side, height: frame.height)
            addSubview(square)
            squares[clip.id] = square
        }
        settle()
        if let square = squares[held] {
            bringSubviewToFront(square)
            square.transform = CGAffineTransform(scaleX: 1.12, y: 1.12)
        }
        move(to: x)
    }
    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    private func settle() {
        for (index, id) in order.enumerated() where id != held {
            squares[id]?.center = CGPoint(x: left + pitch * (CGFloat(index) + 0.5), y: bounds.midY)
        }
    }

    func move(to x: CGFloat) {
        squares[held]?.center = CGPoint(x: x, y: bounds.midY - 6)
        let slot = min(max(0, Int((x - left) / pitch)), order.count - 1)
        guard let now = order.firstIndex(of: held), now != slot else { return }
        order.remove(at: now)
        order.insert(held, at: slot)
        Haptic.tick()
        UIView.animate(withDuration: 0.18) { self.settle() }
    }
}
