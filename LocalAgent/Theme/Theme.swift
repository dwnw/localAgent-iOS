import SwiftUI
import UIKit

// MARK: - Color helpers

extension UIColor {
    convenience init(hex: UInt32, alpha: CGFloat = 1) {
        let red = CGFloat((hex >> 16) & 0xFF) / 255.0
        let green = CGFloat((hex >> 8) & 0xFF) / 255.0
        let blue = CGFloat(hex & 0xFF) / 255.0
        self.init(red: red, green: green, blue: blue, alpha: alpha)
    }
}

extension Color {
    static func adaptive(light: UInt32, dark: UInt32) -> Color {
        Color(UIColor { traits in
            UIColor(hex: traits.userInterfaceStyle == .dark ? dark : light)
        })
    }
}

// MARK: - Theme

enum Theme {
    static let background = Color.adaptive(light: 0xF4F5FB, dark: 0x080A12)
    static let backgroundElevated = Color.adaptive(light: 0xFFFFFF, dark: 0x0F1220)
    static let surface = Color.adaptive(light: 0xFFFFFF, dark: 0x13162A)
    static let surfaceAlt = Color.adaptive(light: 0xECEEF8, dark: 0x1B1F37)
    static let surfaceStrong = Color.adaptive(light: 0xE2E5F4, dark: 0x252A46)
    static let textPrimary = Color.adaptive(light: 0x12152B, dark: 0xF3F5FF)
    static let textSecondary = Color.adaptive(light: 0x5F6584, dark: 0x9BA3C7)
    static let textTertiary = Color.adaptive(light: 0x8B91AD, dark: 0x6F779C)
    static let border = Color.adaptive(light: 0xE0E3F0, dark: 0x262B49)
    static let accent = Color.adaptive(light: 0x4C5CF0, dark: 0x8D97FF)
    static let accentSecondary = Color.adaptive(light: 0x18B3C7, dark: 0x4FD8E8)
    static let accentTertiary = Color.adaptive(light: 0x9A50E0, dark: 0xC18CFF)
    static let success = Color.adaptive(light: 0x149C67, dark: 0x41D79B)
    static let warning = Color.adaptive(light: 0xC9780A, dark: 0xFFB648)
    static let danger = Color.adaptive(light: 0xD83B49, dark: 0xFF6E7B)
    static let bubbleStart = Color.adaptive(light: 0x4D5CF2, dark: 0x5361EE)
    static let bubbleEnd = Color.adaptive(light: 0x7B4DE9, dark: 0x7C58EC)

    static var accentGradient: LinearGradient {
        LinearGradient(
            colors: [Color.adaptive(light: 0x4C5CF0, dark: 0x5F6EF6), Color.adaptive(light: 0x8B4FE6, dark: 0x8C5BEE)],
            startPoint: .topLeading,
            endPoint: .bottomTrailing
        )
    }

    static var userBubbleGradient: LinearGradient {
        LinearGradient(colors: [bubbleStart, bubbleEnd], startPoint: .topLeading, endPoint: .bottomTrailing)
    }

    static var heroGradient: LinearGradient {
        LinearGradient(
            colors: [
                Color(hex: 0x171B4D),
                Color(hex: 0x3B3FC4),
                Color(hex: 0x1E8FBF)
            ],
            startPoint: .topLeading,
            endPoint: .bottomTrailing
        )
    }

    static var orbGradient: LinearGradient {
        LinearGradient(
            colors: [Color(hex: 0x8D97FF), Color(hex: 0x5B6AF5), Color(hex: 0x22C3D6)],
            startPoint: .topLeading,
            endPoint: .bottomTrailing
        )
    }
}

extension Color {
    init(hex: UInt32, alpha: Double = 1) {
        self.init(
            .sRGB,
            red: Double((hex >> 16) & 0xFF) / 255.0,
            green: Double((hex >> 8) & 0xFF) / 255.0,
            blue: Double(hex & 0xFF) / 255.0,
            opacity: alpha
        )
    }
}

// MARK: - Reusable styles

struct CardStyle: ViewModifier {
    var cornerRadius: CGFloat = 22
    var highlighted: Bool = false

    @Environment(\.colorScheme) private var colorScheme

    func body(content: Content) -> some View {
        content
            .background(
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .fill(Theme.surface)
            )
            .overlay(
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .stroke(highlighted ? Theme.accent.opacity(0.85) : Theme.border, lineWidth: highlighted ? 1.6 : 1)
            )
            .shadow(color: Color.black.opacity(colorScheme == .dark ? 0 : 0.05), radius: 14, x: 0, y: 6)
    }
}

extension View {
    func cardStyle(cornerRadius: CGFloat = 22, highlighted: Bool = false) -> some View {
        modifier(CardStyle(cornerRadius: cornerRadius, highlighted: highlighted))
    }
}

struct PrimaryButtonStyle: ButtonStyle {
    var color: Color? = nil

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 15, weight: .semibold, design: .rounded))
            .foregroundStyle(.white)
            .padding(.horizontal, 16)
            .padding(.vertical, 11)
            .frame(maxWidth: .infinity)
            .background {
                if let color {
                    RoundedRectangle(cornerRadius: 15, style: .continuous).fill(color)
                } else {
                    RoundedRectangle(cornerRadius: 15, style: .continuous).fill(Theme.accentGradient)
                }
            }
            .opacity(configuration.isPressed ? 0.82 : 1)
            .scaleEffect(configuration.isPressed ? 0.985 : 1)
    }
}

