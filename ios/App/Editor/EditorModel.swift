import AVFoundation
import Combine
import SwiftUI

/// The playhead by itself, so that what does not read it is not redrawn
/// sixty times a second.
@MainActor
final class Playhead: ObservableObject {
    @Published var time = 0.0
    @Published var playing = false
}

/// What the bottom of the editor shows in place of the timeline.
enum Panel: Equatable {
    case speed, volume, animation, opacity, mask, adjust, background, format
    case filters, effects, voice, transitions, cutout, noise, palette
    case text, stickers, captions, sound
}

/// One open project: its edit, what is selected, and everything a tap does.
@MainActor
final class EditorModel: ObservableObject {
    let path: String
    let playhead = Playhead()
    let previewSound = PreviewSound()
    private var playRequest = 0

    @Published var view = ProjectView()
    @Published var selected: String?
    @Published var panel: Panel?
    @Published var ready = false
    @Published var busy: String?
    @Published var progress: Double?
    @Published var message: String?
    @Published var packages: [String: [Package]] = [:]
    @Published var bounds: [String: CGRect] = [:]

    private(set) var preview: Preview?
    /// Where the timeline is told to go; it listens, and scrolls.
    let jumps = PassthroughSubject<Double, Never>()

    private var link: DisplayLink?
    private var tail: Task<Void, Never>?
    private var saving: Task<Void, Never>?
    private var gesture: String?
    private var pending: JSON?
    private var livening = false
    private var cancelJob: (() -> Void)?
    private var closed = false
    private var seeking = false
    private var nextSeek: Double?

    init(path: String) { self.path = path }

    var clip: Clip? { view.clip(selected) }
    private var core: Core { .shared }

    // MARK: opening and closing

    func open(adding picked: [URL]) async {
        do {
            view = ProjectView(try await core.object("project.open", ["path": path]))
            if !view.clips.isEmpty {
                busy = "Проверяю звук"
                defer { busy = nil }
                do { _ = try await repairMovies() } catch { Log.add("Проверка MOV: " + error.localizedDescription) }
            }
            Sound.session()
            preview = try await core.preview(path: path)
            if let preview { previewSound.update(preview) }
            ready = true
        } catch {
            message = "Проект не открылся: \(error.localizedDescription)"
            return
        }
        link = DisplayLink { [weak self] in self?.tick() }
        if view.clips.isEmpty, !picked.isEmpty { addPictures(picked) }
        if !view.timelineId.isEmpty {
            // Overlays, titles and transitions follow the footage under them.
            let on = Do.op("setTimelineLinkage", ["timelineId": view.timelineId, "on": true])
            _ = try? await core.request("edit.apply", ["path": path, "command": on])
            if let fresh = try? await core.object("project.get", ["path": path]) { view = ProjectView(fresh) }
        }
        for kind in ["filter", "effect", "audio", "transition"] {
            packages[kind] = (try? await core.list("catalogue.list", ["kind": kind]))?.map(Package.init) ?? []
        }
    }

    func close() async {
        guard !closed else { return }
        closed = true
        playRequest += 1
        link = nil
        saving?.cancel()
        await tail?.value
        if let preview {
            previewSound.clear(preview)
            _ = try? await core.run { preview.pause(); preview.detachSurface() }
        }
        preview = nil
        await writeCard()
        do { try await core.request("project.close", ["path": path, "save": true]) } catch {
            Log.add("проект не закрылся: \(error.localizedDescription)")
        }
    }

    /// The home screen's card: a frame of the edit, and its length.
    private func writeCard() async {
        let folder = URL(fileURLWithPath: path)
        let facts: JSON = ["duration": view.duration, "clips": view.clips.count, "name": view.name]
        try? Data(facts.text.utf8).write(to: folder.appendingPathComponent(".concat-card.json"))
        let picture = folder.appendingPathComponent(".concat-thumb.png")
        guard !view.clips.isEmpty else {
            try? FileManager.default.removeItem(at: picture)
            return
        }
        let width = 360
        let height = max(2, Int(Double(width) * Double(view.height) / Double(view.width)))
        _ = try? await core.request("project.cover", ["path": path, "output": picture.path, "width": width, "height": height])
    }

