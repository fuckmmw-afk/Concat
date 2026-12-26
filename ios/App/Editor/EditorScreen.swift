import SwiftUI

struct EditorScreen: View {
    let path: String
    let picked: [URL]
    let close: () -> Void

    @StateObject private var model: EditorModel
    @Environment(\.scenePhase) private var phase
    @State private var sheet: Sheet?
    @State private var exporting = false
    @State private var leaving = false
    @State private var typing = false
    @State private var cut: String?
    @State private var loadingFiles = false
    /// How much of the screen above the home bar the keyboard covers.
    @State private var keyboard: CGFloat = 0

    enum Sheet: Identifiable {
        case add, overlay, replace, soundOfVideo, soundFile, subtitles, crop
        var id: Self { self }
    }

    init(path: String, picked: [URL], close: @escaping () -> Void) {
        self.path = path
        self.picked = picked
        self.close = close
        _model = StateObject(wrappedValue: EditorModel(path: path))
    }

    var body: some View {
        VStack(spacing: 0) {
            topBar
            stage
            Transport(model: model, playhead: model.playhead)
            bottom.frame(height: bottomHeight)
        }
        .background(Theme.back.ignoresSafeArea())
        .overlay { if let busy = model.busy ?? (loadingFiles ? "Беру файлы из Фото" : nil) { BusyView(title: busy, progress: model.progress, cancel: model.cancelBusy) } }
        .overlay(alignment: .top) { toast }
        .ignoresSafeArea(.keyboard)
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillChangeFrameNotification)) { note in
            guard let end = note.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? CGRect else { return }
            let window = UIApplication.shared.connectedScenes.compactMap { ($0 as? UIWindowScene)?.keyWindow }.first
            let covered = (window?.bounds.height ?? end.maxY) - end.minY - (window?.safeAreaInsets.bottom ?? 0)
            withAnimation(.easeOut(duration: 0.25)) { keyboard = max(0, covered) }
        }
        .task {
            #if targetEnvironment(simulator)
            Demo.model = model
            Demo.export = { exporting = $0 }
            Demo.leave = { leave() }
            #endif
            await model.open(adding: picked)
        }
        .onChange(of: phase) { _, now in if now == .background { model.sleep() } }
        .onChange(of: model.selected) { _, now in selectionChanged(now) }
        .sheet(item: $sheet) { sheet in content(sheet) }
        .fullScreenCover(isPresented: $exporting) { ExportScreen(model: model) { exporting = false } }
        .statusBarHidden(false)
    }

    /// The text panel stands on the keyboard: its title and its field show.
    private var bottomHeight: CGFloat {
        model.panel == .text && keyboard > 0 ? max(312, keyboard + 132) : 312
    }

    // MARK: top

    private var topBar: some View {
        HStack(spacing: 10) {
            Button { leave() } label: {
                Image(systemName: "chevron.left").font(.system(size: 17, weight: .semibold)).frame(width: 40, height: 40)
            }
            .accessibilityLabel("К проектам")
            Spacer()
            Button { model.selected = nil; model.panel = .format } label: {
                Text(Formats.name(model.view.width, model.view.height))
                    .font(.subheadline.weight(.medium)).monospacedDigit()
                    .padding(.horizontal, 12).frame(height: 34)
                    .background(Theme.raised, in: Capsule())
            }
            .accessibilityLabel("Формат кадра")
            Button { model.pause(); exporting = true } label: {
                Text("Экспорт").font(.subheadline.weight(.semibold))
                    .padding(.horizontal, 16).frame(height: 34)
                    .foregroundStyle(.black).background(Theme.accent, in: Capsule())
            }
            .disabled(model.view.clips.isEmpty)
            .opacity(model.view.clips.isEmpty ? 0.4 : 1)
        }
        .buttonStyle(.plain)
        .foregroundStyle(.white)
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
    }

    private func leave() {
        guard !leaving else { return }
        leaving = true
        Task {
            await model.close()
            close()
        }
    }

    // MARK: the picture

    private var stage: some View {
        ZStack {
            if model.ready {
                PreviewStage(model: model, playhead: model.playhead) { typing = true; model.panel = .text }
                if model.view.clips.isEmpty && model.busy == nil {
                    Button { sheet = .add } label: {
                        VStack(spacing: 10) {
                            Image(systemName: "plus.circle.fill").font(.system(size: 44))
                            Text("Добавить видео или фото").font(.headline)
                        }
                    }
                    .buttonStyle(.plain)
                }
            } else if model.message == nil {
                ProgressView()
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(.horizontal, 8)
        .clipped()
    }

    @ViewBuilder private var toast: some View {
        if let text = model.message {
            Text(text)
                .font(.subheadline)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 18).padding(.vertical, 12)
                .background(Color(white: 0.2), in: RoundedRectangle(cornerRadius: 18))
                .padding(.horizontal, 24).padding(.top, 60)
                .onTapGesture { model.message = nil }
                .task(id: text) {
                    try? await Task.sleep(nanoseconds: 3_800_000_000)
                    if !Task.isCancelled { model.message = nil }
                }
                .transition(.move(edge: .top).combined(with: .opacity))
        }
    }

    // MARK: bottom

    @ViewBuilder private var bottom: some View {
        if let panel = model.panel {
            PanelView(model: model, panel: panel, cut: cut, typing: $typing, keyboard: keyboard > 0) { sheet = $0 }
        } else {
            VStack(spacing: 0) {
                TimelineView(model: model, onAdd: { sheet = .add }, onCut: { clip in
                    model.pause()
                    cut = clip.id
                    model.panel = .transitions
                })
                Toolbar(model: model) { sheet = $0 }
            }
        }
    }

    /// A panel about a clip goes when its clip does.
    private func selectionChanged(_ now: String?) {
        guard let panel = model.panel else { return }
        let clip = model.clip
        switch panel {
        case .speed, .volume, .animation, .opacity, .mask, .voice, .noise, .cutout:
            if clip == nil { model.panel = nil }
        case .text:
            if let clip, clip.kind != .text { model.panel = nil }
        default: break
        }
    }

    @ViewBuilder private func content(_ sheet: Sheet) -> some View {
        switch sheet {
        case .add: library { model.addPictures($0) }
        case .overlay: library { model.addOverlays($0) }
        case .replace: library(limit: 1) { if let file = $0.first { model.replace(with: file) } }
        case .soundOfVideo:
            LibraryPicker(limit: 1, filter: .videos, done: { files in
                self.sheet = nil
                if let file = files.first { model.panel = nil; model.addSound(ofVideo: file) }
            }, loading: { loadingFiles = $0; if $0 { self.sheet = nil } }).ignoresSafeArea()
        case .soundFile:
            FilePicker(types: [.audio]) { files in
                self.sheet = nil
                if let file = files.first { model.panel = nil; model.addSound(file) }
            }.ignoresSafeArea()
        case .subtitles:
            FilePicker(types: [.init(filenameExtension: "srt") ?? .plainText, .plainText]) { files in
                self.sheet = nil
                if let file = files.first { model.panel = nil; model.importSubtitles(file) }
            }.ignoresSafeArea()
        case .crop: CropScreen(model: model)
        }
    }

    private func library(limit: Int = 0, _ take: @escaping ([URL]) -> Void) -> some View {
        LibraryPicker(limit: limit, done: { files in
            sheet = nil
            if !files.isEmpty { take(files) }
        }, loading: { loadingFiles = $0; if $0 { sheet = nil } })
        .ignoresSafeArea()
    }
}

