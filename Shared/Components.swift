import AppKit
import GuardDogKit
import SwiftUI

/// A round icon button with a hover highlight.
struct IconButton: View {
    let symbol: String
    let help: String
    var size: CGFloat = 28
    var iconSize: CGFloat = 13
    var tint: Color = Theme.icon
    var isDisabled = false
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: iconSize, weight: .regular))
                .foregroundStyle(tint)
                .frame(width: size, height: size)
                .background(Circle().fill(hovering && !isDisabled ? Theme.hover : .clear))
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .disabled(isDisabled)
        .opacity(isDisabled ? 0.38 : 1)
        .onHover { hovering = $0 }
        .help(help)
        .accessibilityLabel(help)
    }
}

/// A small rounded-rectangle button for the bars inside a tab: an icon, a title or both, with a hover highlight.
struct BarButton: View {
    var title: String?
    var symbol: String?
    var help: String
    var isProminent = false
    var isDisabled = false
    var isOn = false
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 5) {
                if let symbol {
                    Image(systemName: symbol).font(.system(size: 12, weight: isProminent ? .semibold : .regular))
                }
                // One line always: in a narrow bar a title is cut short rather than broken across lines.
                if let title { Text(title).font(.gd(12, isProminent ? .semibold : .regular)).lineLimit(1) }
            }
            .foregroundStyle(isProminent ? Theme.onAccent : (isOn ? Theme.accentText : Theme.textPrimary))
            .padding(.horizontal, title == nil ? 6 : 9)
            .frame(minWidth: 24, minHeight: 24)
            .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(background))
            .contentShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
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

    private var background: Color {
        if isProminent { return hovering ? Theme.accentFill.opacity(0.88) : Theme.accentFill }
        if isOn { return Theme.selection }
        return hovering && !isDisabled ? Theme.hover : .clear
    }
}

/// A thin vertical line between groups of bar buttons.
struct BarDivider: View {
    var body: some View {
        Rectangle().fill(Theme.divider).frame(width: 1, height: 16)
    }
}

/// A message shown where content would be: an icon, a title, a sentence and an optional button.
struct EmptyStateView: View {
    let symbol: String
    let title: String
    var message: String?
    var buttonTitle: String?
    var action: (() -> Void)?

    var body: some View {
        VStack(spacing: 10) {
            Image(systemName: symbol)
                .font(.system(size: 34, weight: .light))
                .foregroundStyle(Theme.textTertiary)
            Text(title)
                .font(.gd(15, .semibold))
                .foregroundStyle(Theme.textPrimary)
            if let message {
                Text(message)
                    .font(.gd(12.5))
                    .foregroundStyle(Theme.textSecondary)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 360)
            }
            if let buttonTitle, let action {
                Button(buttonTitle, action: action)
                    .controlSize(.large)
                    .padding(.top, 4)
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
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Theme.surface))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Theme.divider))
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

/// A colored capsule with a word in it: a state, such as "Watching".
struct StatusCapsule: View {
    let title: String
    let color: Color

    var body: some View {
        HStack(spacing: 6) {
            Circle().fill(color).frame(width: 7, height: 7)
            Text(title).font(.gd(11.5, .medium)).foregroundStyle(Theme.textPrimary)
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 3)
        .background(Capsule().fill(color.opacity(0.14)))
        .accessibilityElement(children: .combine)
    }
}

/// A number under a small title: a figure in the helper's panel or on the DNS page.
struct StatTile: View {
    let title: String
    let value: String
    let tint: Color

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(value).font(.gd(15, .semibold).monospacedDigit()).foregroundStyle(tint).lineLimit(1).minimumScaleFactor(0.7)
            Text(title).font(.gd(10.5)).foregroundStyle(Theme.textSecondary).lineLimit(1)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 9)
        .padding(.vertical, 7)
        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Theme.surface))
        .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Theme.divider))
        .accessibilityElement(children: .combine)
    }
}

extension SignerKind {
    /// The signer, and for a signature that doesn't prove who made the program, that it isn't verified: said in words,
    /// not only by the warning color. "Not signed" and "Couldn’t be checked" say it already.
    var verifiedTitle: String { isTrusted || self == .unsigned || self == .unchecked ? title : "\(title) (not verified)" }
}
