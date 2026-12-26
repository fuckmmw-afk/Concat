import Photos
import SwiftUI

struct ExportScreen: View {
    @ObservedObject var model: EditorModel
    let close: () -> Void
    @ObservedObject private var prefs = Prefs.shared
    @Environment(\.scenePhase) private var phase

    enum Step {
        case choose
        case running(String, Double)
        case done(URL, saved: Bool, note: String?)
        case failed(String)
    }
    @State private var step = Step.choose
    @State private var job: Job?
    @State private var cover: UIImage?
    @State private var sharing = false

    private let sides = [(720, "720p"), (1080, "1080p"), (1440, "2K"), (2160, "4K")]
    private let qualities: [(name: String, about: String, crf: Int, preset: String)] = [
        ("Лёгкое", "Быстро, маленький файл", 24, "veryfast"), ("Обычное", "Для соцсетей", 20, "medium"), ("Высокое", "Чище, файл больше", 17, "slow"),
    ]

    private var running: Bool { if case .running = step { return true } else { return false } }

    var body: some View {
        VStack(spacing: 22) {
            HStack {
                Button(action: close) { Image(systemName: "xmark").font(.system(size: 17, weight: .semibold)).frame(width: 44, height: 44) }
                    .disabled(running).opacity(running ? 0 : 1).accessibilityLabel("Закрыть")
                Spacer()
            }
            .overlay { Text("Экспорт").font(.headline) }
            ZStack {
                if let cover {
                    Image(uiImage: cover).resizable().scaledToFit().clipShape(RoundedRectangle(cornerRadius: 16))
                        .overlay { if case .running(_, let share) = step { veil(share) } }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            controls
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 20).padding(.bottom, 16)
        .background(Theme.back.ignoresSafeArea())
        .foregroundStyle(.white)
        .task { await drawCover() }
        .sheet(isPresented: $sharing) { if case .done(let file, _, _) = step { ShareSheet(items: [file]) } }
        .onChange(of: phase) { _, now in
            // The GPU is the screen's: a render cannot go on without it.
            if now == .background, running { job?.cancel("export.cancel") }
        }
    }

    private func veil(_ share: Double) -> some View {
        GeometryReader { room in
            Color.black.opacity(0.62).frame(height: room.size.height * (1 - share)).frame(maxHeight: .infinity, alignment: .top)
        }
        .clipShape(RoundedRectangle(cornerRadius: 16))
        .animation(.linear(duration: 0.3), value: share)
    }

    @ViewBuilder private var controls: some View {
        switch step {
        case .choose:
            VStack(spacing: 16) {
                choice("Разрешение") { ForEach(sides, id: \.0) { side in Chip(title: side.1, on: prefs.exportSide == side.0) { prefs.exportSide = side.0 } } }
                choice("Кадров в секунду") {
                    Chip(title: "Как есть", on: prefs.exportRate == 0) { prefs.exportRate = 0 }
                    ForEach([24, 30, 60], id: \.self) { rate in Chip(title: "\(rate)", on: prefs.exportRate == rate) { prefs.exportRate = rate } }
                }
                choice("Качество") {
                    ForEach(qualities.indices, id: \.self) { index in Chip(title: qualities[index].name, on: prefs.exportQuality == index) { prefs.exportQuality = index } }
                }
                Text("\(qualities[min(2, prefs.exportQuality)].about) · примерно \(Files.megabytes(estimate))").font(.footnote).foregroundStyle(Theme.dim)
                big("Экспортировать") { start() }
            }
        case .running(let stage, let share):
            VStack(spacing: 14) {
                Text("\(Int(share * 100))%").font(.system(size: 44, weight: .bold)).monospacedDigit()
                Text(stage).foregroundStyle(Theme.dim)
                Text("Не сворачивай приложение: в фоне айфон не даёт рисовать кадры").font(.footnote).foregroundStyle(Theme.dim).multilineTextAlignment(.center)
                Button("Отменить") { job?.cancel("export.cancel") }.padding(12)
            }
        case .done(_, let saved, let note):
            VStack(spacing: 14) {
                Label(saved ? "Сохранено в Фото" : "Видео готово", systemImage: "checkmark.circle.fill").font(.title3.weight(.semibold))
                if let note { Text(note).font(.footnote).foregroundStyle(Theme.dim).multilineTextAlignment(.center) }
                big("Поделиться") { sharing = true }
                Button("Готово", action: close).padding(10)
            }
        case .failed(let why):
            VStack(spacing: 14) {
                Label("Не получилось", systemImage: "exclamationmark.triangle.fill").font(.title3.weight(.semibold))
                Text(why).font(.footnote).foregroundStyle(Theme.dim).multilineTextAlignment(.center)
                big("Ещё раз") { step = .choose }
            }
        }
    }

    private func choice(_ title: String, @ViewBuilder _ chips: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).font(.footnote).foregroundStyle(Theme.dim)
            HStack(spacing: 8) { chips(); Spacer(minLength: 0) }
        }
    }

