import SwiftUI

/// What replaces the timeline while one thing is being set.
struct PanelView: View {
    @ObservedObject var model: EditorModel
    let panel: Panel
    let cut: String?
    @Binding var typing: Bool
    let keyboard: Bool
    let open: (EditorScreen.Sheet) -> Void

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text(title).font(.headline)
                Spacer()
                Button { done() } label: {
                    Image(systemName: "checkmark").font(.system(size: 16, weight: .bold))
                        .frame(width: 44, height: 34)
                        .foregroundStyle(.black).background(Theme.accent, in: Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Готово")
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            content.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        }
        .background(Theme.panel.ignoresSafeArea(edges: .bottom))
    }

    private func done() {
        Haptic.tick()
        model.endLive()
        // With the keyboard up this puts it away, and the looks under it show.
        if keyboard {
            typing = false
            UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
            return
        }
        model.panel = nil
        typing = false
    }

    private var title: String {
        switch panel {
        case .speed: return "Скорость"
        case .volume: return "Громкость"
        case .animation: return "Анимация"
        case .opacity: return "Прозрачность"
        case .mask: return "Маска"
        case .adjust: return "Коррекция"
        case .background: return "Фон"
        case .format: return "Формат"
        case .noise: return "Шумоподавление звука"
        case .cutout: return "Удалить фон"
        case .palette: return "Палитра"
        case .filters: return "Фильтры"
        case .effects: return "Эффекты"
        case .voice: return "Эффекты звука"
        case .transitions: return "Переход"
        case .text: return "Текст"
        case .stickers: return "Стикеры"
        case .captions: return "Субтитры"
        case .sound: return "Звук"
        }
    }

    @ViewBuilder private var content: some View {
        switch panel {
        case .speed: if let clip = model.clip { SpeedPanel(model: model, clip: clip) }
        case .volume: if let clip = model.clip { VolumePanel(model: model, clip: clip) }
        case .animation: if let clip = model.clip { AnimationPanel(model: model, clip: clip).id(clip.id) }
        case .opacity:
            if let clip = model.clip {
                Dial(title: "Прозрачность", value: clip.opacity, range: 0...1, neutral: 1,
                     change: { model.live(Do.update(clip.id, ["opacity": $0])) }, end: model.endLive).padding(16)
            }
        case .mask: if let clip = model.clip { MaskPanel(model: model, clip: clip) }
        case .adjust: if let clip = model.target { AdjustPanel(model: model, clip: clip) }
        case .background: BackgroundPanel(model: model)
        case .format: FormatPanel(model: model)
        case .noise: if let clip = model.clip { NoisePanel(model: model, clip: clip) }
        case .cutout: if let clip = model.clip { CutoutPanel(model: model, clip: clip) }
        case .palette: if let clip = model.target { PalettePanel(model: model, clip: clip).id(clip.id) }
        case .filters: FiltersPanel(model: model)
        case .effects: EffectsPanel(model: model, kind: "effect")
        case .voice: EffectsPanel(model: model, kind: "audio")
        case .transitions: TransitionsPanel(model: model, cut: cut)
        case .text: TextPanel(model: model, typing: $typing)
        case .stickers: StickersPanel(model: model)
        case .captions: CaptionsPanel(model: model, open: open)
        case .sound: SoundPanel(model: model, open: open)
        }
    }
}

private struct SpeedPanel: View {
    let model: EditorModel
    let clip: Clip
    private let presets = [0.25, 0.5, 0.75, 1, 1.25, 1.5, 2, 3, 5]
    private var ripple: Bool { Prefs.shared.magnet && clip.trackId == model.view.mainTrack }

    private func command(_ speed: Double) -> JSON {
        Do.op("setClipSpeed", ["clipId": clip.id, "speed": speed, "ripple": ripple])
    }

    var body: some View {
        VStack(spacing: 18) {
            // Even steps of the slider are even steps to the eye: doublings.
            Dial(title: "Скорость", value: log2(clip.speed), range: log2(0.1)...log2(10), neutral: 0,
                 show: { Clock.speed(pow(2, $0)) },
                 change: { model.live(command((pow(2, $0) * 100).rounded() / 100)) }, end: model.endLive)
                .padding(.horizontal, 16)
            Row {
                ForEach(presets, id: \.self) { speed in
                    Chip(title: Clock.speed(speed), on: abs(clip.speed - speed) < 0.01) { model.apply(command(speed)) }
                }
            }
            HStack {
                Text("Было \(Clock.seconds(clip.duration * clip.speed)), станет \(Clock.seconds(clip.duration))")
                Spacer()
            }
            .font(.footnote).foregroundStyle(Theme.dim).padding(.horizontal, 16)
        }
        .padding(.top, 12)
    }
}

