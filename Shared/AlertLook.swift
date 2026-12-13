import SwiftUI

// What the connection alert is drawn with, as TidyPaws' and HealthyPaws' panels are: the background colour chosen in
// Settings (the deep blue with Rotating colors), dark whatever the Mac's look, its choices as frosted pills, a frosted segmented row for what more it can show, and translucent cards.

/// The alert's look, beyond `Backdrop`'s colours.
///
/// Contrast, measured on the alert as it's drawn on the deep blue, where each part is lightest (its top left, near the orange light):
/// white words read at 6:1 or better on the backdrop, and the softer white at 5:1. On the choices' card they read at
/// 5.3:1 and 4.5:1, and on a frosted pill on it at 4.8:1. On the section on show, white reads at 5:1, and the caution
/// symbol beside Warnings at 3.6:1. On a section's card, white reads at 7.3:1, the softer white at 6:1, the backdrop's
/// caution at 5.2:1 and its orange for words at 5.8:1. In the notes field, what's written reads at 12:1 and the prompt
/// at 7.3:1.
enum AlertLook {
    static let backdrop = Backdrop.monitor
    /// The alert's corners.
    static let radius: CGFloat = 18
    /// How far in from the alert's edges everything is.
    static let inset: CGFloat = 16
    /// The glass disc the app's icon sits on, and how far its middle is from the alert's top and left edges.
    static let disc: CGFloat = 66
    static var iconCentre: CGFloat { inset + disc / 2 }
    /// The fine edge round the alert.
    static let edge = Color.white.opacity(0.16)
    /// The section on show, on its row: brighter than the row, faint enough for white words.
    static let chosen = Color.white.opacity(0.14)
    /// A line between parts of a card.
    static let line = Color.white.opacity(0.12)
    /// The notes field: darker than what's round it, as a place to write.
    static let well = Color.black.opacity(0.22)
    /// What the notes field says before anything is written in it: quieter than what's written, still 7.3:1.
    static let prompt = Color.white.opacity(0.72)

    /// The headline and other big words, rounded as the window's titles are.
    static func rounded(_ size: CGFloat, _ weight: Font.Weight = .bold) -> Font {
        .system(size: size, weight: weight, design: .rounded)
    }
}

/// The alert's backdrop: the Monitor's colour, a soft orange light behind the app's icon, and a darker foot. The
/// light is kept to the icon's corner (a page spreads its light wider): over the whole alert it would lift the choices
/// below 4.5:1.
struct AlertBackdrop: View {
    /// Whether there's the light, which is behind the icon: not on the minimized chip.
    var glows = true

    var body: some View {
        let colors = AlertLook.backdrop.colors
        ZStack(alignment: .topLeading) {
            LinearGradient(colors: [colors.top, colors.bottom], startPoint: .topLeading, endPoint: .bottomTrailing)
            if glows {
                RadialGradient(colors: [Theme.glow.opacity(0.18), .clear], center: .center, startRadius: 0, endRadius: 104)
                    .frame(width: 208, height: 208)
                    .offset(x: AlertLook.iconCentre - 104, y: AlertLook.iconCentre - 104)
            }
            LinearGradient(colors: [.clear, .black.opacity(0.22)], startPoint: .center, endPoint: .bottom)
        }
        .ignoresSafeArea()
    }
}

/// A choice in the alert as a frosted pill, which opens a menu of all the choices with the chosen one ticked. It's as
/// wide as what it says, and no wider than there's room for: a whole IPv6 address is cut short in its middle.
struct AlertPillMenu<Choices: View>: View {
    /// What the choice is about, for VoiceOver ("Connections").
    let title: String
    /// What's chosen.
    let value: String
    @ViewBuilder var choices: Choices

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 9, style: .continuous)
        Menu { choices } label: {
            HStack(spacing: 7) {
                Text(value)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Image(systemName: "chevron.up.chevron.down")
                    .font(.system(size: 9.5, weight: .bold))
                    .foregroundStyle(Theme.onBackdropSecondary)
                    .accessibilityHidden(true)
            }
            .font(.callout.weight(.semibold))
            .foregroundStyle(Theme.onBackdrop)
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .background {
                // As faint as the window's frosted pills, so white words on it read on a card.
                shape.fill(.white.opacity(0.1))
                shape.strokeBorder(.white.opacity(0.22))
            }
            .contentShape(shape)
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .accessibilityLabel(title)
        .accessibilityValue(value)
    }
}

/// A tick box in GuardDog's orange with its words beside it in white; the words tick it too.
struct AlertTick: View {
    let title: String
    @Binding var isOn: Bool

