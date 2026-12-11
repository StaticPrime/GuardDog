import AppKit
import GuardDogKit
import SwiftUI

/// GuardDog's window: the sidebar (All Connections, DNS and the rules), the connections (on the map, in detail or as
/// statistics, as the toolbar's View chooses) or the rules beside it, and the inspector on the right, under a unified
/// toolbar. Until the network filter runs, the setup takes their place.
final class MainWindowController: NSWindowController, NSWindowDelegate, NSToolbarDelegate, NSMenuItemValidation, NSToolbarItemValidation {
    let app: AppModel
    let split = NSSplitViewController()
    let sidebar: SidebarController
    let sidebarItem: NSSplitViewItem
    let content: MonitorContentController
    let inspectorItem: NSSplitViewItem

    static let frameAutosaveName = "GuardDogMainWindow"
    static let splitAutosaveName = "GuardDogMainSplit"
    /// Named anew when the toolbar's items change, so a toolbar saved before shows the new ones.
    static let toolbarIdentifier = "GuardDogToolbar"

    init(app: AppModel) {
        self.app = app
        sidebar = SidebarController(monitor: app.monitor, state: app.state, actions: app.actions)
        sidebarItem = NSSplitViewItem(sidebarWithViewController: sidebar)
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

        sidebarItem.minimumThickness = SidebarController.fullWidths.lowerBound
        sidebarItem.maximumThickness = SidebarController.fullWidths.upperBound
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
            split.splitView.setPosition(SidebarController.initialWidth, ofDividerAt: 0)
            split.splitView.setPosition(1280 - 300, ofDividerAt: 1)
        }
        // The sidebar as it was last time: the rail of icons (at first) or the full sidebar, hidden or not; and the
        // inspector, closed at first, then open or closed as it was left.
        applySidebarStyle(restoringWidth: false)
        if app.settings.sidebarHidden { sidebarItem.isCollapsed = true }
        if !app.settings.inspectorShown { inspectorItem.isCollapsed = true }

        let toolbar = NSToolbar(identifier: Self.toolbarIdentifier)
        toolbar.delegate = self
        toolbar.displayMode = .iconAndLabel
        toolbar.allowsUserCustomization = true
        toolbar.autosavesConfiguration = Self.remembersLayout
        window.toolbar = toolbar
        window.toolbarStyle = .unified
        if !Self.remembersLayout || !window.setFrameUsingName(Self.frameAutosaveName) { window.center() }
        if Self.remembersLayout { window.setFrameAutosaveName(Self.frameAutosaveName) }
        window.level = app.settings.floatsOnTop ? .floating : .normal
        // What the Monitor's filter bar and chart need from the rules and settings.
        app.monitor.currentRules = { [weak state = app.state] in state?.compiled }
        app.monitor.historyDays = { [weak state = app.state] in state?.settings.historyRetention.days ?? 366 }

