import Foundation
import UIKit

/// The engine, held once per process: requests go to it one at a time on a
/// queue of their own, its events come back on the main thread.
final class Core {
    static let shared = Core()

    private let queue = DispatchQueue(label: "skleyka.engine", qos: .userInitiated)
    private let api: EditorApi
    let logFolder: String?

    static let didSendEvent = Notification.Name("skleyka.event")

    private init() {
        logFolder = openLog()
        let support = Files.engine.path
        api = EditorApi(configDir: support, dataDir: support, events: Events())
        setKeepAwake(hook: Awake())
    }

    /// Runs `body` on the engine's queue.
    func run<T>(_ body: @escaping () throws -> T) async throws -> T {
        try await withCheckedThrowingContinuation { next in
            queue.async {
                next.resume(with: Result(catching: body))
            }
        }
    }

    private func result(_ reply: String) throws -> Any {
        guard let json = parseJSON(reply) as? JSON else {
            throw APIError(code: "failed", message: "Движок ответил непонятно")
        }
        if let error = json.obj("error") {
            let text = error.str("message")
            Log.add("движок отказал: \(text)")
            throw APIError(code: error.str("code"), message: Names.error(text))
        }
        return json["result"] ?? JSON()
    }

    @discardableResult
    func request(_ method: String, _ fields: JSON = [:]) async throws -> Any {
        let text = fields.with("method", method).text
        return try await run { [self] in try result(api.call(request: text)) }
    }

    func object(_ method: String, _ fields: JSON = [:]) async throws -> JSON {
        try await request(method, fields) as? JSON ?? [:]
    }

    func list(_ method: String, _ fields: JSON = [:]) async throws -> [JSON] {
        try await request(method, fields) as? [JSON] ?? []
    }

    /// One edit of a gesture still going; all of one gesture are one undo.
    func live(path: String, command: JSON, gesture: String) async throws -> JSON {
        let text = command.text
        return try await run { [self] in
            try result(api.editLive(path: path, command: text, gesture: gesture)) as? JSON ?? [:]
        }
    }

    func endGesture(path: String) {
        queue.async { [self] in api.endGesture(path: path) }
    }

    func preview(path: String) async throws -> Preview {
        try await run { [self] in try api.preview(projectPath: path) }
    }

    /// Work that has to be over before the app is put to sleep.
    func finish(_ name: String, _ body: @escaping () async -> Void) {
        let app = UIApplication.shared
        var task = UIBackgroundTaskIdentifier.invalid
        task = app.beginBackgroundTask(withName: name) {
            app.endBackgroundTask(task)
            task = .invalid
        }
        Task { @MainActor in
            await body()
            if task != .invalid { app.endBackgroundTask(task) }
        }
    }
}

private final class Events: ApiEvents {
    func event(json: String) {
        guard let event = parseJSON(json) as? JSON else { return }
        DispatchQueue.main.async {
            NotificationCenter.default.post(name: Core.didSendEvent, object: nil, userInfo: ["event": event])
        }
    }
}

private final class Awake: KeepAwake {
    func stayAwake(on: Bool) {
        DispatchQueue.main.async { UIApplication.shared.isIdleTimerDisabled = on }
    }
}

/// One background job of the engine's, awaited: its progress as it comes,
/// its last event returned. An engine may speak before the reply that names
/// the job lands, so what comes early is kept.
@MainActor
final class Job {
    private let prefix: String
    private var id: String?
    private var early: [JSON] = []
    private var ending: CheckedContinuation<JSON, Error>?
    private var ended: Result<JSON, Error>?
    private var token: NSObjectProtocol?
    private let progress: (JSON) -> Void

    init(_ prefix: String, progress: @escaping (JSON) -> Void) {
        self.prefix = prefix + "."
        self.progress = progress
        token = NotificationCenter.default.addObserver(forName: Core.didSendEvent, object: nil, queue: .main) { [weak self] note in
            guard let event = note.userInfo?["event"] as? JSON else { return }
            MainActor.assumeIsolated { self?.offer(event) }
        }
    }