private struct VolumePanel: View {
    let model: EditorModel
    let clip: Clip

    var body: some View {
        VStack(spacing: 18) {
            Dial(title: "Громкость", value: clip.muted ? 0 : clip.volume, range: 0...2, neutral: 1,
                 change: { model.live(Do.update(clip.id, ["volume": $0, "muted": false])) }, end: model.endLive)
            let most = max(0.2, min(10, clip.duration / 2))
            Dial(title: "Нарастание", value: clip.fadeIn, range: 0...most, neutral: 0, show: Clock.seconds,
                 change: { model.live(Do.update(clip.id, ["fadeIn": $0])) }, end: model.endLive)
            Dial(title: "Затухание", value: clip.fadeOut, range: 0...most, neutral: 0, show: Clock.seconds,
                 change: { model.live(Do.update(clip.id, ["fadeOut": $0])) }, end: model.endLive)
            Chip(title: clip.muted ? "Включить звук" : "Без звука", icon: clip.muted ? "speaker.wave.2" : "speaker.slash", on: clip.muted,
                 tap: model.toggleMute)
        }
        .padding(.horizontal, 16)
        .padding(.top, 6)
    }
}

private struct AnimationPanel: View {
    let model: EditorModel
    let clip: Clip
    @State private var phase = "in"

    private var move: JSON? { clip.motion.obj(phase) }

    private func command(_ kind: String?, seconds: Double) -> JSON {
        var motion = clip.motion
        if let kind {
            var next: JSON = ["kind": kind, "seconds": seconds]
            if phase == "loop" { next["amount"] = move?.num("amount", 1) ?? 1 }
            motion[phase] = next
        } else {
            motion[phase] = nil
        }
        return Do.update(clip.id, ["motion": motion.isEmpty ? NSNull() : motion as Any])
    }

    /// Shows the move as soon as it is chosen.
    private func play() {
        let from = phase == "out" ? max(clip.start, clip.end - 1.2) : clip.start
        model.scrub(from, scroll: true)
        model.play()
    }

    var body: some View {
        let seconds = move?.num("seconds", 0.5) ?? (phase == "loop" ? 1 : 0.5)
        VStack(spacing: 14) {
            Picker("", selection: $phase) {
                Text("Появление").tag("in")
                Text("Исчезновение").tag("out")
                Text("Всё время").tag("loop")
            }
            .pickerStyle(.segmented).padding(.horizontal, 16)
            Row {
                IconCard(title: "Нет", icon: "nosign", on: move == nil) { model.apply(command(nil, seconds: 0)) }
                ForEach(phase == "loop" ? Names.loops : Names.entrances, id: \.id) { item in
                    IconCard(title: item.name, icon: item.icon, on: move?.str("kind") == item.id) {
                        model.apply(command(item.id, seconds: seconds))
                        play()
                    }
                }
            }
            if let move {
                Dial(title: phase == "loop" ? "Период" : "Длительность", value: seconds,
                     range: 0.1...(phase == "loop" ? 4 : max(0.2, min(3, clip.duration / 2))), show: Clock.seconds,
                     change: { model.live(command(move.str("kind"), seconds: $0)) }, end: model.endLive)
                    .padding(.horizontal, 16)
            }
        }
    }
}

struct IconCard: View {
    let title: String
    let icon: String
    let on: Bool
    let tap: () -> Void

    var body: some View {
        Button { Haptic.tick(); tap() } label: {
            VStack(spacing: 6) {
                Image(systemName: icon).font(.system(size: 21)).frame(width: 62, height: 56)
                    .background(Theme.raised, in: RoundedRectangle(cornerRadius: 12))
                    .overlay { RoundedRectangle(cornerRadius: 12).strokeBorder(on ? Theme.accent : .clear, lineWidth: 2) }
                Text(title).font(.system(size: 11)).lineLimit(1).foregroundStyle(on ? .white : Theme.dim)
            }
            .frame(width: 76)
        }
        .buttonStyle(.plain)
    }
}

