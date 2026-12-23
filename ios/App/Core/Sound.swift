import AVFoundation
import SwiftUI

/// Sound made on the phone: taken out of a video, recorded, read aloud.
enum Sound {
    static func session(recording: Bool = false) {
        let session = AVAudioSession.sharedInstance()
        do {
            if recording {
                try session.setCategory(.playAndRecord, mode: .default, options: [.defaultToSpeaker, .allowBluetoothA2DP])
            } else {
                try session.setCategory(.playback, mode: .moviePlayback)
            }
            try session.setActive(true)
        } catch {
            Log.add("звук: \(error.localizedDescription)")
        }
    }

    static func extract(from video: URL, to output: URL) async throws {
        let asset = AVURLAsset(url: video)
        guard try await !asset.loadTracks(withMediaType: .audio).isEmpty,
              let export = AVAssetExportSession(asset: asset, presetName: AVAssetExportPresetAppleM4A) else {
            throw APIError(code: "failed", message: "В этом видео нет звука")
        }
        export.outputURL = output
        export.outputFileType = .m4a
        await export.export()
        if export.status != .completed {
            throw export.error ?? APIError(code: "failed", message: "Звук не достался")
        }
    }

    static var voices: [AVSpeechSynthesisVoice] {
        AVSpeechSynthesisVoice.speechVoices()
            .filter { $0.language.hasPrefix("ru") }
            .sorted { $0.quality.rawValue > $1.quality.rawValue }
    }
}

/// Reads a text aloud into a file, with the voices the phone has.
final class Reader {
    private let synthesizer = AVSpeechSynthesizer()

    func read(_ text: String, voice: AVSpeechSynthesisVoice?, rate: Float, to output: URL) async throws {
        let utterance = AVSpeechUtterance(string: text)
        utterance.voice = voice ?? AVSpeechSynthesisVoice(language: "ru-RU")
        utterance.rate = AVSpeechUtteranceDefaultSpeechRate * rate
        var file: AVAudioFile?
        var finished = false
        try await withCheckedThrowingContinuation { (next: CheckedContinuation<Void, Error>) in
            synthesizer.write(utterance) { buffer in
                guard !finished, let buffer = buffer as? AVAudioPCMBuffer else { return }
                if buffer.frameLength == 0 {
                    finished = true
                    if file == nil {
                        next.resume(throwing: APIError(code: "failed", message: "Голос ничего не сказал"))
                    } else {
                        file = nil
                        next.resume()
                    }
                    return
                }
                do {
                    if file == nil {
                        file = try AVAudioFile(forWriting: output, settings: buffer.format.settings,
                                               commonFormat: buffer.format.commonFormat, interleaved: buffer.format.isInterleaved)
                    }
                    try file?.write(from: buffer)
                } catch {
                    finished = true
                    next.resume(throwing: error)
                }
            }
        }
    }
}

@MainActor
final class Recorder: ObservableObject {
    @Published var recording = false
    @Published var seconds = 0.0
    @Published var level = 0.0
    private var recorder: AVAudioRecorder?
    private var timer: Timer?

    func start() async -> Bool {
        guard await AVAudioApplication.requestRecordPermission() else { return false }
        Sound.session(recording: true)
        let url = Files.exports.appendingPathComponent("Голос-\(UUID().uuidString.prefix(4)).m4a")
        let settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 48_000, AVNumberOfChannelsKey: 1,
            AVEncoderBitRateKey: 160_000,
        ]
        guard let recorder = try? AVAudioRecorder(url: url, settings: settings) else { return false }
        recorder.isMeteringEnabled = true
        guard recorder.record() else { return false }
        self.recorder = recorder
        recording = true
        timer = Timer.scheduledTimer(withTimeInterval: 0.05, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, let recorder = self.recorder else { return }
                recorder.updateMeters()
                self.seconds = recorder.currentTime
                self.level = pow(10, Double(recorder.averagePower(forChannel: 0)) / 30)
            }
        }
        return true
    }

    func stop() -> URL? {
        timer?.invalidate()
        timer = nil
        let url = recorder?.url
        recorder?.stop()
        recorder = nil
        recording = false
        seconds = 0
        Sound.session()
        return url
    }
}
