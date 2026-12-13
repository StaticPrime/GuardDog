import AppKit
import SwiftUI

/// Help ▸ Keyboard Shortcuts: every shortcut, by where it works. It lists every key equivalent the menu bar has
/// (`MenuBuilder`) beyond the usual ones (Undo, Cut, Copy, Paste, Hide, Quit), and the connection alert's keys
/// (`AlertPanelController`).
@MainActor
enum KeyboardShortcutsSheet {
    static let groups: [(String, [(String, String)])] = [
        ("Connections", [
            ("Show the map, with the apps beside it", "⌃⌘1"), ("Show the details: the chart, the list and the log", "⌃⌘2"),
            ("Show the statistics", "⌃⌘3"),
            ("Search apps, hosts, addresses and rules (in the Map view, the field over the list)", "⌘F"),
            ("Clear the Map view’s search field, then go to its list", "Esc"), ("Go from the Map view’s search field to its list", "↓ or Return"),
            ("Open or close an app’s hosts", "→ / ←, or double-click"),
            ("Add a row to those chosen, or take it away", "⌘-click"), ("Choose the rows between", "⇧-click"),
            ("Copy the chosen rows’ names", "⌘C"), ("Allow the chosen rows", "⌥⌘A"),
            ("Deny the chosen rows", "⌥⌘D"), ("Show the rules for the chosen app", "⌘R"),
            ("Focus the list on the chosen row", "⌥⌘F"), ("Show or hide the log under the list", "⌘L"),
            ("Show the rules that decided the chosen row", "⌥⌘R"), ("List only what happens from now on, or everything again", "⌘K"),
            ("Show a shorter or a longer time on the chart", "⌘+ / ⌘−"), ("Go to the first or the last page of the chart", "⌘-click ‹ or ›"),
            ("Show the chart’s data per second", "Hold ⌥"), ("Zoom the map, then move it", "Pinch or ⌘-scroll, then drag"),
            ("Zoom the map in or out, after clicking it", "+ / −"), ("Add a place on the map to those chosen, or take it out", "⌘-click or ⇧-click"),
        ]),
        ("Rules", [
            ("New rule", "⌘N"), ("Edit the chosen rule", "Return or double-click"), ("Delete the chosen rules", "Delete"),
            ("Open the chosen group, profile or blocklist", "Return or double-click"),
            ("Rename the chosen network", "Return or double-click"), ("Cancel renaming", "Esc"),
            ("Import rules", "⇧⌘I"), ("Export rules", "⇧⌘E"),
        ]),
        ("Connection Alerts", [
            ("Allow", "Return"), ("Deny", "Esc or ⌘."), ("Allow or deny once", "⇧Return or ⇧Esc"),
            ("Allow or deny for ever", "⌥Return or ⌥Esc"), ("Widen or narrow the connections it covers", "↑ / ↓"),
            ("Any server, the domain, the narrowest choice", "A, N, S"), ("A shorter or a longer time", "← / →"),
            ("Once, until quit, until logout, until restart", "O, Q, L, R"), ("1 minute, 5 minutes, an hour, 24 hours", "0, 5, H, T"),
            ("Forever", "1 or F"), ("In the profile that’s on, or in every profile", "P"),
            ("Details, warnings, the developer’s explanation, notes", "D, W, I, C"), ("Minimize the alert", "⌘M"),
        ]),
        ("Filter", [
            ("Ask", "⌥⌘1"), ("Allow Silently", "⌥⌘2"), ("Deny Silently", "⌥⌘3"),
        ]),
        ("Menu Bar Panel", [
            ("Frame ten seconds of the panel’s chart", "Point at the chart"), ("Frame 30 seconds, 50 seconds or all five minutes", "Hold ⌘, ⌥ or ⌥⌘"),
            ("Show the time framed in the Monitor", "Click"), ("Close the panel", "Esc"),
        ]),
        ("Windows", [
            ("Monitor", "⌘1"), ("Rules", "⌘2"), ("To Review", "⌘3"), ("Blocklists", "⌘4"), ("Networks", "⌘5"), ("Clean Up", "⌘6"),
            ("DNS", "⌘7"), ("Show or hide the sidebar", "⌃⌘S"), ("Show or hide the inspector", "⌃⌘I"), ("The main window", "⌘0"),
            ("Minimize the window", "⌘M"), ("Close the window", "⌘W"), ("Full screen", "⌃⌘F"), ("Settings", "⌘,"),
            ("Keyboard Shortcuts", "⌘/"),
        ]),
    ]