    deinit { if let token { NotificationCenter.default.removeObserver(token) } }

    /// Starts the job with `method` and waits it out.
    func run(_ method: String, _ fields: JSON) async throws -> JSON {
        let started = try await Core.shared.object(method, fields)
        id = started.str("job")
        let held = early
        early = []
        held.forEach(offer)
        return try await withCheckedThrowingContinuation { next in
            if let ended { next.resume(with: ended) } else { ending = next }
        }
    }

    func cancel(_ method: String) {
        guard let id else { return }
        Task { try? await Core.shared.request(method, ["job": id]) }
    }

    private func offer(_ event: JSON) {
        guard let id else {
            if early.count < 256 { early.append(event) }
            return
        }
        guard event.str("job") == id else { return }
        let name = event.str("event")
        guard name.hasPrefix(prefix) else { return progress(event) }
        if name.hasSuffix(".done") {
            finish(.success(event))
        } else if name.hasSuffix(".failed") {
            let error = event.obj("error") ?? [:]
            Log.add("\(name): \(error.str("message"))")
            finish(.failure(APIError(code: error.str("code"), message: Names.error(error.str("message")))))
        } else {
            progress(event)
        }
    }

    private func finish(_ result: Result<JSON, Error>) {
        guard ended == nil else { return }
        ended = result
        ending?.resume(with: result)
        ending = nil
    }
}

/// Where everything is kept.
enum Files {
    private static let manager = FileManager.default
    static let documents = manager.urls(for: .documentDirectory, in: .userDomainMask)[0]
    static let projects = made(documents.appendingPathComponent("Projects"))
    /// The engine's own folder: settings, models, caches.
    static let engine: URL = {
        let support = manager.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        var url = made(support.appendingPathComponent("app.concat.editor"))
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? url.setResourceValues(values)
        return url
    }()
    static let caches = manager.urls(for: .cachesDirectory, in: .userDomainMask)[0]
    static let cards = made(caches.appendingPathComponent("cards"))
    static let exports = made(caches.appendingPathComponent("exports"))