struct BusyView: View {
    let title: String
    let progress: Double?
    let cancel: () -> Void

    var body: some View {
        ZStack {
            Color.black.opacity(0.45).ignoresSafeArea()
            VStack(spacing: 14) {
                if let progress, progress > 0 {
                    ProgressView(value: min(1, progress)).tint(Theme.accent).frame(width: 170)
                    Text("\(title) · \(Int(progress * 100))%").monospacedDigit()
                } else {
                    ProgressView()
                    Text(title)
                }
                if progress != nil {
                    Button("Отменить", action: cancel).font(.footnote).tint(Theme.dim)
                }
            }
            .font(.subheadline)
            .padding(26)
            .background(Color(white: 0.14), in: RoundedRectangle(cornerRadius: 22))
        }
    }
}

/// Play, the time, and a step back or forward.
struct Transport: View {
    @ObservedObject var model: EditorModel
    @ObservedObject var playhead: Playhead

    var body: some View {
        ZStack {
            HStack {
                Text(Clock.short(playhead.time)).foregroundStyle(.white)
                    + Text(" / " + Clock.short(model.view.duration)).foregroundStyle(Theme.dim)
                Spacer()
                Button(action: model.undo) { Image(systemName: "arrow.uturn.backward").frame(width: 40, height: 40) }
                    .disabled(!model.view.canUndo).opacity(model.view.canUndo ? 1 : 0.3)
                    .accessibilityLabel("Отменить")
                Button(action: model.redo) { Image(systemName: "arrow.uturn.forward").frame(width: 40, height: 40) }
                    .disabled(!model.view.canRedo).opacity(model.view.canRedo ? 1 : 0.3)
                    .accessibilityLabel("Повторить")
            }
            Button(action: model.togglePlay) {
                Image(systemName: playhead.playing ? "pause.fill" : "play.fill")
                    .font(.system(size: 22)).frame(width: 60, height: 44)
            }
            .accessibilityLabel(playhead.playing ? "Пауза" : "Играть")
        }
        .font(.system(size: 14, weight: .medium)).monospacedDigit()
        .buttonStyle(.plain)
        .padding(.horizontal, 16)
        .frame(height: 46)
    }
}

