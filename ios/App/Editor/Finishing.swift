import SwiftUI

// Colour parameters in the engine are packed as RRGGBBAA.
private enum Ink {
    static func color(_ n: Int) -> Color {
        Color(.sRGB, red: Double(n >> 24 & 255) / 255, green: Double(n >> 16 & 255) / 255,
              blue: Double(n >> 8 & 255) / 255)
    }
    static func pack(_ c: Color) -> Int {
        let v = c.resolve(in: EnvironmentValues())
        func byte(_ f: Float) -> Int { Int((min(1, max(0, f)) * 255).rounded()) }
        return (byte(v.red) << 24) | (byte(v.green) << 16) | (byte(v.blue) << 8) | 255
    }
}

struct PalettePanel: View {
    @ObservedObject var model: EditorModel
    let clip: Clip
    @AppStorage("savedDuotones") private var saved = ""
    private let presets = [[0x101010ff, 0xffffffff], [0x172047ff, 0xffc398ff],
                           [0x29233aff, 0xe7bdffff], [0x003637ff, 0xffedbfff]]
    private var palettes: [[Int]] {
        saved.split(separator: "|").map { $0.split(separator: ",").compactMap { Int($0) } }.filter { $0.count == 2 }
    }
    private var current: Link? { clip.effects.first { $0.id == "concat.duotone" } }
    private var pair: [Int] {
        [current?.params.int("shadows", 706436863) ?? presets[1][0],
         current?.params.int("highlights", 4289948671) ?? presets[1][1]]
    }
    private func apply(_ colors: [Int]?) {
        var links = clip.effects.filter { $0.id != "concat.duotone" }
        if let colors {
            let effect = current ?? Link.fresh("concat.duotone").setting("amount", 70)
            links.append(effect.setting("shadows", colors[0]).setting("highlights", colors[1]))
        }
        model.apply(EditorModel.chain(clip, sound: false, links))
    }
    private func pick(_ index: Int) -> Binding<Color> {
        Binding(get: { Ink.color(pair[index]) }, set: { value in
            var next = pair
            next[index] = Ink.pack(value)
            apply(next)
        })
    }
    private func store(_ list: [[Int]]) {
        saved = list.map { "\($0[0]),\($0[1])" }.joined(separator: "|")
    }
    var body: some View {
        VStack(spacing: 12) {
            HStack {
                Button("‹ Фильтры") { model.panel = .filters }
                Spacer()
                Button("Сбросить") { apply(nil) }.disabled(current == nil)
                Spacer()
                Button(palettes.contains(pair) ? "Убрать" : "Сохранить") {
                    store(palettes.contains(pair) ? palettes.filter { $0 != pair } : [pair] + palettes)
                }.disabled(current == nil)
            }.font(.subheadline).padding(.horizontal)
            Row {
                ForEach(palettes + presets.filter { !palettes.contains($0) }, id: \.self) { colors in
                    Button { apply(colors) } label: {
                        LinearGradient(colors: colors.map(Ink.color), startPoint: .leading, endPoint: .trailing)
                            .frame(width: 76, height: 48).clipShape(RoundedRectangle(cornerRadius: 10))
                            .overlay { RoundedRectangle(cornerRadius: 10).strokeBorder(current != nil && pair == colors ? .white : .clear, lineWidth: 2) }
                    }.buttonStyle(.plain)
                }
            }
            HStack {
                ColorPicker("Тени", selection: pick(0), supportsOpacity: false)
                Button { apply([pair[1], pair[0]]) } label: { Image(systemName: "arrow.left.arrow.right") }.padding(.horizontal)
                ColorPicker("Свет", selection: pick(1), supportsOpacity: false)
            }.padding(.horizontal)
            if let index = clip.effects.firstIndex(where: { $0.id == "concat.duotone" }) {
                Dial(title: "Интенсивность", value: clip.effects[index].params.num("amount", 100), range: 0...100,
                     show: { "\(Int($0))%" }, change: { model.setParam(clip, sound: false, index: index, key: "amount", value: $0) },
                     end: model.endLive).padding(.horizontal)
            }
        }
    }
}

struct NoisePanel: View {
    @ObservedObject var model: EditorModel
    let clip: Clip
    var body: some View {
        let index = clip.soundEffects.firstIndex { $0.id == "concat.denoise" }
        VStack(spacing: 16) {
            Text("Приглушает фоновое шипение и гул в записи.").font(.subheadline).foregroundStyle(Theme.dim)
            Chip(title: index == nil ? "Включить" : "Выключить", icon: "waveform", on: index != nil) {
                var links = clip.soundEffects
                if let index { links.remove(at: index) } else { links.append(.fresh("concat.denoise")) }
                model.apply(EditorModel.chain(clip, sound: true, links))
            }
            if let index {
                Dial(title: "Сила", value: clip.soundEffects[index].params.num("strength", 50), range: 0...100, neutral: 50,
                     show: { "\(Int($0))%" }, change: { model.setParam(clip, sound: true, index: index, key: "strength", value: $0) },
                     end: model.endLive)
            }
        }.padding(.horizontal)
    }
}

struct CutoutPanel: View {
    @ObservedObject var model: EditorModel
    let clip: Clip
    private var key: Link? { clip.effects.first { $0.id == "concat.chroma-key" } }
    private func set(_ color: Int?) {
        var chain = clip.effects.filter { $0.id != "concat.chroma-key" }
        if let color { chain.insert((key ?? Link.fresh("concat.chroma-key")).setting("color", color), at: 0) }
        model.apply(EditorModel.chain(clip, sound: false, chain))
    }
    var body: some View {
        VStack(spacing: 14) {
            Chip(title: clip.kind == .image ? "Оставить объекты на фото" : "Оставить людей на видео",
                 icon: "person.crop.rectangle", on: true) { model.isolate(clip) }
            Text("Или убери однотонный фон хромакеем").font(.footnote).foregroundStyle(Theme.dim)
            HStack {
                Chip(title: "Выкл.", on: key == nil) { set(nil) }
                Chip(title: "Авто", on: key?.params.int("color") == 0) { set(0) }
                ColorPicker("Цвет", selection: Binding(get: { Ink.color(key?.params.int("color") ?? 0x00ff00ff) },
                                                       set: { set(Ink.pack($0)) }), supportsOpacity: false)
            }
            if let index = clip.effects.firstIndex(where: { $0.id == "concat.chroma-key" }) {
                Dial(title: "Сила", value: clip.effects[index].params.num("strength", 100), range: 50...200, neutral: 100,
                     show: { "\(Int($0))%" }, change: { model.setParam(clip, sound: false, index: index, key: "strength", value: $0) },
                     end: model.endLive)
            }
        }.padding(.horizontal)
    }
}
