import GuardDogKit
import SwiftUI

// What the Organize pages (Clean Up, the rule groups, the blocklists, the profiles and the networks) and their sheets are
// drawn with, on a panel that follows the Mac's light or dark, as TidyPaws' and HealthyPaws' lists and sheets are: a
// name beside its icon tile, a bar along a page's foot with the one thing to do as a paw button, and a sheet's tile and
// title across its top. Everything here is in `Theme`'s colours, which read at 4.5:1 or better on the panel, its bars
// and the sheets' ground in both looks.

/// The tiles' colours for what the Organize pages list.
enum OrganizeTiles {
    /// A group: the person's own in GuardDog's orange, one that comes with GuardDog in the shield's blue, and one
    /// subscribed to in violet.
    static func group(_ group: RuleGroup) -> TilePalette {
        switch group.kind {
        case .local: .orange
        case .factory: .blue
        case .remote: .violet
        }
    }

    /// A blocklist denies, so it's coral.
    static let blocklist = TilePalette.coral
    static let profile = TilePalette.teal
    static let network = TilePalette.blue

    /// The sidebar's symbols for a list and a profile are drawn in a square already: on a tile, the symbol alone.
    static let blocklistSymbol = "hand.raised.fill"
    static let profileSymbol = "person.fill"
}

/// A name in one of the lists, beside its icon tile, and a word or two after it. While what it names is off, the
/// tile is slate and the name is in the quieter grey (not faded, so it still reads at 4.5:1 or better).
struct TiledName: View {
    let name: String
    let symbol: String
    var palette = TilePalette.orange
    var isOn = true
    var detail: String?

    var body: some View {
        HStack(spacing: 8) {
            IconTile(symbol: symbol, palette: isOn ? palette : .slate, size: 20)
            Text(name).foregroundStyle(isOn ? Theme.textPrimary : Theme.textSecondary).lineLimit(1)
            if let detail {
                Text(detail).foregroundStyle(Theme.textSecondary).lineLimit(1)
            }
        }
        // A row a little taller than the table's own, as the lists in TidyPaws and HealthyPaws are.
        .padding(.vertical, 3)
    }
}

/// Along the foot of a page's panel: a line about the page, then what else can be done and the one thing to do next,
/// as GuardDog's orange paw button.
struct PageFoot<Buttons: View>: View {
    var note: String?
    @ViewBuilder var buttons: Buttons

    var body: some View {
        HStack(spacing: 12) {
            if let note {
                Image(systemName: "pawprint.fill")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(Theme.accentText)
                    .accessibilityHidden(true)
                Text(note)
                    .font(.gd(12))
                    .foregroundStyle(Theme.textSecondary)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 8)
            buttons
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .frame(minHeight: 56)
        .background(Theme.bar)
        .overlay(alignment: .top) { Rectangle().fill(Theme.divider).frame(height: 1) }
    }
}

// MARK: Sheets

/// What the sheets are drawn on.
enum SheetLook {
    /// A sheet's ground, the rule editor's: the canvas in light; in dark, a step lighter than the window's panels, so the
    /// sheet stands off the dark window behind it. Its words read at 11.3:1 on it in dark (secondary 6.9:1, the
    /// quietest 5.4:1, a warning 8.7:1, a failure 5.9:1), and at 15.3:1 in light (6.9:1, 5.2:1, 5.5:1, 5.8:1).
    static let ground = Theme.dynamic(light: 0xF4F6F9, dark: 0x2A2B2F)
    /// What its switches are filled with: GuardDog's orange, 4.3:1 against the light ground and 3.1:1 against the dark.
    static let tint = Theme.tickFill
    /// The lists in a sheet sit on the panels' own colour, as the window's lists do, so their tick boxes keep the
    /// contrast they were measured at.
    static let card = Theme.surface
}

/// A sheet in the shared look: its tile and title across the top (a sheet shows no title bar), what it holds, and its
/// foot, on a solid ground that follows the Mac's light or dark (`SheetLook`).
struct SheetFrame<Content: View, Foot: View>: View {
    let title: String
    let symbol: String
    var palette = TilePalette.orange
    var subtitle: String?
    @ViewBuilder var content: Content
    @ViewBuilder var foot: Foot

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .top, spacing: 14) {
                IconTile(symbol: symbol, palette: palette, size: 42)
                VStack(alignment: .leading, spacing: 4) {
                    Text(title)
                        .font(.system(size: 22, weight: .bold, design: .rounded))
                        .foregroundStyle(Theme.textPrimary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .accessibilityAddTraits(.isHeader)
                    if let subtitle {
                        Text(subtitle)
                            .font(.gd(13))
                            .foregroundStyle(Theme.textSecondary)
                            .lineLimit(3)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 24)
            .padding(.top, 20)
            .padding(.bottom, 6)
            content
            Rectangle().fill(Theme.divider).frame(height: 1)
            foot
        }
        .background(SheetLook.ground)
        .tint(SheetLook.tint)
    }
}

extension View {
    /// A grouped form in a sheet, on the sheet's own ground.
    func sheetForm() -> some View {
        formStyle(.grouped).scrollContentBackground(.hidden)
    }

    /// A sheet's button that isn't the one thing to do, such as Cancel: a pill as tall as the paw button beside it, as
    /// in the rule editor.
    func sheetPill() -> some View {
        buttonStyle(PanelPillStyle(large: true))
    }

    /// The words under a section of a sheet's form.
    func sheetNote() -> some View {
        font(.gd(11.5)).foregroundStyle(Theme.textSecondary).fixedSize(horizontal: false, vertical: true)
    }
}