    static func show(over window: NSWindow?) {
        let closer = SheetCloser()
        let host = NSHostingController(rootView: ShortcutsView(closer: closer))
        let sheet = NSWindow(contentViewController: host)
        sheet.title = "Keyboard Shortcuts"
        sheet.styleMask = [.titled, .closable]
        closer.window = sheet
        if let window { window.beginSheet(sheet) } else { sheet.center(); sheet.makeKeyAndOrderFront(nil) }
    }
}

/// The shortcuts in the look of GuardDog's other sheets: the pug and the title in big rounded type, then each place's
/// shortcuts on a panel of their own under its icon tile, each key on a key cap.
private struct ShortcutsView: View {
    let closer: SheetCloser

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 12) {
                Pug(size: 46)
                Text("Keyboard Shortcuts")
                    .font(.system(size: 22, weight: .bold, design: .rounded))
                    .foregroundStyle(Theme.textPrimary)
                    .accessibilityAddTraits(.isHeader)
            }
            .padding(.horizontal, 18)
            .padding(.top, 14)
            .padding(.bottom, 10)
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    ForEach(KeyboardShortcutsSheet.groups, id: \.0) { group in
                        VStack(alignment: .leading, spacing: 8) {
                            HStack(spacing: 8) {
                                IconTile(symbol: Self.symbol(group.0), palette: Self.palette(group.0), size: 22)
                                Text(group.0).font(.gd(13, .semibold)).foregroundStyle(Theme.textPrimary)
                            }
                            .accessibilityAddTraits(.isHeader)
                            VStack(spacing: 0) {
                                ForEach(Array(group.1.enumerated()), id: \.offset) { index, item in
                                    if index > 0 { Rectangle().fill(Theme.divider).frame(height: 1).padding(.leading, 12) }
                                    row(item.0, item.1)
                                }
                            }
                            .background(Theme.surface, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Theme.divider))
                        }
                    }
                }
                .padding(.horizontal, 18)
                .padding(.bottom, 16)
            }
            HStack {
                Spacer()
                PawButton("Done", look: .orange, compact: true) { closer.close() }
                    .keyboardShortcut(.defaultAction)
                    // Esc closes it too: a button can have only one key, so an unseen one has Esc.
                    .background {
                        Button("Close") { closer.close() }
                            .keyboardShortcut(.cancelAction)
                            .opacity(0)
                            .accessibilityHidden(true)
                    }
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 12)
            .overlay(alignment: .top) { Rectangle().fill(Theme.divider).frame(height: 1) }
        }
        .frame(width: 520, height: 520)
        .background(Theme.canvas)
    }

    /// What it does, and its keys on a key cap.
    private func row(_ what: String, _ keys: String) -> some View {
        HStack(spacing: 12) {
            Text(what)
                .font(.gd(12.5))
                .foregroundStyle(Theme.textPrimary)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 8)
            Text(keys)
                .font(.gd(12, .medium))
                .foregroundStyle(Theme.textPrimary)
                .padding(.horizontal, 7)
                .padding(.vertical, 2)
                .background(Theme.bar, in: RoundedRectangle(cornerRadius: 5, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 5, style: .continuous).strokeBorder(Theme.divider))
                .fixedSize()
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 7)
        .accessibilityElement(children: .combine)
    }

    private static func symbol(_ group: String) -> String {
        switch group {
        case "Connections": "network"
        case "Rules": "list.bullet"
        case "Connection Alerts": "bell.fill"
        case "Filter": "shield.lefthalf.filled"
        case "Menu Bar Panel": "menubar.rectangle"
        default: "macwindow"
        }
    }

    private static func palette(_ group: String) -> TilePalette {
        switch group {
        case "Connections": .blue
        case "Rules": .orange
        case "Connection Alerts": .amber
        case "Filter": .teal
        case "Menu Bar Panel": .violet
        default: .slate
        }
    }
}
