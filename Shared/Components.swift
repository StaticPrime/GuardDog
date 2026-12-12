import AppKit
import GuardDogKit
import SwiftUI

extension EnvironmentValues {
    /// Set on what sits straight on a deep backdrop (the window's header, a page's cards, the menu bar panel, the
    /// alert): the shared pieces below draw in white and frosted glass there, and in `Theme`'s colours on a panel.
    @Entry var isOnBackdrop = false
}

extension View {
    /// What sits straight on a deep backdrop: drawn in the dark look whatever the Mac's, with the shared pieces in white
    /// and frosted glass.
    func onBackdrop() -> some View {
        environment(\.isOnBackdrop, true).environment(\.colorScheme, .dark)
    }
}

/// A round icon button with a hover highlight. On a backdrop, frosted, its symbol white (or its own tint).
struct IconButton: View {
    let symbol: String
    let help: String
    var size: CGFloat = 28
    var iconSize: CGFloat = 13
    var tint: Color = Theme.icon
    var isDisabled = false
    let action: () -> Void
    @State private var hovering = false
    @Environment(\.isOnBackdrop) private var isOnBackdrop

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: iconSize, weight: isOnBackdrop ? .semibold : .regular))
                .foregroundStyle(symbolColor)
                .frame(width: size, height: size)
                .background(Circle().fill(ground))
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .disabled(isDisabled)
        .opacity(isDisabled ? 0.38 : 1)
        .onHover { hovering = $0 }
        .help(help)
        .accessibilityLabel(help)
    }

    /// On a backdrop the usual greys are white; a tint of the caller's own (red for Remove) stays, at 3:1 or better
    /// there in the dark look a backdrop is drawn in.
    private var symbolColor: Color {
        guard isOnBackdrop else { return tint }
        return tint == Theme.icon || tint == Theme.textTertiary || tint == Theme.textSecondary ? Theme.onBackdrop : tint
    }

    private var ground: Color {
        let lit = hovering && !isDisabled
        if isOnBackdrop { return .white.opacity(lit ? 0.18 : 0.08) }
        return lit ? Theme.hover : .clear
    }
}

/// A small rounded-rectangle button for the bars inside a tab: an icon, a title or both, with a hover highlight. On a
/// backdrop it's a frosted pill (white words at 4.5:1 or better), or white when prominent.
struct BarButton: View {
    var title: String?
    var symbol: String?
    var help: String
    var isProminent = false
    var isDisabled = false
    var isOn = false
    let action: () -> Void
    @State private var hovering = false
    @Environment(\.isOnBackdrop) private var isOnBackdrop

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: isOnBackdrop ? 8 : 6, style: .continuous)
        Button(action: action) {
            HStack(spacing: 5) {
                if let symbol {
                    Image(systemName: symbol).font(.system(size: 12, weight: isProminent || isOnBackdrop ? .semibold : .regular))
                }
                // One line always: in a narrow bar a title is cut short rather than broken across lines.
                if let title { Text(title).font(.gd(12, isProminent || isOnBackdrop ? .semibold : .regular)).lineLimit(1) }
            }
            .foregroundStyle(foreground)
            .padding(.horizontal, title == nil ? 6 : 9)
            .frame(minWidth: 24, minHeight: 24)
            .background {
                shape.fill(background)
                if isOnBackdrop, !isProminent { shape.strokeBorder(.white.opacity(isOn ? 0.32 : 0.2)) }
            }
            .contentShape(shape)
        }
        .buttonStyle(.plain)
        .disabled(isDisabled)
        .opacity(isDisabled ? 0.4 : 1)
        .onHover { hovering = $0 }
        .help(help)
        .accessibilityLabel(title ?? help)
        // Its highlight says it's on; VoiceOver hears it as chosen.
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }

    private var foreground: Color {
        if isOnBackdrop { return isProminent ? Theme.pawInk : Theme.onBackdrop }
        return isProminent ? Theme.onAccent : (isOn ? Theme.accentText : Theme.textPrimary)
    }

    private var background: Color {
        if isOnBackdrop {
            if isProminent { return .white.opacity(hovering ? 0.88 : 1) }
            return .white.opacity(isOn ? 0.22 : hovering && !isDisabled ? 0.16 : 0.08)
        }
        if isProminent { return hovering ? Theme.accentFill.opacity(0.88) : Theme.accentFill }
        if isOn { return Theme.selection }
        return hovering && !isDisabled ? Theme.hover : .clear
    }
}

/// A thin vertical line between groups of bar buttons.
struct BarDivider: View {
    @Environment(\.isOnBackdrop) private var isOnBackdrop

    var body: some View {
        Rectangle().fill(isOnBackdrop ? Color.white.opacity(0.2) : Theme.divider).frame(width: 1, height: 16)
    }
}

/// A message shown where content would be: an icon, a title, a sentence and an optional button, the one thing to do,
/// as a paw button. In `Theme`'s colours on a panel; white on a backdrop.
struct EmptyStateView: View {
    let symbol: String
    let title: String
    var message: String?
    var buttonTitle: String?
    var action: (() -> Void)?
    @Environment(\.isOnBackdrop) private var isOnBackdrop