private struct MaskPanel: View {
    let model: EditorModel
    let clip: Clip
    private let shapes: [(id: String?, name: String, icon: String)] = [
        (nil, "Нет", "nosign"), ("circle", "Круг", "circle"), ("rectangle", "Рамка", "rectangle"), ("linear", "Половина", "rectangle.lefthalf.filled"),
        ("mirror", "Полоса", "rectangle.split.3x1"), ("heart", "Сердце", "heart"), ("star", "Звезда", "star"),
    ]

    private var mask: JSON? { clip.masks.first }
    private var shape: String? { mask?.obj("source")?.str("shape") }

    private func command(_ mask: JSON?) -> JSON { Do.update(clip.id, ["masks": mask.map { [$0] } ?? [JSON]()]) }

    var body: some View {
        VStack(spacing: 14) {
            Row {
                ForEach(shapes, id: \.name) { item in
                    IconCard(title: item.name, icon: item.icon, on: shape == item.id) {
                        guard let id = item.id else { return model.apply(command(nil)) }
                        model.apply(command(["source": ["kind": "shape", "shape": id] as JSON, "feather": mask?.num("feather") ?? 0,
                                             "invert": mask?.flag("invert") ?? false]))
                    }
                }
            }
            if let mask {
                HStack(spacing: 16) {
                    Dial(title: "Размер", value: mask.num("scale", 1), range: 0.1...3, neutral: 1,
                         change: { model.live(command(mask.with("scale", $0))) }, end: model.endLive)
                    Dial(title: "Мягкость", value: mask.num("feather"), range: 0...1, neutral: 0,
                         change: { model.live(command(mask.with("feather", $0))) }, end: model.endLive)
                }
                .padding(.horizontal, 16)
                Chip(title: "Наоборот", icon: "circle.righthalf.filled", on: mask.flag("invert")) {
                    model.apply(command(mask.with("invert", !mask.flag("invert"))))
                }
            }
        }
    }
}

private struct AdjustPanel: View {
    @ObservedObject var model: EditorModel
    let clip: Clip
    @State private var key = "brightness"

    private let icons = [
        "brightness": "sun.max", "contrast": "circle.lefthalf.filled", "saturation": "drop", "temperature": "thermometer.medium",
        "exposure": "plusminus.circle", "highlights": "sun.horizon", "shadows": "moon", "sharpen": "triangle", "fade": "smoke",
        "vignette": "circle.dashed", "tint": "paintpalette", "whites": "circle", "blacks": "circle.fill",
    ]
    private let order = ["brightness", "contrast", "saturation", "temperature", "exposure", "highlights", "shadows", "sharpen",
                         "fade", "vignette", "tint", "whites", "blacks"]

    var body: some View {
        let params = Dictionary((model.package("concat.adjust")?.params ?? []).map { ($0.key, $0) }, uniquingKeysWith: { a, _ in a })
        let now = clip.effects.first { $0.id == "concat.adjust" }?.params ?? [:]
        VStack(spacing: 16) {
            Row {
                ForEach(order.filter { params[$0] != nil }, id: \.self) { item in
                    let changed = abs(now.num(item, params[item]!.fallback) - params[item]!.fallback) > 1e-6
                    IconCard(title: Names.param(params[item]!.label) + (changed ? " •" : ""), icon: icons[item] ?? "slider.horizontal.3", on: key == item) { key = item }
                }
            }
            if let param = params[key] {
                Dial(title: Names.param(param.label), value: now.num(key, param.fallback), range: param.min...param.max, neutral: param.fallback,
                     show: { Self.show($0, param) },
                     change: { model.setAdjust(clip, key: key, value: $0) }, end: model.endLive)
                    .padding(.horizontal, 16).id(key)
            }
            if !now.isEmpty { Chip(title: "Сбросить всё", icon: "arrow.counterclockwise", on: false) { model.resetAdjust(clip) } }
        }
    }

    static func show(_ value: Double, _ param: Param) -> String {
        let span = param.max - param.min
        if span <= 0 { return "" }
        if span <= 10 { return String(format: "%.2f", value).replacingOccurrences(of: ".", with: ",") }
        return "\(Int(value.rounded()))"
    }
}

private struct BackgroundPanel: View {
    @ObservedObject var model: EditorModel
    static let colors = ["#000000", "#ffffff", "#1c1c1e", "#ff5c3a", "#ffcc00", "#34c759", "#0a84ff", "#5e5ce6", "#ff375f", "#f5e6d3", "#a2d2ff", "#cdb4db"]
    @State private var kind = "none"
    @State private var amount = 0.5
    @State private var color = "#000000"

