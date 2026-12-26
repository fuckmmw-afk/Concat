import AVFoundation
import CoreImage
import Vision

enum Isolation {
    static func photo(_ source: URL, to output: URL) throws {
        guard let image = CIImage(contentsOf: source, options: [.applyOrientationProperty: true]) else {
            throw APIError(code: "image", message: "Не удалось открыть фото")
        }
        let handler = VNImageRequestHandler(ciImage: image, options: [:])
        let request = VNGenerateForegroundInstanceMaskRequest()
        try handler.perform([request])
        guard let mask = request.results?.first, !mask.allInstances.isEmpty else {
            throw APIError(code: "empty", message: "На фото не найден объект переднего плана")
        }
        let buffer = try mask.generateMaskedImage(ofInstances: mask.allInstances, from: handler, croppedToInstancesExtent: false)
        try CIContext().writePNGRepresentation(of: CIImage(cvPixelBuffer: buffer), to: output,
                                              format: .RGBA8, colorSpace: CGColorSpaceCreateDeviceRGB())
    }

    // Render a temporary green screen. The editor keys it before grading,
    // so the normal preview and export pipelines composite it identically.
    static func movie(_ source: URL, to output: URL, progress: @escaping @MainActor (Double) -> Void) async throws -> JSON {
        let asset = AVURLAsset(url: source)
        guard let session = AVAssetExportSession(asset: asset, presetName: AVAssetExportPresetHighestQuality) else {
            throw APIError(code: "video", message: "Не удалось подготовить видео")
        }
        let context = CIContext(options: [.cacheIntermediates: false])
        session.videoComposition = AVVideoComposition(asset: asset, applyingCIFiltersWithHandler: { frame in
            autoreleasepool {
                do {
                    let input = frame.sourceImage
                    let person = VNGeneratePersonSegmentationRequest()
                    person.qualityLevel = .balanced
                    person.outputPixelFormat = kCVPixelFormatType_OneComponent8
                    try VNImageRequestHandler(ciImage: input, options: [:]).perform([person])
                    guard let buffer = person.results?.first?.pixelBuffer else {
                        throw APIError(code: "mask", message: "Не удалось выделить людей")
                    }
                    let mask = CIImage(cvPixelBuffer: buffer)
                    let scaled = mask.transformed(by: CGAffineTransform(scaleX: input.extent.width / mask.extent.width,
                                                                        y: input.extent.height / mask.extent.height))
                    let green = CIImage(color: CIColor(red: 0, green: 1, blue: 0)).cropped(to: input.extent)
                    let result = input.applyingFilter("CIBlendWithMask", parameters: [kCIInputMaskImageKey: scaled,
                                                                                     kCIInputBackgroundImageKey: green])
                    frame.finish(with: result, context: context)
                } catch { frame.finish(with: error) }
            }
        })
        session.outputURL = output
        session.outputFileType = .mov
        let monitor = Task {
            while !Task.isCancelled {
                await progress(Double(session.progress))
                try? await Task.sleep(nanoseconds: 350_000_000)
            }
        }
        defer { monitor.cancel() }
        await withTaskCancellationHandler(operation: { await session.export() }, onCancel: { session.cancelExport() })
        try Task.checkCancellation()
        guard session.status == .completed else {
            throw session.error ?? APIError(code: "export", message: "Обработка видео прервалась")
        }
        let result = AVURLAsset(url: output)
        let tracks = try await result.loadTracks(withMediaType: .video)
        let audio = try await result.loadTracks(withMediaType: .audio)
        let duration = try await result.load(.duration)
        guard let track = tracks.first else { throw APIError(code: "video", message: "Нет видеодорожки") }
        let size = try await track.load(.naturalSize)
        let rate = try await track.load(.nominalFrameRate)
        return ["kind": "video", "duration": duration.seconds, "hasAudio": !audio.isEmpty,
                "width": Int(size.width), "height": Int(size.height), "frameRate": Double(rate)]
    }
}
