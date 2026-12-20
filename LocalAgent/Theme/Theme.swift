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
    static let actionBlue = Color.adaptive(light: 0x007AFF, dark: 0x0A84FF)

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
        case .bonsai: return Color.adaptive(light: 0x2D7A5B, dark: 0x7BD4AE)
        case .qwen: return Color.adaptive(light: 0x7A4BCF, dark: 0xC3A6FF)
        case .custom: return Color(.systemGray)
        }
    }
}

/// A quiet, tinted icon for a model family with bundled brand artwork.
struct ModelIcon: View {
    let family: ModelFamily
    var size: CGFloat = 38

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: size * 0.27, style: .continuous)
                .fill(family.tint.opacity(0.13))
            if let assetName = family.iconAssetName {
                Image(assetName)
                    .resizable()
                    .renderingMode(family.usesTemplateIcon ? .template : .original)
                    .interpolation(.high)
                    .scaledToFit()
                    .foregroundStyle(family.usesTemplateIcon ? Theme.label : family.tint)
                    .frame(width: size * 0.64, height: size * 0.64)
            } else {
                Image(systemName: family.iconName)
                    .font(.system(size: size * 0.4, weight: .semibold))
                    .foregroundStyle(family.tint)
            }
        }
        .frame(width: size, height: size)
    }
}

/// Translucent "liquid glass" backdrop matching the iOS floating control style.
struct GlassBackdrop<S: InsettableShape>: View {
    let shape: S
    var prominent: Bool = false
    @Environment(\.colorScheme) private var colorScheme

    init(shape: S, prominent: Bool = false) {
        self.shape = shape
        self.prominent = prominent
    }

    var body: some View {
        ZStack {
            if prominent {
                shape.fill(
                    LinearGradient(
                        colors: [Theme.actionBlue.opacity(0.97), Theme.actionBlue],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                )
                shape.fill(Color.white.opacity(colorScheme == .dark ? 0.04 : 0.06))
                shape.strokeBorder(
                    LinearGradient(
                        colors: [Color.white.opacity(0.28), Color.white.opacity(0.04)],
                        startPoint: .top,
                        endPoint: .bottom
                    ),
                    lineWidth: 0.7
                )
            } else {
                shape.fill(.ultraThinMaterial)
                shape.fill(colorScheme == .dark ? Color.white.opacity(0.025) : Color.white.opacity(0.07))
                shape.strokeBorder(
                    LinearGradient(
                        colors: [
                            Color.white.opacity(colorScheme == .dark ? 0.16 : 0.5),
                            Color.white.opacity(colorScheme == .dark ? 0.025 : 0.1)
                        ],
                        startPoint: .top,
                        endPoint: .bottom
                    ),
                    lineWidth: 0.7
                )
            }
        }
        .compositingGroup()
        .shadow(
            color: prominent
                ? Theme.actionBlue.opacity(0.20)
                : Color.black.opacity(colorScheme == .dark ? 0.28 : 0.08),
            radius: prominent ? 8 : 7,
            x: 0,
            y: 3
        )
    }
}

/// A circular glass icon button used in the chat top bar.
struct TopBarIconButton: View {
    let systemName: String
    let accessibilityLabel: String
    var isEnabled: Bool = true
    let action: () -> Void

    var body: some View {
        GlassButton(isEnabled: isEnabled, action: action) {
            Image(systemName: systemName)
                .font(.system(size: 19, weight: .semibold))
                .foregroundStyle(Theme.label)
                .frame(width: 24, height: 24)
        }
        .accessibilityLabel(accessibilityLabel)
    }
}

/// Button wrapper that uses Apple's native Liquid Glass button styles on
/// iOS 26+, with the custom glass fallback on earlier systems.
struct GlassButton<Label: View>: View {
    var prominent: Bool = false
    var isEnabled: Bool = true
    let action: () -> Void
    let label: () -> Label

    init(
        prominent: Bool = false,
        isEnabled: Bool = true,
        action: @escaping () -> Void,
        @ViewBuilder label: @escaping () -> Label
    ) {
        self.prominent = prominent
        self.isEnabled = isEnabled
        self.action = action
        self.label = label
    }

    var body: some View {
        Group {
            if #available(iOS 26.0, *) {
                if prominent {
                    Button(action: action) {
                        label().contentShape(Rectangle())
                    }
                    .buttonStyle(.glassProminent)
                    .controlSize(.large)
                } else {
                    Button(action: action) {
                        label().contentShape(Rectangle())
                    }
                    .buttonStyle(.glass)
                    .controlSize(.large)
                }
            } else {
                Button(action: action) {
                    label()
                        .frame(minWidth: 48, minHeight: 48)
                        .background {
                            GlassBackdrop(shape: Capsule(style: .continuous), prominent: prominent)
                        }
                        .contentShape(Capsule(style: .continuous))
                }
                .buttonStyle(.plain)
            }
        }
        .disabled(!isEnabled)
        .opacity(isEnabled ? 1 : 0.45)
    }
}

extension View {
    /// Applies Apple's native Liquid Glass material to a surface such as the
    /// message input or search field, falling back on earlier iOS versions.
    @ViewBuilder
    func glassSurface<S: InsettableShape>(_ shape: S) -> some View {
        if #available(iOS 26.0, *) {
            self.glassEffect(.regular, in: shape)
        } else {
            self.background {
                GlassBackdrop(shape: shape)
            }
        }
    }
}
