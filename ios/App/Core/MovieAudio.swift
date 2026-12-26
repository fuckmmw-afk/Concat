import AVFoundation

/// Keep the camera original intact. For spatial, multi-track or non-AAC
/// recordings, make a local MOV with one compatible audio track.
enum MovieAudio {
    static func compatible(_ url: URL, force: Bool = false) async throws -> URL {
        guard ["mov", "mp4", "m4v"].contains(url.pathExtension.lowercased()) else { return url }
        let source = AVURLAsset(url: url)
        let tracks = try await source.loadTracks(withMediaType: .audio)
        guard !tracks.isEmpty, let video = try await source.loadTracks(withMediaType: .video).first else { return url }
        var aac: [AVAssetTrack] = []
        for track in tracks {
            if let desc = try? await track.load(.formatDescriptions).first,
               CMFormatDescriptionGetMediaSubType(desc) == kAudioFormatMPEG4AAC,
               let format = CMAudioFormatDescriptionGetStreamBasicDescription(desc),
               format.pointee.mChannelsPerFrame <= 2 {
                aac.append(track)
            }
        }
        if !force && tracks.count == 1 && (!aac.isEmpty || url.lastPathComponent.hasPrefix("audio-")) { return url }
        let temp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".m4a")
        defer { try? FileManager.default.removeItem(at: temp) }
        let out = url.deletingLastPathComponent().appendingPathComponent("audio-" + UUID().uuidString + ".mov")
        let duration = try await source.load(.duration)
        let full = CMTimeRange(start: .zero, duration: duration)
        let transform = try await video.load(.preferredTransform)
        for track in aac + tracks.filter({ !aac.contains($0) }) {
            do {
                var sound = track
                var start = try await track.load(.timeRange).start
                var converted: AVURLAsset?
                if force || !aac.contains(track) {
                    let audio = AVMutableComposition()
                    let range = try await track.load(.timeRange)
                    guard let lane = audio.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid) else { continue }
                    try lane.insertTimeRange(range, of: track, at: .zero)
                    try? FileManager.default.removeItem(at: temp)
                    try await write(audio, preset: AVAssetExportPresetAppleM4A, type: .m4a, to: temp)
                    let asset = AVURLAsset(url: temp)
                    converted = asset
                    guard let decoded = try await asset.loadTracks(withMediaType: .audio).first else { continue }
                    sound = decoded
                }
                let result = AVMutableComposition()
                guard let picture = result.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid),
                      let lane = result.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid) else { continue }
                try picture.insertTimeRange(full, of: video, at: .zero)
                picture.preferredTransform = transform
                let range = try await sound.load(.timeRange)
                let skip = max(CMTime.zero, CMTime.zero - start)
                start = max(start, .zero)
                let length = min(range.duration - skip, duration - start)
                guard length > .zero else { continue }
                try lane.insertTimeRange(CMTimeRange(start: range.start + skip, duration: length), of: sound, at: start)
                try await write(result, preset: force ? AVAssetExportPresetHighestQuality : AVAssetExportPresetPassthrough, type: .mov, to: out)
                withExtendedLifetime(converted) {}
                let check = AVURLAsset(url: out)
                guard try await !check.loadTracks(withMediaType: .audio).isEmpty,
                      try await !check.loadTracks(withMediaType: .video).isEmpty,
                      abs(try await check.load(.duration).seconds - duration.seconds) < 0.1 else {
                    throw APIError(code: "audio", message: "Неполная копия ролика")
                }
                Log.add("MOV: совместимая аудиодорожка готова")
                return out
            } catch {
                Log.add("MOV: \(error.localizedDescription)")
                try? FileManager.default.removeItem(at: out)
            }
        }
        throw APIError(code: "audio", message: "Не удалось преобразовать звук в \(url.lastPathComponent). Оригинал сохранён.")
    }

    private static func write(_ asset: AVAsset, preset: String, type: AVFileType, to output: URL) async throws {
        guard let session = AVAssetExportSession(asset: asset, presetName: preset) else {
            throw APIError(code: "audio", message: "Этот формат не поддерживается")
        }
        session.outputURL = output
        session.outputFileType = type
        await session.export()
        guard session.status == .completed else {
            throw session.error ?? APIError(code: "audio", message: "Не удалось сохранить звук")
        }
    }
}
