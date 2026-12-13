import SwiftUI

// What the Statistics and the DNS page draw on their backdrop, besides the shared pieces: a figure on a card with its
// icon tile, a frosted choice of a few, and a frosted search field. White words on these read at 4.5:1 or better on
// every backdrop, as a frosted pill's do.

/// One of the figures across the top of a page on a backdrop: its icon tile, the number big and rounded, and what it
/// counts, on a card. White words: 5.8:1 or better on a card on the connections' backdrop, the title (at 0.88) 4.9:1.
/// `inline` puts the tile beside the number, a step smaller, where the page has less room to spare.
struct FigureCard: View {
    let title: String
    let value: String
    let symbol: String
    var palette = TilePalette.orange
    var inline = false

    var body: some View {
        Group {
            if inline {
                HStack(spacing: 12) {
                    IconTile(symbol: symbol, palette: palette, size: 32)
                    VStack(alignment: .leading, spacing: 1) {
                        number(size: 22)
                        caption
                    }
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 12)
            } else {
                VStack(alignment: .leading, spacing: 4) {
                    IconTile(symbol: symbol, palette: palette, size: 30)
                        .padding(.bottom, 8)
                    number(size: 30)
                    caption
                }
                .padding(18)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .backdropCard(radius: 20)
        // Read as words, the title then the number: an element without a kind keeps no value.
        .accessibilityElement(children: .ignore)
        .accessibilityAddTraits(.isStaticText)
        .accessibilityLabel(title)
        .accessibilityValue(value)
    }

    private func number(size: CGFloat) -> some View {
        Text(value)
            .font(.system(size: size, weight: .bold, design: .rounded))
            .monospacedDigit()
            .foregroundStyle(Theme.onBackdrop)
            .lineLimit(1)
            .minimumScaleFactor(0.6)
    }

    private var caption: some View {
        Text(title)
            .font(.callout)
            .foregroundStyle(Theme.onBackdropSecondary)
            .lineLimit(1)
            .minimumScaleFactor(0.85)
    }
}

/// Figure cards side by side, as wide as one another and as tall as the tallest: in one row when the page is wide
/// enough for `minimumWidth` each, else in as few rows as fit, as even as they can be (three and two, not four and one).
struct FigureRow: View {
    let cards: [FigureCard]
    /// How wide the row can be.
    let width: CGFloat
    var minimumWidth: CGFloat = 130
    var spacing: CGFloat = 14

    var body: some View {
        let count = max(1, cards.count)
        let fits = max(1, min(count, Int((width + spacing) / (minimumWidth + spacing))))
        let rows = (count + fits - 1) / fits
        let perRow = (count + rows - 1) / rows
        VStack(spacing: spacing) {
            ForEach(Array(stride(from: 0, to: cards.count, by: perRow)), id: \.self) { start in
                HStack(spacing: spacing) {
                    ForEach(start ..< start + perRow, id: \.self) { index in
                        if index < cards.count {
                            cards[index]
                        } else {
                            Color.clear.frame(maxWidth: .infinity)
                        }
                    }
                }
                .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

/// A choice of a few on a backdrop, as HealthyPaws' Statistics choose their time: frosted segments, the chosen one
/// white with dark words (17:1). VoiceOver hears a standard picker, named `label`, whose choices have their full titles.
struct FrostedPicker<Value: Hashable>: View {
    struct Choice {
        let value: Value
        let title: String
        /// What's shown when there's little room, if it's shorter.
        var short: String?
    }

    let label: String
    @Binding var selection: Value
    let choices: [Choice]
    /// The short titles, for a narrow page.
    var short = false
    /// A step smaller, for a bar over a list.
    var compact = false
    @Namespace private var chosen
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        HStack(spacing: 2) {
            ForEach(Array(choices.enumerated()), id: \.offset) { _, choice in
                let selected = choice.value == selection
                Button { selection = choice.value } label: {
                    Text(short ? choice.short ?? choice.title : choice.title)
                        .font(.system(size: compact ? 12 : 13, weight: .semibold))
                        .foregroundStyle(selected ? Theme.pawInk : Theme.onBackdrop)
                        .lineLimit(1)
                        .padding(.horizontal, compact ? 11 : 14)
                        .padding(.vertical, compact ? 4 : 6)
                        .background {
                            if selected { Capsule().fill(.white).matchedGeometryEffect(id: "chosen", in: chosen) }
                        }
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(3)
        .background {
            Capsule().fill(.white.opacity(0.1))
            Capsule().strokeBorder(.white.opacity(0.22))
        }
        .fixedSize()
        .animation(reduceMotion ? nil : .smooth(duration: 0.25), value: selection)
        .accessibilityRepresentation {
            // Its label names the control, rather than standing beside it as words of its own.
            Picker(label, selection: $selection) {
                ForEach(Array(choices.enumerated()), id: \.offset) { _, choice in Text(choice.title).tag(choice.value) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
        }
    }
}

/// A search field on a backdrop: frosted, with white words, its prompt at 0.88 (4.5:1 or better), and a button that
/// empties it.
struct FrostedSearchField: View {
    let prompt: String
    @Binding var text: String
    var submit: () -> Void = {}

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 9, style: .continuous)
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(Theme.onBackdropSecondary)
                .accessibilityHidden(true)
            TextField(prompt, text: $text, prompt: Text(prompt).foregroundStyle(Theme.onBackdropSecondary))
                .textFieldStyle(.plain)
                .font(.gd(12.5))
                .foregroundStyle(Theme.onBackdrop)
                .onSubmit(submit)
                .accessibilityLabel(prompt)
            if !text.isEmpty {
                Button { text = "" } label: {
                    Image(systemName: "xmark.circle.fill").font(.system(size: 12))
                }
                .buttonStyle(.plain)
                .foregroundStyle(Theme.onBackdropSecondary)
                .help("Clear the Search")
                .accessibilityLabel("Clear the Search")
            }
        }
        .padding(.horizontal, 10)
        .frame(height: 30)
        .background {
            shape.fill(.white.opacity(0.1))
            shape.strokeBorder(.white.opacity(0.22))
        }
    }
}