    var body: some View {
        VStack(spacing: 16) {
            Text("Видно, когда видео меньше кадра").font(.footnote).foregroundStyle(Theme.dim)
            Row {
                IconCard(title: "Чёрный", icon: "rectangle.fill", on: kind == "none") { kind = "none"; model.setBackground(["kind": "none"]) }
                ForEach([(0.25, "Слегка"), (0.5, "Размытие"), (0.9, "Сильно")], id: \.0) { item in
                    IconCard(title: item.1, icon: "drop.halffull", on: kind == "blur" && amount == item.0) {
                        kind = "blur"
                        amount = item.0
                        model.setBackground(["kind": "blur", "amount": item.0])
                    }
                }
            }
            Swatches(colors: Self.colors, chosen: kind == "color" ? color : nil) {
                kind = "color"
                color = $0
                model.setBackground(["kind": "color", "color": $0])
            }
        }
    }
}

struct Swatches: View {
    let colors: [String]
    let chosen: String?
    let pick: (String) -> Void

    var body: some View {
        Row(spacing: 10) {
            ColorPicker("", selection: Binding(get: { Color(hex: chosen ?? "#ffffff") }, set: { pick($0.hex) }), supportsOpacity: false)
                .labelsHidden().frame(width: 34, height: 34).accessibilityLabel("Свой цвет")
            ForEach(colors, id: \.self) { color in
                Button { Haptic.tick(); pick(color) } label: {
                    Circle().fill(Color(hex: color)).frame(width: 32, height: 32)
                        .overlay { Circle().strokeBorder(.white.opacity(0.25), lineWidth: 1) }
                        .padding(3)
                        .overlay { Circle().strokeBorder(chosen?.lowercased() == color ? Theme.accent : .clear, lineWidth: 2) }
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Цвет \(color)")
            }
        }
    }
}

extension Color {
    init(hex: String) {
        var value: UInt64 = 0
        Scanner(string: String(hex.dropFirst().prefix(6))).scanHexInt64(&value)
        self.init(red: Double(value >> 16 & 255) / 255, green: Double(value >> 8 & 255) / 255, blue: Double(value & 255) / 255)
    }

    var hex: String {
        var red: CGFloat = 0, green: CGFloat = 0, blue: CGFloat = 0, alpha: CGFloat = 0
        UIColor(self).getRed(&red, green: &green, blue: &blue, alpha: &alpha)
        func byte(_ value: CGFloat) -> Int { Int((min(1, max(0, value)) * 255).rounded()) }
        return String(format: "#%02x%02x%02x", byte(red), byte(green), byte(blue))
    }
}

private struct FormatPanel: View {
    @ObservedObject var model: EditorModel

    var body: some View {
        let short = min(model.view.width, model.view.height)
        let now = Formats.name(model.view.width, model.view.height)
        VStack(spacing: 14) {
            Row(spacing: 12) {
                ForEach(Formats.all, id: \.name) { format in
                    Button {
                        Haptic.tick()
                        let size = Formats.size(format.width, format.height, short: short)
                        model.setFormat(size.0, size.1)
                    } label: {
                        VStack(spacing: 8) {
                            let scale = 52 / max(format.width, format.height)
                            RoundedRectangle(cornerRadius: 5)
                                .strokeBorder(now == format.name ? Theme.accent : Theme.dim, lineWidth: 2)
                                .frame(width: format.width * scale, height: format.height * scale)
                                .frame(width: 64, height: 58)
                            Text(format.name).font(.subheadline.weight(.semibold)).monospacedDigit()
                            Text(format.about).font(.system(size: 10)).foregroundStyle(Theme.dim)
                        }
                        .frame(width: 82)
                    }
                    .buttonStyle(.plain)
                }
            }
            if let clip = model.target, clip.kind.isPicture {
                HStack(spacing: 8) {
                    Chip(title: "Заполнить кадр", icon: "arrow.up.left.and.arrow.down.right", on: false) { model.fill(clip) }
                    Chip(title: "Вписать", icon: "arrow.down.right.and.arrow.up.left", on: false) { model.apply(Do.transform(clip.id, Placement())) }
                }
            }
        }
        .padding(.top, 8)
    }
}

extension EditorModel {
    /// `clip` just large enough to leave no edge bare.
    func fill(_ clip: Clip) {
        guard let size = view.media[clip.mediaId]?.size, size.width > 0, size.height > 0 else { return }
        let across = view.size.width / size.width, down = view.size.height / size.height
        apply(Do.transform(clip.id, Placement(scale: max(across, down) / min(across, down))))
    }
}

/// Packages as pictures, by category.
private struct PackageGrid: View {
    @ObservedObject var model: EditorModel
    @ObservedObject private var cards = Cards.shared
    let kind: String
    let chosen: Set<String>
    var none: (() -> Void)?
    let tap: (Package) -> Void
    @AppStorage("favoriteFilters") private var saved = ""
    private var favorites: Set<String> { Set(saved.split(separator: "|").map(String.init)) }
    private func star(_ package: Package) -> some View {
        let on = favorites.contains(package.id)
        return Button {
            var next = favorites
            if on { next.remove(package.id) } else { next.insert(package.id) }
            saved = next.sorted().joined(separator: "|")
            Haptic.tick()
        } label: {
            Image(systemName: on ? "star.fill" : "star")
                .font(.system(size: 13, weight: .semibold)).foregroundStyle(.white)
                .frame(width: 26, height: 26).background(.black.opacity(0.7), in: Circle())
                .frame(width: 36, height: 36).contentShape(Rectangle())
        }.buttonStyle(.plain).accessibilityLabel(on ? "Убрать из избранного" : "В избранное")
    }
    @State private var category: String?

