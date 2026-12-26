import AVFoundation
import SwiftUI

struct Project: Identifiable {
    let path: String
    let name: String
    let duration: Double
    let changed: Date
    var id: String { path }
    var thumb: String { path + "/.concat-thumb.png" }
}

@MainActor
final class Library: ObservableObject {
    @Published var projects: [Project] = []
    @Published var message: String?

    /// Every folder with an edit in it, newest first.
    func refresh() {
        let manager = FileManager.default
        let folders = (try? manager.contentsOfDirectory(at: Files.projects, includingPropertiesForKeys: nil)) ?? []
        projects = folders.compactMap { folder in
            let document = folder.appendingPathComponent("concat.json")
            guard let facts = try? manager.attributesOfItem(atPath: document.path) else { return nil }
            let card = (try? Data(contentsOf: folder.appendingPathComponent(".concat-card.json")))
                .flatMap { try? JSONSerialization.jsonObject(with: $0) as? JSON } ?? [:]
            return Project(path: folder.path, name: card.str("name").isEmpty ? folder.lastPathComponent : card.str("name"),
                           duration: card.num("duration"), changed: facts[.modificationDate] as? Date ?? .distantPast)
        }
        .sorted { $0.changed > $1.changed }
    }

    /// The app's folder moves when it is installed again; the files an edit
    /// names are kept as whole paths, so they are pointed at the new place.
    static func rehome(_ path: String) {
        let file = URL(fileURLWithPath: path).appendingPathComponent("concat.json")
        guard var text = try? String(contentsOf: file, encoding: .utf8) else { return }
        let home = NSHomeDirectory()
        guard let pattern = try? NSRegularExpression(pattern: "(?:/private)?/var/mobile/Containers/Data/Application/[0-9A-Fa-f-]{36}") else { return }
        let range = NSRange(text.startIndex..., in: text)
        let old = Set(pattern.matches(in: text, range: range).compactMap { Range($0.range, in: text).map { String(text[$0]) } }).filter { $0 != home }
        guard !old.isEmpty else { return }
        // The longer first: "/private/var…" holds "/var…".
        for place in old.sorted(by: { $0.count > $1.count }) { text = text.replacingOccurrences(of: place, with: home) }
        do { try text.write(to: file, atomically: true, encoding: .utf8) } catch { Log.add("пути не поправились: \(error.localizedDescription)") }
    }

    /// A project shaped after the first of `files`.
    func create(_ files: [URL]) async -> String? {
        var size = CGSize(width: 1080, height: 1920)
        var rate = 30
        if let first = files.first {
            let asset = AVURLAsset(url: first)
            if let track = try? await asset.loadTracks(withMediaType: .video).first,
               let (natural, turn, fps) = try? await track.load(.naturalSize, .preferredTransform, .nominalFrameRate) {
                let turned = CGRect(origin: .zero, size: natural).applying(turn)
                size = CGSize(width: abs(turned.width), height: abs(turned.height))
                rate = [24, 25, 30, 50, 60].min { abs(Float($0) - fps) < abs(Float($1) - fps) } ?? 30
            } else if let image = UIImage(contentsOfFile: first.path) {
                size = image.size
            }
        }
        // The short side at 1080, or at 2160 for footage that large.
        let short = min(size.width, size.height) >= 2000 ? 2160 : 1080
        let shape = max(size.width, size.height) / max(1, min(size.width, size.height)) > 3 ? CGSize(width: 9, height: 16) : size
        let frame = Formats.size(shape.width, shape.height, short: short)

        let format = DateFormatter()
        format.locale = Locale(identifier: "ru_RU")
        format.dateFormat = "d MMMM HH.mm"
        var name = format.string(from: Date())
        var index = 2
        while FileManager.default.fileExists(atPath: Files.projects.appendingPathComponent(name).path) {
            name = "\(format.string(from: Date())) (\(index))"
            index += 1
        }
        do {
            let before = Set((try? FileManager.default.contentsOfDirectory(atPath: Files.projects.path)) ?? [])
            try await Core.shared.request("project.create", [
                "location": Files.projects.path, "name": name,
                "video": ["width": frame.0, "height": frame.1, "rateNum": rate, "rateDen": 1] as JSON])
            let after = (try? FileManager.default.contentsOfDirectory(atPath: Files.projects.path)) ?? []
            guard let made = after.first(where: { !before.contains($0) }) else {
                throw APIError(code: "failed", message: "Папка проекта не появилась")
            }
            return Files.projects.appendingPathComponent(made).path
        } catch {
            message = "Проект не создался: \(error.localizedDescription)"
            return nil
        }
    }