        follow(self, read: { controller in
            _ = controller.app.setup.state
            _ = controller.app.monitor.revision
            _ = controller.app.state.settings
            _ = controller.app.state.library.profiles
            _ = controller.app.monitor.sidebar
        }, changed: { controller in controller.updateSubtitle() })
        // Focus on This, the inspector's lines and links change the search: the field shows it.
        follow(self, read: { _ = $0.app.monitor.search }, changed: { controller in
            guard let field = controller.searchField, field.stringValue != controller.app.monitor.search else { return }
            field.stringValue = controller.app.monitor.search
        })
        // The toolbar's View shows the layout on screen, and the connections shown last are kept to go back to.
        lastConnections = app.monitor.sidebar.isRules ? .allConnections : app.monitor.sidebar
        follow(self, read: { controller in
            _ = controller.app.monitor.sidebar
            _ = controller.app.settings.monitorLayout
        }, changed: { controller in
            if !controller.app.monitor.sidebar.isRules { controller.lastConnections = controller.app.monitor.sidebar }
            controller.updateLayoutControl()
        })
        follow(self, read: { _ = $0.app.settings.sidebarStyle }, changed: { $0.applySidebarStyle() })
        // A sidebar hidden and an inspector opened or closed: kept for next time.
        NotificationCenter.default.addObserver(forName: NSSplitView.didResizeSubviewsNotification, object: split.splitView,
                                               queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.panesResized() }
        }
        updateSubtitle()
    }

    private var searchField: NSSearchField? {
        (window?.toolbar?.items.first { $0.itemIdentifier == ToolbarItem.search } as? NSSearchToolbarItem)?.searchField
    }

    /// The search field over the Map view's list, once the Map view has been shown.
    var mapSearchBar: MapSearchBar? {
        func find(_ view: NSView) -> MapSearchBar? {
            if let bar = view as? MapSearchBar { return bar }
            return view.subviews.lazy.compactMap(find).first
        }
        return content.mapSplit?.arrangedSubviews.first.flatMap(find)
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
            let profile = app.state.activeProfile.map { " · \($0.name)" } ?? ""
            window.subtitle = "\(FilterStatusBadge.doing(app.state.settings, mode: app.state.mode))\(profile) · \(apps) \(apps == 1 ? "app" : "apps") · \(open) open"
        } else {
            window.subtitle = app.setup.state.title
        }
        updateModeItem()
        updateLayoutControl()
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
        static let sidebar = NSToolbarItem.Identifier("SidebarStyle")
        static let status = NSToolbarItem.Identifier("FilterStatus")
        static let mode = NSToolbarItem.Identifier("Mode")
        static let profile = NSToolbarItem.Identifier("Profile")
        static let layout = NSToolbarItem.Identifier("Layout")
        static let allow = NSToolbarItem.Identifier("Allow")
        static let deny = NSToolbarItem.Identifier("Deny")
        static let newRule = NSToolbarItem.Identifier("NewRule")
        static let search = NSToolbarItem.Identifier("Search")
        static let inspector = NSToolbarItem.Identifier("Inspector")
    }

    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        [.sidebarTrackingSeparator, ToolbarItem.sidebar, ToolbarItem.status, ToolbarItem.mode, ToolbarItem.profile, ToolbarItem.layout, .flexibleSpace,
         ToolbarItem.allow, ToolbarItem.deny, ToolbarItem.newRule, ToolbarItem.search, .inspectorTrackingSeparator, ToolbarItem.inspector]
    }

    func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        toolbarDefaultItemIdentifiers(toolbar) + [.space, .flexibleSpace]
    }

    func toolbar(_ toolbar: NSToolbar, itemForItemIdentifier identifier: NSToolbarItem.Identifier,
                 willBeInsertedIntoToolbar flag: Bool) -> NSToolbarItem? {
        switch identifier {
        case ToolbarItem.sidebar:
            // At the start of the window's own part of the toolbar, beside the rail, which has room for nothing more.
            let item = NSToolbarItem(itemIdentifier: identifier)
            item.label = "Sidebar"
            item.paletteLabel = "Sidebar"
            item.image = NSImage(systemSymbolName: "sidebar.left", accessibilityDescription: "Sidebar")
            item.target = self
            item.action = #selector(toggleSidebarStyle(_:))
            item.isBordered = true
            item.isNavigational = true
            item.visibilityPriority = .high
            sidebarToolbarItem = item
            updateSidebarItem()
            return item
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
        case ToolbarItem.profile:
            let item = NSMenuToolbarItem(itemIdentifier: identifier)
            item.label = "Profile"
            item.paletteLabel = "Profile"
            item.toolTip = "The profile that’s on: its rules apply, along with the rules for every profile"
            item.image = NSImage(systemSymbolName: SidebarSymbols.profile, accessibilityDescription: "Profile")
            item.showsIndicator = true
            item.menu = MenuBuilder.profilesMenu()
            item.visibilityPriority = .low
            profileItem = item
            updateModeItem()
            return item
        case ToolbarItem.layout:
            let item = NSToolbarItem(itemIdentifier: identifier)
            item.label = "View"
            item.paletteLabel = "View"
            let layouts = MonitorLayout.allCases
            let images = layouts.map { NSImage(systemSymbolName: $0.symbol, accessibilityDescription: $0.title) ?? NSImage() }
            let control = NSSegmentedControl(images: images, trackingMode: .selectOne, target: self, action: #selector(chooseLayout(_:)))
            for (index, layout) in layouts.enumerated() {
                control.setToolTip("\(layout.title) (\(MenuBuilder.layoutShortcut(layout)))", forSegment: index)
            }
            control.setAccessibilityLabel("View")
            item.view = control
            // In a narrow window's overflow menu, and with text only: the layouts as a menu.
            let menuItem = NSMenuItem(title: "View", action: nil, keyEquivalent: "")
            menuItem.submenu = MenuBuilder.layoutMenu()
            item.menuFormRepresentation = menuItem
            item.visibilityPriority = .high
            layoutControl = control
            updateLayoutControl()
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

    private(set) weak var modeItem: NSMenuToolbarItem?
    private(set) weak var sidebarToolbarItem: NSToolbarItem?
    private(set) weak var profileItem: NSMenuToolbarItem?
    /// The toolbar's View: a segment for each layout.
    private(set) weak var layoutControl: NSSegmentedControl?

    /// The toolbar's View shows the layout on screen (no segment while the rules or the setup show), and is turned off
    /// while the layouts can't be chosen, as their menu items are.
    private func updateLayoutControl() {
        guard let layoutControl else { return }
        layoutControl.isEnabled = canPerform(#selector(showMapLayout(_:)))
        let shown = layoutShown.flatMap { MonitorLayout.allCases.firstIndex(of: $0) } ?? -1
        if layoutControl.selectedSegment != shown { layoutControl.selectedSegment = shown }
    }

    /// The Mode item shows the mode (the profile's, when it sets one), or that the filter is off; the Profile item, the
    /// profile that's on.
    private func updateModeItem() {
        let settings = app.state.settings
        let mode = app.state.mode
        if let modeItem {
            let on = settings.filterSwitch.isOn(at: Date())
            modeItem.title = on ? mode.title : "Filter Off"
            modeItem.image = NSImage(systemSymbolName: on ? (mode == .ask ? "shield.lefthalf.filled" : "shield") : "shield.slash",
                                     accessibilityDescription: modeItem.title)
        }
        if let profileItem {
            profileItem.title = app.state.activeProfile?.name ?? "No Profile"
        }
    }

    // MARK: Commands

    private var actions: RuleActions { app.actions }

    /// The selection the Monitor's commands act on, when one row is chosen.
    private var monitorSelection: MonitorSelection? {
        app.monitor.sidebar.isRules ? nil : app.monitor.selection
    }

    /// Every row chosen, for the commands that act on several at once: Allow, Deny, Reset, Hide and Remove from List.
    private var monitorSelections: [MonitorSelection] {
        app.monitor.sidebar.isRules ? [] : app.monitor.selections
    }

    /// What Allow and Deny decide: every row chosen; with macOS's row chosen, the programs a decision for the whole row
    /// covers, as its control and its menus do (`MonitorModel.macOSDecided`).
    private var decidingSelections: [MonitorSelection] {
        let selections = monitorSelections
        guard !app.monitor.sidebar.isRules, app.monitor.choosesMacOS else { return selections }
        let decided = Set(app.monitor.macOSDecided(selections.compactMap(\.app)))
        return selections.filter { $0.app.map(decided.contains) ?? false }
    }

    /// Connection ▸ Allow (⌥⌘A) and the toolbar's Allow.
    @objc func allowSelection(_ sender: Any?) { actions.decide(decidingSelections, .allow) }
    /// Connection ▸ Deny (⌥⌘D) and the toolbar's Deny. With macOS's row chosen, each of the Deny commands asks first.
    @objc func denySelection(_ sender: Any?) { denying { $0.decide($1, .deny) } }
    @objc func allowSelectionForAWhile(_ sender: Any?) { actions.decide(decidingSelections, .allow, duration: 300) }
    @objc func denySelectionForAWhile(_ sender: Any?) { denying { $0.decide($1, .deny, duration: 300) } }
    /// Connection ▸ Allow and Deny for 1 Hour and Until Logout, as the list's context menu has them.
    @objc func allowSelectionForAnHour(_ sender: Any?) { actions.decide(decidingSelections, .allow, duration: 3_600) }
    @objc func denySelectionForAnHour(_ sender: Any?) { denying { $0.decide($1, .deny, duration: 3_600) } }
    @objc func allowSelectionUntilLogout(_ sender: Any?) { actions.decideUntilLogout(decidingSelections, .allow) }
    @objc func denySelectionUntilLogout(_ sender: Any?) { denying { $0.decideUntilLogout($1, .deny) } }

    /// Denies what's chosen: with macOS's row chosen (the programs a decision for it covers), after asking.
    private func denying(_ deny: @escaping (RuleActions, [MonitorSelection]) -> Void) {
        let selections = decidingSelections, actions = actions
        guard !app.monitor.sidebar.isRules, app.monitor.choosesMacOS else { return deny(actions, selections) }
        MacOSRow.confirmDenying(actions: actions) { deny(actions, selections) }
    }

    /// The row chosen in the list, for Connection ▸ Copy and Show in Finder.
    private var selectedNode: TrafficNode? { monitorSelection.flatMap { app.monitor.node(for: $0) } }

    /// The chosen host's or domain's domain; none for a host known only by its address.
    private var selectedDomain: String? {
        guard let node = selectedNode else { return nil }
        if let host = node.host { return IPAddress(host.name) == nil ? host.domain : nil }
        if case let .domain(domain) = node.kind { return domain }
        return nil
    }

    private var selectedAddresses: [String] { selectedNode?.host?.addresses ?? [] }

    /// The chosen row's program, when GuardDog knows where it is.
    private var selectedProgram: ProcessIdentity? {
        monitorSelection?.app.flatMap { app.monitor.identity($0) }.flatMap { $0.path.isEmpty ? nil : $0 }
    }

    /// Connection ▸ Copy ▸ Domain, IP Address and Path, and Show in Finder.
    @objc func copySelectionDomain(_ sender: Any?) { copyText(selectedDomain) }
    @objc func copySelectionAddresses(_ sender: Any?) { copyText(selectedAddresses.joined(separator: "\n")) }
    @objc func copySelectionPath(_ sender: Any?) { copyText(selectedProgram?.path) }
    @objc func showSelectionInFinder(_ sender: Any?) {
        guard let program = selectedProgram else { return }
        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: program.appPath ?? program.path)])
    }

    /// Connection ▸ Scan with HealthyPaws, there while GuardDog and HealthyPaws work together.
    @objc func scanSelectionWithHealthyPaws(_ sender: Any?) {
        guard HealthyPaws.isOn, let program = selectedProgram else { return }
        HealthyPawsPanel.check([program])
    }

    private func copyText(_ text: String?) {
        guard let text, !text.isEmpty else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    /// File ▸ New Rule (⌘N).
    @objc func newRule(_ sender: Any?) { actions.newRule() }

    /// File ▸ Import Rules (⇧⌘I), Export Rules (⇧⌘E), Back Up and Restore.
    @objc func importRules(_ sender: Any?) { actions.importRules() }
    /// File ▸ Import from Another Firewall: another firewall's backup of its rules, blocklists and settings.
    @objc func importFromAnotherFirewall(_ sender: Any?) { actions.importFromAnotherFirewall() }
    @objc func importBlocklists(_ sender: Any?) { actions.importBlocklists() }
    @objc func exportBlocklists(_ sender: Any?) { actions.exportBlocklists() }
    @objc func exportRules(_ sender: Any?) {
        let chosen = app.monitor.sidebar.listsRules ? Array(app.monitor.ruleSelection) : []
        actions.exportRules(chosen)
    }
    @objc func backUp(_ sender: Any?) { actions.backUp() }
    @objc func restoreBackup(_ sender: Any?) { actions.restore() }

    /// Filter ▸ Profiles ▸ a profile (or No Profile), and the toolbar's Profile menu.
    @objc func activateProfileItem(_ sender: NSMenuItem) { actions.activate(sender.representedObject as? UUID) }
    /// Filter ▸ Profiles ▸ Edit Profiles…
    @objc func showProfiles(_ sender: Any?) { app.monitor.sidebar = .profiles }
    /// View ▸ Blocklists (⌘4), Networks (⌘5), Clean Up (⌘6).
    @objc func showBlocklists(_ sender: Any?) { app.monitor.sidebar = .blocklists }
    @objc func showNetworks(_ sender: Any?) { app.monitor.sidebar = .networks }
    @objc func showCleanUp(_ sender: Any?) { app.monitor.sidebar = .cleanUp }
    @objc func showDNS(_ sender: Any?) { app.monitor.sidebar = .dns }

    /// Connection ▸ Show Rules (⌘R): the rules, narrowed to the chosen app's.
    @objc func showRulesForSelection(_ sender: Any?) {
        guard let identity = monitorSelection?.app.flatMap({ app.monitor.identity($0) }) else { return }
        actions.focus(on: identity)
        app.monitor.sidebar = .rules(.all)
    }

    /// Connection ▸ Show Recently Used Rules (⌥⌘R, with Show Rules): the rules that decided what's chosen, chosen in the
    /// rules list.
    @objc func showRecentlyUsedRulesForSelection(_ sender: Any?) {
        guard let node = selectedNode else { return }
        actions.showRecentlyUsedRules(node.verdicts, app: node.scope.app.flatMap { app.monitor.identity($0) })
    }

    /// Connection ▸ Delete Rule…: the rules that decided what's chosen, after asking.
    @objc func deleteRuleForSelection(_ sender: Any?) {
        guard let node = selectedNode else { return }
        let rules = actions.decidingRules(node.verdicts)
        if !rules.isEmpty { actions.delete(rules.map(\.id)) }
    }

    /// Connection ▸ Reset…: the rules about nothing but what's chosen deleted, after asking, so GuardDog asks again.
    @objc func resetSelection(_ sender: Any?) { actions.reset(monitorSelections) }

    /// Connection ▸ Show in Blocklist: the list with the entry that denied what's chosen.
    @objc func showSelectionInBlocklist(_ sender: Any?) {
        guard let entry = selectedNode?.verdicts.entries.first else { return }
        actions.showInBlocklist(entry)
    }

    /// Connection ▸ Focus on This (⌥⌘F): the search, narrowed to what's chosen.
    @objc func focusOnSelection(_ sender: Any?) { content.list.focusOnSelection() }

    /// Connection ▸ Hide Connections…: a hide rule for what's chosen.
    @objc func hideSelection(_ sender: Any?) { actions.hide(monitorSelections) }

    /// Connection ▸ Remove from List…: what's chosen, and its history, forgotten.
    @objc func removeSelectionFromList(_ sender: Any?) { actions.removeFromList(monitorSelections) }

    /// A search to run, sent by a view (an `NSString`).
    @objc func searchFor(_ sender: Any?) {
        guard let text = sender as? String else { return }
        app.monitor.sidebar = .allConnections
        setSearch(text)
    }

    // MARK: Layouts

    /// The layout the connections are shown in; none while the rules or the setup show.
    var layoutShown: MonitorLayout? { content.layoutShown }

    /// The connections the sidebar showed last (All Connections or an app), to go back to from a rules page.
    private(set) var lastConnections: SidebarItem = .allConnections

    /// View ▸ Map (⌃⌘1), Details (⌃⌘2) and Statistics (⌃⌘3).
    @objc func showMapLayout(_ sender: Any?) { showLayout(.map) }
    @objc func showDetailsLayout(_ sender: Any?) { showLayout(.details) }
    @objc func showStatisticsLayout(_ sender: Any?) { showLayout(.statistics) }

    /// The toolbar's View: the segment clicked.
    @objc func chooseLayout(_ sender: NSSegmentedControl) {
        let layouts = MonitorLayout.allCases
        guard layouts.indices.contains(sender.selectedSegment) else { return }
        showLayout(layouts[sender.selectedSegment])
    }

    /// The connections in a layout. From a rules page, the connections shown last: the app chosen last while it's still
    /// listed, else All Connections.
    func showLayout(_ layout: MonitorLayout) {
        if app.monitor.sidebar.isRules {
            if case let .app(id) = lastConnections, app.monitor.allApps.contains(where: { $0.id == id }) {
                app.monitor.sidebar = lastConnections
            } else {
                app.monitor.sidebar = .allConnections
            }
        }
        if app.settings.monitorLayout != layout { app.settings.monitorLayout = layout }
    }

    /// View ▸ Show Log (⌘L): the drawer under the Details layout's list. In Details it opens and closes it; from the Map
    /// or Statistics layout or a rules page, it shows Details with the log open.
    @objc func toggleLog(_ sender: Any?) { toggleDrawer(.log) }

    private func toggleDrawer(_ tab: DrawerTab) {
        if layoutShown == .details {
            app.settings.drawer = app.settings.drawer == tab ? nil : tab
        } else {
            showLayout(.details)
            app.settings.drawer = tab
        }
    }

    /// View ▸ Group By ▸ App, Domain, Country.
    @objc func groupByApp(_ sender: Any?) { group(.app) }
    @objc func groupByDomain(_ sender: Any?) { group(.domain) }
    @objc func groupByCountry(_ sender: Any?) { group(.country) }

    private func group(_ grouping: TrafficGrouping) {
        app.monitor.grouping = grouping
        app.settings.grouping = grouping
    }

    /// View ▸ Sort By ▸ Name, Traffic, Connections, Last Active.
    @objc func sortConnections(_ sender: NSMenuItem) {
        guard let order = (sender.representedObject as? String).flatMap(TrafficOrder.init(rawValue:)) else { return }
        content.list.sort(by: order)
    }

    /// View ▸ From Now (⌘K): only what happens from now on is listed; chosen again, everything.
    @objc func toggleFromNow(_ sender: Any?) {
        if app.monitor.sidebar.isRules { app.monitor.sidebar = .allConnections }
        app.monitor.toggleFromNow()
    }

    /// View ▸ Zoom In (⌘+) and Zoom Out (⌘−): the chart's next shorter or longer page.
    @objc func zoomIn(_ sender: Any?) { app.monitor.zoom(in: true) }
    @objc func zoomOut(_ sender: Any?) { app.monitor.zoom(in: false) }

    /// Window ▸ Float on Top: the window stays above other apps' windows, and does next time too.
    @objc func toggleFloatOnTop(_ sender: Any?) {
        app.settings.floatsOnTop.toggle()
        window?.level = app.settings.floatsOnTop ? .floating : .normal
    }

    /// View ▸ Monitor (⌘1), Rules (⌘2), To Review (⌘3).
    @objc func showMonitor(_ sender: Any?) { app.monitor.sidebar = .allConnections }
    @objc func showRules(_ sender: Any?) {
        app.monitor.ruleFocus = nil
        app.monitor.sidebar = .rules(.all)
    }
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
        ModeChoiceSheet.show(over: window, state: app.state, actions: actions, isSample: app.isSample)
    }

    // MARK: The sidebar

    /// The toolbar's Sidebar button steps through the sidebar's three looks in turn: the full sidebar, only its icons (the
    /// rail), then hidden, and the full sidebar again. GuardDog opens next time as it was left. View ▸ Hide Sidebar (⌃⌘S)
    /// hides it and shows it again as it was. Each step is at once, so a quick second click takes the next one.
    @objc func toggleSidebarStyle(_ sender: Any?) {
        if sidebarItem.isCollapsed {
            if app.settings.sidebarStyle == .minimized {
                // Hidden from the rail: the full sidebar, as wide as it was.
                app.settings.sidebarStyle = .full
                sidebarItem.isCollapsed = false
                applySidebarStyle()
            } else {
                sidebarItem.isCollapsed = false
            }
        } else if app.settings.sidebarStyle == .full {
            app.settings.sidebarStyle = .minimized
            applySidebarStyle()
        } else {
            sidebarItem.isCollapsed = true
        }
    }

    /// The sidebar as its style says: the rail at its one width, or the full sidebar as wide as it was before the rail.
    /// Without `restoringWidth`, the width the window opens with stands, as wide as last time (as narrow, for the rail).
    func applySidebarStyle(restoringWidth: Bool = true) {
        let minimized = app.settings.sidebarStyle == .minimized
        let widths = minimized ? SidebarController.railWidth...SidebarController.railWidth : SidebarController.fullWidths
        guard sidebar.isMinimized != minimized || sidebarItem.minimumThickness != widths.lowerBound
                || sidebarItem.maximumThickness != widths.upperBound else { return }
        let width = sidebar.view.frame.width
        if minimized, !sidebar.isMinimized, !sidebarItem.isCollapsed, SidebarController.fullWidths.contains(width) {
            app.settings.sidebarWidth = Double(width)
        }
        sidebar.isMinimized = minimized
        // The limits move so they never cross: down from the full sidebar's, up from the rail's.
        if minimized {
            sidebarItem.minimumThickness = widths.lowerBound
            sidebarItem.maximumThickness = widths.upperBound
        } else {
            sidebarItem.maximumThickness = widths.upperBound
            sidebarItem.minimumThickness = widths.lowerBound
        }
        if restoringWidth, !sidebarItem.isCollapsed {
            let wanted = min(max(CGFloat(app.settings.sidebarWidth), widths.lowerBound), widths.upperBound)
            split.splitView.layoutSubtreeIfNeeded()
            split.splitView.setPosition(wanted, ofDividerAt: 0)
        }
        updateSidebarItem()
    }

    /// Whether the sidebar is hidden and the inspector open, kept for the next time GuardDog opens.
    private func panesResized() {
        let hidden = sidebarItem.isCollapsed
        if app.settings.sidebarHidden != hidden { app.settings.sidebarHidden = hidden }
        let inspectorShown = !inspectorItem.isCollapsed
        if app.settings.inspectorShown != inspectorShown { app.settings.inspectorShown = inspectorShown }
        updateSidebarItem()
    }

    /// The toolbar's Sidebar button says what it does next.
    private func updateSidebarItem() {
        sidebarToolbarItem?.toolTip = sidebarItem.isCollapsed ? "Show the Full Sidebar"
            : app.settings.sidebarStyle == .minimized ? "Hide the Sidebar" : "Show Only the Sidebar’s Icons"
    }

    /// View ▸ Show Inspector (⌃⌘I) and the toolbar's Inspector button.
    @objc func toggleInspector(_ sender: Any?) {
        inspectorItem.animator().isCollapsed.toggle()
    }

    /// Edit ▸ Find (⌘F): the search field over the list while the Map view shows, else the toolbar's. Both edit the same
    /// search.
    @objc func focusSearch(_ sender: Any?) {
        if content.layoutShown == .map, mapSearchBar?.focus() == true { return }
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
        case #selector(allowSelection(_:)), #selector(denySelection(_:)), #selector(allowSelectionForAWhile(_:)), #selector(denySelectionForAWhile(_:)),
             #selector(allowSelectionForAnHour(_:)), #selector(denySelectionForAnHour(_:)), #selector(allowSelectionUntilLogout(_:)),
             #selector(denySelectionUntilLogout(_:)):
            return running && !actions.rules(for: decidingSelections, action: .allow, duration: nil).isEmpty
        case #selector(copySelectionDomain(_:)):
            return selectedDomain != nil
        case #selector(copySelectionAddresses(_:)):
            return !selectedAddresses.isEmpty
        case #selector(copySelectionPath(_:)), #selector(showSelectionInFinder(_:)):
            return selectedProgram != nil
        case #selector(scanSelectionWithHealthyPaws(_:)):
            return HealthyPaws.isOn && selectedProgram != nil
        case #selector(hideSelection(_:)):
            return running && !actions.rules(for: monitorSelections, action: .hide, duration: nil).isEmpty
        case #selector(showRulesForSelection(_:)):
            return running && monitorSelection?.app != nil
        case #selector(showRecentlyUsedRulesForSelection(_:)):
            return running && selectedNode?.verdicts.ruleIDs.isEmpty == false
        case #selector(deleteRuleForSelection(_:)):
            return running && selectedNode.map { !actions.decidingRules($0.verdicts).isEmpty } == true
        case #selector(resetSelection(_:)):
            return running && !actions.resetRules(for: monitorSelections).isEmpty
        case #selector(showSelectionInBlocklist(_:)):
            return running && selectedNode?.verdicts.entries.isEmpty == false
        case #selector(toggleFromNow(_:)):
            return app.setup.state.isRunning
        case #selector(zoomIn(_:)):
            return app.setup.state.isRunning && !app.monitor.sidebar.isRules && app.monitor.canZoomIn
        case #selector(zoomOut(_:)):
            return app.setup.state.isRunning && !app.monitor.sidebar.isRules && app.monitor.canZoomOut
        case #selector(toggleFloatOnTop(_:)):
            return true
        case #selector(focusOnSelection(_:)):
            return monitorSelection != nil && monitorSelection?.group == nil
        case #selector(removeSelectionFromList(_:)):
            return running && !monitorSelections.isEmpty
        case #selector(toggleLog(_:)), #selector(groupByApp(_:)), #selector(groupByDomain(_:)),
             #selector(groupByCountry(_:)), #selector(sortConnections(_:)), #selector(searchFor(_:)):
            return app.setup.state.isRunning
        case #selector(showMapLayout(_:)), #selector(showDetailsLayout(_:)), #selector(showStatisticsLayout(_:)):
            return app.setup.state.isRunning
        case #selector(setModeAsk(_:)), #selector(setModeAllowSilently(_:)), #selector(setModeDenySilently(_:)):
            // While a profile sets the mode, it's the profile's to change.
            return running && app.state.activeProfile?.mode == nil
        case #selector(newRule(_:)), #selector(toggleFilter(_:)), #selector(filterOffForAWhile(_:)), #selector(importRules(_:)),
             #selector(importFromAnotherFirewall(_:)), #selector(backUp(_:)), #selector(restoreBackup(_:)), #selector(activateProfileItem(_:)),
             #selector(importBlocklists(_:)):
            return running
        case #selector(exportBlocklists(_:)):
            return running && !app.state.library.blocklists.isEmpty
        case #selector(exportRules(_:)):
            return running && !app.state.rules.isEmpty
        case #selector(showProfiles(_:)), #selector(showBlocklists(_:)), #selector(showNetworks(_:)), #selector(showCleanUp(_:)):
            return app.setup.state.isRunning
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
        case #selector(setModeAsk(_:)): menuItem.state = app.state.mode == .ask ? .on : .off
        case #selector(setModeAllowSilently(_:)): menuItem.state = app.state.mode == .allowSilently ? .on : .off
        case #selector(setModeDenySilently(_:)): menuItem.state = app.state.mode == .denySilently ? .on : .off
        case #selector(activateProfileItem(_:)):
            menuItem.state = (menuItem.representedObject as? UUID) == settings.activeProfileID ? .on : .off
        case #selector(exportRules(_:)):
            let chosen = app.monitor.sidebar.listsRules ? app.monitor.ruleSelection.count : 0
            menuItem.title = chosen > 1 ? "Export \(chosen) Rules…" : (chosen == 1 ? "Export Rule…" : "Export Rules…")
        case #selector(showBlocklists(_:)): menuItem.state = app.monitor.sidebar == .blocklists ? .on : .off
        case #selector(showNetworks(_:)): menuItem.state = app.monitor.sidebar == .networks ? .on : .off
        case #selector(showDNS(_:)): menuItem.state = app.monitor.sidebar == .dns ? .on : .off
        case #selector(showCleanUp(_:)): menuItem.state = app.monitor.sidebar == .cleanUp ? .on : .off
        case #selector(toggleFilter(_:)): menuItem.title = settings.filterSwitch.isOn(at: Date()) ? "Turn Filter Off" : "Turn Filter On"
        case #selector(showMonitor(_:)): menuItem.state = app.monitor.sidebar.isRules ? .off : .on
        case #selector(showRules(_:)): menuItem.state = app.monitor.sidebar == .rules(.all) ? .on : .off
        case #selector(showToReview(_:)): menuItem.state = app.monitor.sidebar == .rules(.toReview) ? .on : .off
        // Hide only while the drawer is on screen; elsewhere they show it.
        case #selector(toggleLog(_:)): menuItem.title = layoutShown == .details && app.settings.drawer == .log ? "Hide Log" : "Show Log"
        case #selector(showMapLayout(_:)): menuItem.state = layoutShown == .map ? .on : .off
        case #selector(showDetailsLayout(_:)): menuItem.state = layoutShown == .details ? .on : .off
        case #selector(showStatisticsLayout(_:)): menuItem.state = layoutShown == .statistics ? .on : .off
        case #selector(groupByApp(_:)): menuItem.state = app.monitor.grouping == .app ? .on : .off
        case #selector(groupByDomain(_:)): menuItem.state = app.monitor.grouping == .domain ? .on : .off
        case #selector(groupByCountry(_:)): menuItem.state = app.monitor.grouping == .country ? .on : .off
        case #selector(sortConnections(_:)): menuItem.state = (menuItem.representedObject as? String) == app.monitor.order.rawValue ? .on : .off
        case #selector(scanSelectionWithHealthyPaws(_:)): menuItem.isHidden = !HealthyPaws.isOn
        case #selector(copySelectionAddresses(_:)): menuItem.title = selectedAddresses.count > 1 ? "IP Addresses" : "IP Address"
        case #selector(toggleFromNow(_:)): menuItem.state = app.monitor.fromNow != nil ? .on : .off
        case #selector(toggleFloatOnTop(_:)): menuItem.state = app.settings.floatsOnTop ? .on : .off
        case #selector(deleteRuleForSelection(_:)):
            let count = selectedNode.map { actions.decidingRules($0.verdicts).count } ?? 0
            menuItem.title = count > 1 ? "Delete \(count) Rules…" : "Delete Rule…"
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

    /// What the filter does, in a few words (in `mode`: a profile's, when it sets one).
    static func doing(_ settings: FilterSettings, mode: FilterMode? = nil) -> String {
        guard settings.filterSwitch.isOn(at: Date()) else {
            if case let .offUntil(end) = settings.filterSwitch {
                return "Filter off until " + end.formatted(date: .omitted, time: .shortened)
            }
            return "Filter off: every connection is allowed"
        }
        return switch mode ?? settings.mode {
        case .ask: "Asking about new connections"
        case .allowSilently: "Allowing new connections silently"
        case .denySilently: "Denying new connections silently"
        }
    }

    private var title: String {
        guard setup.state.isRunning, state.isLoaded else { return setup.state.title }
        guard state.settings.filterSwitch.isOn(at: Date()) else { return "Filter Off" }
        return switch state.mode {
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
            return state.mode == .ask ? Theme.success : Theme.toReview
        case .failed, .filterOff, .notInApplications: return Theme.danger
        case .awaitingApproval, .notInstalled, .needsRestart: return Theme.warning
        case .checking, .installing, .connecting: return Theme.textTertiary
        }
    }

    private var help: String {
        if case let .running(status) = setup.state {
            return "\(Self.doing(state.settings, mode: state.mode)). \(status.connectionsSeen) connections since the filter started, \(status.connectionsDenied) denied."
        }
        return setup.state.title
    }
}
