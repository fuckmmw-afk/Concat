import AVFoundation
import SwiftUI

/// The clip's frame with a window over it to pull by the corners.
struct CropScreen: View {
    @ObservedObject var model: EditorModel
    @Environment(\.dismiss) private var dismiss
    @State private var picture: UIImage?
    @State private var window = CGRect(x: 0, y: 0, width: 1, height: 1)
    @State private var start: CGRect?
    @State private var ratio: Double?

    private let ratios: [(String, Double?)] = [("Свободно", nil), ("9:16", 9 / 16), ("1:1", 1), ("4:5", 0.8), ("3:4", 0.75), ("4:3", 4 / 3), ("16:9", 16 / 9)]

    var body: some View {
        NavigationStack {
            VStack(spacing: 20) {
                GeometryReader { room in
                    if let picture {
                        let scale = min(room.size.width / picture.size.width, room.size.height / picture.size.height)
                        let size = CGSize(width: picture.size.width * scale, height: picture.size.height * scale)
                        ZStack(alignment: .topLeading) {
                            Image(uiImage: picture).resizable().frame(width: size.width, height: size.height)
                            frame(size)
                        }
                        .frame(width: size.width, height: size.height)
                        .position(x: room.size.width / 2, y: room.size.height / 2)
                    } else {
                        ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                }
                .padding(20)
                Row {
                    ForEach(ratios, id: \.0) { item in
                        Chip(title: item.0, on: ratio == item.1) { ratio = item.1; shape() }
                    }
                }
            }
            .padding(.bottom, 20)
            .background(Theme.back)
            .navigationTitle("Обрезка").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Отмена") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) { Button("Готово") { save() } }
            }
        }
        .interactiveDismissDisabled()
        .task { await load() }
    }

    private func frame(_ size: CGSize) -> some View {
        let rect = CGRect(x: window.minX * size.width, y: window.minY * size.height, width: window.width * size.width, height: window.height * size.height)
        return ZStack(alignment: .topLeading) {
            Path { path in
                path.addRect(CGRect(origin: .zero, size: size))
                path.addRect(rect)
            }
            .fill(.black.opacity(0.6), style: FillStyle(eoFill: true))
            .allowsHitTesting(false)
            Path { path in
                path.addRect(rect)
                for third in [1.0, 2.0] {
                    path.move(to: CGPoint(x: rect.minX + rect.width * third / 3, y: rect.minY))
                    path.addLine(to: CGPoint(x: rect.minX + rect.width * third / 3, y: rect.maxY))
                    path.move(to: CGPoint(x: rect.minX, y: rect.minY + rect.height * third / 3))
                    path.addLine(to: CGPoint(x: rect.maxX, y: rect.minY + rect.height * third / 3))
                }
            }
            .stroke(.white.opacity(0.8), lineWidth: 1)
            .allowsHitTesting(false)
            Color.white.opacity(0.001).frame(width: rect.width, height: rect.height).offset(x: rect.minX, y: rect.minY)
                .gesture(drag(size) { box, dx, dy in
                    CGRect(x: min(max(0, box.minX + dx), 1 - box.width), y: min(max(0, box.minY + dy), 1 - box.height), width: box.width, height: box.height)
                })
            ForEach(0..<4, id: \.self) { index in
                let right = index % 2 == 1, low = index > 1
                Circle().fill(.white).frame(width: 18, height: 18).frame(width: 44, height: 44).contentShape(Rectangle())
                    .offset(x: (right ? rect.maxX : rect.minX) - 22, y: (low ? rect.maxY : rect.minY) - 22)
                    .gesture(drag(size) { box, dx, dy in corner(box, dx, dy, right: right, low: low) })
            }
        }
    }

    private func drag(_ size: CGSize, _ change: @escaping (CGRect, Double, Double) -> CGRect) -> some Gesture {
        DragGesture(minimumDistance: 1, coordinateSpace: .global)
            .onChanged { value in
                let from = start ?? window
                start = from
                window = change(from, value.translation.width / size.width, value.translation.height / size.height)
            }
            .onEnded { _ in start = nil }
    }

    /// The window's shape in shares of the picture, for the ratio chosen.
    private var share: Double? {
        guard let ratio, let picture else { return nil }
        return ratio * picture.size.height / picture.size.width
    }

    private func corner(_ box: CGRect, _ dx: Double, _ dy: Double, right: Bool, low: Bool) -> CGRect {
        let least = 0.08
        let roomX = right ? 1 - box.minX : box.maxX, roomY = low ? 1 - box.minY : box.maxY
        var width = min(max(least, box.width + (right ? dx : -dx)), roomX)
        var height = min(max(least, box.height + (low ? dy : -dy)), roomY)
        if let share {
            height = width / share
            if height > roomY { height = roomY; width = height * share }
        }
        return CGRect(x: right ? box.minX : box.maxX - width, y: low ? box.minY : box.maxY - height, width: width, height: height)
    }

    private func shape() {
        guard let share else { return }
        let width = min(1, share), height = width / share
        withAnimation(.snappy) { window = CGRect(x: (1 - width) / 2, y: (1 - height) / 2, width: width, height: height) }
    }

    private func load() async {
        guard let clip = model.clip, let media = model.view.media[clip.mediaId] else { return dismiss() }
        if let crop = clip.crop {
            window = CGRect(x: crop.num("left"), y: crop.num("top"), width: max(0.05, 1 - crop.num("left") - crop.num("right")),
                            height: max(0.05, 1 - crop.num("top") - crop.num("bottom")))
        }
        if clip.kind == .image {
            picture = UIImage(contentsOfFile: media.path)
        } else {
            let maker = AVAssetImageGenerator(asset: AVURLAsset(url: URL(fileURLWithPath: media.path)))
            maker.appliesPreferredTrackTransform = true
            maker.maximumSize = CGSize(width: 1400, height: 1400)
            let inside = min(max(0, model.playhead.time - clip.start), clip.duration)
            let time = CMTime(seconds: clip.sourceStart + inside * clip.speed, preferredTimescale: 600)
            if let made = try? await maker.image(at: time) { picture = UIImage(cgImage: made.image) }
        }
        if picture == nil {
            model.say("Кадр не открылся")
            dismiss()
        }
    }

    private func save() {
        guard let clip = model.clip else { return dismiss() }
        let whole = window.width > 0.998 && window.height > 0.998
        let crop: JSON = ["left": max(0, window.minX), "top": max(0, window.minY), "right": max(0, 1 - window.maxX), "bottom": max(0, 1 - window.maxY)]
        model.apply(Do.update(clip.id, ["crop": whole ? NSNull() : crop as Any]))
        dismiss()
    }
}