    var body: some View {
        let all = (model.packages[kind] ?? []).filter { $0.id != "concat.adjust" }
        let categories = all.reduce(into: [String]()) { if !$0.contains($1.category) { $0.append($1.category) } }
        let shown = category.map { wanted in all.filter { wanted == "*" ? favorites.contains($0.id) : $0.category == wanted } } ?? all
        VStack(spacing: 10) {
            Row {
                Chip(title: "Все", on: category == nil) { category = nil }
                if kind == "filter" {
                    Chip(title: "Избранное", icon: "star.fill", on: category == "*") { category = "*" }
                    Chip(title: "Палитра", icon: "paintpalette", on: false) { model.panel = .palette }
                }
                ForEach(categories, id: \.self) { item in
                    Chip(title: Names.category(item), on: category == item) { category = item }
                }
            }
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(spacing: 8) {
                    if let none { card("Нет", nil, chosen.isEmpty, none) }
                    if category == "*" && shown.isEmpty {
                        Text("Нажми ☆ на фильтре").font(.footnote).foregroundStyle(Theme.dim)
                    }
                    ForEach(shown) { package in
                        card(package.title, package, chosen.contains(package.id)) { tap(package) }
                            .overlay(alignment: .topTrailing) { if kind == "filter" { star(package) } }
                    }
                }
                .padding(.horizontal, 16)
            }
            .frame(height: 96)
        }
    }

    private func card(_ title: String, _ package: Package?, _ on: Bool, _ tap: @escaping () -> Void) -> some View {
        Button { Haptic.tick(); tap() } label: {
            VStack(spacing: 5) {
                ZStack {
                    Theme.raised
                    if let package, let path = cards.paths[package.id], let image = CardCache.image(path) {
                        Image(uiImage: image).resizable().scaledToFill()
                    } else {
                        Image(systemName: package == nil ? "nosign" : kind == "audio" ? "waveform" : "sparkles").foregroundStyle(Theme.dim)
                    }
                }
                .frame(width: 72, height: 72)
                .clipShape(RoundedRectangle(cornerRadius: 12))
                .overlay { RoundedRectangle(cornerRadius: 12).strokeBorder(on ? Theme.accent : .clear, lineWidth: 2.5) }
                Text(title).font(.system(size: 10.5)).lineLimit(1).foregroundStyle(on ? .white : Theme.dim)
            }
            .frame(width: 76)
        }
        .buttonStyle(.plain)
    }
}

/// The packages' pictures. The engine draws them once, on the first run, and
/// takes a while over it: each is shown as soon as its file is there.
@MainActor
final class Cards: ObservableObject {
    static let shared = Cards()
    @Published private(set) var paths: [String: String] = [:]
    private var drawing = false

    func load() {
        guard !drawing else { return }
        drawing = true
        let look = Task { [weak self] in
            while !Task.isCancelled {
                self?.found()
                try? await Task.sleep(nanoseconds: 700_000_000)
            }
        }
        Task {
            let drawn = await Task.detached(priority: .utility) { effectCards(dir: Files.cards.path) }.value
            look.cancel()
            paths = Dictionary(drawn.map { ($0.id, $0.path) }, uniquingKeysWith: { first, _ in first })
            // None drawn: the next editor opened tries again.
            drawing = !drawn.isEmpty
        }
    }

