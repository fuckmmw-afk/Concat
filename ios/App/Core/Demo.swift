#if targetEnvironment(simulator)
import SwiftUI

/// Drives the app on CI's simulator: `-demo <folder>` makes a project of the
/// folder's files and walks the editor, writing where it is to `demo.txt`
/// for the script that takes the pictures. Not in a phone's build.
@MainActor
enum Demo {
    static var model: EditorModel?
    static var export: ((Bool) -> Void)?
    static var leave: (() -> Void)?
    static var settings: ((Bool) -> Void)?
    private static var folder: String? { UserDefaults.standard.string(forKey: "demo") }

    static func prepare() {
        guard folder != nil else { return }
        try? "".write(to: mark, atomically: true, encoding: .utf8)
    }

    private static var mark: URL { Files.documents.appendingPathComponent("demo.txt") }

    static func step(_ name: String, _ seconds: Double = 5) async {
        try? await Task.sleep(nanoseconds: 1_500_000_000)
        try? name.write(to: mark, atomically: true, encoding: .utf8)
        try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
    }

    static func run(_ open: (String, [URL]) -> Void) async {
        guard let folder else { return }
        await step("01-home", 20)
        settings?(true)
        await step("01-settings", 8)
        settings?(false)
        let all = ((try? FileManager.default.contentsOfDirectory(atPath: folder)) ?? []).sorted()
        // Copies: the project takes the files it is given.
        let inbox = Files.made(Files.caches.appendingPathComponent("in/demo"))
        let files: [URL] = all.compactMap { name in
            let target = inbox.appendingPathComponent(name)
            try? FileManager.default.removeItem(at: target)
            try? FileManager.default.copyItem(atPath: folder + "/" + name, toPath: target.path)
            return FileManager.default.fileExists(atPath: target.path) ? target : nil
        }
        guard let path = await Library().create(files) else { return await step("failed-create") }
        open(path, files)
        for _ in 0..<60 where model?.view.clips.isEmpty != false { try? await Task.sleep(nanoseconds: 500_000_000) }
        guard let model else { return await step("failed-open") }
        try? await Task.sleep(nanoseconds: 4_000_000_000)
        await step("02-editor")
        model.play()
        try? await Task.sleep(nanoseconds: 2_000_000_000)
        Log.add("Проверка аудио: iOS=\(model.previewSound.playbackSeconds), видео=\(model.playhead.time)")
        model.pause()
        try? await Task.sleep(nanoseconds: 500_000_000)
        model.scrub(1, scroll: true)
        model.selected = model.view.mainClips.first?.id
        await step("03-selected")
        model.panel = .filters
        await step("04-filters", 6)
        if let clip = model.target { model.setFilter("concat.teal-orange", on: [clip]) }
        await step("05-filter-on")
        if let clip = model.target {
            let tone = Link.fresh("concat.duotone").setting("shadows", 0x172047ff)
                .setting("highlights", 0xffc398ff).setting("amount", 60)
            model.apply(Do.batch([EditorModel.chain(clip, sound: false, clip.effects + [tone]),
                                  EditorModel.chain(clip, sound: true, [.fresh("concat.denoise")])]))
        }
        model.panel = .palette
        await step("05-palette")
        model.panel = .cutout
        await step("05-cutout")
        model.panel = .noise
        await step("05-noise")
        model.panel = .adjust
        await step("06-adjust")
        model.panel = .speed
        await step("07-speed")
        model.panel = nil
        model.selected = nil
        model.addText()
        await step("08-text")
        if let clip = model.clip { model.style(clip, ["content": "Привет, мир!"]) }
        await step("09-text-typed")
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
        await step("09-text-looks")
        if let clip = model.clip, let glow = model.package("concat.glow"),
           let file = Bundle.main.url(forResource: "Lobster-Regular", withExtension: "ttf"),
           let font = try? UserFont.load(file) {
            model.style(clip, ["fontFamily": font.family, "fontWeight": font.weight, "tracking": 0.003], font: font)
            model.toggle(glow, on: clip)
            await step("09-font-fx")
        }
        model.panel = nil
        model.selected = nil
        if model.view.mainClips.count > 1 { model.setTransition("concat.dissolve", before: model.view.mainClips[1], seconds: 0.6) }
        await step("10-transition")
        model.panel = .stickers
        await step("11-stickers")
        if let file = Pictures.sticker("🔥") { model.addOverlays([file], scale: 0.3, seconds: 3) }
        model.panel = nil
        await step("12-sticker-on")
        for (index, panel) in [Panel.captions, .sound, .format, .background, .effects].enumerated() {
            model.selected = nil
            model.panel = panel
            await step("\(13 + index)-\(panel)")
        }
        model.selected = nil
        model.panel = .filters
        await step("17-filters-again")
        model.panel = nil
        export?(true)
        await step("17-export")
        export?(false)
        model.scrub(0, scroll: true)
        model.play()
        await step("18-playing", 3)
        Log.add("Проверка микшера: peak=\(model.preview?.stats().audioPeak ?? -1)")
        model.pause()
        await model.save()
        let output = Files.documents.appendingPathComponent("demo.mp4")
        try? FileManager.default.removeItem(at: output)
        do {
            let size = Formats.size(Double(model.view.width), Double(model.view.height), short: 720)
            _ = try await Job("export") { _ in }.run("export.run", [
                "path": model.path, "output": output.path, "width": size.0, "height": size.1, "crf": 24, "preset": "veryfast", "codec": "h264"])
            await step("19-exported")
        } catch {
            Log.add("экспорт: \(error.localizedDescription)")
            await step("19-export-failed")
        }
        leave?()
        await step("20-home-again", 6)
        try? Log.read().write(to: Files.documents.appendingPathComponent("log.txt"), atomically: true, encoding: .utf8)
        await step("done", 1)
    }
}
#endif
