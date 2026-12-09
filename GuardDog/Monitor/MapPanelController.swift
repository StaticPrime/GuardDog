import AppKit
import GuardDogKit

/// The list in the Map view's panel: the apps the Monitor lists (all of them, or the one it's focused on, as the search,
/// the filters and the places chosen on the map leave them), each opening to its hosts, with their traffic and an
/// allow-or-deny control. Rows are kept by id; twice a second only the rows on screen are drawn again, unless the rows
/// themselves changed. Several rows can be chosen (⇧-click for the rows between, ⌘-click to add or take away one): the
/// Monitor shows what they cover together, and with none chosen, everything.
final class MapPanelController: NSObject, NSOutlineViewDataSource, NSOutlineViewDelegate {
    let app: AppModel
    let options: MapPanelOptions
    let outlineView = MapPanelOutlineView()
    let scrollView = NSScrollView()

    private var monitor: MonitorModel { app.monitor }
    private var state: FilterState { app.state }
    /// The apps listed, in order, each with its hosts.
    private(set) var rows: [MapPanelRow] = []
    private var rowsByID: [String: MapPanelRow] = [:]
    /// The rows that were dropped at the last reload, kept a while longer: the outline doesn't keep its items, and may
    /// still point at them until it has reloaded and the run loop has turned.
    private var retired: [MapPanelRow] = []
    /// The rows' ids in order, each app's hosts after it: when it changes, the outline reloads; otherwise only the
    /// rows on screen are drawn again.
    private var shape: [String] = []
    private var isSyncing = false
    private let standings = RuleStandings()
    private var lastSample = Date.distantPast
    /// The busiest app's and host's rate in the last few seconds, and data in the time shown: what fills a meter.
    private var scales = (apps: 1.0, hosts: 1.0, appTotals: 1.0, hostTotals: 1.0)
    private var deniedCounts: [String: Int] = [:]
    private var lastSidebar: SidebarItem?
    /// Rows whose change is on its way to the filter: their controls wait for it.
    private var pending: Set<String> = []
    /// Rows chosen elsewhere (in Details, on the map, by a link) that weren't listed yet: the list scrolls to them once
    /// they are.
    private var scrollsToChoice = false
    private lazy var menuDelegate = ContextMenuDelegate(owner: self)

