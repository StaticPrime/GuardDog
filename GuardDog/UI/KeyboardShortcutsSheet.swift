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

private struct ShortcutsView: View {
    let closer: SheetCloser

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("Keyboard Shortcuts").font(.gd(16, .bold)).padding(16)
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    ForEach(KeyboardShortcutsSheet.groups, id: \.0) { group in
                        VStack(alignment: .leading, spacing: 5) {
                            Text(group.0).font(.gd(12, .semibold)).foregroundStyle(Theme.textSecondary)
                            ForEach(group.1, id: \.0) { item in
                                HStack {
                                    Text(item.0).font(.gd(12.5))
                                    Spacer()
                                    Text(item.1).font(.gd(12.5, .medium)).foregroundStyle(Theme.textSecondary)
                                }
                            }
                        }
                    }
                }
                .padding(16)
            }
            Divider()
            HStack {
                Spacer()
                Button("Done") { closer.close() }
                    .keyboardShortcut(.defaultAction)
                    // Esc closes it too: a button can have only one key, so an unseen one has Esc.
                    .background {
                        Button("Close") { closer.close() }
                            .keyboardShortcut(.cancelAction)
                            .opacity(0)
                            .accessibilityHidden(true)
                    }
            }
            .padding(12)
        }
        .frame(width: 480, height: 460)
    }
}