    func save() async {
        guard ready else { return }
        do { try await core.request("project.save", ["path": path]) } catch {
            Log.add("не сохранилось: \(error.localizedDescription)")
        }
    }

    private func saveSoon() {
        saving?.cancel()
        saving = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            guard !Task.isCancelled else { return }
            await self?.save()
        }
    }

    /// The app leaves the screen: sound off, the edit on disk.
    func sleep() {
        pause()
        core.finish("save") { [weak self] in await self?.save() }
    }

    // MARK: the clock

    private func tick() {
        guard let preview, playhead.playing else { return }
        let now = preview.position()
        if !preview.isPlaying() {
            previewSound.pause(preview)
            playhead.playing = false
        } else {
            previewSound.follow(preview, at: now)
        }
        playhead.time = min(now, view.duration)
        jumps.send(playhead.time)
    }

    func togglePlay() { playhead.playing ? pause() : play() }

    func play() {
        guard let preview, view.duration > 0 else { return }
        if playhead.time >= view.duration - 0.05 { playhead.time = 0 }
        let from = playhead.time
        Sound.session()
        playRequest += 1
        let request = playRequest
        Task {
            _ = try? await core.run { preview.seek(seconds: from); preview.play() }
            guard request == playRequest, !closed else { return }
            previewSound.play(preview, from: from)
            playhead.playing = true
        }
    }

    func pause() {
        playRequest += 1
        guard let preview else { return }
        previewSound.pause(preview)
        guard playhead.playing || preview.isPlaying() else { return }
        playhead.playing = false
        Task {
            _ = try? await core.run { preview.pause() }
            playhead.time = min(preview.position(), view.duration)
        }
    }

    /// The playhead put somewhere by a finger; the timeline is there already
    /// unless `scroll` says to bring it.
    func scrub(_ time: Double, scroll: Bool = false) {
        let at = min(max(0, time), view.duration)
        if playhead.playing { pause() }
        playhead.time = at
        if scroll { jumps.send(at) }
        show(at)
    }

    /// The frame at `time` in the preview, the playhead left where it is.
    func show(_ time: Double) {
        nextSeek = time
        guard !seeking, let preview else { return }
        seeking = true
        Task.detached { [weak self] in
            while let at = await self?.takeSeek() { preview.seek(seconds: at) }
        }
    }

    private func takeSeek() -> Double? {
        defer { nextSeek = nil }
        if nextSeek == nil { seeking = false }
        return nextSeek
    }

    // MARK: edits

    private func take(_ fresh: ProjectView) {
        view = fresh
        if view.clip(selected) == nil { selected = nil }
        if playhead.time > view.duration {
            playhead.time = view.duration
            jumps.send(playhead.time)
        }
        loadBounds()
    }

    /// Runs `body` after every edit asked for before it.
    func change(_ label: String?, _ body: @escaping @MainActor () async throws -> JSON?) {
        endLive()
        let before = tail
        tail = Task { [weak self] in
            await before?.value
            guard let self, !self.closed || self.preview != nil else { return }
            if let label { self.busy = label }
            do {
                if let reply = try await body() {
                    await self.refresh()
                    self.take(ProjectView(reply))
                }
            } catch let error as APIError where error.cancelled {
                // Asked for.
            } catch {
                self.message = error.localizedDescription
            }
            if label != nil {
                self.busy = nil
                self.progress = nil
                self.cancelJob = nil
            }
            self.saveSoon()
        }
    }

    private func refresh() async {
        guard let preview else { return }
        do {
            try await core.run { try preview.refresh() }
            previewSound.update(preview)
        } catch {
            Log.add("предпросмотр не обновился: \(error)")
        }
    }

    func send(_ command: JSON) async throws -> JSON {
        try await core.object("edit.apply", ["path": path, "command": command])
    }

    func apply(_ command: JSON, selecting: Bool = false) {
        change(nil) { [self] in
            let reply = try await send(command)
            if selecting, let made = reply["createdId"] as? String {
                view = ProjectView(reply)
                selected = made
            }
            return reply
        }
    }

    /// An edit of a finger still down: the newest wins, and all of them
    /// until `endLive` are one step back.
    func live(_ command: JSON) {
        if gesture == nil { gesture = UUID().uuidString }
        pending = command
        guard !livening, let gesture else { return }
        livening = true
        Task {
            while let command = pending {
                pending = nil
                do {
                    let reply = try await core.live(path: path, command: command, gesture: self.gesture ?? gesture)
                    await refresh()
                    take(ProjectView(reply))
                } catch {
                    message = error.localizedDescription
                }
            }
            livening = false
        }
    }

    func endLive() {
        guard gesture != nil else { return }
        gesture = nil
        let path = path
        Task {
            while livening { try? await Task.sleep(nanoseconds: 10_000_000) }
            if gesture == nil { core.endGesture(path: path) }
        }
        saveSoon()
    }

    func undo() { change(nil) { [self] in try await core.object("edit.undo", ["path": path]) } }
    func redo() { change(nil) { [self] in try await core.object("edit.redo", ["path": path]) } }

    func cancelBusy() { cancelJob?() }

    private func loadBounds() {
        guard view.clips.contains(where: { $0.kind == .text || $0.kind == .shape }) else {
            bounds = [:]
            return
        }
        Task {
            guard let list = try? await core.list("clips.bounds", ["path": path]) else { return }
            var out: [String: CGRect] = [:]
            for item in list {
                out[item.str("clipId")] = CGRect(x: item.num("offsetX"), y: item.num("offsetY"),
                                                 width: item.num("width"), height: item.num("height"))
            }
            bounds = out
        }
    }

    // MARK: bringing files in

    /// Re-link a compatible copy without changing clip IDs, trims or edits.
    @discardableResult
    func repairMovies(failure: String? = nil) async throws -> Bool {
        let used = Set(view.clips.map(\.mediaId))
        var changes: [JSON] = []
        for media in view.media.values where used.contains(media.id) && media.kind == "video" {
            let file = URL(fileURLWithPath: media.path)
            if let failure, !failure.contains(file.lastPathComponent) { continue }
            do {
                let output = try await MovieAudio.compatible(file, force: failure != nil)
                guard output != file else { continue }
                changes.append(Do.op("updateMediaPath", ["mediaId": media.id, "newPath": output.path]))
            } catch {
                Log.add("Проверка звука: " + error.localizedDescription)
                if failure != nil { throw error }
            }
        }
        guard !changes.isEmpty else { return false }
        let reply = try await send(Do.batch(changes))
        if preview != nil { await refresh() }
        take(ProjectView(reply))
        try await core.request("project.save", ["path": path])
        return true
    }

    /// `file` copied into the project and into its bin; its id there.
    private func bring(_ file: URL) async throws -> (id: String, view: ProjectView) {
        let folder = Files.made(URL(fileURLWithPath: path).appendingPathComponent("media"))
        var target = file
        if !file.path.hasPrefix(folder.path) {
            target = folder.appendingPathComponent("\(UUID().uuidString.prefix(6))-\(file.lastPathComponent)")
            do { try FileManager.default.moveItem(at: file, to: target) } catch {
                try FileManager.default.copyItem(at: file, to: target)
            }
        }
        do { target = try await MovieAudio.compatible(target) }
        catch { Log.add("Импортирую оригинал: " + error.localizedDescription) }
        let reply = try await core.object("media.import", ["path": path, "file": target.path])
        let fresh = ProjectView(reply)
        let id = fresh.createdId ?? fresh.media.values.first { $0.path.hasSuffix(target.lastPathComponent) }?.id
        guard let id else { throw APIError(code: "failed", message: "Файл не добавился: \(file.lastPathComponent)") }
        return (id, fresh)
    }

    /// The cut nearest the playhead on the main lane: where new footage goes.
    private func insertion(in view: ProjectView) -> Double {
        let main = view.mainClips
        guard let under = main.first(where: { $0.contains(playhead.time) }) else { return main.last?.end ?? 0 }
        return playhead.time - under.start < under.end - playhead.time ? under.start : under.end
    }

    func addPictures(_ files: [URL]) {
        guard !files.isEmpty else { return }
        change("Добавляю") { [self] in
            var ids: [String] = []
            var latest = view
            for (index, file) in files.enumerated() {
                progress = Double(index) / Double(files.count)
                let brought = try await bring(file)
                ids.append(brought.id)
                latest = brought.view
            }
            let fresh = latest.mainClips.isEmpty
            let start = fresh ? 0 : insertion(in: latest)
            let track = latest.mainTrack
            var reply = try await send(Do.addRun(ids, at: start, track: track))
            reply = try await settlePhotos(reply, ids: Set(ids))
            if !fresh {
                playhead.time = start
                jumps.send(start)
            }
            return reply
        }
    }

    /// Pictures just added take the length the settings ask for.
    private func settlePhotos(_ reply: JSON, ids: Set<String>) async throws -> JSON {
        let seconds = Prefs.shared.photoSeconds
        var latest = reply
        for clip in ProjectView(reply).clips where clip.kind == .image && ids.contains(clip.mediaId) {
            let delta = seconds - clip.duration
            if abs(delta) > 0.01 { latest = try await send(Do.trim(clip.id, edge: "end", delta: delta, ripple: true)) }
        }
        return latest
    }

    /// Pictures over the main lane, at the playhead.
    func addOverlays(_ files: [URL], scale: Double = 0.6, seconds: Double? = nil) {
        guard !files.isEmpty else { return }
        change("Добавляю") { [self] in
            var reply: JSON?
            for file in files {
                let id = try await bring(file).id
                reply = try await layOver(id)
                if let made = reply?["createdId"] as? String {
                    if let seconds, let clip = ProjectView(reply!).clip(made), abs(seconds - clip.duration) > 0.01 {
                        _ = try await send(Do.trim(made, edge: "end", delta: seconds - clip.duration, ripple: false))
                    }
                    reply = try await send(Do.transform(made, Placement(scale: scale)))
                    selected = made
                }
            }
            return reply
        }
    }

    /// One file of the bin at the playhead, off the main lane.
    private func layOver(_ media: String) async throws -> JSON {
        let time = playhead.time
        let main = view.mainTrack
        let reply = try await send(Do.addRun([media], at: time, track: nil))
        guard let made = reply["createdId"] as? String, let clip = ProjectView(reply).clip(made),
              main != nil, clip.trackId == main else { return reply }
        var moved = try await send(Do.moveToNewTrack(made, start: time))
        moved["createdId"] = made
        return moved
    }

    func addSound(_ file: URL) {
        change("Добавляю звук") { [self] in
            let id = try await bring(file).id
            let reply = try await layOver(id)
            if let made = reply["createdId"] as? String {
                view = ProjectView(reply)
                selected = made
            }
            return reply
        }
    }

    /// The sound of a video, without its picture.
    func addSound(ofVideo file: URL) {
        change("Достаю звук") { [self] in
            let out = Files.exports.appendingPathComponent("Звук-\(UUID().uuidString.prefix(4)).m4a")
            try await Sound.extract(from: file, to: out)
            let reply = try await layOver(try await bring(out).id)
            selected = reply["createdId"] as? String
            return reply
        }
    }

    func importSubtitles(_ file: URL) {
        change("Читаю субтитры") { [self] in
            try await core.object("captions.import", ["path": path, "file": file.path, "placement": "bottom", "size": "medium"])
        }
    }

    // MARK: the selected clip

    private var ripples: Bool { Prefs.shared.magnet && clip?.trackId == view.mainTrack }

    func splitAtPlayhead() {
        let time = playhead.time
        let target = clip?.contains(time) == true ? clip : view.mainClips.first { $0.contains(time) }
        guard let target else { return say("Поставь линию на клип, который надо разрезать") }
        Haptic.bump()
        apply(Do.split([target.id], at: time))
    }

    func deleteSelected() {
        guard let clip else { return }
        Haptic.bump()
        let main = clip.trackId == view.mainTrack
        let commands = main && ripples
            ? [Do.remove([clip.id], ripple: false)] + arrange(view.mainClips.filter { $0.id != clip.id })
            : [Do.remove([clip.id], ripple: false)]
        selected = nil
        panel = nil
        apply(commands.count == 1 ? commands[0] : Do.batch(commands))
    }

    func duplicate() {
        guard let clip else { return }
        apply(Do.op("duplicateClips", ["clipIds": [clip.id]]), selecting: true)
    }

    func toggleMute() {
        guard let clip else { return }
        apply(Do.update(clip.id, ["muted": !clip.muted]))
    }

    func toggleMainSound() {
        let main = view.mainClips.filter { $0.kind == .video }
        guard !main.isEmpty else { return }
        let muted = main.contains { !$0.muted }
        apply(Do.batch(main.map { Do.update($0.id, ["muted": muted]) }))
    }

    func flip() {
        guard let clip else { return }
        apply(Do.update(clip.id, ["flipH": !clip.flipH]))
    }

    func turn() {
        guard let clip else { return }
        var placement = clip.placement
        placement.rotation = (placement.rotation + 90).truncatingRemainder(dividingBy: 360)
        apply(Do.transform(clip.id, placement))
    }

    func resetPlacement() {
        guard let clip else { return }
        apply(Do.transform(clip.id, Placement()))
    }

    func detachSound() {
        guard let clip else { return }
        apply(Do.op("detachAudio", ["clipId": clip.id]))
    }

    func freeze() {
        guard let clip else { return }
        let time = playhead.time
        let edge = 1.5 / view.fps
        guard time > clip.start + edge, time < clip.end - edge else { return say("Поставь линию внутрь клипа") }
        change("Стоп-кадр") { [self] in
            try await core.object("clips.freeze", ["path": path, "clipId": clip.id, "time": time, "duration": Prefs.shared.photoSeconds])
        }
    }

    func replace(with file: URL) {
        guard let clip else { return }
        change("Заменяю") { [self] in
            let folder = Files.made(URL(fileURLWithPath: path).appendingPathComponent("media"))
            let target = folder.appendingPathComponent("\(UUID().uuidString.prefix(6))-\(file.lastPathComponent)")
            try FileManager.default.moveItem(at: file, to: target)
            let movie = (try? await MovieAudio.compatible(target)) ?? target
            return try await core.object("clips.replace", ["path": path, "clipId": clip.id, "file": movie.path])
        }
    }

    func isolate(_ clip: Clip) {
        guard let media = view.media[clip.mediaId] else { return }
        pause()
        change("Удаляю фон") { [self] in
            progress = 0
            let video = clip.kind == .video
            let folder = Files.made(URL(fileURLWithPath: path).appendingPathComponent("media"))
            let file = folder.appendingPathComponent(UUID().uuidString).appendingPathExtension(video ? "mov" : "png")
            let source = URL(fileURLWithPath: media.path)
            let report: @MainActor (Double) -> Void = { [weak self] value in
                if self?.busy == "Удаляю фон" { self?.progress = value }
            }
            let task = Task.detached(priority: .userInitiated) { () throws -> JSON in
                if video { return try await Isolation.movie(source, to: file, progress: report) }
                try Isolation.photo(source, to: file)
                return [:]
            }
            cancelJob = { task.cancel() }
            do {
                var item = try await task.value
                if task.isCancelled { throw CancellationError() }
                item["path"] = file.path
                item["name"] = "Без фона · " + clip.name
                if !video {
                    item["kind"] = "image"
                    item["hasAudio"] = false
                    item["width"] = Int(media.size.width)
                    item["height"] = Int(media.size.height)
                }
                var chain = clip.effects.filter { $0.id != "concat.chroma-key" }
                if video { chain.insert(Link.fresh("concat.chroma-key").setting("color", 0x00ff00ff), at: 0) }
                let replace = Do.op("replaceClipMedia", ["clipId": clip.id, "item": item])
                let reply = try await send(Do.batch([replace, Self.chain(clip, sound: false, chain)]))
                panel = nil
                return reply
            } catch {
                try? FileManager.default.removeItem(at: file)
                if task.isCancelled { return nil }
                throw error
            }
        }
    }

    func reverse() {
        guard let clip else { return }
        change("Разворачиваю") { [self] in
            let job = Job("reverse") { [weak self] event in self?.progress = event.num("fraction") }
            cancelJob = { job.cancel("reverse.cancel") }
            let done = try await job.run("clips.reverse", ["path": path, "clipId": clip.id])
            return try await core.object("clips.useReversed", [
                "path": path, "clipId": done.str("clipId"), "file": done.str("file"),
                "sourceStart": done.num("sourceStart"), "covered": done.num("covered"),
            ])
        }
    }

    /// A main-lane clip lifted over the rest, or an overlay put back in line.
    func toggleOverlay() {
        guard let clip, let main = view.mainTrack else { return }
        if clip.trackId == main {
            let rest = view.mainClips.filter { $0.id != clip.id }
            guard !rest.isEmpty else { return say("На главной дорожке должен остаться хотя бы один клип") }
            var commands = [Do.moveToNewTrack(clip.id, start: clip.start)]
            if Prefs.shared.magnet { commands += arrange(rest) }
            apply(Do.batch(commands))
        } else {
            var order = view.mainClips
            order.insert(clip, at: order.firstIndex { $0.start + $0.duration / 2 > clip.start } ?? order.count)
            apply(Do.batch(arrange(order) + [Do.transform(clip.id, Placement())]))
        }
    }

    private func inLine(_ clips: [Clip], on track: String) -> [(id: String, start: Double, track: String)] {
        var at = 0.0
        return clips.map { clip in
            defer { at += clip.duration }
            return (clip.id, at, track)
        }
    }

    // MARK: the timeline's drags

    /// The main lane with exactly `order` on it, end to end, what lies over
    /// each clip carried along, and the transitions whose cut is gone taken
    /// off.
    private func arrange(_ order: [Clip]) -> [JSON] {
        guard let main = view.mainTrack else { return [] }
        let old = view.mainClips
        var moves = inLine(order, on: main)
        let starts = Dictionary(uniqueKeysWithValues: moves.map { ($0.id, $0.start) })
        let ids = order.map(\.id)
        var gone: [String] = []
        for clip in view.clips where starts[clip.id] == nil {
            if clip.kind == .transition {
                let middle = (clip.start + clip.end) / 2
                let after = old.firstIndex { abs($0.start - middle) <= clip.duration / 2 + 1e-3 } ?? 0
                if after > 0, let start = starts[old[after].id], let place = ids.firstIndex(of: old[after].id),
                   place > 0, ids[place - 1] == old[after - 1].id {
                    moves.append((clip.id, clip.start + start - old[after].start, clip.trackId))
                } else {
                    gone.append(clip.id)
                }
            } else if clip.trackId != main, let under = old.first(where: { $0.contains(clip.start) }), let start = starts[under.id] {
                moves.append((clip.id, clip.start + start - under.start, clip.trackId))
            }
        }
        var commands: [JSON] = []
        if !gone.isEmpty { commands.append(Do.remove(gone, ripple: false)) }
        if !moves.isEmpty { commands.append(Do.move(moves)) }
        return commands
    }

    func reorder(_ order: [String]) {
        let old = view.mainClips
        guard order != old.map(\.id) else { return }
        let byId = Dictionary(uniqueKeysWithValues: old.map { ($0.id, $0) })
        apply(Do.batch(arrange(order.compactMap { byId[$0] })))
    }

    func move(_ clip: Clip, to start: Double, track: String?) {
        if let track {
            apply(Do.move([(clip.id, start, track)]))
        } else {
            apply(Do.moveToNewTrack(clip.id, start: start))
        }
    }

    // MARK: effects

    func package(_ id: String) -> Package? {
        for list in packages.values {
            if let found = list.first(where: { $0.id == id }) { return found }
        }
        return nil
    }

    /// The links of `clip`'s chain that are of one kind of package.
    func links(_ clip: Clip, kind: String) -> [(index: Int, link: Link, package: Package)] {
        let chain = kind == "audio" ? clip.soundEffects : clip.effects
        return chain.enumerated().compactMap { index, link in
            guard let package = package(link.id), package.kind == kind, package.id != "concat.adjust" else { return nil }
            return (index, link, package)
        }
    }

    static func chain(_ clip: Clip, sound: Bool, _ links: [Link]) -> JSON {
        Do.update(clip.id, [sound ? "filters" : "videoEffects": links.map(\.raw)])
    }

    /// The clip a look goes on: the selected one, else the one in view.
    var target: Clip? {
        clip ?? view.mainClips.first { $0.contains(playhead.time) } ?? view.mainClips.last
    }

    /// One filter (or none) in place of the one there was.
    func setFilter(_ id: String?, on clips: [Clip]) {
        let commands = clips.map { clip -> JSON in
            let taken = Set(links(clip, kind: "filter").map(\.index))
            var chain = clip.effects.enumerated().filter { !taken.contains($0.offset) }.map(\.element)
            if let id { chain.append(.fresh(id)) }
            return Self.chain(clip, sound: false, chain)
        }
        guard !commands.isEmpty else { return }
        apply(commands.count == 1 ? commands[0] : Do.batch(commands))
    }

    /// An effect put on, or taken off when it is there.
    func toggle(_ package: Package, on clip: Clip) {
        let sound = package.kind == "audio"
        var chain = sound ? clip.soundEffects : clip.effects
        if let index = chain.firstIndex(where: { $0.id == package.id }) { chain.remove(at: index) } else { chain.append(.fresh(package.id)) }
        apply(Self.chain(clip, sound: sound, chain))
    }

    func setParam(_ clip: Clip, sound: Bool, index: Int, key: String, value: Double) {
        var chain = sound ? clip.soundEffects : clip.effects
        guard chain.indices.contains(index) else { return }
        chain[index] = chain[index].setting(key, value)
        live(Self.chain(clip, sound: sound, chain))
    }

    /// An effect over everything beneath the playhead, as a clip of its own.
    func addLayer(_ package: Package) {
        let room = max(0.5, min(3, view.duration - playhead.time))
        apply(Do.op("addLayerClip", ["start": playhead.time, "effectId": package.id, "name": package.title,
                                     "duration": room, "sound": false]), selecting: true)
    }

    func setAdjust(_ clip: Clip, key: String, value: Double) {
        var chain = clip.effects
        if let index = chain.firstIndex(where: { $0.id == "concat.adjust" }) {
            chain[index] = chain[index].setting(key, value)
        } else {
            chain.append(Link.fresh("concat.adjust").setting(key, value))
        }
        live(Self.chain(clip, sound: false, chain))
    }

    func resetAdjust(_ clip: Clip) {
        apply(Self.chain(clip, sound: false, clip.effects.filter { $0.id != "concat.adjust" }))
    }

    /// A transition over the cut into `clip`; `id` nil takes it off.
    func setTransition(_ id: String?, before clip: Clip, seconds: Double) {
        var commands: [JSON] = []
        if let old = view.transition(before: clip) { commands.append(Do.remove([old.id], ripple: false)) }
        if let id {
            commands.append(Do.op("addTransitionClip", [
                "transitionId": id, "name": package(id)?.title ?? "Переход",
                "start": max(0, clip.start - seconds / 2), "duration": seconds, "trackId": NSNull(),
            ]))
        }
        guard !commands.isEmpty else { return }
        apply(commands.count == 1 ? commands[0] : Do.batch(commands))
        if id != nil { peek(around: clip.start, seconds: seconds) }
    }

    func setTransitionEverywhere(_ id: String, seconds: Double) {
        var commands: [JSON] = []
        let old = view.clips.filter { $0.kind == .transition }.map(\.id)
        if !old.isEmpty { commands.append(Do.remove(old, ripple: false)) }
        for clip in view.mainClips.dropFirst() {
            commands.append(Do.op("addTransitionClip", [
                "transitionId": id, "name": package(id)?.title ?? "Переход",
                "start": max(0, clip.start - seconds / 2), "duration": seconds, "trackId": NSNull(),
            ]))
        }
        apply(Do.batch(commands))
    }

    /// Plays just what was changed, so a choice is seen without asking.
    private func peek(around time: Double, seconds: Double) {
        Task {
            await tail?.value
            scrub(max(0, time - seconds / 2 - 0.4), scroll: true)
            play()
            try? await Task.sleep(nanoseconds: UInt64((seconds + 0.9) * 1_000_000_000))
            pause()
        }
    }

    // MARK: titles

    static let freshText: JSON = [
        "content": "Текст", "fontFamily": "Montserrat", "fontSize": 0.05, "fontWeight": 700, "color": "#ffffff", "align": "center",
    ]

    func addText() {
        panel = .text
        apply(Do.op("addTextClip", ["start": playhead.time, "style": Self.freshText, "above": true, "duration": 3,
                                    "trackId": NSNull()]), selecting: true)
    }

    /// The title's look changed. A caption's look belongs to its lane, so
    /// every caption on it changes together; its words stay its own.
    func style(_ clip: Clip, _ patch: JSON, live isLive: Bool = false, font: UserFont? = nil) {
        var style = clip.text
        for (key, value) in patch { style[key] = value }
        var command = Do.update(clip.id, ["text": style])
        if let look = view.tracks.first(where: { $0.id == clip.trackId })?.captions {
            var lane = look.obj("style") ?? [:]
            for (key, value) in patch where key != "content" { lane[key] = value }
            let laneCommand = Do.op("setCaptionLook", ["trackId": clip.trackId, "look": look.with("style", lane)])
            command = patch.keys.contains("content") ? Do.batch([command, laneCommand]) : laneCommand
        }
        if let font {
            let folder = Files.made(URL(fileURLWithPath: path).appendingPathComponent("fonts"))
            let file = folder.appendingPathComponent(font.id)
            do {
                if !FileManager.default.fileExists(atPath: file.path) {
                    try FileManager.default.copyItem(at: font.url, to: file)
                }
                command = Do.batch([Do.op("addFont", ["family": font.family, "path": file.path]), command])
            } catch { say(error.localizedDescription); return }
        }
        isLive ? live(command) : apply(command)
    }

    // MARK: the frame

    func setFormat(_ width: Int, _ height: Int) {
        change(nil) { [self] in
            try await core.object("project.setVideo", ["path": path, "video": [
                "width": width, "height": height, "rateNum": view.rateNum, "rateDen": view.rateDen] as JSON])
        }
    }

    func setBackground(_ background: JSON, live isLive: Bool = false) {
        view.background = background
        let command = Do.op("setTimelineBackground", ["timelineId": view.timelineId, "background": background])
        isLive ? live(command) : apply(command)
    }

    func say(_ text: String) { message = text }

    // MARK: captions

    /// Hears `clips` and lays their words along the bottom.
    func caption(_ clips: [Clip], model: String, language: String, style: String, layout: JSON?) {
        panel = nil
        change("Слушаю речь") { [self] in
            var reply: JSON?
            for (index, clip) in clips.enumerated() {
                let share = 1 / Double(clips.count)
                let job = Job("captions") { [weak self] event in
                    self?.progress = (Double(index) + event.num("fraction")) * share
                }
                cancelJob = { job.cancel("captions.cancel") }
                var ask: JSON = ["path": path, "clipId": clip.id, "model": model]
                if !language.isEmpty { ask["language"] = language }
                let done: JSON
                do { done = try await job.run("captions.transcribe", ask) } catch let error as APIError {
                    if error.cancelled { throw error }
                    // One silent clip among many is no reason to stop.
                    if clips.count == 1 { throw error }
                    continue
                }
                let segments = done.list("segments").filter { !$0.str("text").trimmingCharacters(in: .whitespaces).isEmpty }
                guard !segments.isEmpty else { continue }
                var place: JSON = ["path": path, "clipId": clip.id, "segments": segments,
                                   "placement": "bottom", "size": "medium", "style": style]
                if let layout { place["layout"] = layout }
                reply = try await core.object("captions.place", place)
            }
            if reply == nil { throw APIError(code: "failed", message: "Речи не слышно: субтитры делать не из чего") }
            return reply
        }
    }
}

/// A display link that does not keep its owner alive.
final class DisplayLink: NSObject {
    private var link: CADisplayLink?
    private let body: @MainActor () -> Void

    @MainActor
    init(_ body: @escaping @MainActor () -> Void) {
        self.body = body
        super.init()
        let target = Weak(self)
        let link = CADisplayLink(target: target, selector: #selector(Weak.fire))
        link.preferredFrameRateRange = CAFrameRateRange(minimum: 30, maximum: 60, preferred: 60)
        link.add(to: .main, forMode: .common)
        self.link = link
    }

    deinit { link?.invalidate() }

    private final class Weak: NSObject {
        weak var owner: DisplayLink?
        init(_ owner: DisplayLink) { self.owner = owner }
        @objc func fire() {
            guard let owner else { return }
            MainActor.assumeIsolated { owner.body() }
        }
    }
}