    /// Cards are named "<package>-<sixteen hex digits>.jpg".
    private func found() {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: Files.cards.path)) ?? []
        var now: [String: String] = [:]
        for name in names where name.hasSuffix(".jpg") {
            let stem = name.dropLast(4)
            guard stem.count > 17, stem.dropLast(16).last == "-" else { continue }
            now[String(stem.dropLast(17))] = Files.cards.appendingPathComponent(name).path
        }
        if now != paths { paths = now }
    }
}

enum CardCache {
    private static let cache = NSCache<NSString, UIImage>()
    static func image(_ path: String) -> UIImage? {
        if let known = cache.object(forKey: path as NSString) { return known }
        guard let image = UIImage(contentsOfFile: path) else { return nil }
        cache.setObject(image, forKey: path as NSString)
        return image
    }
}

private struct FiltersPanel: View {
    @ObservedObject var model: EditorModel

    var body: some View {
        if let clip = model.target, clip.kind.isPicture {
            let now = model.links(clip, kind: "filter").first
            VStack(spacing: 10) {
                PackageGrid(model: model, kind: "filter", chosen: now.map { [$0.package.id] } ?? [], none: { model.setFilter(nil, on: [clip]) }) {
                    model.setFilter($0.id, on: [clip])
                }
                if let now {
                    HStack(spacing: 14) {
                        if let param = now.package.mainParam {
                            Dial(title: Names.param(param.label), value: now.link.params.num(param.key, param.fallback), range: param.min...param.max,
                                 neutral: param.fallback, show: { AdjustPanel.show($0, param) },
                                 change: { model.setParam(clip, sound: false, index: now.index, key: param.key, value: $0) }, end: model.endLive)
                        }
                        Chip(title: "На всё", icon: "square.stack.3d.up", on: false) {
                            model.setFilter(now.package.id, on: model.view.mainClips.filter { $0.kind.isPicture })
                            model.say("Фильтр теперь на всех клипах")
                        }
                    }
                    .padding(.horizontal, 16)
                }
            }
        } else {
            Hint(text: "Фильтр ложится на видео или фото. Добавь клип или выбери его на дорожке.")
        }
    }
}

struct Hint: View {
    let text: String
    var body: some View {
        Text(text).font(.subheadline).foregroundStyle(Theme.dim).multilineTextAlignment(.center).padding(32)
    }
}

/// Effects of the picture, or of the sound.
private struct EffectsPanel: View {
    @ObservedObject var model: EditorModel
    let kind: String

    var body: some View {
        let clip = model.clip
        let layer = clip?.kind == .layer
        let links = clip.map { model.links($0, kind: kind) } ?? []
        VStack(spacing: 10) {
            if clip == nil {
                Text("Эффект ляжет поверх всего видео с места, где стоит линия").font(.footnote).foregroundStyle(Theme.dim).padding(.horizontal, 16)
            }
            if !layer {
                PackageGrid(model: model, kind: kind, chosen: Set(links.map(\.package.id))) { package in
                    if let clip { model.toggle(package, on: clip) } else { model.addLayer(package) }
                }
            }
            if let clip {
                ScrollView {
                    VStack(spacing: 14) {
                        ForEach(links, id: \.package.id) { item in
                            let params = item.package.params.filter(\.isSlider)
                            if links.count > 1 || layer {
                                Text(item.package.title).font(.subheadline.weight(.semibold)).frame(maxWidth: .infinity, alignment: .leading)
                            }
                            ForEach(layer ? params : Array(params.prefix(3)), id: \.key) { param in
                                Dial(title: Names.param(param.label), value: item.link.params.num(param.key, param.fallback),
                                     range: param.min...param.max, neutral: param.fallback, show: { AdjustPanel.show($0, param) },
                                     change: { model.setParam(clip, sound: kind == "audio", index: item.index, key: param.key, value: $0) },
                                     end: model.endLive)
                            }
                        }
                    }
                    .padding(.horizontal, 16).padding(.bottom, 20)
                }
            }
        }
    }
}

private struct TransitionsPanel: View {
    @ObservedObject var model: EditorModel
    let cut: String?
    @State private var seconds = 0.6