    init(_ title: String, isOn: Binding<Bool>) {
        self.title = title
        _isOn = isOn
    }

    var body: some View {
        HStack(spacing: 8) {
            Toggle(title, isOn: $isOn)
                .toggleStyle(TickBoxStyle())
            Button { isOn.toggle() } label: {
                Text(title)
                    .font(.callout)
                    .foregroundStyle(Theme.onBackdrop)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .buttonStyle(.plain)
            // The tick box says it to VoiceOver already.
            .accessibilityHidden(true)
        }
    }
}

/// What more the alert can show (Details, Warnings, what the developer says, Notes), as a frosted segmented row: one
/// at a time, or none. Choosing the one on show hides it.
struct AlertSectionBar: View {
    let sections: [AlertModel.Section]
    @Binding var selection: AlertModel.Section?

    var body: some View {
        let track = RoundedRectangle(cornerRadius: 11, style: .continuous)
        HStack(spacing: 2) {
            ForEach(sections, id: \.self) { section in
                segment(section)
            }
        }
        .padding(3)
        .background {
            track.fill(Theme.cardFill)
            track.strokeBorder(LinearGradient(colors: [.white.opacity(0.24), .white.opacity(0.06)], startPoint: .top, endPoint: .bottom))
        }
    }

    private func segment(_ section: AlertModel.Section) -> some View {
        let isOn = selection == section
        let shape = RoundedRectangle(cornerRadius: 8, style: .continuous)
        return Button { selection = isOn ? nil : section } label: {
            HStack(spacing: 6) {
                Image(systemName: section.symbol)
                    // Warnings' symbol in the backdrop's caution, so they're seen before they're opened.
                    .foregroundStyle(section == .warnings ? Theme.onBackdropCaution : Theme.onBackdrop)
                    .accessibilityHidden(true)
                Text(section.rawValue).lineLimit(1)
            }
            .font(.callout.weight(.semibold))
            .foregroundStyle(Theme.onBackdrop)
            .padding(.horizontal, 8)
            .frame(maxWidth: .infinity, minHeight: 28)
            .background {
                if isOn {
                    shape.fill(AlertLook.chosen)
                    shape.strokeBorder(.white.opacity(0.3))
                }
            }
            .contentShape(shape)
        }
        .buttonStyle(.plain)
        .help(isOn ? "Hide \(section.rawValue)" : "Show \(section.rawValue)")
        .accessibilityLabel(section.rawValue)
        // Its highlight says it's on show; VoiceOver hears it as chosen.
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }
}

extension AlertModel.Section {
    var symbol: String {
        switch self {
        case .details: "info.circle"
        case .warnings: "exclamationmark.triangle.fill"
        case .developer: "person.text.rectangle"
        case .notes: "note.text"
        }
    }
}

/// One line of the alert's details: its label on the left in the softer white, its value on the right in white, which
/// can be selected and copied.
struct AlertFact: View {
    let label: String
    let value: String
    var monospaced = false
    var tint = Theme.onBackdrop

    init(_ label: String, _ value: String, monospaced: Bool = false, tint: Color = Theme.onBackdrop) {
        self.label = label
        self.value = value
        self.monospaced = monospaced
        self.tint = tint
    }

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text(label)
                .font(.system(size: 12))
                .foregroundStyle(Theme.onBackdropSecondary)
                .frame(width: 84, alignment: .trailing)
            Text(value)
                .font(monospaced ? .code(12) : .system(size: 12))
                .foregroundStyle(tint)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .combine)
    }
}

/// A line about the answer under way, above the buttons: its symbol in a colour, its words in white.
struct AlertNote: View {
    let symbol: String
    var tint = Theme.onBackdropSecondary
    let text: String

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: symbol)
                .foregroundStyle(tint)
                .accessibilityHidden(true)
            Text(text)
                .foregroundStyle(Theme.onBackdrop)
                .fixedSize(horizontal: false, vertical: true)
        }
        .font(.system(size: 12))
        .accessibilityElement(children: .combine)
    }
}

/// A small frosted square with a symbol: the alert's Minimize.
struct AlertSquareButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        let shape = RoundedRectangle(cornerRadius: 8, style: .continuous)
        configuration.label
            .font(.system(size: 12, weight: .bold))
            .foregroundStyle(Theme.onBackdrop)
            .frame(width: 28, height: 28)
            .background {
                shape.fill(.white.opacity(configuration.isPressed ? 0.24 : 0.12))
                shape.strokeBorder(.white.opacity(0.18))
            }
            .contentShape(shape)
    }
}
