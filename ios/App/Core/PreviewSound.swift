import AVFoundation

/// Stream the original audio tracks without waiting for a full WAV cache.
/// The renderer remains the clock. Processed mixes use the engine exclusively.
@MainActor
final class PreviewSound {
    private struct Span: Decodable {
        let path: String
        let start, duration, offset: Double
        let volume: Float
    }
    private var plan = ""
    private var player: AVPlayer?
    private var preparing: Task<Void, Never>?
    private var generation = 0
    private var seeking = false
    private var lastCheck = 0.0
    private var running = false
    private var observation: NSKeyValueObservation?

    func update(_ preview: Preview) {
        let next = preview.directAudio()
        guard next != plan else { return }
        let resume = running
        clear(preview)
        running = resume
        plan = next
        guard let spans = try? JSONDecoder().decode([Span].self, from: Data(next.utf8)), !spans.isEmpty else { return }
        preparing = Task { [weak self, weak preview] in
            do {
                let item = try await Self.compose(spans)
                guard !Task.isCancelled, let self, let preview else { return }
                let player = AVPlayer(playerItem: item)
                player.automaticallyWaitsToMinimizeStalling = false
                self.player = player
                self.observation = item.observe(\.status, options: [.initial, .new]) { [weak self, weak preview] item, _ in
                    Task { @MainActor in
                        guard let self, let preview, item === self.player?.currentItem else { return }
                        if item.status == .failed {
                            Log.add("Аудиодорожка недоступна, включён микшер")
                            self.clear(preview)
                        } else if item.status == .readyToPlay, self.running {
                            self.align(preview, at: preview.position())
                        }
                    }
                }
            } catch {
                if !Task.isCancelled { Log.add("Звук через микшер: \(error.localizedDescription)") }
            }
        }
    }

    private static func compose(_ spans: [Span]) async throws -> AVPlayerItem {
        let timeline = AVMutableComposition()
        let mix = AVMutableAudioMix()
        var params: [AVMutableAudioMixInputParameters] = []
        func time(_ seconds: Double) -> CMTime { CMTime(seconds: seconds, preferredTimescale: 48000) }
        for span in spans {
            try Task.checkCancellation()
            let asset = AVURLAsset(url: URL(fileURLWithPath: span.path))
            let tracks = try await asset.loadTracks(withMediaType: .audio)
            guard tracks.count == 1, let track = tracks.first,
                  let lane = timeline.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid) else {
                throw APIError(code: "tracks", message: "Нужен выбор аудиодорожки")
            }
            let available = try await track.load(.timeRange)
            let wanted = CMTimeRange(start: time(span.offset), duration: time(span.duration))
            let begin = max(wanted.start, available.start)
            let end = min(wanted.end, available.end)
            guard end > begin else { continue }
            let range = CMTimeRange(start: begin, duration: end - begin)
            let at = time(span.start) + (range.start - wanted.start)
            try lane.insertTimeRange(range, of: track, at: at)
            let input = AVMutableAudioMixInputParameters(track: lane)
            input.setVolume(span.volume, at: .zero)
            params.append(input)
        }
        guard !params.isEmpty else { throw APIError(code: "empty", message: "Нет аудио в выбранном отрезке") }
        mix.inputParameters = params
        let item = AVPlayerItem(asset: timeline)
        item.audioMix = mix
        return item
    }

    func play(_ preview: Preview, from seconds: Double) {
        running = true
        align(preview, at: seconds)
    }

    private func align(_ preview: Preview, at seconds: Double) {
        guard let player, player.currentItem?.status == .readyToPlay else { return }
        generation += 1
        let token = generation
        seeking = true
        lastCheck = seconds
        player.seek(to: CMTime(seconds: seconds, preferredTimescale: 48000),
                    toleranceBefore: .zero, toleranceAfter: .zero) { [weak self, weak preview, weak player] ok in
            Task { @MainActor in
                guard let self, self.running, self.generation == token, let preview, let player else { return }
                self.seeking = false
                guard ok else { self.clear(preview); return }
                preview.muteMixer(muted: true)
                player.playImmediately(atRate: 1)
            }
        }
    }

    func follow(_ preview: Preview, at seconds: Double) {
        guard running, !seeking, let player, player.currentItem?.status == .readyToPlay,
              abs(seconds - lastCheck) >= 0.5 else { return }
        lastCheck = seconds
        let position = player.currentTime().seconds
        if let item = player.currentItem, seconds >= item.duration.seconds { return }
        if abs(position - seconds) > 0.12 || player.rate == 0 { align(preview, at: seconds) }
    }

    func pause(_ preview: Preview) {
        generation += 1
        running = false
        seeking = false
        player?.pause()
        preview.muteMixer(muted: false)
    }

    func clear(_ preview: Preview) {
        preparing?.cancel()
        preparing = nil
        observation = nil
        pause(preview)
        player = nil
        plan = ""
    }

    var playbackSeconds: Double { player?.currentTime().seconds ?? -1 }
}
