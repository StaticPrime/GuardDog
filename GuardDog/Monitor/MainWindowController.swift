import AppKit
import GuardDogKit
import SwiftUI

/// GuardDog's window: the sidebar (All Connections, then each app), the connections beside it, and the inspector on the
/// right, under a unified toolbar. Until the network filter runs, the setup takes the connections' place.
final class MainWindowController: NSWindowController, NSWindowDelegate, NSToolbarDelegate, NSMenuItemValidation, NSToolbarItemValidation {
    let app: AppModel
    let split = NSSplitViewController()
    let sidebar: SidebarController
    let content: MonitorContentController
    let inspectorItem: NSSplitViewItem

    static let frameAutosaveName = "GuardDogMainWindow"
    static let splitAutosaveName = "GuardDogMainSplit"
    static let toolbarIdentifier = "GuardDogMainWindow"

    init(app: AppModel) {
        self.app = app
        sidebar = SidebarController(monitor: app.monitor)
        content = MonitorContentController(app: app)
        let inspectorHost = NSHostingController(rootView: InspectorView(monitor: app.monitor))
        inspectorHost.sizingOptions = []
        inspectorItem = NSSplitViewItem(inspectorWithViewController: inspectorHost)
        inspectorItem.minimumThickness = 280
        inspectorItem.maximumThickness = 440
        inspectorItem.canCollapse = true

        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1280, height: 820),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                              backing: .buffered, defer: false)
        window.title = "GuardDog"
        window.minSize = NSSize(width: 900, height: 560)
        window.isRestorable = false
        window.tabbingMode = .disallowed
        window.isReleasedWhenClosed = false
        super.init(window: window)
        window.delegate = self

        let sidebarItem = NSSplitViewItem(sidebarWithViewController: sidebar)
        sidebarItem.minimumThickness = 200
        sidebarItem.maximumThickness = 420
        sidebarItem.canCollapse = true
        split.addSplitViewItem(sidebarItem)
        let contentItem = NSSplitViewItem(viewController: content)
        contentItem.minimumThickness = 600
        split.addSplitViewItem(contentItem)
        split.addSplitViewItem(inspectorItem)
        if Self.remembersLayout { split.splitView.autosaveName = Self.splitAutosaveName }
        window.contentViewController = split
        window.setContentSize(NSSize(width: 1280, height: 820))
        if !Self.remembersLayout || UserDefaults.standard.object(forKey: "NSSplitView Subview Frames " + Self.splitAutosaveName) == nil {
            split.splitView.layoutSubtreeIfNeeded()
            split.splitView.setPosition(240, ofDividerAt: 0)
            split.splitView.setPosition(1280 - 300, ofDividerAt: 1)
        }

        let toolbar = NSToolbar(identifier: Self.toolbarIdentifier)
        toolbar.delegate = self
        toolbar.displayMode = .iconAndLabel
        toolbar.allowsUserCustomization = true
        toolbar.autosavesConfiguration = Self.remembersLayout
        window.toolbar = toolbar
        window.toolbarStyle = .unified
        if !Self.remembersLayout || !window.setFrameUsingName(Self.frameAutosaveName) { window.center() }
        if Self.remembersLayout { window.setFrameAutosaveName(Self.frameAutosaveName) }

        follow(self, read: { controller in
            _ = controller.app.setup.state
            _ = controller.app.monitor.revision
        }, changed: { controller in controller.updateSubtitle() })
        updateSubtitle()
    }

    /// Whether the window keeps its size, its panes' widths, its toolbar and its columns from one run to the next: always,
    /// except in a self-test or a snapshot, which start from the same layout each time and leave the person's alone.
    static var remembersLayout: Bool {
        #if DEBUG
        !DebugLaunchOptions.isAutomated
        #else
        true
        #endif
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    /// The subtitle says what GuardDog is doing: watching, and how much, or where setting up the filter stands.
    func updateSubtitle() {
        guard let window else { return }
        if app.setup.state.isRunning {
            let apps = app.monitor.allApps.count
            let open = app.monitor.totals.open
            window.subtitle = "Watching every connection · \(apps) \(apps == 1 ? "app" : "apps") · \(open) open"
        } else {
            window.subtitle = app.setup.state.title
        }
        window.toolbar?.validateVisibleItems()
    }

    // MARK: The window

    func windowDidChangeOcclusionState(_ notification: Notification) {
        app.monitorVisibilityChanged(window?.occlusionState.contains(.visible) == true)
    }

    func windowWillClose(_ notification: Notification) {
        app.monitorVisibilityChanged(false)
    }

    // MARK: Toolbar

    enum ToolbarItem {
        static let status = NSToolbarItem.Identifier("FilterStatus")
        static let search = NSToolbarItem.Identifier("Search")
        static let inspector = NSToolbarItem.Identifier("Inspector")
    }

    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        [.toggleSidebar, .sidebarTrackingSeparator, ToolbarItem.status, .flexibleSpace, ToolbarItem.search,
         .inspectorTrackingSeparator, ToolbarItem.inspector]
    }

    func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        toolbarDefaultItemIdentifiers(toolbar) + [.space, .flexibleSpace]
    }

    func toolbar(_ toolbar: NSToolbar, itemForItemIdentifier identifier: NSToolbarItem.Identifier,
                 willBeInsertedIntoToolbar flag: Bool) -> NSToolbarItem? {
        switch identifier {
        case ToolbarItem.status:
            let item = NSToolbarItem(itemIdentifier: identifier)
            item.label = "Filter"
            item.paletteLabel = "Filter Status"
            item.toolTip = "What GuardDog’s network filter is doing"
            let host = NSHostingView(rootView: FilterStatusBadge(setup: app.setup))
            host.sizingOptions = [.intrinsicContentSize]
            item.view = host
            item.visibilityPriority = .high
            return item
        case ToolbarItem.search:
            let item = NSSearchToolbarItem(itemIdentifier: identifier)
            item.label = "Search"
            item.paletteLabel = "Search"
            item.toolTip = "Search Apps, Hosts and Addresses (⌘F)"
            item.searchField.placeholderString = "Apps, hosts, addresses"
            item.searchField.target = self
            item.searchField.action = #selector(searchChanged(_:))
            item.searchField.sendsSearchStringImmediately = true
            item.preferredWidthForSearchField = 220
            return item
        case ToolbarItem.inspector:
            let item = NSToolbarItem(itemIdentifier: identifier)
            item.label = "Inspector"
            item.paletteLabel = "Inspector"
            item.toolTip = "Show or Hide the Inspector (⌃⌘I)"
            item.image = NSImage(systemSymbolName: "sidebar.right", accessibilityDescription: "Inspector")
            item.target = self
            item.action = #selector(toggleInspector(_:))
            item.isBordered = true
            return item
        default:
            return nil
        }
    }

    @objc func searchChanged(_ sender: NSSearchField) {
        app.monitor.search = sender.stringValue
    }

    // MARK: Commands

    /// View ▸ Show Inspector (⌃⌘I) and the toolbar's Inspector button.
    @objc func toggleInspector(_ sender: Any?) {
        inspectorItem.animator().isCollapsed.toggle()
    }

    /// Edit ▸ Find (⌘F): the toolbar's search field.
    @objc func focusSearch(_ sender: Any?) {
        guard let item = window?.toolbar?.items.first(where: { $0.itemIdentifier == ToolbarItem.search }) as? NSSearchToolbarItem else { return }
        item.beginSearchInteraction()
    }

    /// Help ▸ Keyboard Shortcuts (⌘/).
    @objc func showKeyboardShortcuts(_ sender: Any?) {
        KeyboardShortcutsSheet.show(over: window)
    }

    /// Filter ▸ Reinstall Network Filter…
    @objc func reinstallFilter(_ sender: Any?) {
        let alert = NSAlert()
        alert.messageText = "Reinstall GuardDog’s network filter?"
        alert.informativeText = "GuardDog takes its network filter out and puts it back. macOS may ask you to allow it again."
        alert.addButton(withTitle: "Reinstall")
        alert.addButton(withTitle: "Cancel")
        guard let window else { return }
        alert.beginSheetModal(for: window) { [weak self] response in
            if response == .alertFirstButtonReturn { self?.app.setup.reinstall() }
        }
    }

    /// Filter ▸ Open Network Extension Settings.
    @objc func openExtensionSettings(_ sender: Any?) {
        app.setup.openSystemSettings()
    }

    func canPerform(_ action: Selector?) -> Bool {
        switch action {
        case #selector(toggleInspector(_:)), #selector(focusSearch(_:)), #selector(showKeyboardShortcuts(_:)), #selector(openExtensionSettings(_:)):
            return true
        case #selector(reinstallFilter(_:)):
            switch app.setup.state {
            case .checking, .installing, .notInApplications: return false
            default: return true
            }
        default:
            return true
        }
    }

    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        if menuItem.action == #selector(toggleInspector(_:)) {
            menuItem.title = inspectorItem.isCollapsed ? "Show Inspector" : "Hide Inspector"
        }
        return canPerform(menuItem.action)
    }

    func validateToolbarItem(_ item: NSToolbarItem) -> Bool {
        canPerform(item.action)
    }
}

/// The toolbar's word on the filter: Watching in green while it runs, else where setting it up stands.
struct FilterStatusBadge: View {
    let setup: FilterSetup

    var body: some View {
        StatusCapsule(title: setup.state.title, color: color)
            .fixedSize()
            .help(help)
    }

    private var color: Color {
        switch setup.state {
        case .running: Theme.success
        case .failed, .filterOff, .notInApplications: Theme.danger
        case .awaitingApproval, .notInstalled, .needsRestart: Theme.warning
        case .checking, .installing, .connecting: Theme.textTertiary
        }
    }

    private var help: String {
        if case let .running(status) = setup.state {
            return "GuardDog sees every connection and blocks nothing yet. \(status.connectionsSeen) connections since the filter started."
        }
        return setup.state.title
    }
}
