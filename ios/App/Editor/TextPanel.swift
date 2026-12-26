import SwiftUI
import UniformTypeIdentifiers

/// A title: its words, a ready look, a font, colours.
struct TextPanel: View {
    @ObservedObject var model: EditorModel
    @Binding var typing: Bool
    @State private var page = "look"
    @State private var words = ""
    @State private var editing: String?
    @State private var importing = false
    @State private var custom: [UserFont] = []
    @FocusState private var focused: Bool

    static let fonts: [(name: String, weight: Int)] = [
        ("Montserrat", 700), ("Inter", 600), ("Lobster", 400), ("Pacifico", 400), ("Rubik Scribble", 400), ("Pixelify Sans", 600),
        ("Arial", 700), ("Georgia", 700), ("Times New Roman", 400), ("Courier New", 700), ("Avenir Next", 700), ("Helvetica Neue", 700),
    ]
    static let colors = ["#ffffff", "#000000", "#ffcc00", "#ff5c3a", "#ff375f", "#bf5af2", "#5e5ce6", "#0a84ff", "#64d2ff", "#30d158", "#a2845e", "#8e8e93"]

    /// Ready looks: what each changes, over a plain title.
    static let looks: [(name: String, patch: JSON)] = [
        ("Простой", ["color": "#ffffff", "strokeWidth": 0, "shadow": false, "background": ""]),
        ("Тень", ["color": "#ffffff", "strokeWidth": 0, "shadow": true, "background": ""]),
        ("Обводка", ["color": "#ffffff", "strokeColor": "#000000", "strokeWidth": 0.006, "shadow": false, "background": ""]),
        ("Жёлтый", ["color": "#ffcc00", "strokeColor": "#000000", "strokeWidth": 0.007, "shadow": false, "background": ""]),
        ("Плашка", ["color": "#ffffff", "strokeWidth": 0, "shadow": false, "background": "#000000cc"]),
        ("Белая", ["color": "#000000", "strokeWidth": 0, "shadow": false, "background": "#ffffff"]),
        ("Красная", ["color": "#ffffff", "strokeWidth": 0, "shadow": false, "background": "#ff375f"]),
        ("Неон", ["color": "#64d2ff", "strokeColor": "#5e5ce6", "strokeWidth": 0.005, "shadow": true, "background": ""]),
    ]

    var body: some View {
        if let clip = model.clip, clip.kind == .text {
            VStack(spacing: 12) {
                TextField("Введи текст", text: $words, axis: .vertical)
                    .lineLimit(1...2)
                    .focused($focused)
                    .padding(.horizontal, 14).padding(.vertical, 10)
                    .background(Theme.raised, in: RoundedRectangle(cornerRadius: 12))
                    .padding(.horizontal, 16)
                    .onChange(of: words) { _, now in
                        guard editing == clip.id, now != clip.text.str("content"), !now.isEmpty else { return }
                        model.style(clip, ["content": now], live: true)
                    }
                    .onChange(of: focused) { _, now in if !now { model.endLive() } }
                Picker("", selection: $page) {
                    Text("Вид").tag("look")
                    Text("Шрифт").tag("font")
                    Text("Цвет").tag("color")
                    Text("Размер").tag("size")
                    Text("FX").tag("fx")
                }
                .pickerStyle(.segmented).padding(.horizontal, 16)
                ScrollView { VStack(spacing: 12) { pages(clip) } }
            }
            .onAppear { load(clip); custom = UserFont.all() }
            .fileImporter(isPresented: $importing, allowedContentTypes: ["ttf", "otf"].compactMap { UTType(filenameExtension: $0) }) { result in
                do {
                    let font = try UserFont.load(result.get())
                    custom = UserFont.all()
                    select(font, clip)
                } catch { model.say(error.localizedDescription) }
            }
            .onChange(of: clip.id) { load(clip) }
            .onChange(of: typing) { _, now in if now { focused = true } }
        } else {
            VStack(spacing: 14) {
                Hint(text: "Выбери текст на видео или добавь новый")
                Chip(title: "Добавить текст", icon: "plus", on: true, tap: model.addText)
            }
        }
    }