struct Tool: Identifiable {
    let title: String
    let icon: String
    let act: () -> Void
    var id: String { title }
}

/// What can be done now: with the whole video, or with the clip selected.
struct Toolbar: View {
    @ObservedObject var model: EditorModel
    let open: (EditorScreen.Sheet) -> Void

    var body: some View {
        HStack(spacing: 0) {
            if model.clip != nil {
                Button { Haptic.tick(); model.selected = nil } label: {
                    Image(systemName: "chevron.down").font(.system(size: 15, weight: .semibold))
                        .frame(width: 34, height: 48)
                        .background(Theme.raised, in: RoundedRectangle(cornerRadius: 10))
                }
                .buttonStyle(.plain)
                .padding(.leading, 10)
                .accessibilityLabel("Снять выделение")
            }
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 0) {
                    ForEach(tools) { tool in
                        Button { Haptic.tick(); tool.act() } label: {
                            VStack(spacing: 6) {
                                Image(systemName: tool.icon).font(.system(size: 19)).frame(height: 22)
                                Text(tool.title).font(.system(size: 10.5)).lineLimit(1).fixedSize()
                            }
                            .frame(minWidth: 62)
                            .padding(.horizontal, 4)
                            .frame(height: 60)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 6)
            }
            .id(model.clip.map { "\($0.kind)" } ?? "none")
        }
        .frame(height: 64)
        .background(Theme.panel)
    }

    private func panel(_ panel: Panel) -> () -> Void { { model.panel = panel } }

