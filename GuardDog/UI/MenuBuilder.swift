import AppKit

/// Builds the menu bar: GuardDog, File, Edit, View, Filter, Window and Help. Commands travel the responder chain: the
/// connection list answers Copy, and the main window (`MainWindowController`) the rest.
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
            ("File", fileItems()), ("Edit", editItems()), ("View", viewItems()), ("Filter", filterItems()),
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
        helpItem.submenu = helpMenu
        main.addItem(helpItem)
        NSApp.helpMenu = helpMenu
        return main
    }

    static func makeAppMenu() -> NSMenu {
        let menu = NSMenu(title: "GuardDog")
        menu.addItem(item("About GuardDog", #selector(AppDelegate.showAboutWindow(_:))))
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
        menu.addItem(.separator())
        menu.addItem(item("GuardDog", #selector(AppDelegate.showMainWindow(_:)), "0"))
        menu.addItem(.separator())
        menu.addItem(item("Bring All to Front", #selector(NSApplication.arrangeInFront(_:))))
        return menu
    }

    private static func fileItems() -> [NSMenuItem] {
        [item("Close", #selector(NSWindow.performClose(_:)), "w")]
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
            .separator(),
            item("Find…", #selector(W.focusSearch(_:)), "f"),
        ]
    }

    private static func viewItems() -> [NSMenuItem] {
        [
            item("Show Sidebar", #selector(NSSplitViewController.toggleSidebar(_:)), "s", [.command, .control]),
            item("Show Inspector", #selector(W.toggleInspector(_:)), "i", [.command, .control]),
            .separator(),
            item("Enter Full Screen", #selector(NSWindow.toggleFullScreen(_:)), "f", [.command, .control]),
        ]
    }

    private static func filterItems() -> [NSMenuItem] {
        [
            item("Open Network Extension Settings", #selector(W.openExtensionSettings(_:))),
            item("Reinstall Network Filter…", #selector(W.reinstallFilter(_:))),
        ]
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
