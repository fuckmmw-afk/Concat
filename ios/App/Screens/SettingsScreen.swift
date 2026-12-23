import SwiftUI

struct SettingsScreen: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var prefs = Prefs.shared
    @ObservedObject private var models = SpeechModels.shared
    @State private var cache: Int64 = 0

    var body: some View {
        NavigationStack {
            Form {
                Section("Монтаж") {
                    Toggle("Смыкать клипы", isOn: $prefs.magnet)
                    Toggle("Текст и звук едут за клипом", isOn: $prefs.linked)
                    Toggle("Прилипание", isOn: $prefs.snapping)
                    if prefs.snapping {
                        Dial(title: "Сила прилипания", value: prefs.snapDistance, range: 4...24, neutral: 10, show: { "\(Int($0))" }, change: { prefs.snapDistance = $0 })
                    }
                    Dial(title: "Длительность фото и стоп-кадра", value: prefs.photoSeconds, range: 0.5...10, neutral: 3, show: Clock.seconds,
                         change: { prefs.photoSeconds = ($0 * 10).rounded() / 10 })
                    Toggle("Вибрация", isOn: $prefs.haptics)
                }
                Section("Экспорт") {
                    Toggle("Сохранять в Фото", isOn: $prefs.saveToPhotos)
                }
                Section {
                    ForEach(models.items) { item in
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(item.name)
                                Text("\(item.about) · \(Files.megabytes(item.size))").font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer()
                            if models.loading == item.id {
                                Text("\(Int(models.progress * 100))%").monospacedDigit().foregroundStyle(.secondary)
                            } else if item.ready {
                                Button(role: .destructive) { Task { await models.delete(item.id) } } label: { Image(systemName: "trash") }
                                    .accessibilityLabel("Удалить модель \(item.name)")
                            } else {
                                Button { Task { _ = await models.download(item.id) } } label: { Image(systemName: "arrow.down.circle") }
                                    .disabled(models.loading != nil).accessibilityLabel("Скачать модель \(item.name)")
                            }
                        }
                        .buttonStyle(.borderless)
                    }
                    if let error = models.error { Text(error).font(.footnote).foregroundStyle(.orange) }
                } header: { Text("Модели для субтитров") } footer: { Text("Речь распознаётся на самом айфоне, в интернет ничего не уходит.") }
                Section {
                    Button("Очистить кэш (\(Files.megabytes(cache)))") {
                        Files.empty(Files.exports)
                        Files.empty(Files.caches.appendingPathComponent("in"))
                        Thumbs.shared.forget()
                        measure()
                    }
                    NavigationLink("Журнал") { LogScreen() }
                    NavigationLink("О приложении") { AboutScreen() }
                }
            }
            .scrollContentBackground(.hidden)
            .background(Theme.back)
            .navigationTitle("Настройки").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Готово") { dismiss() } } }
        }
        .tint(Theme.accent)
        .task {
            measure()
            await models.refresh()
        }
    }

    private func measure() { cache = Files.size(Files.exports) + Files.size(Files.caches.appendingPathComponent("in")) }
}

struct LogScreen: View {
    @State private var text = ""
    @State private var copied = false

    var body: some View {
        ScrollView {
            Text(text).font(.system(size: 10, design: .monospaced)).textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading).padding(12)
        }
        .defaultScrollAnchor(.bottom)
        .background(Theme.back)
        .navigationTitle("Журнал").navigationBarTitleDisplayMode(.inline)
        .safeAreaInset(edge: .bottom) {
            HStack(spacing: 12) {
                Chip(title: copied ? "Скопировано" : "Скопировать", icon: "doc.on.doc", on: true) {
                    UIPasteboard.general.string = text
                    copied = true
                }
                Chip(title: "Очистить", icon: "trash", on: false) { Log.clear(); text = Log.read(); copied = false }
            }
            .padding(12)
        }
        .onAppear { text = Log.read() }
    }
}

struct AboutScreen: View {
    private var version: String { Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "" }

    var body: some View {
        Form {
            Section {
                LabeledContent("Версия", value: version)
                LabeledContent("Движок", value: "Concat 0.2.14")
            }
            Section {
                Link("Исходный код", destination: URL(string: "https://github.com/fuckmmw-afk/Concat")!)
                Link("Оригинальный Concat", destination: URL(string: "https://github.com/jub0t/Concat")!)
                Link("Лицензия AGPL-3.0", destination: URL(string: "https://www.gnu.org/licenses/agpl-3.0.html")!)
            } footer: {
                Text("«Склейка» — неофициальная сборка для айфона на движке открытого редактора Concat. Авторы Concat её не выпускают и за неё не отвечают. Внутри также FFmpeg (LGPL), whisper.cpp и ONNX Runtime (MIT).")
            }
        }
        .scrollContentBackground(.hidden)
        .background(Theme.back)
        .navigationTitle("О приложении").navigationBarTitleDisplayMode(.inline)
    }
}