    func rename(_ project: Project, to name: String) {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return }
        Task {
            do {
                try await Core.shared.request("project.open", ["path": project.path])
                try await Core.shared.request("project.save", ["path": project.path, "name": name])
                try await Core.shared.request("project.close", ["path": project.path, "save": true])
                let card: JSON = ["name": name, "duration": project.duration]
                try Data(card.text.utf8).write(to: URL(fileURLWithPath: project.path).appendingPathComponent(".concat-card.json"))
            } catch { message = error.localizedDescription }
            refresh()
        }
    }

    func duplicate(_ project: Project) {
        Task {
            let from = URL(fileURLWithPath: project.path)
            var target = Files.projects.appendingPathComponent(from.lastPathComponent + " копия")
            var index = 2
            while FileManager.default.fileExists(atPath: target.path) {
                target = Files.projects.appendingPathComponent(from.lastPathComponent + " копия \(index)")
                index += 1
            }
            do {
                // Copies share their bytes on this disk until one changes.
                try FileManager.default.copyItem(at: from, to: target)
                let file = target.appendingPathComponent("concat.json")
                let text = try String(contentsOf: file, encoding: .utf8)
                try text.replacingOccurrences(of: from.path + "/", with: target.path + "/").write(to: file, atomically: true, encoding: .utf8)
                let card: JSON = ["name": project.name + " копия", "duration": project.duration]
                try Data(card.text.utf8).write(to: target.appendingPathComponent(".concat-card.json"))
            } catch { message = "Не скопировалось: \(error.localizedDescription)" }
            refresh()
        }
    }

    func delete(_ project: Project) {
        do { try FileManager.default.removeItem(atPath: project.path) } catch { message = error.localizedDescription }
        refresh()
    }
}

struct HomeScreen: View {
    let open: (String, [URL]) -> Void
    @StateObject private var library = Library()
    @State private var picking = false
    @State private var working: String?
    @State private var settings = false
    @State private var renaming: Project?
    @State private var newName = ""
    @State private var deleting: Project?

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 22) {
                    Button { picking = true } label: {
                        HStack(spacing: 14) {
                            Image(systemName: "plus").font(.system(size: 24, weight: .bold))
                            Text("Новый проект").font(.title3.weight(.semibold))
                        }
                        .frame(maxWidth: .infinity).frame(height: 112)
                        .foregroundStyle(.black).background(Theme.accent, in: RoundedRectangle(cornerRadius: 24))
                    }
                    .buttonStyle(.plain)
                    if library.projects.isEmpty {
                        Hint(text: "Выбери видео или фото — остальное сделаем внутри. Проекты сохраняются сами.")
                            .frame(maxWidth: .infinity)
                    } else {
                        Text("Проекты").font(.title3.weight(.semibold))
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 104), spacing: 10)], spacing: 16) {
                            ForEach(library.projects) { project in card(project) }
                        }
                    }
                }
                .padding(16)
            }
            .background(Theme.back)
            .navigationTitle("Склейка")
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button { settings = true } label: { Image(systemName: "gearshape") }.accessibilityLabel("Настройки")
                }
            }
        }
        .tint(.white)
        .overlay { if let working { BusyView(title: working, progress: nil, cancel: {}) } }
        .onAppear {
            library.refresh()
            Cards.shared.load()
            #if targetEnvironment(simulator)
            Demo.settings = { settings = $0 }
            #endif
        }
        .sheet(isPresented: $picking) {
            LibraryPicker(done: { files in
                picking = false
                if !files.isEmpty { create(files) }
            }, loading: { working = $0 ? "Беру файлы из Фото" : nil; if $0 { picking = false } })
            .ignoresSafeArea()
        }
        .sheet(isPresented: $settings) { SettingsScreen() }
        .alert("Название", isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } })) {
            TextField("Название", text: $newName)
            Button("Отмена", role: .cancel) {}
            Button("Сохранить") { if let renaming { library.rename(renaming, to: newName) } }
        }
        .confirmationDialog("Удалить «\(deleting?.name ?? "")»?", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }),
                            titleVisibility: .visible) {
            Button("Удалить", role: .destructive) { if let deleting { library.delete(deleting) } }
        } message: { Text("Готовые видео в Фото останутся") }
        .alert("Ошибка", isPresented: Binding(get: { library.message != nil }, set: { if !$0 { library.message = nil } })) {
            Button("Понятно", role: .cancel) {}
        } message: { Text(library.message ?? "") }
    }

    private func create(_ files: [URL]) {
        working = "Создаю проект"
        Task {
            let path = await library.create(files)
            working = nil
            if let path { open(path, files) }
        }
    }

    private func card(_ project: Project) -> some View {
        Button {
            Library.rehome(project.path)
            open(project.path, [])
        } label: {
            VStack(alignment: .leading, spacing: 6) {
                Color(white: 0.13)
                    .aspectRatio(0.8, contentMode: .fit)
                    .overlay {
                        if let image = UIImage(contentsOfFile: project.thumb) { Image(uiImage: image).resizable().scaledToFill() } else {
                            Image(systemName: "film").font(.title2).foregroundStyle(Theme.dim)
                        }
                    }
                    .overlay(alignment: .bottomTrailing) {
                        Text(Clock.short(project.duration)).font(.caption2.weight(.semibold)).monospacedDigit()
                            .padding(.horizontal, 6).padding(.vertical, 3).background(.black.opacity(0.6), in: Capsule()).padding(6)
                    }
                    .clipShape(RoundedRectangle(cornerRadius: 14))
                Text(project.name).font(.footnote).lineLimit(1)
            }
        }
        .buttonStyle(.plain)
        .contextMenu {
            Button { newName = project.name; renaming = project } label: { Label("Переименовать", systemImage: "pencil") }
            Button { library.duplicate(project) } label: { Label("Сделать копию", systemImage: "plus.square.on.square") }
            Button(role: .destructive) { deleting = project } label: { Label("Удалить", systemImage: "trash") }
        }
    }
}