    private func select(_ font: UserFont, _ clip: Clip) {
        model.style(clip, ["fontFamily": font.family, "fontWeight": font.weight, "italic": font.italic], font: font)
    }

    private func load(_ clip: Clip) {
        editing = nil
        let now = clip.text.str("content")
        // A fresh title starts empty, ready to be typed over.
        words = now == "Текст" ? "" : now
        if now == "Текст" || typing { focused = true }
        DispatchQueue.main.async { editing = clip.id }
    }

    @ViewBuilder private func pages(_ clip: Clip) -> some View {
        let style = clip.text
        switch page {
        case "font":
            Row {
                Button { focused = false; importing = true } label: {
                    VStack(spacing: 5) {
                        Image(systemName: "plus").frame(width: 76, height: 56)
                            .background(Theme.raised, in: RoundedRectangle(cornerRadius: 12))
                        Text("TTF / OTF").font(.caption2)
                    }
                }.buttonStyle(.plain)
                ForEach(custom) { font in
                    Button { select(font, clip) } label: {
                        VStack(spacing: 5) {
                            Text("Абв Aa").font(.custom(font.face, size: 20)).frame(width: 96, height: 56)
                                .background(Theme.raised, in: RoundedRectangle(cornerRadius: 12))
                                .overlay { RoundedRectangle(cornerRadius: 12).strokeBorder(style.str("fontFamily") == font.family ? .white : .clear, lineWidth: 2) }
                            Text(font.face).font(.caption2).lineLimit(1).frame(width: 96)
                        }
                    }.buttonStyle(.plain)
                }
                ForEach(Self.fonts, id: \.name) { font in
                    let on = style.str("fontFamily") == font.name
                    Button {
                        Haptic.tick()
                        model.style(clip, ["fontFamily": font.name, "fontWeight": font.weight])
                    } label: {
                        VStack(spacing: 5) {
                            Text("Абв").font(.custom(font.name, size: 24)).frame(width: 84, height: 56)
                                .background(Theme.raised, in: RoundedRectangle(cornerRadius: 12))
                                .overlay { RoundedRectangle(cornerRadius: 12).strokeBorder(on ? Theme.accent : .clear, lineWidth: 2) }
                            Text(font.name).font(.system(size: 10)).lineLimit(1).foregroundStyle(on ? .white : Theme.dim)
                        }
                        .frame(width: 88)
                    }
                    .buttonStyle(.plain)
                }
            }
            HStack {
                Chip(title: "Жирный", icon: "bold", on: style.num("fontWeight", 400) >= 600) {
                    model.style(clip, ["fontWeight": style.num("fontWeight", 400) >= 600 ? 400 : 800])
                }
                Chip(title: "Курсив", icon: "italic", on: style.flag("italic")) { model.style(clip, ["italic": !style.flag("italic")]) }
                Chip(title: "Черта", icon: "underline", on: style.flag("underline")) { model.style(clip, ["underline": !style.flag("underline")]) }
            }
        case "fx":
            TextEffects(model: model, clip: clip)
        case "color":
            line("Буквы") { Swatches(colors: Self.colors, chosen: style.str("color")) { model.style(clip, ["color": $0]) } }
            line("Обводка") {
                Swatches(colors: Self.colors, chosen: style.num("strokeWidth") > 0 ? style.str("strokeColor") : nil) {
                    let width = style.num("strokeWidth")
                    let off = width > 0 && style.str("strokeColor").lowercased() == $0
                    model.style(clip, ["strokeColor": $0, "strokeWidth": off ? 0 : max(width, 0.006)])
                }
            }
            line("Плашка") {
                Swatches(colors: Self.colors, chosen: style.str("background").isEmpty ? nil : String(style.str("background").prefix(7))) {
                    let off = style.str("background").hasPrefix($0)
                    model.style(clip, ["background": off ? "" : $0])
                }
            }
        case "size":
            VStack(spacing: 14) {
                Dial(title: "Размер", value: style.num("fontSize", 0.05), range: 0.015...0.25, show: { "\(Int(($0 * 1000).rounded()))" },
                     change: { model.style(clip, ["fontSize": $0], live: true) }, end: model.endLive)
                if style.num("strokeWidth") > 0 {
                    Dial(title: "Обводка", value: style.num("strokeWidth"), range: 0.001...0.03, show: { "\(Int(($0 * 1000).rounded()))" },
                         change: { model.style(clip, ["strokeWidth": $0], live: true) }, end: model.endLive)
                }
                HStack {
                    ForEach([("left", "text.alignleft"), ("center", "text.aligncenter"), ("right", "text.alignright")], id: \.0) { item in
                        let on = style.str("align") == item.0
                        Button { Haptic.tick(); model.style(clip, ["align": item.0]) } label: {
                            Image(systemName: item.1).frame(width: 52, height: 36)
                                .background(on ? Color.white : Theme.raised, in: Capsule()).foregroundStyle(on ? .black : .white)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            .padding(.horizontal, 16)
        default:
            Row {
                ForEach(Self.looks, id: \.name) { look in
                    Button { Haptic.tick(); model.style(clip, look.patch) } label: {
                        VStack(spacing: 5) {
                            LookSample(patch: look.patch).frame(width: 72, height: 60)
                                .background(Theme.raised, in: RoundedRectangle(cornerRadius: 12))
                            Text(look.name).font(.system(size: 11)).foregroundStyle(Theme.dim)
                        }
                    }
                    .buttonStyle(.plain)
                }
            }
            Chip(title: "Анимация", icon: "wand.and.rays", on: false) { focused = false; model.panel = .animation }
        }
    }

    private func line(_ title: String, @ViewBuilder _ content: () -> some View) -> some View {
        HStack(spacing: 0) {
            Text(title).font(.footnote).foregroundStyle(Theme.dim).frame(width: 74, alignment: .leading).padding(.leading, 16)
            content()
        }
    }
}

/// A look in miniature.
private struct LookSample: View {
    let patch: JSON
    var body: some View {
        let plate = patch.str("background")
        let edge = patch.num("strokeWidth") > 0 ? Color(hex: patch.str("strokeColor")) : .clear
        ZStack {
            ForEach(0..<8, id: \.self) { index in
                let angle = Double(index) * .pi / 4
                Text("Абв").foregroundStyle(edge).offset(x: cos(angle) * 1.5, y: sin(angle) * 1.5)
            }
            Text("Абв").foregroundStyle(Color(hex: patch.str("color")))
        }
        .font(.system(size: 19, weight: .heavy))
        .shadow(color: patch.flag("shadow") ? .black : .clear, radius: 2, x: 1, y: 2)
        .padding(.horizontal, 7).padding(.vertical, 3)
        .background(plate.isEmpty ? .clear : Color(hex: plate), in: RoundedRectangle(cornerRadius: 5))
    }
}

private struct TextEffects: View {
    @ObservedObject var model: EditorModel
    let clip: Clip
    private let ids = ["concat.glow", "concat.glitch", "concat.chromatic-aberration", "concat.pixelate", "concat.gaussian-blur"]
    var body: some View {
        VStack(spacing: 12) {
            Row {
                Chip(title: "Тень", on: clip.text.flag("shadow")) { model.style(clip, ["shadow": !clip.text.flag("shadow")]) }
                Chip(title: "Зачеркнуть", on: clip.text.flag("strikethrough")) {
                    model.style(clip, ["strikethrough": !clip.text.flag("strikethrough")])
                }
                ForEach(ids, id: \.self) { id in
                    if let package = model.package(id) {
                        Chip(title: package.title, on: clip.effects.contains { $0.id == id }) { model.toggle(package, on: clip) }
                    }
                }
            }
            Dial(title: "Межбуквенный интервал", value: clip.text.num("tracking"), range: 0...0.03, neutral: 0,
                 show: { "\(Int(($0 * 1000).rounded()))" }, change: { model.style(clip, ["tracking": $0], live: true) },
                 end: model.endLive).padding(.horizontal)
            Chip(title: "Настроить эффекты", icon: "slider.horizontal.3", on: false) { model.panel = .effects }
        }
    }
}
