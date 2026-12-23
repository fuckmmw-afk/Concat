import AVFoundation
import UIKit

/// The timeline's pictures and sound outlines, made once and kept while
/// memory allows.
@MainActor
final class Thumbs {
    static let shared = Thumbs()
    static let didLoad = Notification.Name("skleyka.thumb")

    private let cache = NSCache<NSString, UIImage>()
    private var makers: [String: AVAssetImageGenerator] = [:]
    private var asked: Set<String> = []
    private var outlines: [String: [Float]] = [:]
    private var announcing = false
    static let perSecond = 20

    private init() { cache.countLimit = 1200 }

    /// The frame of `path` near `time`; nil while it is being made.
    func frame(_ path: String, at time: Double, still: Bool, step: Double) -> UIImage? {
        let slot = still ? 0 : (max(0, time) / step).rounded(.down) * step
        let key = "\(path)#\(slot)"
        if let image = cache.object(forKey: key as NSString) { return image }
        guard asked.insert(key).inserted else { return nil }
        if still {
            Task.detached(priority: .utility) {
                let image = UIImage(contentsOfFile: path)?.preparingThumbnail(of: CGSize(width: 240, height: 240))
                await self.keep(image, key)
            }
            return nil
        }
        let maker = makers[path] ?? {
            let new = AVAssetImageGenerator(asset: AVURLAsset(url: URL(fileURLWithPath: path)))
            new.appliesPreferredTrackTransform = true
            new.maximumSize = CGSize(width: 220, height: 220)
            let slack = CMTime(seconds: 0.4, preferredTimescale: 600)
            new.requestedTimeToleranceBefore = slack
            new.requestedTimeToleranceAfter = slack
            makers[path] = new
            return new
        }()
        maker.generateCGImageAsynchronously(for: CMTime(seconds: slot, preferredTimescale: 600)) { image, _, _ in
            let picture = image.map { UIImage(cgImage: $0) }
            Task { @MainActor in self.keep(picture, key) }
        }
        return nil
    }

    private func keep(_ image: UIImage?, _ key: String) {
        guard let image else { return }
        cache.setObject(image, forKey: key as NSString)
        // Evicted later, it may be asked for again.
        asked.remove(key)
        announce()
    }

    /// The loudness of a file, `perSecond` a second, 0 to 1; nil until read.
    func outline(project: String, file: String) -> [Float]? {
        if let known = outlines[file] { return known.isEmpty ? nil : known }
        outlines[file] = []
        Task {
            let reply = try? await Core.shared.object("media.peaks", [
                "path": project, "file": file, "stream": NSNull(), "perSecond": Self.perSecond])
            let low = reply?["min"] as? [NSNumber] ?? []
            let high = reply?["max"] as? [NSNumber] ?? []
            outlines[file] = zip(low, high).map { max(abs($0.floatValue), abs($1.floatValue)) }
            announce()
        }
        return nil
    }

    /// One redraw for whatever landed in the same moment.
    private func announce() {
        guard !announcing else { return }
        announcing = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) { [self] in
            announcing = false
            NotificationCenter.default.post(name: Self.didLoad, object: nil)
        }
    }

    func forget() {
        cache.removeAllObjects()
        makers = [:]
        asked = []
        outlines = [:]
    }
}
