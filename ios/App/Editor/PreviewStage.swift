import SwiftUI
import UIKit

/// The picture, with the selected clip's box over it.
struct PreviewStage: UIViewRepresentable {
    @ObservedObject var model: EditorModel
    @ObservedObject var playhead: Playhead
    let onEditText: () -> Void

    func makeUIView(context: Context) -> StageView { StageView(model: model) }
    func updateUIView(_ view: StageView, context: Context) {
        view.onEditText = onEditText
        view.refresh()
    }
    static func dismantleUIView(_ view: StageView, coordinator: ()) { view.detach() }
}

/// The layer the engine draws on.
final class MetalView: UIView {
    override class var layerClass: AnyClass { CAMetalLayer.self }
}

final class StageView: UIView, UIGestureRecognizerDelegate {
    var onEditText: () -> Void = {}

    private let model: EditorModel
    private let metal = MetalView()
    private let box = CAShapeLayer()
    private let shade = CAShapeLayer()
    private let guideX = UIView()
    private let guideY = UIView()
    private let grip = UIImageView(image: UIImage(systemName: "arrow.up.left.and.arrow.down.right.circle.fill"))
    private var attached: CGSize = .zero
    private var attaching: Task<Void, Never>?
    private var awake = true

    /// The clip under the fingers and where it was when they came down.
    private var held: (clip: Clip, start: Placement, now: Placement)?
    private var cornerStart: CGPoint?
    private var down = 0
    private var snapped = (false, false)

