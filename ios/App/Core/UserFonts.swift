import CoreText
import CryptoKit
import Foundation

struct UserFont: Identifiable {
    let url: URL
    let family: String
    let face: String
    let weight: Int
    let italic: Bool
    var id: String { url.lastPathComponent }
    static var folder: URL { Files.made(Files.documents.appendingPathComponent("UserFonts")) }

    init?(_ file: URL) {
        guard let descriptors = CTFontManagerCreateFontDescriptorsFromURL(file as CFURL) as? [CTFontDescriptor],
              let descriptor = descriptors.first else { return nil }
        url = file
        let font = CTFontCreateWithFontDescriptor(descriptor, 18, nil)
        family = CTFontCopyFamilyName(font) as String
        face = CTFontCopyPostScriptName(font) as String
        let traits = CTFontGetSymbolicTraits(font)
        weight = traits.contains(.traitBold) ? 700 : 400
        italic = traits.contains(.traitItalic)
        CTFontManagerRegisterFontsForURL(file as CFURL, .process, nil)
    }

    static func all() -> [UserFont] {
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        return files.compactMap(UserFont.init).sorted { $0.face < $1.face }
    }

    static func load(_ file: URL) throws -> UserFont {
        let access = file.startAccessingSecurityScopedResource()
        defer { if access { file.stopAccessingSecurityScopedResource() } }
        let data = try Data(contentsOf: file, options: .mappedIfSafe)
        let hash = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        let dest = folder.appendingPathComponent(hash).appendingPathExtension(file.pathExtension.lowercased())
        try data.write(to: dest, options: .atomic)
        guard let result = UserFont(dest) else {
            try? FileManager.default.removeItem(at: dest)
            throw APIError(code: "font", message: "Не удалось прочитать шрифт. Выбери файл TTF или OTF.")
        }
        return result
    }
}