    private func big(_ title: String, _ tap: @escaping () -> Void) -> some View {
        Button(action: tap) {
            Text(title).font(.headline).frame(maxWidth: .infinity).frame(height: 54)
                .foregroundStyle(.black).background(Theme.accent, in: RoundedRectangle(cornerRadius: 16))
        }
    }

    private var size: (Int, Int) { Formats.size(Double(model.view.width), Double(model.view.height), short: prefs.exportSide) }

    private var estimate: Int64 {
        let crf = Double(qualities[min(2, prefs.exportQuality)].crf)
        let rate = prefs.exportRate > 0 ? Double(prefs.exportRate) : model.view.fps
        let area = Double(size.0) * Double(size.1) / 2_073_600
        let finer = pow(2.0, (16 - crf) / 5)
        let mbps: Double = 16 * finer * area * rate / 30
        let bits: Double = min(200, max(0.5, mbps)) * 1_000_000 + 192_000
        return Int64(bits * model.view.duration / 8)
    }

    private func drawCover() async {
        let file = Files.exports.appendingPathComponent("cover.png")
        let width = 540, height = max(2, width * model.view.height / model.view.width)
        _ = try? await Core.shared.request("project.cover", ["path": model.path, "output": file.path, "width": width, "height": height])
        cover = UIImage(contentsOfFile: file.path)
    }

    private func start() { start(repair: true) }

    private func start(repair: Bool) {
        step = .running("Готовлю", 0)
        let quality = qualities[min(2, prefs.exportQuality)]
        let name = model.view.name.replacingOccurrences(of: "/", with: "-")
        let stamp = Int(Date().timeIntervalSince1970) % 100_000
        let output = Files.exports.appendingPathComponent("\(name.isEmpty ? "Видео" : name)-\(stamp).mp4")
        var ask: JSON = ["path": model.path, "output": output.path, "width": size.0, "height": size.1,
                         "crf": quality.crf, "preset": quality.preset, "codec": "h264"]
        if prefs.exportRate > 0 {
            ask["rateNum"] = prefs.exportRate
            ask["rateDen"] = 1
        }
        let job = Job("export") { event in
            let total = event.num("total")
            let share = total > 0 ? event.num("frame") / total : event.num("fraction")
            let stage = event.str("stage").isEmpty ? String(event.str("event").split(separator: ".").first ?? "") : event.str("stage")
            step = .running(Names.stage(stage), min(1, share))
        }
        self.job = job
        Task {
            await model.save()
            let began = Date()
            do {
                let done = try await job.run("export.run", ask)
                Log.add("экспорт \(size.0)×\(size.1) за \(Int(Date().timeIntervalSince(began))) с")
                let file = URL(fileURLWithPath: done.str("output").isEmpty ? output.path : done.str("output"))
                let note = prefs.saveToPhotos ? await keep(file) : nil
                step = .done(file, saved: prefs.saveToPhotos && note == nil, note: note)
                Haptic.bump()
            } catch let error as APIError where error.cancelled {
                step = .choose
            } catch let error as APIError where repair && error.message.contains("Не удалось декодировать") {
                step = .running("Восстанавливаю звук", 0)
                do {
                    if try await model.repairMovies(failure: error.message) {
                        start(repair: false)
                    } else { step = .failed(error.message) }
                } catch { step = .failed(error.localizedDescription) }
            } catch {
                step = .failed(error.localizedDescription)
            }
        }
    }

    /// Into Photos; why not, when it would not go.
    private func keep(_ file: URL) async -> String? {
        let allowed = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
        guard allowed == .authorized || allowed == .limited else { return "Нет доступа к Фото. Видео можно сохранить через «Поделиться»." }
        do {
            try await PHPhotoLibrary.shared().performChanges { PHAssetChangeRequest.creationRequestForAssetFromVideo(atFileURL: file) }
            return nil
        } catch {
            Log.add("в Фото не легло: \(error.localizedDescription)")
            return "В Фото не сохранилось: \(error.localizedDescription)"
        }
    }
}
