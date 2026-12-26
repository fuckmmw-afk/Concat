import SwiftUI

/// The speech models: what is on the phone, and getting one.
@MainActor
final class SpeechModels: ObservableObject {
    static let shared = SpeechModels()

    struct Item: Identifiable {
        let id: String
        let name: String
        let about: String
        let size: Int64
        let ready: Bool
    }

    @Published var items: [Item] = []
    @Published var loading: String?
    @Published var progress = 0.0
    @Published var error: String?
    private var job: Job?

    func refresh() async {
        guard let reply = try? await Core.shared.object("models.list") else { return }
        items = reply.list("transcribers").filter { !$0.flag("englishOnly") }.map {
            let words = Names.model($0.str("id"), $0.str("label"))
            return Item(id: $0.str("id"), name: words.name, about: words.about, size: Int64($0.num("sizeBytes")), ready: $0.flag("downloaded"))
        }
    }

    func download(_ id: String) async -> Bool {
        guard loading == nil else { return false }
        loading = id
        progress = 0
        error = nil
        defer { loading = nil; job = nil }
        let job = Job("models") { [weak self] event in
            let total = event.num("total")
            self?.progress = total > 0 ? event.num("received") / total : 0
        }
        self.job = job
        do {
            _ = try await job.run("models.download", ["kind": "transcriber", "id": id])
            await refresh()
            return true
        } catch {
            if (error as? APIError)?.cancelled != true { self.error = error.localizedDescription }
            await refresh()
            return false
        }
    }

    func delete(_ id: String) async {
        do { try await Core.shared.request("models.delete", ["kind": "transcriber", "id": id]) } catch {
            self.error = error.localizedDescription
        }
        await refresh()
    }
}

struct CaptionsPanel: View {
    @ObservedObject var model: EditorModel
    let open: (EditorScreen.Sheet) -> Void
    @ObservedObject private var prefs = Prefs.shared
    @ObservedObject private var models = SpeechModels.shared
    @State private var styles: [(id: String, name: String, picture: UIImage?)] = []
    @State private var onlyClip = false

    static let layouts: [(id: String, name: String, value: JSON)] = [
        ("short", "Одна строка", ["charsPerLine": 32, "linesPerScreen": 1, "wordsPerLine": 0]),
        ("twoLines", "Две строки", ["charsPerLine": 42, "linesPerScreen": 2, "wordsPerLine": 0]),
        ("oneWord", "По слову", ["charsPerLine": 32, "linesPerScreen": 1, "wordsPerLine": 1]),
    ]

    private var chosen: SpeechModels.Item? {
        models.items.first { $0.id == prefs.captionModel } ?? models.items.first(where: \.ready) ?? models.items.first
    }

    private var clips: [Clip] {
        if let clip = model.clip, clip.kind == .audio || clip.kind == .video, onlyClip || clip.kind == .audio { return [clip] }
        let main = model.view.mainClips.filter { $0.kind == .video && !$0.muted }
        return main.isEmpty ? model.view.clips.filter { $0.kind == .audio } : main
    }

    var body: some View {
        ScrollView {
            VStack(spacing: 14) {
                Row {
                    ForEach(styles, id: \.id) { style in
                        Button { Haptic.tick(); prefs.captionStyle = style.id } label: {
                            VStack(spacing: 5) {
                                ZStack {
                                    Theme.raised
                                    if let picture = style.picture { Image(uiImage: picture).resizable().scaledToFit().padding(4) } else { Text("Абв") }
                                }
                                .frame(width: 96, height: 54).clipShape(RoundedRectangle(cornerRadius: 12))
                                .overlay { RoundedRectangle(cornerRadius: 12).strokeBorder(prefs.captionStyle == style.id ? Theme.accent : .clear, lineWidth: 2) }
                                Text(style.name).font(.system(size: 11)).foregroundStyle(prefs.captionStyle == style.id ? .white : Theme.dim)
                            }
                        }
                        .buttonStyle(.plain)
                    }
                }
                Row {
                    ForEach(Self.layouts, id: \.id) { item in
                        Chip(title: item.name, on: prefs.captionLayout == item.id) { prefs.captionLayout = item.id }
                    }
                }
                HStack(spacing: 10) {
                    Menu {
                        ForEach(Names.languages, id: \.id) { language in Button(language.name) { prefs.captionLanguage = language.id } }
                    } label: { pill("globe", Names.languages.first { $0.id == prefs.captionLanguage }?.name ?? "Русский") }
                    Menu {
                        ForEach(models.items) { item in
                            Button("\(item.name) · \(Files.megabytes(item.size))\(item.ready ? " ✓" : "")") { prefs.captionModel = item.id }
                        }
                    } label: { pill("brain", chosen?.name ?? "Модель") }
                }
                .padding(.horizontal, 16)
                if model.clip?.kind == .video {
                    Toggle("Только выбранный клип", isOn: $onlyClip).font(.subheadline).tint(Theme.accent).padding(.horizontal, 16)
                }
                if let error = models.error { Text(error).font(.footnote).foregroundStyle(.white).padding(.horizontal, 16) }
                Button(action: go) {
                    Group {
                        if models.loading != nil {
                            Text("Качаю модель · \(Int(models.progress * 100))%").monospacedDigit()
                        } else if let chosen, !chosen.ready {
                            Text("Скачать модель (\(Files.megabytes(chosen.size))) и сделать")
                        } else {
                            Text("Сделать субтитры")
                        }
                    }
                    .font(.headline).frame(maxWidth: .infinity).frame(height: 48)
                    .foregroundStyle(.black).background(Theme.accent, in: RoundedRectangle(cornerRadius: 14))
                }
                .buttonStyle(.plain)
                .disabled(models.loading != nil || clips.isEmpty || chosen == nil)
                .opacity(clips.isEmpty ? 0.4 : 1)
                .padding(.horizontal, 16)
                Button("Загрузить файл .srt") { open(.subtitles) }.font(.footnote).tint(Theme.dim)
            }
            .padding(.bottom, 24)
        }
        .task {
            await models.refresh()
            let list = (try? await Core.shared.list("captions.styles", ["language": "ru"])) ?? []
            styles = list.map { item in
                let id = item.str("id")
                let data = Data(base64Encoded: item.str("preview"), options: .ignoreUnknownCharacters)
                return (id, Names.captionStyles[id] ?? item.str("name"), data.flatMap(UIImage.init(data:)))
            }
        }
    }

    private func pill(_ icon: String, _ text: String) -> some View {
        HStack { Image(systemName: icon); Text(text).lineLimit(1); Spacer(minLength: 0); Image(systemName: "chevron.up.chevron.down").font(.caption2) }
            .font(.subheadline).foregroundStyle(.white)
            .padding(.horizontal, 12).frame(height: 40).frame(maxWidth: .infinity)
            .background(Theme.raised, in: RoundedRectangle(cornerRadius: 12))
    }

    private func go() {
        guard let chosen else { return }
        let clips = clips
        Task {
            if !chosen.ready, await !models.download(chosen.id) { return }
            let layout = Self.layouts.first { $0.id == prefs.captionLayout }?.value
            model.caption(clips, model: chosen.id, language: prefs.captionLanguage, style: prefs.captionStyle, layout: layout)
        }
    }
}
