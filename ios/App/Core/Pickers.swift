import PhotosUI
import SwiftUI
import UniformTypeIdentifiers

/// The photo library's picker. Files come as copies in the order tapped.
struct LibraryPicker: UIViewControllerRepresentable {
    var limit = 0
    var filter: PHPickerFilter = .any(of: [.videos, .images])
    let done: ([URL]) -> Void
    var loading: (Bool) -> Void = { _ in }

    func makeUIViewController(context: Context) -> PHPickerViewController {
        var configuration = PHPickerConfiguration(photoLibrary: .shared())
        configuration.selectionLimit = limit
        configuration.filter = filter
        configuration.selection = .ordered
        // As shot: no re-encode of an HEVC clip on the way in.
        configuration.preferredAssetRepresentationMode = .current
        let picker = PHPickerViewController(configuration: configuration)
        picker.delegate = context.coordinator
        return picker
    }

    func updateUIViewController(_ controller: PHPickerViewController, context: Context) {}
    func makeCoordinator() -> Coordinator { Coordinator(self) }

    final class Coordinator: NSObject, PHPickerViewControllerDelegate {
        let owner: LibraryPicker
        init(_ owner: LibraryPicker) { self.owner = owner }

        func picker(_ picker: PHPickerViewController, didFinishPicking results: [PHPickerResult]) {
            guard !results.isEmpty else { return owner.done([]) }
            owner.loading(true)
            Task { @MainActor in
                var files: [URL] = []
                for result in results {
                    if let file = await Self.copy(result.itemProvider) { files.append(file) }
                }
                owner.loading(false)
                owner.done(files)
            }
        }

        static func copy(_ provider: NSItemProvider) async -> URL? {
            let movie = provider.registeredTypeIdentifiers.first { UTType($0)?.conforms(to: .movie) == true }
            let image = provider.registeredTypeIdentifiers.first { UTType($0)?.conforms(to: .image) == true }
            guard let type = movie ?? image else { return nil }
            let file: URL? = await withCheckedContinuation { next in
                provider.loadFileRepresentation(forTypeIdentifier: type) { url, error in
                    guard let url else {
                        Log.add("фото не отдали файл: \(error?.localizedDescription ?? "?")")
                        return next.resume(returning: nil)
                    }
                    // The file is gone once this returns: moved out first.
                    let folder = Files.made(Files.caches.appendingPathComponent("in/\(UUID().uuidString)"))
                    let target = folder.appendingPathComponent(url.lastPathComponent)
                    do {
                        try FileManager.default.copyItem(at: url, to: target)
                        next.resume(returning: target)
                    } catch {
                        Log.add("файл не скопировался: \(error.localizedDescription)")
                        next.resume(returning: nil)
                    }
                }
            }
            guard let file, movie == nil else { return file }
            return Pictures.plain(file)
        }
    }
}

enum Pictures {
    /// A photo as the engine reads it: HEIC, and anything lying on its side,
    /// drawn upright into a JPEG, at 4K at most.
    static func plain(_ file: URL) -> URL {
        let ext = file.pathExtension.lowercased()
        guard let image = UIImage(contentsOfFile: file.path) else { return file }
        let simple = ["jpg", "jpeg", "png"].contains(ext) && image.imageOrientation == .up
        let longest = max(image.size.width, image.size.height) * image.scale
        if simple && longest <= 4096 { return file }
        let scale = min(1, 4096 / max(1, longest))
        let size = CGSize(width: image.size.width * image.scale * scale, height: image.size.height * image.scale * scale)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = ext != "png"
        let renderer = UIGraphicsImageRenderer(size: size, format: format)
        let target = file.deletingPathExtension().appendingPathExtension(ext == "png" ? "small.png" : "jpg")
        let draw: (UIGraphicsImageRendererContext) -> Void = { _ in image.draw(in: CGRect(origin: .zero, size: size)) }
        let data = ext == "png" ? renderer.pngData(actions: draw) : renderer.jpegData(withCompressionQuality: 0.93, actions: draw)
        do { try data.write(to: target) } catch { return file }
        return target
    }

    /// An emoji as a picture of its own.
    static func sticker(_ emoji: String) -> URL? {
        let side: CGFloat = 640
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let data = UIGraphicsImageRenderer(size: CGSize(width: side, height: side), format: format).pngData { _ in
            let text = emoji as NSString
            let font: [NSAttributedString.Key: Any] = [.font: UIFont.systemFont(ofSize: 520)]
            let size = text.size(withAttributes: font)
            text.draw(at: CGPoint(x: (side - size.width) / 2, y: (side - size.height) / 2), withAttributes: font)
        }
        let folder = Files.made(Files.caches.appendingPathComponent("in/\(UUID().uuidString)"))
        let file = folder.appendingPathComponent("Стикер.png")
        do { try data.write(to: file) } catch { return nil }
        return file
    }
}

/// The Files app's picker, giving copies.
struct FilePicker: UIViewControllerRepresentable {
    let types: [UTType]
    let done: ([URL]) -> Void

    func makeUIViewController(context: Context) -> UIDocumentPickerViewController {
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: types, asCopy: true)
        picker.delegate = context.coordinator
        return picker
    }

    func updateUIViewController(_ controller: UIDocumentPickerViewController, context: Context) {}
    func makeCoordinator() -> Coordinator { Coordinator(self) }

    final class Coordinator: NSObject, UIDocumentPickerDelegate {
        let owner: FilePicker
        init(_ owner: FilePicker) { self.owner = owner }
        func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) { owner.done(urls) }
        func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) { owner.done([]) }
    }
}

struct ShareSheet: UIViewControllerRepresentable {
    let items: [Any]
    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: items, applicationActivities: nil)
    }
    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}