    init(model: EditorModel) {
        self.model = model
        super.init(frame: .zero)
        isMultipleTouchEnabled = true
        metal.isUserInteractionEnabled = false
        metal.backgroundColor = .black
        metal.layer.contentsGravity = .resizeAspect
        addSubview(metal)
        for (layer, color, width) in [(shade, UIColor(white: 0, alpha: 0.4), 3.5), (box, UIColor.white, 1.5)] {
            layer.fillColor = nil
            layer.strokeColor = color.cgColor
            layer.lineWidth = width
            self.layer.addSublayer(layer)
        }
        for guide in [guideX, guideY] {
            guide.backgroundColor = Theme.uiAccent
            guide.isHidden = true
            addSubview(guide)
        }
        grip.tintColor = .white
        grip.backgroundColor = UIColor(white: 0.1, alpha: 1)
        grip.layer.cornerRadius = 13
        grip.isHidden = true
        addSubview(grip)

        let tap = UITapGestureRecognizer(target: self, action: #selector(tapped))
        let twice = UITapGestureRecognizer(target: self, action: #selector(tappedTwice))
        twice.numberOfTapsRequired = 2
        let pan = UIPanGestureRecognizer(target: self, action: #selector(panned))
        pan.maximumNumberOfTouches = 2
        let pinch = UIPinchGestureRecognizer(target: self, action: #selector(pinched))
        let turn = UIRotationGestureRecognizer(target: self, action: #selector(turned))
        for gesture in [tap, twice, pan, pinch, turn] as [UIGestureRecognizer] {
            gesture.delegate = self
            addGestureRecognizer(gesture)
        }

        let centre = NotificationCenter.default
        centre.addObserver(self, selector: #selector(slept), name: UIApplication.didEnterBackgroundNotification, object: nil)
        centre.addObserver(self, selector: #selector(woke), name: UIApplication.willEnterForegroundNotification, object: nil)
    }
    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    // MARK: the surface

    /// The frame's shape, centred in what room there is.
    private var frameRect: CGRect {
        let size = model.view.size
        guard bounds.width > 0, bounds.height > 0, size.width > 0, size.height > 0 else { return .zero }
        let scale = min(bounds.width / size.width, bounds.height / size.height)
        let fitted = CGSize(width: size.width * scale, height: size.height * scale)
        return CGRect(x: (bounds.width - fitted.width) / 2, y: (bounds.height - fitted.height) / 2,
                      width: fitted.width, height: fitted.height)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        refresh()
    }

    private func attach() {
        guard awake, window != nil, let preview = model.preview else { return }
        let size = metal.bounds.size
        guard size.width > 4, size.height > 4, size != attached else { return }
        attached = size
        let scale = window?.screen.scale ?? 3
        metal.contentScaleFactor = scale
        let layer = metal.layer
        layer.contentsScale = scale
        let address = UInt64(UInt(bitPattern: Unmanaged.passUnretained(layer).toOpaque()))
        let width = UInt32(size.width * scale), height = UInt32(size.height * scale)
        let before = attaching
        let again = model.playhead.time
        attaching = Task {
            await before?.value
            do {
                let said = try await Core.shared.run {
                    // The layer is held here until the engine has taken it.
                    try withExtendedLifetime(layer) {
                        try preview.attachSurface(window: address, width: width, height: height, mode: "metal")
                    }
                }
                Log.add("предпросмотр: \(said)")
                model.show(again)
            } catch {
                attached = .zero
                Log.add("предпросмотр не подключился: \(error)")
            }
        }
    }

    func detach() {
        attached = .zero
        guard let preview = model.preview else { return }
        let layer = metal.layer
        // Nothing may draw on the layer once it is gone.
        Task { _ = try? await Core.shared.run { withExtendedLifetime(layer) { preview.detachSurface() } } }
    }

    @objc private func slept() {
        awake = false
        attached = .zero
        guard let preview = model.preview else { return }
        // Metal from the background is an error, so at once and here.
        preview.pause()
        preview.detachSurface()
    }

    @objc private func woke() {
        awake = true
        refresh()
    }

    // MARK: the box

    func refresh() {
        let rect = frameRect
        if metal.frame != rect { metal.frame = rect }
        attach()
        drawBox()
    }

    private struct Quad {
        var centre: CGPoint
        var size: CGSize
        var angle: CGFloat
        var anchor: CGPoint

        func local(_ point: CGPoint) -> CGPoint {
            let dx = point.x - centre.x, dy = point.y - centre.y
            return CGPoint(x: dx * cos(-angle) - dy * sin(-angle), y: dx * sin(-angle) + dy * cos(-angle))
        }
        func contains(_ point: CGPoint, slack: CGFloat) -> Bool {
            let at = local(point)
            return abs(at.x) <= size.width / 2 + slack && abs(at.y) <= size.height / 2 + slack
        }
        func corner(_ sx: CGFloat, _ sy: CGFloat) -> CGPoint {
            let x = sx * size.width / 2, y = sy * size.height / 2
            return CGPoint(x: centre.x + x * cos(angle) - y * sin(angle), y: centre.y + x * sin(angle) + y * cos(angle))
        }
    }

    private func quad(_ clip: Clip, _ place: Placement) -> Quad {
        let frame = metal.frame
        let anchor = CGPoint(x: frame.midX + place.offsetX * frame.width, y: frame.midY + place.offsetY * frame.height)
        let angle = place.rotation * .pi / 180
        if clip.kind == .text || clip.kind == .shape {
            let painted = model.bounds[clip.id] ?? CGRect(x: 0, y: 0, width: 0.4, height: 0.12)
            let px = painted.minX * frame.width * place.scale, py = painted.minY * frame.height * place.scale
            let turned = CGPoint(x: px * cos(angle) - py * sin(angle), y: px * sin(angle) + py * cos(angle))
            let size = CGSize(width: painted.width * frame.width * place.scale, height: painted.height * frame.height * place.scale)
            return Quad(centre: CGPoint(x: anchor.x + turned.x, y: anchor.y + turned.y), size: size, angle: angle, anchor: anchor)
        }
        let media = model.view.media[clip.mediaId]
        let source = media.map(\.size).flatMap { $0.width > 0 && $0.height > 0 ? $0 : nil } ?? model.view.size
        let fit = min(frame.width / source.width, frame.height / source.height)
        return Quad(centre: anchor, size: CGSize(width: source.width * fit * place.scale, height: source.height * fit * place.scale),
                    angle: angle, anchor: anchor)
    }

    private var shown: Clip? {
        guard let clip = model.clip, clip.kind.isPlaceable, clip.contains(model.playhead.time), !model.playhead.playing else { return nil }
        return clip
    }

    private func drawBox() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        guard let clip = shown else {
            box.path = nil
            shade.path = nil
            grip.isHidden = true
            return
        }
        let place = held?.clip.id == clip.id ? held!.now : clip.placement
        let quad = self.quad(clip, place)
        let path = CGMutablePath()
        path.addLines(between: [quad.corner(-1, -1), quad.corner(1, -1), quad.corner(1, 1), quad.corner(-1, 1)])
        path.closeSubpath()
        box.path = path
        shade.path = path
        // Full-frame footage needs no handle in its way.
        grip.isHidden = clip.trackId == model.view.mainTrack && held == nil && place == Placement()
        let corner = quad.corner(1, 1)
        let inside = bounds.insetBy(dx: 13, dy: 13)
        grip.bounds = CGRect(x: 0, y: 0, width: 26, height: 26)
        grip.center = CGPoint(x: min(max(corner.x, inside.minX), inside.maxX), y: min(max(corner.y, inside.minY), inside.maxY))
    }

    // MARK: fingers

    private func hit(_ point: CGPoint) -> Clip? {
        let time = model.playhead.time
        let order = Dictionary(uniqueKeysWithValues: model.view.tracks.enumerated().map { ($1.id, $0) })
        return model.view.clips
            .filter { $0.kind.isPlaceable && $0.contains(time) }
            .sorted { order[$0.trackId, default: 0] > order[$1.trackId, default: 0] }
            .first { quad($0, $0.placement).contains(point, slack: 8) }
    }

    @objc private func tapped(_ tap: UITapGestureRecognizer) {
        let clip = hit(tap.location(in: self))
        if model.playhead.playing { return model.pause() }
        Haptic.tick()
        model.selected = clip?.id == model.selected ? nil : clip?.id
    }

    @objc private func tappedTwice(_ tap: UITapGestureRecognizer) {
        guard let clip = hit(tap.location(in: self)), clip.kind == .text else { return }
        model.selected = clip.id
        onEditText()
    }

    private func grab(at point: CGPoint) {
        model.pause()
        let over = hit(point)
        let main = model.view.mainTrack
        // A title over the picture wins over the picture being selected.
        let target = shown.flatMap { mine -> Clip? in
            if let over, over.id != mine.id, over.trackId != main, mine.trackId == main { return over }
            return mine
        } ?? over
        guard let target else { return }
        if model.selected != target.id { model.selected = target.id }
        held = (target, target.placement, target.placement)
    }

    private func begin(_ gesture: UIGestureRecognizer) {
        down += 1
        if held == nil { grab(at: gesture.location(in: self)) }
    }

    private func finish() {
        down = max(0, down - 1)
        guard down == 0 else { return }
        cornerStart = nil
        guideX.isHidden = true
        guideY.isHidden = true
        if held != nil { model.endLive() }
        held = nil
    }

    private func push() {
        guard let held else { return }
        model.live(Do.transform(held.clip.id, held.now))
        drawBox()
    }

    @objc private func panned(_ pan: UIPanGestureRecognizer) {
        let point = pan.location(in: self)
        switch pan.state {
        case .began:
            let moved = pan.translation(in: self)
            let origin = CGPoint(x: point.x - moved.x, y: point.y - moved.y)
            if !grip.isHidden, hypot(origin.x - grip.center.x, origin.y - grip.center.y) < 30, let clip = shown {
                model.pause()
                held = (clip, clip.placement, clip.placement)
                cornerStart = origin
            }
            begin(pan)
        case .changed:
            guard var now = held else { return }
            let frame = metal.frame
            if let from = cornerStart, pan.numberOfTouches < 2 {
                let anchor = quad(now.clip, now.start).anchor
                let a = CGPoint(x: from.x - anchor.x, y: from.y - anchor.y), b = CGPoint(x: point.x - anchor.x, y: point.y - anchor.y)
                now.now.scale = min(8, max(0.05, now.start.scale * hypot(b.x, b.y) / max(1, hypot(a.x, a.y))))
                now.now.rotation = square(now.start.rotation + (atan2(b.y, b.x) - atan2(a.y, a.x)) * 180 / .pi)
            } else {
                let moved = pan.translation(in: self)
                var x = now.start.offsetX + moved.x / frame.width
                var y = now.start.offsetY + moved.y / frame.height
                let near = (abs(x) * frame.width < 7, abs(y) * frame.height < 7)
                if near.0 { x = 0 }
                if near.1 { y = 0 }
                if (near.0 && !snapped.0) || (near.1 && !snapped.1) { Haptic.tick() }
                snapped = near
                guideX.isHidden = !near.0
                guideY.isHidden = !near.1
                guideX.frame = CGRect(x: frame.midX - 0.5, y: frame.minY, width: 1, height: frame.height)
                guideY.frame = CGRect(x: frame.minX, y: frame.midY - 0.5, width: frame.width, height: 1)
                now.now.offsetX = x
                now.now.offsetY = y
            }
            held = now
            push()
        case .ended, .cancelled, .failed: finish()
        default: break
        }
    }

    @objc private func pinched(_ pinch: UIPinchGestureRecognizer) {
        switch pinch.state {
        case .began: begin(pinch)
        case .changed:
            guard var now = held else { return }
            now.now.scale = min(8, max(0.05, now.start.scale * pinch.scale))
            held = now
            push()
        case .ended, .cancelled, .failed: finish()
        default: break
        }
    }

    @objc private func turned(_ turn: UIRotationGestureRecognizer) {
        switch turn.state {
        case .began: begin(turn)
        case .changed:
            guard var now = held else { return }
            now.now.rotation = square(now.start.rotation + turn.rotation * 180 / .pi)
            held = now
            push()
        case .ended, .cancelled, .failed: finish()
        default: break
        }
    }

    private func square(_ degrees: Double) -> Double {
        let near = (degrees / 90).rounded() * 90
        return abs(degrees - near) < 4 ? near : degrees
    }

    func gestureRecognizer(_ gesture: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
        !(gesture is UITapGestureRecognizer) && !(other is UITapGestureRecognizer)
    }
}