    init(app: AppModel, options: MapPanelOptions) {
        self.app = app
        self.options = options
        super.init()
        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("row"))
        column.resizingMask = .autoresizingMask
        outlineView.addTableColumn(column)
        outlineView.outlineTableColumn = column
        outlineView.headerView = nil
        outlineView.style = .inset
        outlineView.rowSizeStyle = .custom
        outlineView.intercellSpacing = NSSize(width: 0, height: 2)
        outlineView.indentationPerLevel = 10
        outlineView.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
        outlineView.usesAlternatingRowBackgroundColors = false
        outlineView.backgroundColor = Theme.surfaceNS
        outlineView.allowsMultipleSelection = true
        outlineView.allowsEmptySelection = true
        outlineView.autoresizesOutlineColumn = false
        outlineView.dataSource = self
        outlineView.delegate = self
        outlineView.target = self
        outlineView.doubleAction = #selector(toggleRow(_:))
        outlineView.setAccessibilityLabel("Apps and connections")
        outlineView.onSpace = { [weak self] in self?.flipChosenRows() }
        outlineView.onCopy = { [weak self] in self?.copyNames() }
        let menu = NSMenu()
        menu.delegate = menuDelegate
        outlineView.menu = menu
        scrollView.documentView = outlineView
        scrollView.hasVerticalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.borderType = .noBorder
        scrollView.drawsBackground = true
        scrollView.backgroundColor = Theme.surfaceNS
        reload()
        follow(self, read: { panel in
            _ = panel.state.rules
            _ = panel.state.library
            _ = panel.state.settings
        }, changed: { panel in
            panel.standings.invalidate()
            panel.reload()
        })
        follow(self, read: { panel in
            _ = panel.monitor.revision
            _ = panel.options.order
            _ = panel.app.settings.rateUnit
        }, changed: { $0.reload() })
        // What's chosen elsewhere (Details, the map, a link), chosen here too; what the list itself chose needs nothing.
        follow(self, read: { _ = $0.monitor.selections }, changed: { panel in
            guard !panel.isSyncing, Set(panel.chosenRows.map(\.scope)) != Set(panel.monitor.selections) else { return }
            panel.isSyncing = true
            panel.select(panel.monitor.selections, scroll: true)
            panel.isSyncing = false
        })
    }

    // MARK: Reloading

    /// The rows again: what's listed, what decides it and its traffic; what's open and chosen stays.
    func reload() {
        var alive: [String: MapPanelRow] = [:]
        func row(_ id: String, _ kind: MapPanelRow.Kind) -> MapPanelRow {
            let row = rowsByID[id] ?? MapPanelRow(id: id, kind: kind)
            row.kind = kind
            alive[id] = row
            return row
        }
        var listed: [MapPanelRow] = []
        var hosts: [HostSummary] = []
        for summary in sortedApps(monitor.apps) {
            let appRow = row("a:" + summary.id, .app(summary))
            appRow.parent = nil
            let appHosts = sortedHosts(summary.hosts)
            hosts += appHosts
            appRow.children = appHosts.map { host in
                let hostRow = row("h:" + host.id, .host(host))
                hostRow.parent = appRow
                return hostRow
            }
            listed.append(appRow)
        }
        let states = standings.states(for: hosts, monitor: monitor, state: state)
        for appRow in listed {
            let identity = monitor.identity(appRow.appKey)
            let decidable = identity.map { !$0.isUnknown } ?? false
            for child in appRow.children {
                child.toggle = child.host.flatMap { states[$0.id] } ?? .unset(asks: false)
                child.canDecide = decidable
                child.flipAction = child.toggle.flipAction
            }
            appRow.toggle = RuleToggleState.combined(appRow.children.map(\.toggle))
            appRow.canDecide = decidable
            appRow.flipAction = flipAction(for: appRow)
        }
        rows = listed
        retired = rowsByID.values.filter { alive[$0.id] == nil }
        rowsByID = alive
        workOutTraffic()

        isSyncing = true
        let shape = listed.flatMap { [$0.id] + $0.children.map(\.id) }
        if shape != self.shape {
            self.shape = shape
            outlineView.reloadData()
            select(monitor.selections, scroll: scrollsToChoice)
        } else {
            refreshVisibleRows()
        }
        if monitor.sidebar != lastSidebar {
            // Focused on one app: its row opens (once it's listed).
            if case let .app(key) = monitor.sidebar {
                if let row = rowsByID["a:" + key] {
                    outlineView.expandItem(row)
                    lastSidebar = monitor.sidebar
                }
            } else {
                lastSidebar = monitor.sidebar
            }
        }
        isSyncing = false
        flashNewDenials()
    }

    /// What pressing an app's control does: allows what's denied or not decided, denies what's allowed. An app that's
    /// partly allowed is allowed if that would allow any more of its hosts, and denied if not (its own rule allows it
    /// already, and a blocklist or a rule for a host denies the rest, say), so a press always changes what it shows.
    private func flipAction(for row: MapPanelRow) -> RuleAction {
        guard row.canDecide, case .mixed = row.toggle else { return row.toggle.flipAction }
        guard let change = app.actions.switchChange(row.scope, allow: true), !change.isEmpty else { return .deny }
        return standings.allows(change, any: row.children.compactMap(\.host), state: state) ? .allow : .deny
    }

    private func sortedApps(_ apps: [AppSummary]) -> [AppSummary] {
        apps.sorted { a, b in
            if options.order == .traffic, a.sent + a.received != b.sent + b.received { return a.sent + a.received > b.sent + b.received }
            let order = a.identity.displayName.localizedStandardCompare(b.identity.displayName)
            return order == .orderedSame ? a.id < b.id : order == .orderedAscending
        }
    }

    private func sortedHosts(_ hosts: [HostSummary]) -> [HostSummary] {
        hosts.sorted { a, b in
            if options.order == .traffic, a.sent + a.received != b.sent + b.received { return a.sent + a.received > b.sent + b.received }
            let order = a.name.localizedStandardCompare(b.name)
            return order == .orderedSame ? a.id < b.id : order == .orderedAscending
        }
    }

    /// Each row's rate now (an app's is its hosts'), a bar a second for its meter, and what fills a meter.
    private func workOutTraffic() {
        let live = !monitor.showsHistory
        let now = Date()
        let sampling = live && now.timeIntervalSince(lastSample) >= 0.9
        if sampling { lastSample = now }
        func keep(_ row: MapPanelRow, _ rate: RateSample) {
            row.rate = rate
            guard live else {
                row.history = []
                return
            }
            if sampling || row.history.isEmpty {
                row.history.append(rate)
                if row.history.count > TrafficSparkView.samples { row.history.removeFirst(row.history.count - TrafficSparkView.samples) }
            }
        }
        var most = (apps: 1.0, hosts: 1.0, appTotals: 1.0, hostTotals: 1.0)
        for appRow in rows {
            var sum = RateSample.zero
            for child in appRow.children {
                let rate = live ? monitor.rates[child.host?.id ?? ""].map { RateSample(sent: $0.sent, received: $0.received) } ?? .zero : .zero
                sum.sent += rate.sent
                sum.received += rate.received
                keep(child, rate)
                most.hosts = max(most.hosts, child.history.map { max($0.sent, $0.received) }.max() ?? 0)
                most.hostTotals = max(most.hostTotals, Double(max(child.sent, child.received)))
            }
            keep(appRow, sum)
            most.apps = max(most.apps, appRow.history.map { max($0.sent, $0.received) }.max() ?? 0)
            most.appTotals = max(most.appTotals, Double(max(appRow.sent, appRow.received)))
        }
        scales = most
    }

    /// A share of the busiest, on a square-root scale, so a quiet row still shows next to a busy one.
    private static func share(_ value: Double, of most: Double) -> Double {
        value <= 0 ? 0 : min(1, (value / max(1, most)).squareRoot())
    }

    /// The rows on screen, drawn again in place.
    private func refreshVisibleRows() {
        let visible = outlineView.rows(in: outlineView.visibleRect)
        guard visible.length > 0 else { return }
        for index in visible.location..<(visible.location + visible.length) {
            guard let row = outlineView.item(atRow: index) as? MapPanelRow,
                  let cell = outlineView.view(atColumn: 0, row: index, makeIfNecessary: false) as? MapPanelCell else { continue }
            cell.configure(content(for: row))
        }
    }

    /// A row whose denied connections went up flashes red.
    private func flashNewDenials() {
        var counts: [String: Int] = [:]
        for row in rowsByID.values {
            let denied = row.verdicts.denied
            counts[row.id] = denied
            guard let before = deniedCounts[row.id], denied > before, !monitor.showsHistory else { continue }
            let index = outlineView.row(forItem: row)
            if index >= 0, let view = outlineView.rowView(atRow: index, makeIfNecessary: false) as? MonitorRowView { view.flash() }
        }
        deniedCounts = counts
    }

    // MARK: What a row shows

    func content(for row: MapPanelRow) -> MapPanelCell.Content {
        let live = !monitor.showsHistory
        let unit = app.settings.rateUnit
        let rateScale = row.isApp ? scales.apps : scales.hosts
        let totalScale = row.isApp ? scales.appTotals : scales.hostTotals
        let samples = live ? row.history.map { RateSample(sent: Self.share($0.sent, of: rateScale), received: Self.share($0.received, of: rateScale)) } : nil
        let totals = RateSample(sent: Self.share(Double(row.sent), of: totalScale), received: Self.share(Double(row.received), of: totalScale))
        let figures = live ? ("↑" + unit.string(row.rate.sent), "↓" + unit.string(row.rate.received))
            : ("↑" + ByteText.string(row.sent), "↓" + ByteText.string(row.received))
        let title = MapPanelText.name(of: row, monitor: monitor)
        let image: NSImage?
        let monospaced: Bool
        switch row.kind {
        case let .app(summary):
            image = AppIcons.icon(for: monitor.identity(summary.id) ?? summary.identity)
            monospaced = false
        case let .host(host):
            let symbol = host.direction == .incoming ? "arrow.down.left.circle" : (host.scope == .localNetwork ? "house" : "globe")
            image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
            monospaced = IPAddress(host.name) != nil
        }
        return MapPanelCell.Content(title: title, isHost: !row.isApp, monospaced: monospaced, image: image, badges: badges(for: row),
                                    samples: samples, totals: totals, figures: figures,
                                    traffic: MapPanelText.traffic(row, live: live, unit: unit), toggle: row.toggle, canDecide: row.canDecide,
                                    flipAction: row.flipAction, allowLabel: MapPanelText.decision(.allow, row: row, monitor: monitor),
                                    denyLabel: MapPanelText.decision(.deny, row: row, monitor: monitor))
    }

    /// An app that's an extension, or whose developer explains its connections; a host a blocklist denies.
    private func badges(for row: MapPanelRow) -> [MapPanelCell.Badge] {
        var badges: [MapPanelCell.Badge] = []
        switch row.kind {
        case let .app(summary):
            let identity = monitor.identity(summary.id) ?? summary.identity
            if let kind = identity.extensionKind {
                badges.append(MapPanelCell.Badge(symbol: "puzzlepiece.extension", tint: Theme.shieldTextNS,
                                                 help: monitor.extensions.help(for: identity) ?? kind.title, spoken: kind.title, menu: nil))
            }
            if monitor.policies.policy(for: identity) != nil {
                badges.append(MapPanelCell.Badge(symbol: "text.bubble", tint: Theme.textSecondaryNS,
                                                 help: "Its developer explains its connections: the inspector shows what they say.",
                                                 spoken: "Its developer explains its connections", menu: nil))
            }
        case let .host(host):
            if row.toggle == .blocklisted, !host.verdicts.entries.isEmpty {
                let entries = host.verdicts.entries
                let identity = monitor.identity(host.app)
                let help = entries.count == 1 ? "Denied by the blocklist entry “\(entries[0])”. Click for what to do about it."
                    : "Denied by the blocklist entries \(entries.map { "“\($0)”" }.joined(separator: ", ")). Click for what to do about them."
                badges.append(MapPanelCell.Badge(symbol: SidebarSymbols.blocklist, tint: Theme.deniedNS, help: help, spoken: "Denied by a blocklist") {
                    [weak self] in
                    guard let self else { return nil }
                    let menu = NSMenu()
                    let header = NSMenuItem(title: entries.count == 1 ? "Denied by “\(entries[0])”" : "Denied by \(entries.count) entries", action: nil,
                                            keyEquivalent: "")
                    header.isEnabled = false
                    menu.addItem(header)
                    app.actions.blocklistItems(entries, identity: identity).forEach(menu.addItem)
                    return menu
                })
            }
        }
        return badges
    }

    // MARK: Data source and delegate

    func outlineView(_ outlineView: NSOutlineView, numberOfChildrenOfItem item: Any?) -> Int {
        guard let row = item as? MapPanelRow else { return rows.count }
        return row.children.count
    }

    func outlineView(_ outlineView: NSOutlineView, child index: Int, ofItem item: Any?) -> Any {
        guard let row = item as? MapPanelRow else { return rows[index] }
        return row.children[index]
    }

    func outlineView(_ outlineView: NSOutlineView, isItemExpandable item: Any) -> Bool {
        (item as? MapPanelRow)?.children.isEmpty == false
    }

    func outlineView(_ outlineView: NSOutlineView, heightOfRowByItem item: Any) -> CGFloat {
        (item as? MapPanelRow)?.isApp == true ? 28 : 24
    }

    func outlineView(_ outlineView: NSOutlineView, rowViewForItem item: Any) -> NSTableRowView? {
        MonitorRowView()
    }

    func outlineView(_ outlineView: NSOutlineView, viewFor tableColumn: NSTableColumn?, item: Any) -> NSView? {
        guard let row = item as? MapPanelRow else { return nil }
        let cell = outlineView.makeView(withIdentifier: MapPanelCell.identifier, owner: self) as? MapPanelCell ?? MapPanelCell()
        cell.configure(content(for: row))
        cell.toggle.onChoose = { [weak self, weak row] action in
            guard let self, let row else { return }
            set(row, allow: action == .allow)
        }
        return cell
    }

    func outlineView(_ outlineView: NSOutlineView, typeSelectStringFor tableColumn: NSTableColumn?, item: Any) -> String? {
        (item as? MapPanelRow).map { MapPanelText.name(of: $0, monitor: monitor) }
    }

    func outlineViewSelectionDidChange(_ notification: Notification) {
        guard !isSyncing else { return }
        let chosen = chosenRows.map(\.scope)
        // Nothing the panel lists was chosen or let go (AppKit telling of rows that moved as an app opened, say): the
        // Monitor's choice stays as it is, with anything chosen that the panel has no row for.
        guard Set(chosen) != Set(monitor.selections.filter { row(for: $0) != nil }) else { return }
        scrollsToChoice = false
        isSyncing = true
        // In the order they were chosen, as Details keeps them: those chosen already first.
        let kept = monitor.selections.filter(chosen.contains)
        monitor.selections = kept + chosen.filter { !kept.contains($0) }
        // The inspector shows the rows again, rather than a line of the log.
        if monitor.logChoice != nil { monitor.logChoice = nil }
        isSyncing = false
    }

    @objc private func toggleRow(_ sender: Any?) {
        guard let row = outlineView.item(atRow: outlineView.clickedRow) as? MapPanelRow, !row.children.isEmpty else { return }
        if outlineView.isItemExpanded(row) { outlineView.collapseItem(row) } else { outlineView.expandItem(row) }
    }

    // MARK: Choosing

    /// The rows for what's chosen in the Monitor (opening the apps of hosts chosen), leaving out what the panel has no row
    /// for (a domain chosen in the Details list, say). `scroll`: the row just chosen is scrolled to, now or once it's
    /// listed.
    private func select(_ selections: [MonitorSelection], scroll: Bool) {
        let rows = selections.compactMap(row(for:))
        for row in rows {
            if let parent = row.parent, !outlineView.isItemExpanded(parent) { outlineView.expandItem(parent) }
        }
        let indexes = IndexSet(rows.map { outlineView.row(forItem: $0) }.filter { $0 >= 0 })
        let before = outlineView.selectedRowIndexes
        if before != indexes { outlineView.selectRowIndexes(indexes, byExtendingSelection: false) }
        guard scroll else { return }
        if let index = indexes.subtracting(before).last ?? indexes.last { outlineView.scrollRowToVisible(index) }
        scrollsToChoice = indexes.isEmpty && selections.contains(where: Self.isListable)
    }

    /// The panel's row for a selection: an app's or a host's.
    func row(for selection: MonitorSelection) -> MapPanelRow? {
        guard Self.isListable(selection), let app = selection.app else { return nil }
        return rowsByID[selection.host.map { "h:" + $0 } ?? "a:" + app]
    }

    /// Whether a selection is one the panel has rows for: an app, or one of its hosts.
    private static func isListable(_ selection: MonitorSelection) -> Bool {
        selection.domain == nil && selection.country == nil && selection.group == nil && selection.app != nil
    }

    /// The rows chosen, in the list's order.
    var chosenRows: [MapPanelRow] {
        outlineView.selectedRowIndexes.compactMap { outlineView.item(atRow: $0) as? MapPanelRow }
    }

    // MARK: Allowing and denying

    /// The control's click: its row allowed or denied (see `RuleActions.switchChange`).
    func set(_ row: MapPanelRow, allow: Bool) {
        set([row], allow: allow)
    }

    /// Space, or the menu's Forever: the rows allowed or denied together, in one change.
    func set(_ rows: [MapPanelRow], allow: Bool) {
        let rows = rows.filter { $0.canDecide && !pending.contains($0.id) }
        guard !rows.isEmpty else { return }
        let ids = Set(rows.map(\.id))
        pending.formUnion(ids)
        app.actions.setSwitches(rows.map(\.scope), allow: allow) { [weak self] in self?.pending.subtract(ids) }
    }

    /// Space: the chosen rows' controls flip.
    func flipChosenRows() {
        let flip = Self.flip(chosenRows.filter(\.canDecide))
        set(flip.rows, allow: flip.action == .allow)
    }

    /// What Space does to the rows chosen. One row flips as its control would. Several are allowed together (those not
    /// allowed already), unless they're all allowed: then they're all denied.
    static func flip(_ rows: [MapPanelRow]) -> (action: RuleAction, rows: [MapPanelRow]) {
        let action: RuleAction = rows.contains { $0.flipAction == .allow } ? .allow : .deny
        return (action, rows.filter { $0.flipAction == action })
    }

    // MARK: The context menu

    /// Builds the context menu for the row right-clicked, as it opens.
    final class ContextMenuDelegate: NSObject, NSMenuDelegate {
        weak var owner: MapPanelController?

        init(owner: MapPanelController) { self.owner = owner }

        func menuNeedsUpdate(_ menu: NSMenu) {
            MainActor.assumeIsolated {
                guard let owner else { return }
                owner.fill(menu, clickedRow: owner.outlineView.clickedRow)
            }
        }
    }

    /// The list's main commands, for the rows chosen. Right-clicking a row that isn't chosen chooses it alone first; one
    /// that is, or the keyboard's menu (no row clicked), acts on every row chosen. What's about one thing only (New
    /// Rule…, Focus on This, Search the Web, Capture Traffic…) is there for one row.
    func fill(_ menu: NSMenu, clickedRow clicked: Int) {
        menu.removeAllItems()
        if clicked >= 0, !outlineView.selectedRowIndexes.contains(clicked) {
            outlineView.selectRowIndexes(IndexSet(integer: clicked), byExtendingSelection: false)
        }
        let rows = chosenRows
        guard let first = rows.first else { return }
        let one = rows.count == 1
        let actions = app.actions
        let identities = Self.unique(rows.map(\.appKey)).compactMap { monitor.identity($0) }
        // The app the rows are about, when they're all about one.
        let identity = identities.count == 1 ? identities[0] : nil
        let decidable = rows.filter(\.canDecide)
        if !decidable.isEmpty {
            // Forever is the controls' (in place of the rules the other way); for a while, the list's own Allow and Deny.
            let deciding = decidable.map(\.scope)
            for action in [RuleAction.allow, .deny] {
                let item = NSMenuItem(title: action.title, action: nil, keyEquivalent: "")
                let sub = NSMenu(title: action.title)
                sub.addItem(closureMenuItem("Forever") { [weak self] in self?.set(decidable, allow: action == .allow) })
                sub.addItem(closureMenuItem("For 5 Minutes") { actions.decide(deciding, action, duration: 300) })
                sub.addItem(closureMenuItem("For 1 Hour") { actions.decide(deciding, action, duration: 3_600) })
                sub.addItem(closureMenuItem("Until Logout") { actions.decideUntilLogout(deciding, action) })
                item.submenu = sub
                menu.addItem(item)
            }
            if one {
                let scope = first.scope
                menu.addItem(closureMenuItem("New Rule…") { [weak self] in
                    self?.monitor.selection = scope
                    actions.newRule()
                })
            }
        }
        if let identity {
            menu.addItem(closureMenuItem("Show Rules") { [weak self] in
                actions.focus(on: identity)
                self?.monitor.sidebar = .rules(.all)
            })
            // Holding ⌥: the rules that decided the rows' connections.
            let verdicts = Self.tally(rows.map(\.verdicts))
            let recent = closureMenuItem("Show Recently Used Rules") { actions.showRecentlyUsedRules(verdicts, app: identity) }
            recent.isAlternate = true
            recent.keyEquivalentModifierMask = .option
            menu.addItem(recent)
        }
        let scopes = rows.map(\.scope)
        if !actions.resetRules(for: scopes).isEmpty {
            let item = closureMenuItem("Reset…") { actions.reset(scopes) }
            item.toolTip = "Delete the rules about nothing but these connections, so GuardDog asks about them again"
            menu.addItem(item)
        }
        let entries = Self.unique(rows.flatMap(\.verdicts.entries))
        if !entries.isEmpty {
            let item = NSMenuItem(title: "Blocklist", action: nil, keyEquivalent: "")
            let sub = NSMenu(title: "Blocklist")
            actions.blocklistItems(entries, identity: identity).forEach(sub.addItem)
            item.submenu = sub
            menu.addItem(item)
        }
        if one {
            menu.addItem(.separator())
            menu.addItem(closureMenuItem("Focus on This") { [weak first] in
                guard let first, let token = MapPanelController.focusToken(first) else { return }
                NSApp.sendAction(#selector(MainWindowController.searchFor(_:)), to: nil, from: token as NSString)
            })
        }
        menu.addItem(.separator())
        addCopyItems(to: menu, rows: rows, identities: identities)
        let paths = Self.unique(identities.filter { !$0.path.isEmpty }.map { $0.appPath ?? $0.path })
        if !paths.isEmpty {
            menu.addItem(closureMenuItem("Show in Finder") {
                NSWorkspace.shared.activateFileViewerSelecting(paths.map { URL(fileURLWithPath: $0) })
            })
        }
        guard one else { return }
        let words = first.host.map { DomainName.unicode($0.name) } ?? identity.flatMap { $0.isUnknown ? nil : $0.displayName }
        if let words {
            menu.addItem(closureMenuItem("Search the Web for “\(ConnectionListController.short(words, 40))”") { WebSearch.search(words) })
        }
        if first.isApp, let identity, CaptureController.shared.canCapture(identity) {
            menu.addItem(closureMenuItem(CaptureController.title) { CaptureController.shared.capture(identity) })
        }
    }

    /// Copy Name, Domain, IP Addresses and Path, for the rows chosen: one of each a line.
    private func addCopyItems(to menu: NSMenu, rows: [MapPanelRow], identities: [ProcessIdentity]) {
        let names = Self.names(of: rows, monitor: monitor)
        let title = rows.count > 1 ? "Copy Names" : rows[0].isApp ? "Copy Name" : "Copy Host Name"
        menu.addItem(closureMenuItem(title) { Self.put(names.joined(separator: "\n")) })
        let hosts = rows.compactMap(\.host)
        let domains = Self.unique(hosts.filter { IPAddress($0.name) == nil }.map(\.domain))
        if !domains.isEmpty {
            menu.addItem(closureMenuItem(domains.count == 1 ? "Copy Domain" : "Copy Domains") { Self.put(domains.joined(separator: "\n")) })
        }
        let addresses = Self.unique(hosts.flatMap(\.addresses))
        if !addresses.isEmpty {
            menu.addItem(closureMenuItem(addresses.count == 1 ? "Copy IP Address" : "Copy IP Addresses") { Self.put(addresses.joined(separator: "\n")) })
        }
        let paths = Self.unique(identities.map(\.path).filter { !$0.isEmpty })
        if !paths.isEmpty {
            menu.addItem(closureMenuItem(paths.count == 1 ? "Copy Path" : "Copy Paths") { Self.put(paths.joined(separator: "\n")) })
        }
    }

    /// The rows' names, as Copy copies them: a host's as it was asked for, an app's as the list shows it.
    static func names(of rows: [MapPanelRow], monitor: MonitorModel) -> [String] {
        rows.map { $0.host?.name ?? MapPanelText.name(of: $0, monitor: monitor) }
    }

    /// The rows' verdicts together: what decided all of their connections.
    private static func tally(_ tallies: [VerdictTally]) -> VerdictTally {
        var sum = VerdictTally()
        for tally in tallies {
            sum.allowed += tally.allowed
            sum.denied += tally.denied
            sum.waiting += tally.waiting
            sum.ruleIDs += tally.ruleIDs.filter { !sum.ruleIDs.contains($0) }
            sum.entries += tally.entries.filter { !sum.entries.contains($0) }
        }
        return sum
    }

    /// Each once, in order.
    private static func unique<Item: Hashable>(_ items: [Item]) -> [Item] {
        var seen = Set<Item>()
        return items.filter { seen.insert($0).inserted }
    }

    /// Focus on This: the search, narrowed to what a row shows (`app:Safari`, `host:example.com`, `ip:192.0.2.1`).
    static func focusToken(_ row: MapPanelRow) -> String? {
        switch row.kind {
        case let .app(summary):
            let name = summary.identity.displayName
            return name.contains(" ") ? "app:\"\(name)\"" : "app:\(name)"
        case let .host(host):
            return IPAddress(host.name) == nil ? "host:\(host.name)" : "ip:\(host.name)"
        }
    }

    /// Edit ▸ Copy (⌘C): the chosen rows' names, one a line.
    private func copyNames() {
        Self.put(Self.names(of: chosenRows, monitor: monitor).joined(separator: "\n"))
    }

    private static func put(_ text: String) {
        guard !text.isEmpty else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    // MARK: For the self-test

    /// The cell a row is drawn in, made if it's not on screen.
    func cell(for row: MapPanelRow) -> MapPanelCell? {
        let index = outlineView.row(forItem: row)
        guard index >= 0 else { return nil }
        return outlineView.view(atColumn: 0, row: index, makeIfNecessary: true) as? MapPanelCell
    }

    /// Opens or closes an app's row.
    func expand(_ row: MapPanelRow, _ open: Bool = true) {
        if open { outlineView.expandItem(row) } else { outlineView.collapseItem(row) }
    }
}