    var body: some View {
        if let clip = model.view.clip(cut), clip.id != model.view.mainClips.first?.id {
            let now = model.view.transition(before: clip)
            let id = now?.effects.first?.id
            VStack(spacing: 10) {
                PackageGrid(model: model, kind: "transition", chosen: id.map { [$0] } ?? [], none: { model.setTransition(nil, before: clip, seconds: 0) }) {
                    model.setTransition($0.id, before: clip, seconds: now?.duration ?? seconds)
                }
                if let id {
                    HStack(spacing: 14) {
                        Dial(title: "Длительность", value: now?.duration ?? seconds, range: 0.1...2, show: Clock.seconds,
                             change: { seconds = $0 }, end: { model.setTransition(id, before: clip, seconds: seconds) })
                        Chip(title: "На все", icon: "square.stack.3d.up", on: false) {
                            model.setTransitionEverywhere(id, seconds: now?.duration ?? seconds)
                        }
                    }
                    .padding(.horizontal, 16)
                }
            }
        } else {
            Hint(text: "Этой склейки больше нет")
        }
    }
}

private struct StickersPanel: View {
    @ObservedObject var model: EditorModel
    @State private var shapes: [JSON] = []
    @State private var page = 0

    static let emoji: [(String, String)] = [
        ("Лица", "😂 🤣 😍 🥰 😎 🤩 🥳 😭 😱 🤯 😡 🤬 🥶 🥵 😴 🤔 🙄 😏 😈 💀 🤡 👽 🤖 💩 🙈 😇 🤤 🤮 🫠 🫡 🥹 😮‍💨"),
        ("Жесты", "👍 👎 👏 🙌 🙏 💪 👀 👋 🤝 ✌️ 🤞 🤟 🤘 👌 🤏 👆 👇 👉 👈 🖕 ✍️ 🫶 🫵 💅"),
        ("Любовь", "❤️ 🧡 💛 💚 💙 💜 🖤 🤍 💔 ❤️‍🔥 💕 💘 💋 🌹 💍 🎁"),
        ("Знаки", "🔥 ✨ ⭐️ 🌟 💥 💯 ✅ ❌ ❗️ ❓ ⚠️ 🚫 💢 💤 💬 💭 ➡️ ⬅️ ⬆️ ⬇️ 🔴 🟢 🆕 🆒"),
        ("Разное", "🎉 🎊 🎈 🎵 🎶 🎬 📸 🎤 🎧 🎮 🏆 🥇 ⚽️ 🚗 ✈️ 🚀 💰 💸 💎 📈 📉 💡 ⏰ 📍 🍕 🍔 🍺 ☕️ 🍾 🌈 ☀️ 🌙 ❄️ ⚡️ 🌊 🐶 🐱 🐻 🦊 🐸"),
    ]
    private let names = [
        "square": ("Квадрат", "square"), "rounded": ("Скруглённый", "app"), "circle": ("Круг", "circle"), "ring": ("Кольцо", "circle.circle"),
        "triangle": ("Треугольник", "triangle"), "pentagon": ("Пятиугольник", "pentagon"), "polygon": ("Шестиугольник", "hexagon"),
        "star": ("Звезда", "star"), "heart": ("Сердце", "heart"), "pill": ("Капсула", "capsule"), "parallelogram": ("Параллелограмм", "parallelogram"),
        "trapezoid": ("Трапеция", "trapezoid.and.line.horizontal"), "line": ("Линия", "line.diagonal"), "arrow": ("Стрелка", "arrow.right"),
        "double-arrow": ("Две стрелки", "arrow.left.and.right"),
    ]

    var body: some View {
        VStack(spacing: 10) {
            Row {
                ForEach(Self.emoji.indices, id: \.self) { index in Chip(title: Self.emoji[index].0, on: page == index) { page = index } }
                Chip(title: "Фигуры", on: page == 99) { page = 99 }
            }
            ScrollView {
                if page == 99 {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 76))], spacing: 12) {
                        ForEach(shapes.indices, id: \.self) { index in
                            let id = shapes[index].str("id")
                            IconCard(title: names[id]?.0 ?? id, icon: names[id]?.1 ?? "star", on: false) {
                                model.apply(Do.op("addShapeClip", [
                                    "start": model.playhead.time, "style": shapes[index].obj("style") ?? [:], "name": names[id]?.0 ?? id,
                                    "above": true, "duration": 3, "trackId": NSNull()]), selecting: true)
                                model.panel = nil
                            }
                        }
                    }
                    .padding(.horizontal, 12)
                } else {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 50))], spacing: 8) {
                        ForEach(Self.emoji[page].1.split(separator: " ").map(String.init), id: \.self) { emoji in
                            Button {
                                Haptic.tick()
                                guard let file = Pictures.sticker(emoji) else { return }
                                model.panel = nil
                                model.addOverlays([file], scale: 0.3, seconds: 3)
                            } label: { Text(emoji).font(.system(size: 34)).frame(width: 50, height: 46) }
                                .buttonStyle(.plain)
                        }
                    }
                    .padding(.horizontal, 12)
                }
            }
        }
        .task { shapes = (try? await Core.shared.list("shapes.list")) ?? [] }
    }
}

