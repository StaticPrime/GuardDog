import AppKit
import GuardDogKit
import SwiftUI

/// GuardDog's window: the sidebar (All Connections, the rules, then each app), the connections or the rules beside it,
/// and the inspector on the right, under a unified toolbar. Until the network filter runs, the setup takes their place.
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
        sidebar = SidebarController(monitor: app.monitor, state: app.state)
        content = MonitorContentController(app: app)
        let inspectorHost = NSHostingController(rootView: InspectorView(app: app))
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
            _ = controller.app.state.settings
            _ = controller.app.monitor.sidebar
        }, changed: { controller in controller.updateSubtitle() })
        // The map and Focus on This change the search: the field shows it.
        follow(self, read: { _ = $0.app.monitor.search }, changed: { controller in
            guard let field = controller.searchField, field.stringValue != controller.app.monitor.search else { return }
            field.stringValue = controller.app.monitor.search
        })
        updateSubtitle()
    }

    private var searchField: NSSearchField? {
        (window?.toolbar?.items.first { $0.itemIdentifier == ToolbarItem.search } as? NSSearchToolbarItem)?.searchField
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

    /// The subtitle says what GuardDog is doing, and how much, or where setting up the filter stands.
    func updateSubtitle() {
        guard let window else { return }
        if app.setup.state.isRunning {
            let apps = app.monitor.allApps.count
            let open = app.monitor.totals.open
            window.subtitle = "\(FilterStatusBadge.doing(app.state.settings)) · \(apps) \(apps == 1 ? "app" : "apps") · \(open) open"
        } else {
            window.subtitle = app.setup.state.title
        }
        updateModeItem()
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
        static let mode = NSToolbarItem.Identifier("Mode")
        static let allow = NSToolbarItem.Identifier("Allow")
        static let deny = NSToolbarItem.Identifier("Deny")
        static let newRule = NSToolbarItem.Identifier("NewRule")
        static let search = NSToolbarItem.Identifier("Search")
        static let inspector = NSToolbarItem.Identifier("Inspector")
    }

    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        [.toggleSidebar, .sidebarTrackingSeparator, ToolbarItem.status, ToolbarItem.mode, .flexibleSpace, ToolbarItem.allow,
         ToolbarItem.deny, ToolbarItem.newRule, ToolbarItem.search, .inspectorTrackingSeparator, ToolbarItem.inspector]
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
            let host = NSHostingView(rootView: FilterStatusBadge(setup: app.setup, state: app.state))
            host.sizingOptions = [.intrinsicContentSize]
            item.view = host
            item.visibilityPriority = .high
            return item
        case ToolbarItem.mode:
            let item = NSMenuToolbarItem(itemIdentifier: identifier)
            item.label = "Mode"
            item.paletteLabel = "Mode"
            item.toolTip = "What GuardDog does with connections no rule covers, and the filter switch"
            item.image = NSImage(systemSymbolName: "shield.lefthalf.filled", accessibilityDescription: "Mode")
            item.showsIndicator = true
            item.menu = MenuBuilder.modeMenu()
            item.visibilityPriority = .high
            modeItem = item
            updateModeItem()
            return item
        case ToolbarItem.allow, ToolbarItem.deny:
            let allow = identifier == ToolbarItem.allow
            let item = NSToolbarItem(itemIdentifier: identifier)
            item.label = allow ? "Allow" : "Deny"
            item.paletteLabel = item.label
            item.toolTip = allow ? "Allow the Chosen App or Host (⌥⌘A)" : "Deny the Chosen App or Host (⌥⌘D)"
            item.image = NSImage(systemSymbolName: allow ? "checkmark.circle" : "xmark.circle", accessibilityDescription: item.label)
            item.target = self
            item.action = allow ? #selector(allowSelection(_:)) : #selector(denySelection(_:))
            item.isBordered = true
            return item
        case ToolbarItem.newRule:
            let item = NSToolbarItem(itemIdentifier: identifier)
            item.label = "New Rule"
            item.paletteLabel = "New Rule"
            item.toolTip = "New Rule (⌘N)"
            item.image = NSImage(systemSymbolName: "plus", accessibilityDescription: "New Rule")
            item.target = self
            item.action = #selector(newRule(_:))
            item.isBordered = true
            return item
        case ToolbarItem.search:
            let item = NSSearchToolbarItem(itemIdentifier: identifier)
            item.label = "Search"
            item.paletteLabel = "Search"
            item.toolTip = "Search Apps, Hosts, Addresses and Rules (⌘F)"
            item.searchField.placeholderString = "Apps, hosts, rules"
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

    private weak var modeItem: NSMenuToolbarItem?

    /// The Mode item shows the mode, or that the filter is off.
    private func updateModeItem() {
        guard let modeItem else { return }
        let settings = app.state.settings
        let on = settings.filterSwitch.isOn(at: Date())
        modeItem.title = on ? settings.mode.title : "Filter Off"
        modeItem.image = NSImage(systemSymbolName: on ? (settings.mode == .ask ? "shield.lefthalf.filled" : "shield") : "shield.slash",
                                 accessibilityDescription: modeItem.title)
    }

    // MARK: Commands

    private var actions: RuleActions { app.actions }

    /// The selection the Monitor's commands act on.
    private var monitorSelection: MonitorSelection? {
        app.monitor.sidebar.isRules ? nil : app.monitor.selection
    }

    /// Connection ▸ Allow (⌥⌘A) and the toolbar's Allow.
    @objc func allowSelection(_ sender: Any?) { actions.decide(monitorSelection, .allow) }
    /// Connection ▸ Deny (⌥⌘D) and the toolbar's Deny.
    @objc func denySelection(_ sender: Any?) { actions.decide(monitorSelection, .deny) }
    @objc func allowSelectionForAWhile(_ sender: Any?) { actions.decide(monitorSelection, .allow, duration: 300) }
    @objc func denySelectionForAWhile(_ sender: Any?) { actions.decide(monitorSelection, .deny, duration: 300) }

    /// File ▸ New Rule (⌘N).
    @objc func newRule(_ sender: Any?) { actions.newRule() }

    /// Connection ▸ Show Rules (⌘R): the rules, narrowed to the chosen app.
    @objc func showRulesForSelection(_ sender: Any?) {
        let name = monitorSelection?.app.flatMap { app.monitor.identity($0)?.displayName }
        app.monitor.sidebar = .rules(.all)
        if let name { setSearch(name) }
    }

    /// Connection ▸ Focus on This (⌥⌘F): the search, narrowed to what's chosen.
    @objc func focusOnSelection(_ sender: Any?) { content.list.focusOnSelection() }

    /// Connection ▸ Hide Connections…: a hide rule for what's chosen.
    @objc func hideSelection(_ sender: Any?) {
        guard let selection = monitorSelection else { return }
        actions.hide(selection)
    }

    /// Connection ▸ Remove from List…: what's chosen, and its history, forgotten.
    @objc func removeSelectionFromList(_ sender: Any?) {
        guard let selection = monitorSelection else { return }
        actions.removeFromList(selection)
    }

    /// A search to run, sent by a view (an `NSString`).
    @objc func searchFor(_ sender: Any?) {
        guard let text = sender as? String else { return }
        app.monitor.sidebar = .allConnections
        setSearch(text)
    }

    /// View ▸ Map (⇧⌘M) and Log (⌘L): the drawer under the list.
    @objc func toggleMap(_ sender: Any?) { toggleDrawer(.map) }
    @objc func toggleLog(_ sender: Any?) { toggleDrawer(.log) }

    private func toggleDrawer(_ tab: DrawerTab) {
        if app.monitor.sidebar.isRules { app.monitor.sidebar = .allConnections }
        app.settings.drawer = app.settings.drawer == tab ? nil : tab
    }

    /// View ▸ Group By ▸ App, Domain, Country.
    @objc func groupByApp(_ sender: Any?) { group(.app) }
    @objc func groupByDomain(_ sender: Any?) { group(.domain) }
    @objc func groupByCountry(_ sender: Any?) { group(.country) }

    private func group(_ grouping: TrafficGrouping) {
        app.monitor.grouping = grouping
        app.settings.grouping = grouping
    }

    /// View ▸ Monitor (⌘1), Rules (⌘2), To Review (⌘3).
    @objc func showMonitor(_ sender: Any?) { app.monitor.sidebar = .allConnections }
    @objc func showRules(_ sender: Any?) { app.monitor.sidebar = .rules(.all) }
    @objc func showToReview(_ sender: Any?) { app.monitor.sidebar = .rules(.toReview) }

    private func setSearch(_ text: String) {
        app.monitor.search = text
        searchField?.stringValue = text
    }

    /// Filter ▸ Ask (⌥⌘1), Allow Silently (⌥⌘2), Deny Silently (⌥⌘3).
    @objc func setModeAsk(_ sender: Any?) { setMode(.ask) }
    @objc func setModeAllowSilently(_ sender: Any?) { setMode(.allowSilently) }
    @objc func setModeDenySilently(_ sender: Any?) { setMode(.denySilently) }

    private func setMode(_ mode: FilterMode) {
        actions.run("The mode couldn’t be changed.") {
            try await self.app.state.change { $0.mode = mode; $0.hasChosenMode = true }
        }
    }

    /// Filter ▸ Turn Filter Off / On.
    @objc func toggleFilter(_ sender: Any?) {
        let on = app.state.settings.filterSwitch.isOn(at: Date())
        actions.run("The filter couldn’t be switched.") { try await self.app.state.change { $0.filterSwitch = on ? .off : .on } }
    }

    /// Filter ▸ Turn Off for 5 Minutes.
    @objc func filterOffForAWhile(_ sender: Any?) {
        actions.run("The filter couldn’t be switched.") { try await self.app.state.change { $0.filterSwitch = .offUntil(Date().addingTimeInterval(300)) } }
    }

    /// The first time the filter runs: how GuardDog should start.
    func chooseStartingMode() {
        guard let window, window.attachedSheet == nil else { return }
        ModeChoiceSheet.show(over: window, state: app.state, actions: actions)
    }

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
        let running = app.setup.state.isRunning && app.state.isLoaded
        switch action {
        case #selector(allowSelection(_:)), #selector(denySelection(_:)), #selector(allowSelectionForAWhile(_:)), #selector(denySelectionForAWhile(_:)):
            guard running, let selection = monitorSelection else { return false }
            return actions.rule(for: selection, action: .allow, duration: nil) != nil
        case #selector(hideSelection(_:)):
            guard running, let selection = monitorSelection else { return false }
            return actions.rule(for: selection, action: .hide, duration: nil) != nil
        case #selector(showRulesForSelection(_:)):
            return running && monitorSelection?.app != nil
        case #selector(focusOnSelection(_:)):
            return monitorSelection != nil && monitorSelection?.group == nil
        case #selector(removeSelectionFromList(_:)):
            return running && monitorSelection != nil
        case #selector(toggleMap(_:)), #selector(toggleLog(_:)), #selector(groupByApp(_:)), #selector(groupByDomain(_:)),
             #selector(groupByCountry(_:)), #selector(searchFor(_:)):
            return app.setup.state.isRunning
        case #selector(newRule(_:)), #selector(setModeAsk(_:)), #selector(setModeAllowSilently(_:)), #selector(setModeDenySilently(_:)),
             #selector(toggleFilter(_:)), #selector(filterOffForAWhile(_:)):
            return running
        case #selector(showMonitor(_:)), #selector(showRules(_:)), #selector(showToReview(_:)):
            return app.setup.state.isRunning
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
        let settings = app.state.settings
        switch menuItem.action {
        case #selector(toggleInspector(_:)):
            menuItem.title = inspectorItem.isCollapsed ? "Show Inspector" : "Hide Inspector"
        case #selector(setModeAsk(_:)): menuItem.state = settings.mode == .ask ? .on : .off
        case #selector(setModeAllowSilently(_:)): menuItem.state = settings.mode == .allowSilently ? .on : .off
        case #selector(setModeDenySilently(_:)): menuItem.state = settings.mode == .denySilently ? .on : .off
        case #selector(toggleFilter(_:)): menuItem.title = settings.filterSwitch.isOn(at: Date()) ? "Turn Filter Off" : "Turn Filter On"
        case #selector(showMonitor(_:)): menuItem.state = app.monitor.sidebar.isRules ? .off : .on
        case #selector(showRules(_:)): menuItem.state = app.monitor.sidebar == .rules(.all) ? .on : .off
        case #selector(showToReview(_:)): menuItem.state = app.monitor.sidebar == .rules(.toReview) ? .on : .off
        case #selector(toggleMap(_:)): menuItem.title = app.settings.drawer == .map ? "Hide Map" : "Show Map"
        case #selector(toggleLog(_:)): menuItem.title = app.settings.drawer == .log ? "Hide Log" : "Show Log"
        case #selector(groupByApp(_:)): menuItem.state = app.monitor.grouping == .app ? .on : .off
        case #selector(groupByDomain(_:)): menuItem.state = app.monitor.grouping == .domain ? .on : .off
        case #selector(groupByCountry(_:)): menuItem.state = app.monitor.grouping == .country ? .on : .off
        default: break
        }
        return canPerform(menuItem.action)
    }

    func validateToolbarItem(_ item: NSToolbarItem) -> Bool {
        canPerform(item.action)
    }
}