    var body: some View {
        VStack(spacing: 10) {
            Image(systemName: symbol)
                .font(.system(size: 34, weight: .light))
                .foregroundStyle(isOnBackdrop ? Theme.onBackdropSecondary : Theme.textTertiary)
            Text(title)
                .font(.system(size: 17, weight: .semibold, design: .rounded))
                .foregroundStyle(isOnBackdrop ? Theme.onBackdrop : Theme.textPrimary)
                .multilineTextAlignment(.center)
            if let message {
                Text(message)
                    .font(.gd(12.5))
                    .foregroundStyle(isOnBackdrop ? Theme.onBackdropSecondary : Theme.textSecondary)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 360)
            }
            if let buttonTitle, let action {
                PawButton(buttonTitle, look: isOnBackdrop ? .white : .orange, compact: true, action: action)
                    .padding(.top, 6)
            }
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// A colored dot: a state's color.
struct ColorDot: View {
    let color: Color?
    var size: CGFloat = 9

    var body: some View {
        Circle()
            .fill(color ?? Theme.textTertiary.opacity(0.5))
            .frame(width: size, height: size)
            .overlay(Circle().strokeBorder(.black.opacity(0.12), lineWidth: 0.5))
    }
}

extension View {
    /// A badge's ground: the color of its words, lightly, on a solid panel, so they read the same on glass as off it.
    func badgeBackground(_ color: Color, in shape: some Shape) -> some View {
        background(shape.fill(color.opacity(Theme.badgeTint))).background(shape.fill(Theme.surface))
    }

    func pointingHand() -> some View {
        onHover { inside in
            if inside { NSCursor.pointingHand.push() } else { NSCursor.pop() }
        }
    }
}

/// Closes the sheet (or window) a SwiftUI view is shown in, without depending on which window is key: GuardDog may not
/// be the active app. Set `window` once the window exists.
@MainActor
final class SheetCloser {
    weak var window: NSWindow?

    func close() {
        guard let window else { return }
        if let parent = window.sheetParent {
            parent.endSheet(window)
        } else {
            // A window of its own (a sheet with no window to hang from): closing it mustn't release it as well, as
            // whoever made it still holds it.
            window.isReleasedWhenClosed = false
            window.close()
        }
    }
}

/// A card in the inspector: an uppercase heading over a grid of labels on the left and values on the right.
struct InspectorCard<Content: View>: View {
    let title: String
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title.uppercased())
                .font(.gd(10.5, .semibold))
                .foregroundStyle(Theme.textSecondary)
                .accessibilityAddTraits(.isHeader)
            content
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .glassCard(cornerRadius: 10)
    }
}

/// One line of an inspector card: its label on the left, its value on the right, which can be selected and copied.
struct PropertyRow: View {
    let label: String
    let value: String
    var monospaced = false
    var tint: Color = Theme.textPrimary

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text(label)
                .font(.gd(11.5))
                .foregroundStyle(Theme.textSecondary)
                .frame(width: 84, alignment: .trailing)
            Text(value)
                .font(monospaced ? .code(11.5) : .gd(11.5))
                .foregroundStyle(tint)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .combine)
    }
}

/// A colored capsule with a word in it: a state, such as "Watching". On a backdrop, frosted with white words (the dot
/// in the state's colour, at 3:1 or better there).
struct StatusCapsule: View {
    let title: String
    let color: Color
    @Environment(\.isOnBackdrop) private var isOnBackdrop

    var body: some View {
        HStack(spacing: 6) {
            Circle().fill(color).frame(width: 7, height: 7)
            Text(title).font(.gd(11.5, .medium)).foregroundStyle(isOnBackdrop ? Theme.onBackdrop : Theme.textPrimary)
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 3)
        .background {
            if isOnBackdrop {
                Capsule().fill(.white.opacity(0.1))
                Capsule().strokeBorder(.white.opacity(0.2))
            } else {
                Capsule().fill(color.opacity(0.14))
            }
        }
        .accessibilityElement(children: .combine)
    }
}

/// A number under a small title: a figure in the helper's panel or on the DNS page, the number in the rounded font. On
/// a backdrop, a translucent card with white words, the tint kept for a dot beside the title.
struct StatTile: View {
    let title: String
    let value: String
    let tint: Color
    @Environment(\.isOnBackdrop) private var isOnBackdrop

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(value)
                .font(.system(size: isOnBackdrop ? 17 : 15, weight: .semibold, design: .rounded).monospacedDigit())
                .foregroundStyle(isOnBackdrop ? Theme.onBackdrop : tint)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
            HStack(spacing: 5) {
                if isOnBackdrop { Circle().fill(tint).frame(width: 6, height: 6).accessibilityHidden(true) }
                Text(title).font(.gd(10.5)).foregroundStyle(isOnBackdrop ? Theme.onBackdropSecondary : Theme.textSecondary).lineLimit(1)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, isOnBackdrop ? 11 : 9)
        .padding(.vertical, isOnBackdrop ? 9 : 7)
        .modifier(StatTileGround(onBackdrop: isOnBackdrop))
        .accessibilityElement(children: .combine)
    }
}

/// A stat tile's card: translucent on a backdrop, glass on a panel.
private struct StatTileGround: ViewModifier {
    let onBackdrop: Bool

    func body(content: Content) -> some View {
        if onBackdrop {
            content.backdropCard(radius: 12)
        } else {
            content.glassCard(cornerRadius: 8)
        }
    }
}

extension SignerKind {
    /// The signer, and for a signature that doesn't prove who made the program, that it isn't verified: said in words,
    /// not only by the warning color. "Not signed" and "Couldn’t be checked" say it already.
    var verifiedTitle: String { isTrusted || self == .unsigned || self == .unchecked ? title : "\(title) (not verified)" }
}
