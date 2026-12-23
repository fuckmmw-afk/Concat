import SwiftUI

enum Theme {
    static let uiBack = UIColor(red: 0.055, green: 0.055, blue: 0.063, alpha: 1)
    static let uiAccent = UIColor(red: 1.0, green: 0.36, blue: 0.23, alpha: 1)
    static let back = Color(uiColor: uiBack)
    static let accent = Color(uiColor: uiAccent)
    static let panel = Color(white: 0.105)
    static let raised = Color(white: 0.165)
    static let dim = Color(white: 0.6)
}

enum Clock {
    static func short(_ seconds: Double) -> String {
        let whole = Int(max(0, seconds) + 0.0001)
        return whole >= 3600
            ? String(format: "%d:%02d:%02d", whole / 3600, whole / 60 % 60, whole % 60)
            : String(format: "%02d:%02d", whole / 60, whole % 60)
    }
    static func seconds(_ value: Double) -> String {
        String(format: "%.1f с", value).replacingOccurrences(of: ".", with: ",")
    }
    static func speed(_ value: Double) -> String {
        let text = abs(value - value.rounded()) < 0.005 ? String(format: "%.0f", value) : String(format: "%.2f", value)
        return text.replacingOccurrences(of: ".", with: ",") + "×"
    }
}

extension View {
    /// Liquid Glass where the system has it, frosted where it does not.
    @ViewBuilder
    func glass(_ shape: some Shape = Capsule()) -> some View {
        if #available(iOS 26, *) {
            glassEffect(.regular.interactive(), in: shape)
        } else {
            background(.ultraThinMaterial, in: shape)
        }
    }
}

/// A slider that says when the finger is off it.
struct Dial: View {
    let title: String
    let value: Double
    let range: ClosedRange<Double>
    var neutral: Double?
    var show: (Double) -> String = { "\(Int(($0 * 100).rounded()))%" }
    let change: (Double) -> Void
    var end: () -> Void = {}

    @State private var held: Double?
    @State private var down = false

    var body: some View {
        VStack(spacing: 6) {
            HStack {
                Text(title).foregroundStyle(Theme.dim)
                Spacer()
                Text(show(held ?? value)).monospacedDigit()
                if let neutral, abs((held ?? value) - neutral) > 1e-6 {
                    Button {
                        held = nil
                        change(neutral)
                        end()
                    } label: { Image(systemName: "arrow.counterclockwise") }
                        .tint(Theme.dim)
                        .accessibilityLabel("Сбросить")
                }
            }
            .font(.footnote)
            Slider(value: Binding(get: { min(max(held ?? value, range.lowerBound), range.upperBound) }, set: { next in
                held = next
                change(next)
            }), in: range) { editing in
                down = editing
                if !editing { end() }
            }
            .tint(Theme.accent)
            // Shown as pulled until the engine has caught up.
            .onChange(of: value) { if !down { held = nil } }
        }
    }
}

struct Chip: View {
    let title: String
    var icon: String?
    let on: Bool
    let tap: () -> Void

    var body: some View {
        Button {
            Haptic.tick()
            tap()
        } label: {
            HStack(spacing: 5) {
                if let icon { Image(systemName: icon) }
                Text(title)
            }
            .font(.subheadline.weight(on ? .semibold : .regular))
            .padding(.horizontal, 13)
            .padding(.vertical, 8)
            .foregroundStyle(on ? Color.black : .white)
            .background(on ? Color.white : Theme.raised, in: Capsule())
        }
        .buttonStyle(.plain)
    }
}

/// Chips in a row that scrolls.
struct Row<Content: View>: View {
    var spacing: CGFloat = 8
    @ViewBuilder let content: Content
    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: spacing) { content }.padding(.horizontal, 16)
        }
    }
}