private struct SoundPanel: View {
    @ObservedObject var model: EditorModel
    let open: (EditorScreen.Sheet) -> Void
    @StateObject private var recorder = Recorder()
    @State private var startedAt = 0.0
    @State private var reading = false

    var body: some View {
        VStack(spacing: 18) {
            if recorder.recording {
                VStack(spacing: 12) {
                    Text(Clock.seconds(recorder.seconds)).font(.title2.weight(.semibold)).monospacedDigit()
                    Capsule().fill(Theme.raised).frame(height: 8)
                        .overlay(alignment: .leading) {
                            GeometryReader { room in
                                Capsule().fill(Theme.accent).frame(width: room.size.width * min(1, recorder.level))
                            }
                        }
                        .padding(.horizontal, 40)
                    Button { stop() } label: {
                        Image(systemName: "stop.fill").font(.title2).frame(width: 68, height: 68).foregroundStyle(.black).background(.white, in: Circle())
                    }
                    .buttonStyle(.plain).accessibilityLabel("Остановить запись")
                }
                .padding(.top, 12)
            } else {
                HStack(alignment: .top, spacing: 8) {
                    IconCard(title: "Из Файлов", icon: "folder", on: false) { open(.soundFile) }
                    IconCard(title: "Из видео", icon: "film", on: false) { open(.soundOfVideo) }
                    IconCard(title: "Записать", icon: "mic", on: false) { record() }
                    IconCard(title: "Озвучить", icon: "person.wave.2", on: false) { reading = true }
                }
                .padding(.top, 14)
                Text("Звук ляжет туда, где стоит линия").font(.footnote).foregroundStyle(Theme.dim)
            }
        }
        .sheet(isPresented: $reading) { ReadAloudSheet(model: model).presentationDetents([.medium, .large]) }
        .onDisappear { if recorder.recording { _ = recorder.stop() } }
    }

    private func record() {
        model.pause()
        startedAt = model.playhead.time
        Task {
            if await !recorder.start() { model.say("Нет доступа к микрофону. Его можно включить в Настройках айфона.") }
        }
    }

    private func stop() {
        Haptic.bump()
        guard let file = recorder.stop() else { return }
        model.playhead.time = startedAt
        model.panel = nil
        model.addSound(file)
    }
}

private struct ReadAloudSheet: View {
    let model: EditorModel
    @Environment(\.dismiss) private var dismiss
    @State private var text = ""
    @State private var voice = Sound.voices.first?.identifier ?? ""
    @State private var rate = 1.0
    @State private var working = false
    @FocusState private var focused: Bool
    @State private var reader = Reader()

    var body: some View {
        NavigationStack {
            Form {
                TextField("Что сказать", text: $text, axis: .vertical).lineLimit(4...8).focused($focused)
                if !Sound.voices.isEmpty {
                    Picker("Голос", selection: $voice) {
                        ForEach(Sound.voices, id: \.identifier) { Text($0.name).tag($0.identifier) }
                    }
                }
                Dial(title: "Темп", value: rate, range: 0.6...1.6, neutral: 1, show: Clock.speed, change: { rate = $0 })
                Section {} footer: { Text("Голоса получше качаются в Настройках айфона: Универсальный доступ → Устный контент → Голоса.") }
            }
            .navigationTitle("Озвучить текст").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Отмена") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    if working { ProgressView() } else {
                        Button("Добавить") { read() }.disabled(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                }
            }
            .onAppear { focused = true }
        }
    }

    private func read() {
        working = true
        Task {
            let file = Files.exports.appendingPathComponent("Озвучка-\(UUID().uuidString.prefix(4)).caf")
            do {
                try await reader.read(text, voice: Sound.voices.first { $0.identifier == voice }, rate: Float(rate), to: file)
                dismiss()
                model.panel = nil
                model.addSound(file)
            } catch {
                working = false
                model.say(error.localizedDescription)
                dismiss()
            }
        }
    }
}