    static func made(_ url: URL) -> URL {
        try? manager.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    static func size(_ url: URL) -> Int64 {
        guard let walk = manager.enumerator(at: url, includingPropertiesForKeys: [.fileSizeKey]) else { return 0 }
        var total: Int64 = 0
        for case let file as URL in walk {
            total += Int64((try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
        }
        return total
    }

    static func empty(_ url: URL) {
        for file in (try? manager.contentsOfDirectory(at: url, includingPropertiesForKeys: nil)) ?? [] {
            try? manager.removeItem(at: file)
        }
    }

    static func megabytes(_ bytes: Int64) -> String {
        let format = ByteCountFormatter()
        format.countStyle = .file
        format.allowedUnits = [.useMB, .useGB]
        return format.string(fromByteCount: bytes)
    }
}

/// The app's own lines, shown with the engine's on the log screen.
enum Log {
    private static let lock = NSLock()
    private static var lines: [String] = []
    private static let clock: DateFormatter = {
        let format = DateFormatter()
        format.dateFormat = "HH:mm:ss"
        return format
    }()

    static func add(_ line: String) {
        lock.lock()
        defer { lock.unlock() }
        lines.append("\(clock.string(from: Date())) \(line)")
        if lines.count > 500 { lines.removeFirst(lines.count - 500) }
        NSLog("skleyka: %@", line)
    }

    private static var engineFiles: [URL] {
        guard let folder = Core.shared.logFolder else { return [] }
        let files = (try? FileManager.default.contentsOfDirectory(
            at: URL(fileURLWithPath: folder), includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
        func date(_ url: URL) -> Date {
            (try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
        }
        return files.filter { !$0.hasDirectoryPath }.sorted { date($0) < date($1) }
    }

    static func read() -> String {
        lock.lock()
        let own = lines.joined(separator: "\n")
        lock.unlock()
        var engine = ""
        for file in engineFiles.suffix(2) {
            guard let data = try? Data(contentsOf: file) else { continue }
            engine += "── \(file.lastPathComponent)\n" + String(decoding: data.suffix(60_000), as: UTF8.self) + "\n"
        }
        return "── Приложение\n\(own)\n\n\(engine)"
    }

    static func clear() {
        lock.lock()
        lines = []
        lock.unlock()
        // The engine keeps its newest file open: emptied, not removed.
        for file in engineFiles {
            if let handle = try? FileHandle(forWritingTo: file) {
                try? handle.truncate(atOffset: 0)
                try? handle.close()
            }
        }
    }
}

/// What the settings screen sets.
final class Prefs: ObservableObject {
    static let shared = Prefs()
    private let store = UserDefaults.standard

    @Published var haptics: Bool { didSet { store.set(haptics, forKey: "haptics") } }
    @Published var snapping: Bool { didSet { store.set(snapping, forKey: "snapping") } }
    @Published var snapDistance: Double { didSet { store.set(snapDistance, forKey: "snapDistance") } }
    @Published var magnet: Bool { didSet { store.set(magnet, forKey: "magnet") } }
    @Published var linked: Bool { didSet { store.set(linked, forKey: "linked") } }
    @Published var photoSeconds: Double { didSet { store.set(photoSeconds, forKey: "photoSeconds") } }
    @Published var exportSide: Int { didSet { store.set(exportSide, forKey: "exportSide") } }
    @Published var exportRate: Int { didSet { store.set(exportRate, forKey: "exportRate") } }
    @Published var exportQuality: Int { didSet { store.set(exportQuality, forKey: "exportQuality") } }
    @Published var saveToPhotos: Bool { didSet { store.set(saveToPhotos, forKey: "saveToPhotos") } }
    @Published var captionModel: String { didSet { store.set(captionModel, forKey: "captionModel") } }
    @Published var captionLanguage: String { didSet { store.set(captionLanguage, forKey: "captionLanguage") } }
    @Published var captionStyle: String { didSet { store.set(captionStyle, forKey: "captionStyle") } }
    @Published var captionLayout: String { didSet { store.set(captionLayout, forKey: "captionLayout") } }

    private init() {
        store.register(defaults: [
            "haptics": true, "snapping": true, "snapDistance": 10.0, "magnet": true, "linked": true, "photoSeconds": 3.0,
            "exportSide": 1080, "exportRate": 0, "exportQuality": 1, "saveToPhotos": true,
            "captionModel": "base", "captionLanguage": "ru", "captionStyle": "concat.classic", "captionLayout": "short",
        ])
        haptics = store.bool(forKey: "haptics")
        snapping = store.bool(forKey: "snapping")
        snapDistance = store.double(forKey: "snapDistance")
        magnet = store.bool(forKey: "magnet")
        linked = store.bool(forKey: "linked")
        photoSeconds = store.double(forKey: "photoSeconds")
        exportSide = store.integer(forKey: "exportSide")
        exportRate = store.integer(forKey: "exportRate")
        exportQuality = store.integer(forKey: "exportQuality")
        saveToPhotos = store.bool(forKey: "saveToPhotos")
        captionModel = store.string(forKey: "captionModel") ?? "base"
        captionLanguage = store.string(forKey: "captionLanguage") ?? "ru"
        captionStyle = store.string(forKey: "captionStyle") ?? "concat.classic"
        captionLayout = store.string(forKey: "captionLayout") ?? "short"
    }
}

@MainActor
enum Haptic {
    static func tick() {
        guard Prefs.shared.haptics else { return }
        UISelectionFeedbackGenerator().selectionChanged()
    }

    static func bump() {
        guard Prefs.shared.haptics else { return }
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
    }
}
