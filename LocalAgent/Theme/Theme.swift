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
    init(hex: UInt32, alpha: Double = 1) {
        self.init(
            .sRGB,
            red: Double((hex >> 16) & 0xFF) / 255.0,
            green: Double((hex >> 8) & 0xFF) / 255.0,
            blue: Double(hex & 0xFF) / 255.0,
            opacity: alpha
        )
    }

    static func adaptive(light: UInt32, dark: UInt32) -> Color {
        Color(UIColor { traits in
            UIColor(hex: traits.userInterfaceStyle == .dark ? dark : light)
        })
    }
}

// MARK: - Theme

/// A small set of semantic colors on top of the system palette. The UI leans on
/// native iOS surfaces and typography so it feels at home in light and dark mode.
enum Theme {
    static let accent = Color.adaptive(light: 0x3F5BD9, dark: 0x8FA2FF)
    static let accentSoft = Color.adaptive(light: 0xE9EDFF, dark: 0x222A4D)
    static let background = Color(.systemBackground)
    static let groupedBackground = Color(.systemGroupedBackground)
    static let secondaryBackground = Color(.secondarySystemBackground)
    static let fill = Color(.tertiarySystemFill)
    static let separator = Color(.separator)
    static let label = Color(.label)
    static let secondaryLabel = Color(.secondaryLabel)
    static let tertiaryLabel = Color(.tertiaryLabel)
    static let green = Color(.systemGreen)
    static let orange = Color(.systemOrange)
    static let red = Color(.systemRed)

    static var brandGradient: LinearGradient {
        LinearGradient(
            colors: [Color(hex: 0x5B6CFF), Color(hex: 0x7C5CF0), Color(hex: 0x2BB3C9)],
            startPoint: .topLeading,
            endPoint: .bottomTrailing
        )
    }
}

// MARK: - Shared small views

/// The app's compact brand mark. Used in the empty state, model picker and About.
struct BrandMark: View {
    var size: CGFloat = 36

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: size * 0.28, style: .continuous)
                .fill(Theme.brandGradient)
            Image(systemName: "sparkles")
                .font(.system(size: size * 0.44, weight: .semibold))
                .foregroundStyle(.white)
        }
        .frame(width: size, height: size)
    }
}

extension ModelFamily {
    var tint: Color {
        switch self {
        case .gemma: return Color.adaptive(light: 0x3558CC, dark: 0x93A8FF)
        case .qwen: return Color.adaptive(light: 0x7A4BCF, dark: 0xC3A6FF)
        case .custom: return Color(.systemGray)
        }
    }
}

/// A quiet, tinted icon for a model family. Replaces the earlier gradient badges.
struct ModelIcon: View {
    let family: ModelFamily
    var size: CGFloat = 38

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: size * 0.27, style: .continuous)
                .fill(family.tint.opacity(0.13))
            Image(systemName: family.iconName)
                .font(.system(size: size * 0.4, weight: .semibold))
                .foregroundStyle(family.tint)
        }
        .frame(width: size, height: size)
    }
}

/// A plain icon button used in the chat top bar.
struct TopBarIconButton: View {
    let systemName: String
    let accessibilityLabel: String
    var isEnabled: Bool = true
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: systemName)
                .font(.system(size: 17, weight: .medium))
                .foregroundStyle(Theme.label)
                .frame(width: 36, height: 36)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!isEnabled)
        .opacity(isEnabled ? 1 : 0.3)
        .accessibilityLabel(accessibilityLabel)
    }
}
