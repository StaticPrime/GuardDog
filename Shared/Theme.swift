import AppKit
import SwiftUI

/// GuardDog's colors, each with a light and a dark version, and the fonts it uses.
///
/// The windows themselves are standard macOS windows (sidebar, toolbar, inspector) in glass (`GlassLook`); these are the
/// colors GuardDog adds: its orange, the panels the lists sit on, and a color for what happened to each connection.
enum Theme {
    /// A color that follows the window's appearance.
    nonisolated static func dynamic(light: UInt32, dark: UInt32, lightAlpha: CGFloat = 1, darkAlpha: CGFloat = 1) -> Color {
        Color(nsColor: dynamicNS(light: light, dark: dark, lightAlpha: lightAlpha, darkAlpha: darkAlpha))
    }

    /// Nonisolated, like the colors it makes: SwiftUI resolves colors on its own threads too (its animation thread, as a
    /// view animates in), so the provider must not be tied to the main actor, whose check would stop the app there.
    nonisolated static func dynamicNS(light: UInt32, dark: UInt32, lightAlpha: CGFloat = 1, darkAlpha: CGFloat = 1) -> NSColor {
        NSColor(name: nil) { appearance in
            appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? hexNS(dark, darkAlpha) : hexNS(light, lightAlpha)
        }
    }

    nonisolated static func hexNS(_ hex: UInt32, _ alpha: CGFloat = 1) -> NSColor {
        NSColor(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255,
                blue: CGFloat(hex & 0xFF) / 255, alpha: alpha)
    }

    static func hex(_ hex: UInt32, _ alpha: CGFloat = 1) -> Color { Color(nsColor: hexNS(hex, alpha)) }

    // MARK: Surfaces

    /// Behind the panels.
    static let canvas = dynamic(light: 0xF4F6F9, dark: 0x1C1D20)
    static let canvasNS = dynamicNS(light: 0xF4F6F9, dark: 0x1C1D20)
    /// The panels the lists and cards sit on.
    static let surface = dynamic(light: 0xFFFFFF, dark: 0x242528)
    static let surfaceNS = dynamicNS(light: 0xFFFFFF, dark: 0x242528)
    /// A panel's header strip and the bars above the lists.
    static let bar = dynamic(light: 0xF8F9FB, dark: 0x2A2B2F)
    static let barNS = dynamicNS(light: 0xF8F9FB, dark: 0x2A2B2F)
    static let divider = dynamic(light: 0xE0E4E9, dark: 0x3A3B40)
    static let dividerNS = dynamicNS(light: 0xE0E4E9, dark: 0x3A3B40)
    static let hover = dynamic(light: 0x1D1F21, dark: 0xE4E6E8, lightAlpha: 0.06, darkAlpha: 0.08)
    static let pressed = dynamic(light: 0x1D1F21, dark: 0xE4E6E8, lightAlpha: 0.12, darkAlpha: 0.14)

    // MARK: Washes

    /// The surfaces above, thinned to lay over a window's frosted glass (`GlassLook`), so the desktop's colors come
    /// through them: behind the panels, the lists, and the header strips.
    static let canvasWash = dynamic(light: 0xF4F6F9, dark: 0x1C1D20, lightAlpha: 0.55, darkAlpha: 0.65)
    static let surfaceWash = dynamic(light: 0xFFFFFF, dark: 0x242528, lightAlpha: 0.65, darkAlpha: 0.82)
    static let surfaceWashNS = dynamicNS(light: 0xFFFFFF, dark: 0x242528, lightAlpha: 0.65, darkAlpha: 0.82)
    static let barWash = dynamic(light: 0xF8F9FB, dark: 0x2A2B2F, lightAlpha: 0.5, darkAlpha: 0.8)
    /// Every other row of the connection list, laid over its wash.
    static let stripeNS = dynamicNS(light: 0x000000, dark: 0xFFFFFF, lightAlpha: 0.03, darkAlpha: 0.03)
    /// Inside a pane that floats over other things, whose glass lets more through.
    static let paneWash = dynamic(light: 0xFFFFFF, dark: 0x242528, lightAlpha: 0.8, darkAlpha: 0.82)

    // MARK: Text and icons

    static let textPrimary = dynamic(light: 0x1D1F21, dark: 0xE4E6E8)
    static let textPrimaryNS = dynamicNS(light: 0x1D1F21, dark: 0xE4E6E8)
    static let textSecondary = dynamic(light: 0x50565D, dark: 0xB0B5BB)
    static let textSecondaryNS = dynamicNS(light: 0x50565D, dark: 0xB0B5BB)
    /// The quietest text, which still says something (a hint, a count, a placeholder): at least 4.5:1 on the canvas,
    /// the bars and the panels in both appearances, solid or washed over glass.
    static let textTertiary = dynamic(light: 0x62686F, dark: 0x9BA1A8)
    static let textTertiaryNS = dynamicNS(light: 0x62686F, dark: 0x9BA1A8)
    static let icon = dynamic(light: 0x50565D, dark: 0xB0B5BB)

