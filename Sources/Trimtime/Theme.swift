import AppKit
import SwiftUI

// Shared look for the Trimtime window and popover: solid, quiet cards for content and
// Liquid Glass (macOS 26+) only for controls, so glass never sits on glass.

enum Theme {
    /// Project colours, assigned by all-time rank so a project keeps its colour everywhere.
    static let palette: [Color] = [0x0a84ff, 0x8e8cf8, 0x64d2ff, 0xff9f0a, 0x30d158, 0xff6482, 0xffd60a, 0x63e6e2].map(hex)
    static let accent = palette[0]

    static func hex(_ value: Int) -> Color {
        Color(.sRGB, red: Double((value >> 16) & 0xff) / 255, green: Double((value >> 8) & 0xff) / 255,
              blue: Double(value & 0xff) / 255, opacity: 1)
    }

    static func color(forProject key: String, order: [String]) -> Color {
        if let i = order.firstIndex(of: key) { return palette[i % palette.count] }
        // Not ranked yet (brand new): a stable pick from its key.
        let sum = key.unicodeScalars.reduce(0) { ($0 &* 31 &+ Int($1.value)) & 0xffff }
        return palette[sum % palette.count]
    }
}

extension Editor {
    /// The short tag shown next to a project: DR, Pr, Ae, Ps, LrC, Lr.
    var tag: String {
        switch self {
        case .resolve: return "DR"
        case .premiere: return "Pr"
        case .afterEffects: return "Ae"
        case .photoshop: return "Ps"
        case .lightroomClassic: return "LrC"
        case .lightroom: return "Lr"
        }
    }

    static func tag(for raw: String) -> String { Editor(rawValue: raw)?.tag ?? String(raw.prefix(2)) }
}

// MARK: - Pieces

/// A content card: a faint fill and hairline edge, 20pt continuous corners.
struct CardStyle: ViewModifier {
    var padding: CGFloat = 20

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: 20, style: .continuous)
        return content
            .padding(padding)
            .background(shape.fill(Color.primary.opacity(0.045)))
            .overlay(shape.strokeBorder(Color.primary.opacity(0.09), lineWidth: 0.5))
    }
}

extension View {
    func card(padding: CGFloat = 20) -> some View { modifier(CardStyle(padding: padding)) }

    /// Liquid Glass on macOS 26+, a material capsule before that.
    @ViewBuilder
    func glassCapsule() -> some View {
        if #available(macOS 26, *) {
            self.glassEffect(.regular.interactive(), in: Capsule())
        } else {
            self.background(Capsule().fill(.regularMaterial))
                .overlay(Capsule().strokeBorder(Color.primary.opacity(0.14), lineWidth: 0.5))
        }
    }
}

/// "DR", "Pr", "Ps"… in a small rounded chip.
struct AppTag: View {
    var editor: String

    var body: some View {
        Text(Editor.tag(for: editor))
            .font(.system(size: 11, weight: .semibold))
            .foregroundStyle(.secondary)
            .padding(.horizontal, 6).padding(.vertical, 2)
            .background(RoundedRectangle(cornerRadius: 5, style: .continuous).fill(Color.primary.opacity(0.08)))
            .fixedSize()
    }
}

struct Dot: View {
    var color: Color
    var size: CGFloat = 8

    var body: some View { Circle().fill(color).frame(width: size, height: size) }
}

/// A round tinted icon, as on the Dashboard's stat cards.
struct IconBadge: View {
    var symbol: String
    var tint: Color
    var neutral = false

    var body: some View {
        Image(systemName: symbol)
            .font(.system(size: 19, weight: .semibold))
            .foregroundStyle(neutral ? Color.primary : tint)
            .frame(width: 46, height: 46)
            .background(Circle().fill(neutral ? Color.primary.opacity(0.08) : tint.opacity(0.18)))
    }
}

/// "All ›": a quiet link to the full list.
struct AllLink: View {
    var action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 3) {
                Text("All")
                Image(systemName: "chevron.right").font(.system(size: 10, weight: .bold))
            }
            .font(.system(size: 13))
            .foregroundStyle(.secondary)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

/// A ring with rounded ends on each slice and a faint track behind it.
struct DonutChart: View {
    struct Slice {
        var value: Double
        var color: Color
    }

    let slices: [Slice]
    var lineWidth: CGFloat = 16

    var body: some View {
        GeometryReader { geo in
            let total = slices.reduce(0) { $0 + $1.value }
            let radius = max(1, (min(geo.size.width, geo.size.height) - lineWidth) / 2)
            let gap = slices.count > 1 ? Double((lineWidth / 2 + 1.5) / (2 * .pi * radius)) : 0
            ZStack {
                Circle().stroke(Color.primary.opacity(0.06), lineWidth: lineWidth)
                ForEach(Array(segments(total: total).enumerated()), id: \.offset) { i, seg in
                    let range = trimmed(seg, gap: gap)
                    Circle()
                        .trim(from: range.from, to: range.to)
                        .stroke(slices[i].color, style: StrokeStyle(lineWidth: lineWidth, lineCap: .round))
                        .rotationEffect(.degrees(-90))
                }
            }
            .padding(lineWidth / 2)
        }
    }

    private func trimmed(_ seg: (from: Double, to: Double), gap: Double) -> (from: Double, to: Double) {
        let from = seg.from + gap, to = seg.to - gap
        if to > from { return (from, to) }
        let mid = (seg.from + seg.to) / 2
        return (mid, mid + 0.0001)
    }

    private func segments(total: Double) -> [(from: Double, to: Double)] {
        guard total > 0 else { return [] }
        var start = 0.0
        return slices.map { slice in
            let end = start + slice.value / total
            defer { start = end }
            return (start, end)
        }
    }
}

/// Rolls digits when a number changes, where the system supports it (macOS 14+).
struct NumericTransition: ViewModifier {
    func body(content: Content) -> some View {
        if #available(macOS 14, *) {
            content.contentTransition(.numericText())
        } else {
            content
        }
    }
}

/// "Off", "30 sec", "3 min".
func formatHold(_ seconds: TimeInterval) -> String {
    if seconds <= 0 { return "Off" }
    if seconds < 60 { return "\(Int(seconds)) sec" }
    return "\(Int(seconds / 60)) min"
}
