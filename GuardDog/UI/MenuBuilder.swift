import AppKit
import GuardDogKit

/// Builds the menu bar: GuardDog, File, Edit, View, Connection, Filter, Window and Help. Commands travel the responder
/// chain: the connection list answers Copy, the rules table Delete, and the main window (`MainWindowController`) the rest.
///
/// Every key equivalent is the menu bar's only one: a hidden item still answers its key equivalent, so two items may
/// never share one.
enum MenuBuilder {
    typealias W = MainWindowController

    static func item(_ title: String, _ action: Selector?, _ key: String = "", _ modifiers: NSEvent.ModifierFlags = .command,
                     symbol: String? = nil) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
        item.keyEquivalentModifierMask = key.isEmpty ? [] : modifiers
        if let symbol { item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil) }
        return item
    }

    static func makeMainMenu() -> NSMenu {
        let main = NSMenu(title: "Main")
        let appItem = NSMenuItem()
        appItem.submenu = makeAppMenu()
        main.addItem(appItem)
        let menus: [(String, [NSMenuItem])] = [
            ("File", fileItems()), ("Edit", editItems()), ("View", viewItems()), ("Connection", connectionItems()),
            ("Filter", filterItems()),
        ]
        for (title, items) in menus {
            let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
            let menu = NSMenu(title: title)
            items.forEach(menu.addItem)
            item.submenu = menu
            main.addItem(item)
        }
        let windowItem = NSMenuItem(title: "Window", action: nil, keyEquivalent: "")
        let windowMenu = makeWindowMenu()
        windowItem.submenu = windowMenu
        main.addItem(windowItem)
        NSApp.windowsMenu = windowMenu
        let helpItem = NSMenuItem(title: "Help", action: nil, keyEquivalent: "")
        let helpMenu = NSMenu(title: "Help")
        helpMenu.addItem(item("Keyboard Shortcuts", #selector(W.showKeyboardShortcuts(_:)), "/", symbol: "keyboard"))
        helpMenu.addItem(.separator())
        helpMenu.addItem(item("Uninstall GuardDog…", #selector(AppDelegate.uninstallGuardDog(_:)), symbol: "trash"))
        helpItem.submenu = helpMenu
        main.addItem(helpItem)
        NSApp.helpMenu = helpMenu
        return main
    }

    static func makeAppMenu() -> NSMenu {
        let menu = NSMenu(title: "GuardDog")
        menu.addItem(item("About GuardDog", #selector(AppDelegate.showAboutWindow(_:))))
        menu.addItem(item("Check for Updates…", #selector(AppDelegate.checkForUpdates(_:))))
        menu.addItem(.separator())
        menu.addItem(item("Settings…", #selector(AppDelegate.showSettings(_:)), ","))
        menu.addItem(.separator())
        let services = NSMenuItem(title: "Services", action: nil, keyEquivalent: "")
        let servicesMenu = NSMenu(title: "Services")
        services.submenu = servicesMenu
        NSApp.servicesMenu = servicesMenu
        menu.addItem(services)
        menu.addItem(.separator())
        menu.addItem(item("Hide GuardDog", #selector(NSApplication.hide(_:)), "h"))
        menu.addItem(item("Hide Others", #selector(NSApplication.hideOtherApplications(_:)), "h", [.command, .option]))
        menu.addItem(item("Show All", #selector(NSApplication.unhideAllApplications(_:))))
        menu.addItem(.separator())
        menu.addItem(item("Quit GuardDog", #selector(NSApplication.terminate(_:)), "q"))
        return menu
    }

    static func makeWindowMenu() -> NSMenu {
        let menu = NSMenu(title: "Window")
        menu.addItem(item("Minimize", #selector(NSWindow.performMiniaturize(_:)), "m"))
        menu.addItem(item("Zoom", #selector(NSWindow.performZoom(_:))))
        menu.addItem(item("Float on Top", #selector(W.toggleFloatOnTop(_:))))
        menu.addItem(.separator())
        menu.addItem(item("GuardDog", #selector(AppDelegate.showMainWindow(_:)), "0"))
        menu.addItem(.separator())
        menu.addItem(item("Bring All to Front", #selector(NSApplication.arrangeInFront(_:))))
        return menu
    }

    private static func fileItems() -> [NSMenuItem] {
        [
            item("New Rule…", #selector(W.newRule(_:)), "n", symbol: "plus"),
            .separator(),
            item("Import Rules…", #selector(W.importRules(_:)), "i", [.command, .shift], symbol: "square.and.arrow.down"),
            item("Import from Another Firewall…", #selector(W.importFromAnotherFirewall(_:)), symbol: "square.and.arrow.down.on.square"),
            item("Export Rules…", #selector(W.exportRules(_:)), "e", [.command, .shift], symbol: "square.and.arrow.up"),
            .separator(),
            item("Import Blocklists…", #selector(W.importBlocklists(_:)), symbol: "hand.raised"),
            item("Export Blocklists…", #selector(W.exportBlocklists(_:)), symbol: "hand.raised.square"),
            .separator(),
            item("Back Up…", #selector(W.backUp(_:)), symbol: "externaldrive"),
            item("Restore…", #selector(W.restoreBackup(_:)), symbol: "clock.arrow.circlepath"),
            .separator(),
            item("Close", #selector(NSWindow.performClose(_:)), "w"),
        ]
    }

    private static func editItems() -> [NSMenuItem] {
        [
            item("Undo", Selector(("undo:")), "z"),
            item("Redo", Selector(("redo:")), "z", [.command, .shift]),
            .separator(),
            item("Cut", #selector(NSText.cut(_:)), "x"),
            item("Copy", #selector(NSText.copy(_:)), "c"),
            item("Paste", #selector(NSText.paste(_:)), "v"),
            item("Select All", #selector(NSText.selectAll(_:)), "a"),
            item("Delete", #selector(NSText.delete(_:))),
            .separator(),
            item("Find…", #selector(W.focusSearch(_:)), "f"),
        ]
    }

    private static func viewItems() -> [NSMenuItem] {
        let pages: [NSMenuItem] = [
            item("Monitor", #selector(W.showMonitor(_:)), "1", symbol: "network"),
            item("Rules", #selector(W.showRules(_:)), "2", symbol: "list.bullet.rectangle"),
            item("To Review", #selector(W.showToReview(_:)), "3", symbol: "checkmark.shield"),
            item("Blocklists", #selector(W.showBlocklists(_:)), "4", symbol: SidebarSymbols.blocklists),
            item("Networks", #selector(W.showNetworks(_:)), "5", symbol: SidebarSymbols.networks),
            item("Clean Up", #selector(W.showCleanUp(_:)), "6", symbol: SidebarSymbols.cleanUp),
            item("DNS", #selector(W.showDNS(_:)), "7", symbol: SidebarSymbols.dns),
            .separator(),
        ]
        let rest: [NSMenuItem] = [
            .separator(),
            item("Show Log", #selector(W.toggleLog(_:)), "l", symbol: "list.bullet.rectangle.portrait"),
            groupByItem(),
            sortByItem(),
            .separator(),
            item("From Now", #selector(W.toggleFromNow(_:)), "k", symbol: "stopwatch"),
            item("Zoom In", #selector(W.zoomIn(_:)), "+", symbol: "plus.magnifyingglass"),
            zoomInTwin(),
            item("Zoom Out", #selector(W.zoomOut(_:)), "-", symbol: "minus.magnifyingglass"),
            .separator(),
            item("Show Sidebar", #selector(NSSplitViewController.toggleSidebar(_:)), "s", [.command, .control]),
            item("Show Inspector", #selector(W.toggleInspector(_:)), "i", [.command, .control]),
            .separator(),
            item("Enter Full Screen", #selector(NSWindow.toggleFullScreen(_:)), "f", [.command, .control]),
        ]
        return pages + layoutItems(keys: true) + rest
    }

    /// View ▸ Map (⌃⌘1), Details (⌃⌘2) and Statistics (⌃⌘3): the Monitor's layouts. The menu bar's copy has the key
    /// equivalents; the toolbar's View (as a menu, in a narrow window's overflow) doesn't, so no key equivalent is used
    /// twice.
    static func layoutItems(keys: Bool) -> [NSMenuItem] {
        MonitorLayout.allCases.map { layout in
            item(layout.title, layoutAction(layout), keys ? layoutKey(layout) : "", layoutModifiers, symbol: layout.symbol)
        }
    }

    /// The toolbar's View as a menu.
    static func layoutMenu() -> NSMenu {
        let menu = NSMenu(title: "View")
        layoutItems(keys: false).forEach(menu.addItem)
        return menu
    }

    static func layoutAction(_ layout: MonitorLayout) -> Selector {
        switch layout {
        case .map: #selector(W.showMapLayout(_:))
        case .details: #selector(W.showDetailsLayout(_:))
        case .statistics: #selector(W.showStatisticsLayout(_:))
        }
    }

    /// The layouts' keys, with ⌃⌘: ⌘1 to ⌘7 choose the pages, and ⌥⌘1 to ⌥⌘3 the modes.
    static let layoutModifiers: NSEvent.ModifierFlags = [.command, .control]

    static func layoutKey(_ layout: MonitorLayout) -> String {
        switch layout {
        case .map: "1"
        case .details: "2"
        case .statistics: "3"
        }
    }

    /// A layout's shortcut as the menus show it ("⌃⌘1"), for tips and Keyboard Shortcuts.
    static func layoutShortcut(_ layout: MonitorLayout) -> String { "⌃⌘" + layoutKey(layout) }

    /// ⌘= zooms in too, as ⌘+ is typed without ⇧ on many keyboards: an item that's never shown, for its key alone.
    private static func zoomInTwin() -> NSMenuItem {
        let twin = item("Zoom In", #selector(W.zoomIn(_:)), "=")
        twin.isHidden = true
        twin.allowsKeyEquivalentWhenHidden = true
        return twin
    }

    /// View ▸ Group By ▸ App, Domain, Country.
    private static func groupByItem() -> NSMenuItem {
        let item = NSMenuItem(title: "Group By", action: nil, keyEquivalent: "")
        let menu = NSMenu(title: "Group By")
        menu.addItem(self.item("App", #selector(W.groupByApp(_:))))
        menu.addItem(self.item("Domain", #selector(W.groupByDomain(_:))))
        menu.addItem(self.item("Country", #selector(W.groupByCountry(_:))))
        item.submenu = menu
        return item
    }

    /// View ▸ Sort By ▸ Name, Traffic, Connections, Last Active, Denied: the connection list's order, as its column titles
    /// set it.
    private static func sortByItem() -> NSMenuItem {
        let item = NSMenuItem(title: "Sort By", action: nil, keyEquivalent: "")
        let menu = NSMenu(title: "Sort By")
        let orders: [(String, TrafficOrder)] = [("Name", .name), ("Traffic", .traffic), ("Connections", .connections), ("Last Active", .lastActivity),
                                                ("Denied", .denials)]
        for (title, order) in orders {
            let entry = self.item(title, #selector(W.sortConnections(_:)))
            entry.representedObject = order.rawValue
            menu.addItem(entry)
        }
        item.submenu = menu
        return item
    }

    /// The Connection menu: what the list's context menu does, from the keyboard.
    private static func connectionItems() -> [NSMenuItem] {
        [
            item("Allow", #selector(W.allowSelection(_:)), "a", [.command, .option], symbol: "checkmark.circle"),
            item("Deny", #selector(W.denySelection(_:)), "d", [.command, .option], symbol: "xmark.circle"),
            item("Allow for 5 Minutes", #selector(W.allowSelectionForAWhile(_:))),
            item("Deny for 5 Minutes", #selector(W.denySelectionForAWhile(_:))),
            item("Allow for 1 Hour", #selector(W.allowSelectionForAnHour(_:))),
            item("Deny for 1 Hour", #selector(W.denySelectionForAnHour(_:))),
            item("Allow Until Logout", #selector(W.allowSelectionUntilLogout(_:))),
            item("Deny Until Logout", #selector(W.denySelectionUntilLogout(_:))),
            .separator(),
            item("Show Rules", #selector(W.showRulesForSelection(_:)), "r"),
            recentlyUsedRulesItem(),
            item("Focus on This", #selector(W.focusOnSelection(_:)), "f", [.command, .option], symbol: "scope"),
            .separator(),
            item("Delete Rule…", #selector(W.deleteRuleForSelection(_:)), symbol: "minus.circle"),
            item("Reset…", #selector(W.resetSelection(_:)), symbol: "arrow.counterclockwise"),
            item("Show in Blocklist", #selector(W.showSelectionInBlocklist(_:)), symbol: SidebarSymbols.blocklist),
            .separator(),
            copyItem(),
            item("Show in Finder", #selector(W.showSelectionInFinder(_:)), symbol: "folder"),
            item(HealthyPaws.scanTitle, #selector(W.scanSelectionWithHealthyPaws(_:)), symbol: "cross.case"),
            captureItem(),
            .separator(),
            item("Hide Connections…", #selector(W.hideSelection(_:)), symbol: "eye.slash"),
            item("Remove from List…", #selector(W.removeSelectionFromList(_:)), symbol: "trash"),
        ]
    }

    /// Connection ▸ Show Recently Used Rules: Show Rules' twin while ⌥ is held (⌥⌘R).
    private static func recentlyUsedRulesItem() -> NSMenuItem {
        let recent = item("Show Recently Used Rules", #selector(W.showRecentlyUsedRulesForSelection(_:)), "r", [.command, .option])
        recent.isAlternate = true
        return recent
    }

    /// Connection ▸ Capture Traffic…: the chosen app's traffic into a pcap file (`CaptureController`).
    private static func captureItem() -> NSMenuItem {
        let capture = item(CaptureController.title, #selector(CaptureController.captureSelectedApp(_:)), symbol: "record.circle")
        capture.target = CaptureController.shared
        return capture
    }

    /// Connection ▸ Copy ▸ Domain, IP Address, Path. (Edit ▸ Copy copies the name.)
    private static func copyItem() -> NSMenuItem {
        let item = NSMenuItem(title: "Copy", action: nil, keyEquivalent: "")
        item.image = NSImage(systemSymbolName: "doc.on.doc", accessibilityDescription: nil)
        let menu = NSMenu(title: "Copy")
        menu.addItem(self.item("Domain", #selector(W.copySelectionDomain(_:))))
        menu.addItem(self.item("IP Address", #selector(W.copySelectionAddresses(_:))))
        menu.addItem(self.item("Path", #selector(W.copySelectionPath(_:))))
        item.submenu = menu
        return item
    }

    private static func filterItems() -> [NSMenuItem] {
        let profiles = NSMenuItem(title: "Profiles", action: nil, keyEquivalent: "")
        profiles.image = NSImage(systemSymbolName: SidebarSymbols.profiles, accessibilityDescription: nil)
        profiles.submenu = profilesMenu()
        return modeItems(keys: true) + [
            .separator(),
            profiles,
            .separator(),
            item("Open Network Extension Settings", #selector(W.openExtensionSettings(_:))),
            item("Reinstall Network Filter…", #selector(W.reinstallFilter(_:))),
        ]
    }

    /// The modes and the filter switch. The menu bar's copy has the key equivalents; the toolbar's Mode menu doesn't,
    /// so no key equivalent is used twice.
    private static func modeItems(keys: Bool) -> [NSMenuItem] {
        [
            item(FilterMode.ask.title, #selector(W.setModeAsk(_:)), keys ? "1" : "", [.command, .option]),
            item(FilterMode.allowSilently.title, #selector(W.setModeAllowSilently(_:)), keys ? "2" : "", [.command, .option]),
            item(FilterMode.denySilently.title, #selector(W.setModeDenySilently(_:)), keys ? "3" : "", [.command, .option]),
            .separator(),
            item("Turn Filter Off", #selector(W.toggleFilter(_:))),
            item("Turn Filter Off for 5 Minutes", #selector(W.filterOffForAWhile(_:))),
        ]
    }

    /// The toolbar's Mode menu.
    static func modeMenu() -> NSMenu {
        let menu = NSMenu(title: "Mode")
        modeItems(keys: false).forEach(menu.addItem)
        return menu
    }

    /// Filter ▸ Profiles and the toolbar's Profile menu: No Profile, each profile, and Edit Profiles. Made again each
    /// time it opens, from the profiles there are then.
    static func profilesMenu() -> NSMenu {
        let menu = NSMenu(title: "Profiles")
        menu.delegate = ProfilesMenuDelegate.shared
        ProfilesMenuDelegate.shared.menuNeedsUpdate(menu)
        return menu
    }

    /// Every key equivalent in a menu and its submenus, with its modifiers: for checking none is used twice.
    static func keyEquivalents(in menu: NSMenu) -> [String] {
        menu.items.flatMap { item -> [String] in
            var keys: [String] = []
            if !item.keyEquivalent.isEmpty {
                keys.append("\(item.keyEquivalentModifierMask.rawValue)-\(item.keyEquivalent.lowercased())\(item.keyEquivalent != item.keyEquivalent.lowercased() ? "⇧" : "")")
            }
            if let submenu = item.submenu { keys += keyEquivalents(in: submenu) }
            return keys
        }
    }
}

/// Fills a Profiles menu with the profiles there are.
@MainActor
final class ProfilesMenuDelegate: NSObject, NSMenuDelegate {
    static let shared = ProfilesMenuDelegate()

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        let none = MenuBuilder.item("No Profile", #selector(MainWindowController.activateProfileItem(_:)))
        menu.addItem(none)
        let profiles = (NSApp.delegate as? AppDelegate)?.app?.state.library.profiles ?? []
        if !profiles.isEmpty { menu.addItem(.separator()) }
        for profile in profiles {
            let item = MenuBuilder.item(profile.name, #selector(MainWindowController.activateProfileItem(_:)))
            item.representedObject = profile.id
            if let mode = profile.mode { item.toolTip = "Sets the mode to \(mode.title)" }
            menu.addItem(item)
        }
        menu.addItem(.separator())
        menu.addItem(MenuBuilder.item("Edit Profiles…", #selector(MainWindowController.showProfiles(_:))))
    }
}