    // MARK: Accents

    /// GuardDog's orange, from the logo.
    static let accent = dynamic(light: 0xE97502, dark: 0xFF9F43)
    static let accentNS = dynamicNS(light: 0xE97502, dark: 0xFF9F43)
    /// GuardDog's orange for words (a badge, a link, what's chosen): darker in light, so it reads at 4.5:1 or more on
    /// the canvas, the bars, the panels and the orange's own tints; lighter in dark, for the same.
    static let accentText = dynamic(light: 0xA34F00, dark: 0xFFB066)
    static let accentTextNS = dynamicNS(light: 0xA34F00, dark: 0xFFB066)
    /// How strongly a badge is tinted with the color of its words: lightly enough that they still read at 4.5:1.
    static let badgeTint = 0.10
    /// GuardDog's orange behind words and icons in `onAccent` (a prominent button, a count): white reads at 4.5:1 or
    /// more on it in light, and the dark brown on it in dark.
    static let accentFill = dynamic(light: 0xA34F00, dark: 0xFFB066)
    static let accentFillNS = dynamicNS(light: 0xA34F00, dark: 0xFFB066)
    /// Text and icons on `accentFill`.
    static let onAccent = dynamic(light: 0xFFFFFF, dark: 0x2B1400)
    static let onAccentNS = dynamicNS(light: 0xFFFFFF, dark: 0x2B1400)
    /// The pill behind what's chosen, and the update banner.
    static let selection = dynamic(light: 0xFCE6D2, dark: 0x4A2600)
    static let onSelection = dynamic(light: 0x5A2A00, dark: 0xFFE2C6)

    /// The shield's blue: connections waiting to be looked at, and traffic received.
    static let shield = dynamic(light: 0x1E6FD9, dark: 0x8AB4F8)
    static let shieldNS = dynamicNS(light: 0x1E6FD9, dark: 0x8AB4F8)
    /// The shield's blue for words: darker in light, so it reads at 4.5:1 or more where words go.
    static let shieldText = dynamic(light: 0x1A5DB8, dark: 0x8AB4F8)
    static let shieldTextNS = dynamicNS(light: 0x1A5DB8, dark: 0x8AB4F8)

    /// The danger, success and warning colors, for words and icons too: in light, dark enough to read at 4.5:1 or more on
    /// the canvas, the bars and the panels and on their own tints.
    static let danger = dynamic(light: 0xBC201E, dark: 0xF28B82)
    static let dangerNS = dynamicNS(light: 0xBC201E, dark: 0xF28B82)
    static let success = dynamic(light: 0x157232, dark: 0x81C995)
    static let successNS = dynamicNS(light: 0x157232, dark: 0x81C995)
    static let warning = dynamic(light: 0x945300, dark: 0xF6C26B)
    static let warningNS = dynamicNS(light: 0x945300, dark: 0xF6C26B)

    // MARK: What happened to a connection

    /// Allowed by a rule.
    static let allowed = success
    static let allowedNS = successNS
    /// Denied by a rule.
    static let denied = danger
    static let deniedNS = dangerNS
    /// Waiting to be looked at (allowed or denied without asking).
    static let toReview = shieldText
    /// Waiting for an answer.
    static let waiting = accent

    // MARK: Traffic

    /// Bytes sent: GuardDog's orange, as it points out of the Mac.
    static let sent = accent
    static let sentNS = accentNS
    /// Bytes received: the shield's blue.
    static let received = shield
    static let receivedNS = shieldNS

    // MARK: Fonts

    /// The monospaced font addresses, ports and other values use.
    static func codeFont(_ size: CGFloat = 12, _ weight: NSFont.Weight = .regular) -> NSFont {
        NSFont.monospacedSystemFont(ofSize: size, weight: weight)
    }
}

extension Font {
    /// The window's fonts: the system font at the sizes GuardDog's layout is drawn for.
    static func gd(_ size: CGFloat, _ weight: Font.Weight = .regular) -> Font { .system(size: size, weight: weight) }

    /// The monospaced font for addresses, ports and other values.
    static func code(_ size: CGFloat = 12, _ weight: Font.Weight = .regular) -> Font {
        .system(size: size, weight: weight, design: .monospaced)
    }
}