/// The toolbar's word on the filter: what it does with new connections while it runs, else where setting it up stands.
struct FilterStatusBadge: View {
    let setup: FilterSetup
    let state: FilterState

    var body: some View {
        StatusCapsule(title: title, color: color)
            .fixedSize()
            .help(help)
    }

    /// What the filter does, in a few words.
    static func doing(_ settings: FilterSettings) -> String {
        guard settings.filterSwitch.isOn(at: Date()) else {
            if case let .offUntil(end) = settings.filterSwitch {
                return "Filter off until " + end.formatted(date: .omitted, time: .shortened)
            }
            return "Filter off: every connection is allowed"
        }
        return switch settings.mode {
        case .ask: "Asking about new connections"
        case .allowSilently: "Allowing new connections silently"
        case .denySilently: "Denying new connections silently"
        }
    }

    private var title: String {
        guard setup.state.isRunning, state.isLoaded else { return setup.state.title }
        guard state.settings.filterSwitch.isOn(at: Date()) else { return "Filter Off" }
        return switch state.settings.mode {
        case .ask: "Asking"
        case .allowSilently: "Allowing Silently"
        case .denySilently: "Denying Silently"
        }
    }

    private var color: Color {
        switch setup.state {
        case .running:
            guard state.isLoaded else { return Theme.success }
            if !state.settings.filterSwitch.isOn(at: Date()) { return Theme.danger }
            return state.settings.mode == .ask ? Theme.success : Theme.toReview
        case .failed, .filterOff, .notInApplications: return Theme.danger
        case .awaitingApproval, .notInstalled, .needsRestart: return Theme.warning
        case .checking, .installing, .connecting: return Theme.textTertiary
        }
    }

    private var help: String {
        if case let .running(status) = setup.state {
            return "\(Self.doing(state.settings)). \(status.connectionsSeen) connections since the filter started, \(status.connectionsDenied) denied."
        }
        return setup.state.title
    }
}