    private var tools: [Tool] {
        guard let clip = model.clip else {
            return [
                Tool(title: "Изменить", icon: "scissors") {
                    if let clip = model.target { model.selected = clip.id } else { open(.add) }
                },
                Tool(title: "Звук", icon: "music.note", act: panel(.sound)),
                Tool(title: "Текст", icon: "textformat", act: model.addText),
                Tool(title: "Субтитры", icon: "captions.bubble", act: panel(.captions)),
                Tool(title: "Наложение", icon: "square.on.square") { open(.overlay) },
                Tool(title: "Стикеры", icon: "face.smiling", act: panel(.stickers)),
                Tool(title: "Эффекты", icon: "sparkles", act: panel(.effects)),
                Tool(title: "Фильтры", icon: "camera.filters", act: panel(.filters)),
                Tool(title: "Формат", icon: "aspectratio", act: panel(.format)),
                Tool(title: "Фон", icon: "rectangle.inset.filled", act: panel(.background)),
            ]
        }
        let split = Tool(title: "Разделить", icon: "square.split.2x1", act: model.splitAtPlayhead)
        let remove = Tool(title: "Удалить", icon: "trash", act: model.deleteSelected)
        let copy = Tool(title: "Копия", icon: "plus.square.on.square", act: model.duplicate)
        let volume = Tool(title: "Громкость", icon: "speaker.wave.2", act: panel(.volume))
        let noise = Tool(title: "Шумоподавление", icon: "waveform.badge.minus", act: panel(.noise))
        let speed = Tool(title: "Скорость", icon: "speedometer", act: panel(.speed))
        let animation = Tool(title: "Анимация", icon: "wand.and.rays", act: panel(.animation))
        let opacity = Tool(title: "Прозрачность", icon: "circle.lefthalf.filled", act: panel(.opacity))
        switch clip.kind {
        case .text:
            return [Tool(title: "Стиль", icon: "textformat", act: panel(.text)), Tool(title: "Эффекты", icon: "sparkles", act: panel(.effects)), split, remove, animation, copy, opacity]
        case .shape:
            return [split, remove, animation, copy, opacity]
        case .audio, .soundLayer:
            return [split, volume, noise, remove, speed, Tool(title: "Эффекты", icon: "waveform", act: panel(.voice)), copy]
        case .layer:
            return [Tool(title: "Настроить", icon: "slider.horizontal.3", act: panel(.effects)), split, remove, copy]
        default: break
        }
        var tools = [split]
        let video = clip.kind == .video
        if video { tools += [speed, volume, noise] }
        if video || clip.kind == .image {
            tools.append(Tool(title: "Удалить фон", icon: "person.crop.rectangle", act: panel(.cutout)))
        }
        tools += [
            remove, animation,
            Tool(title: "Фильтры", icon: "camera.filters", act: panel(.filters)),
            Tool(title: "Эффекты", icon: "sparkles", act: panel(.effects)),
            Tool(title: "Коррекция", icon: "slider.horizontal.3", act: panel(.adjust)),
            Tool(title: "Обрезка", icon: "crop") { open(.crop) },
            Tool(title: "Повернуть", icon: "rotate.right", act: model.turn),
            Tool(title: "Отразить", icon: "arrow.left.and.right.righttriangle.left.righttriangle.right", act: model.flip),
            copy,
            Tool(title: "Заменить", icon: "arrow.triangle.2.circlepath") { open(.replace) },
            Tool(title: clip.trackId == model.view.mainTrack ? "В наложение" : "На дорожку", icon: "square.2.layers.3d", act: model.toggleOverlay),
            Tool(title: "Маска", icon: "theatermasks", act: panel(.mask)),
            opacity,
        ]
        if video {
            tools += [
                Tool(title: "Стоп-кадр", icon: "snowflake", act: model.freeze),
                Tool(title: "Реверс", icon: "backward", act: model.reverse),
                Tool(title: "Отделить звук", icon: "waveform.badge.minus", act: model.detachSound),
                Tool(title: "Голос", icon: "mic", act: panel(.voice)),
            ]
        }
        if clip.placement != Placement() {
            tools.append(Tool(title: "Сбросить", icon: "arrow.counterclockwise", act: model.resetPlacement))
        }
        return tools
    }
}

enum Formats {
    static let all: [(name: String, about: String, width: Double, height: Double)] = [
        ("9:16", "TikTok, Reels", 9, 16), ("16:9", "YouTube", 16, 9), ("1:1", "Квадрат", 1, 1),
        ("4:5", "Пост", 4, 5), ("3:4", "Фото", 3, 4), ("4:3", "Экран", 4, 3), ("21:9", "Кино", 21, 9),
    ]

    static func name(_ width: Int, _ height: Int) -> String {
        let ratio = Double(width) / Double(height)
        return all.first { abs($0.width / $0.height - ratio) < 0.015 }?.name ?? (ratio > 1 ? "Как видео" : "Как видео")
    }

    /// The frame of that shape with the short side as it is now.
    static func size(_ width: Double, _ height: Double, short: Int) -> (Int, Int) {
        let scale = Double(short) / min(width, height)
        func even(_ value: Double) -> Int { Int((value * scale / 2).rounded()) * 2 }
        return (even(width), even(height))
    }
}
