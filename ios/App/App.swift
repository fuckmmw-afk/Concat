import CoreText
import SwiftUI

@main
struct SkleykaApp: App {
    init() {
        // The engine's own faces, for the buttons that offer them.
        let fonts = Bundle.main.urls(forResourcesWithExtension: "ttf", subdirectory: nil) ?? []
        fonts.forEach { CTFontManagerRegisterFontsForURL($0 as CFURL, .process, nil) }
        Sound.session()
        Task { @MainActor in Cards.shared.load() }
        _ = Core.shared
        Log.add("запуск, iOS \(UIDevice.current.systemVersion)")
        #if targetEnvironment(simulator)
        Demo.prepare()
        #endif
    }

    var body: some Scene {
        WindowGroup { Root().preferredColorScheme(.dark).tint(.white) }
    }
}

struct Root: View {
    struct Opened: Equatable {
        let path: String
        let files: [URL]
    }
    @State private var opened: Opened?

    var body: some View {
        ZStack {
            if let opened {
                EditorScreen(path: opened.path, picked: opened.files) { withAnimation(.snappy) { self.opened = nil } }
                    .id(opened.path)
                    .transition(.move(edge: .bottom))
            } else {
                HomeScreen { path, files in withAnimation(.snappy) { opened = Opened(path: path, files: files) } }
            }
        }
        .background(Theme.back.ignoresSafeArea())
        #if targetEnvironment(simulator)
        .task { await Demo.run { opened = Opened(path: $0, files: $1) } }
        #endif
    }
}