struct SoftButtonStyle: ButtonStyle {
    var tint: Color = Theme.accent

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 14, weight: .semibold, design: .rounded))
            .foregroundStyle(tint)
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .frame(maxWidth: .infinity)
            .background(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(tint.opacity(0.12))
            )
            .opacity(configuration.isPressed ? 0.7 : 1)
    }
}

struct IconButtonStyle: ButtonStyle {
    var size: CGFloat = 38

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 15, weight: .semibold))
            .foregroundStyle(Theme.textPrimary)
            .frame(width: size, height: size)
            .background(Circle().fill(Theme.surface))
            .overlay(Circle().stroke(Theme.border, lineWidth: 1))
            .opacity(configuration.isPressed ? 0.65 : 1)
            .scaleEffect(configuration.isPressed ? 0.94 : 1)
    }
}

// MARK: - Small components

struct InfoChip: View {
    let icon: String?
    let text: String
    var tint: Color = Theme.textSecondary
    var filled: Bool = false

    var body: some View {
        HStack(spacing: 4) {
            if let icon {
                Image(systemName: icon)
                    .font(.system(size: 10, weight: .bold))
            }
            Text(text)
                .font(.system(size: 11, weight: .semibold, design: .rounded))
                .lineLimit(1)
        }
        .foregroundStyle(filled ? Color.white : tint)
        .padding(.horizontal, 9)
        .padding(.vertical, 5)
        .background(
            Capsule(style: .continuous)
                .fill(filled ? tint : tint.opacity(0.11))
        )
    }
}

struct AgentAvatar: View {
    var size: CGFloat = 26

    var body: some View {
        ZStack {
            Circle().fill(Theme.orbGradient)
            Image(systemName: "sparkles")
                .font(.system(size: size * 0.46, weight: .bold))
                .foregroundStyle(.white)
        }
        .frame(width: size, height: size)
        .overlay(Circle().stroke(Color.white.opacity(0.25), lineWidth: 0.8))
    }
}

struct AgentOrbView: View {
    @State private var breathe = false

    var body: some View {
        ZStack {
            Circle()
                .fill(Theme.orbGradient)
                .frame(width: 118, height: 118)
                .blur(radius: 26)
                .opacity(breathe ? 0.65 : 0.42)
            Circle()
                .strokeBorder(
                    AngularGradient(
                        colors: [Theme.accent, Theme.accentSecondary, Theme.accentTertiary, Theme.accent],
                        center: .center
                    ),
                    lineWidth: 2.5
                )
                .frame(width: 108, height: 108)
                .rotationEffect(.degrees(breathe ? 18 : -18))
            Circle()
                .fill(
                    LinearGradient(
                        colors: [Color(hex: 0x20265C), Color(hex: 0x11142E)],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                )
                .frame(width: 92, height: 92)
            Circle()
                .fill(Theme.orbGradient)
                .frame(width: 64, height: 64)
                .blur(radius: 12)
                .opacity(0.55)
            Image(systemName: "sparkles")
                .font(.system(size: 34, weight: .semibold))
                .foregroundStyle(.white)
                .shadow(color: Color.black.opacity(0.25), radius: 6, x: 0, y: 3)
        }
        .frame(width: 132, height: 132)
        .onAppear {
            withAnimation(.easeInOut(duration: 3.2).repeatForever(autoreverses: true)) {
                breathe = true
            }
        }
        .accessibilityHidden(true)
    }
}

struct FlowLayout: Layout {
    var spacing: CGFloat = 6

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let maxWidth = proposal.width ?? .greatestFiniteMagnitude
        var originX: CGFloat = 0
        var originY: CGFloat = 0
        var rowHeight: CGFloat = 0
        var widestRow: CGFloat = 0

        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if originX > 0 && originX + size.width > maxWidth {
                originX = 0
                originY += rowHeight + spacing
                rowHeight = 0
            }
            originX += size.width + spacing
            rowHeight = max(rowHeight, size.height)
            widestRow = max(widestRow, originX - spacing)
        }
        let width = proposal.width ?? widestRow
        return CGSize(width: width, height: originY + rowHeight)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let maxWidth = bounds.width
        var originX = bounds.minX
        var originY = bounds.minY
        var rowHeight: CGFloat = 0

        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if originX > bounds.minX && originX + size.width > bounds.minX + maxWidth {
                originX = bounds.minX
                originY += rowHeight + spacing
                rowHeight = 0
            }
            subview.place(at: CGPoint(x: originX, y: originY), anchor: .topLeading, proposal: ProposedViewSize(size))
            originX += size.width + spacing
            rowHeight = max(rowHeight, size.height)
        }
    }
}

// MARK: - Date formatting helpers

enum DateDisplay {
    static func relative(_ date: Date, now: Date = Date()) -> String {
        let seconds = now.timeIntervalSince(date)
        if seconds < 60 { return "Just now" }
        if seconds < 3600 { return "\(Int(seconds / 60))m ago" }
        if seconds < 86_400 { return "\(Int(seconds / 3600))h ago" }
        if seconds < 604_800 { return "\(Int(seconds / 86_400))d ago" }
        return date.formatted(.dateTime.month(.abbreviated).day())
    }

    static func clock(_ date: Date) -> String {
        date.formatted(date: .omitted, time: .shortened)
    }
}
