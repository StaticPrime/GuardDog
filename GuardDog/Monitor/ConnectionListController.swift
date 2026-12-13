import AppKit
import GuardDogKit

/// The connections, arranged by app, domain or country (`TrafficTree`): each row sums up the connections below it, and
/// opens to show them. Each row says what the rules did (its rule button, which allows or denies what it shows), how
/// much is coming and going, how many connections there are and how many are open, how much was sent and received,
/// where the host is, and when it was last active. Clicking a column's title orders the list by it. Arranged by app,
/// macOS's own background programs are listed under a macOS row, which stands for all of them. The list sits on a
/// surface panel of its own on the page's backdrop, which follows the Mac's light or dark.
final class ConnectionListController: NSViewController, NSOutlineViewDataSource, NSOutlineViewDelegate, NSMenuItemValidation {
    let monitor: MonitorModel
    let settings: AppSettings
    let state: FilterState
    let actions: RuleActions
    let outlineView = ChoosingOutlineView()

    /// A row: one node of the tree. Rows are kept by the node's id and reused, so the list keeps what's open and chosen
    /// as it reloads.
    final class Row: NSObject {
        let id: String
        var node: TrafficNode
        var children: [Row] = []
        weak var parent: Row?

        init(_ node: TrafficNode) {
            id = node.id
            self.node = node
        }
    }

    enum Column: String, CaseIterable {
        case name, rule, meter, connections, sent, received, country, last

        var title: String {
            switch self {
            case .name: "App, Domain or Host"
            case .rule: "Rule"
            case .meter: "Traffic"
            case .connections: "Connections"
            case .sent: "Sent"
            case .received: "Received"
            case .country: "Where"
            case .last: "Last Active"
            }
        }

        var order: TrafficOrder {
            switch self {
            case .name, .country: .name
            case .rule: .denials
            case .connections: .connections
            case .sent, .received, .meter: .traffic
            case .last: .lastActivity
            }
        }

        var sorts: Bool { self != .country }
    }

    private var rows: [Row] = []
    private var rowsByID: [String: Row] = [:]
    private var isReloading = false
    /// The list has been loaded once: after that, rows that stay where they were are updated in place.
    private var hasLoaded = false
    private var lastSidebar: SidebarItem?
    private var lastGrouping: TrafficGrouping?
    /// Each row's denied connections at the last reload, so a new denial flashes its row.
    private var deniedCounts: [String: Int] = [:]
    /// Bytes a second by row, worked out at each reload; and the most of any row, which fills a meter.
    private var rowRates: [String: (sent: Double, received: Double)] = [:]
    private var meterScale: Double = 1
    /// The list's panel, and how far it stands from the bottom: clear of the log's panel while the log shows under it.
    private var panelBottom: NSLayoutConstraint?
    private let relative: RelativeDateTimeFormatter = {
        let formatter = RelativeDateTimeFormatter()
        formatter.unitsStyle = .short
        return formatter
    }()

    init(monitor: MonitorModel, settings: AppSettings, state: FilterState, actions: RuleActions) {
        self.monitor = monitor
        self.settings = settings
        self.state = state
        self.actions = actions
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    /// The gap on the backdrop between the list's panel and the log's under it, where the divider between them is dragged.
    static let gap: CGFloat = 10

    /// How far the list's panel stops short of the bottom: half the gap while the log shows under it.
    private var panelInset: CGFloat { settings.drawer == nil ? 0 : -Self.gap / 2 }

    override func loadView() {
        for column in Column.allCases {
            let tableColumn = NSTableColumn(identifier: NSUserInterfaceItemIdentifier(column.rawValue))
            tableColumn.title = column.title
            if column.sorts { tableColumn.sortDescriptorPrototype = NSSortDescriptor(key: column.rawValue, ascending: column == .name) }
            switch column {
            case .rule:
                tableColumn.width = 40
                tableColumn.minWidth = 40
                tableColumn.maxWidth = 48
                tableColumn.resizingMask = []
                tableColumn.headerToolTip = "What the rules did: allowed, denied, to review, or waiting for an answer. Click to put the most denied first."
            // The name takes what the others leave: they fit beside it in the narrowest window.
            case .name:
                tableColumn.width = 200
                tableColumn.minWidth = 140
                tableColumn.resizingMask = [.autoresizingMask, .userResizingMask]
            case .meter:
                tableColumn.width = 56
                tableColumn.minWidth = 44
                tableColumn.resizingMask = .userResizingMask
                tableColumn.headerToolTip = "Data sent (orange) and received (blue)"
            case .connections:
                tableColumn.width = 84
                tableColumn.minWidth = 70
                tableColumn.resizingMask = .userResizingMask
            case .sent, .received:
                tableColumn.width = 70
                tableColumn.minWidth = 56
                tableColumn.resizingMask = .userResizingMask
            case .country:
                tableColumn.width = 54
                tableColumn.minWidth = 44
                tableColumn.resizingMask = .userResizingMask
                tableColumn.headerToolTip = "The country the host’s address is in"
            case .last:
                tableColumn.width = 80
                tableColumn.minWidth = 66
                tableColumn.resizingMask = .userResizingMask
            }
            if column != .name { tableColumn.headerCell.alignment = (column == .rule || column == .country) ? .center : .right }
            if column == .meter { tableColumn.headerCell.alignment = .left }
            outlineView.addTableColumn(tableColumn)
        }
        outlineView.outlineTableColumn = outlineView.tableColumns[0]
        outlineView.style = .inset
        // The inset style's wide gaps between cells would push the last columns out of a narrow window.
        outlineView.intercellSpacing = NSSize(width: 6, height: 0)
        outlineView.isStriped = true
        outlineView.rowHeight = 24
        outlineView.columnAutoresizingStyle = .firstColumnOnlyAutoresizingStyle
        // ⇧-click chooses the rows between, ⌘-click adds a row or takes it away; with none chosen, the Monitor shows all.
        outlineView.allowsMultipleSelection = true
        outlineView.allowsEmptySelection = true
        if MainWindowController.remembersLayout {
            outlineView.autosaveName = "GuardDogConnectionList"
            outlineView.autosaveTableColumns = true
        }
        outlineView.dataSource = self
        outlineView.delegate = self
        outlineView.target = self
        outlineView.action = #selector(rowClicked(_:))
        outlineView.doubleAction = #selector(toggleRow(_:))
        outlineView.menu = makeContextMenu()
        outlineView.setAccessibilityLabel("Connections")
        if let column = Column.allCases.first(where: { $0.sorts && $0.order == monitor.order }) {
            outlineView.sortDescriptors = [NSSortDescriptor(key: column.rawValue, ascending: column == .name)]
        }
        // The panel under the list shows through it (see `ChoosingOutlineView.isStriped`).
        outlineView.backgroundColor = .clear
        let scroll = NSScrollView()
        scroll.drawsBackground = false
        scroll.documentView = outlineView
        scroll.hasVerticalScroller = true
        scroll.hasHorizontalScroller = true
        scroll.autohidesScrollers = true
        let panel = PanelView(look: .surface, radius: WindowChromeMetrics.panelRadius, holding: scroll)
        panel.translatesAutoresizingMaskIntoConstraints = false
        let ground = NSView()
        ground.addSubview(panel)
        let bottom = panel.bottomAnchor.constraint(equalTo: ground.bottomAnchor, constant: panelInset)
        panelBottom = bottom
        NSLayoutConstraint.activate([
            panel.topAnchor.constraint(equalTo: ground.topAnchor),
            panel.leadingAnchor.constraint(equalTo: ground.leadingAnchor),
            panel.trailingAnchor.constraint(equalTo: ground.trailingAnchor),
            bottom,
        ])
        view = ground
        follow(self, read: { _ = $0.settings.drawer }, changed: { $0.panelBottom?.constant = $0.panelInset })
        reload()
        follow(self, read: { controller in
            _ = controller.monitor.revision
            _ = controller.state.rules
            _ = controller.settings.meterStyle
            _ = controller.settings.rateUnit
        }, changed: { $0.reload() })
        follow(self, read: { _ = $0.monitor.selections }, changed: { controller in
            guard !controller.isReloading else { return }
            controller.isReloading = true
            controller.select(controller.monitor.selections)
            controller.isReloading = false
        })
    }

    // MARK: Reloading

    /// The rows again, keeping what's open and chosen. Focusing on one app opens its row. While the rows are the same, in
    /// the same places, as they are between most of the Monitor's updates, what they show is updated where it is: making
    /// every row again each second kept GuardDog busy for nothing. When rows came, went or moved, the outline is told
    /// which (`OutlineUpdates`); it reloads only for another app or grouping.
    func reload() {
        var selected = monitor.selections
        let before = OutlineUpdates.levels(rows, id: \.id, children: \.children)
        // macOS's row chosen: programs new to it are chosen with it.
        let macOSBefore = rowsByID[TrafficTree.macOSID]
        let macOSChosen = macOSBefore.map { outlineView.isRowSelected(outlineView.row(forItem: $0)) } ?? false
        let programsBefore = Set(macOSBefore?.node.scopes ?? [])
        var alive: [String: Row] = [:]
        func make(_ node: TrafficNode, parent: Row?) -> Row {
            let row = rowsByID[node.id] ?? Row(node)
            row.node = node
            row.parent = parent
            row.children = node.children.map { make($0, parent: row) }
            alive[node.id] = row
            return row
        }
        rows = monitor.nodes.map { make($0, parent: nil) }
        rowsByID = alive
        workOutRates()

        isReloading = true
        if macOSChosen, let macOS = rowsByID[TrafficTree.macOSID] {
            // (Only while the Monitor still has every program it had: else something else was chosen in the meantime.)
            let programs = macOS.node.scopes
            let added = programs.filter { !programsBefore.contains($0) && !selected.contains($0) }
            if !added.isEmpty, programs.filter(programsBefore.contains).allSatisfy(selected.contains) {
                selected += added
                monitor.selections = selected
            }
        }
        let elsewhere = monitor.sidebar != lastSidebar || monitor.grouping != lastGrouping
        let levels = OutlineUpdates.levels(rows, id: \.id, children: \.children)
        if hasLoaded, !elsewhere, levels == before {
            refreshCells()
        } else if hasLoaded, !elsewhere {
            OutlineUpdates.apply(outlineView, from: before, to: levels, item: { [rowsByID] in rowsByID[$0] }, animated: false)
            refreshCells()
        } else {
            outlineView.reloadData()
            hasLoaded = true
        }
        if elsewhere {
            lastSidebar = monitor.sidebar
            lastGrouping = monitor.grouping
            if case .app = monitor.sidebar, let row = rows.first { outlineView.expandItem(row) }
        }
        select(selected)
        isReloading = false
        flashNewDenials()
    }

    /// What the rows on screen (and those AppKit keeps ready beside them) show, updated in their own cells.
    private func refreshCells() {
        let columns = outlineView.tableColumns.map { Column(rawValue: $0.identifier.rawValue) }
        outlineView.enumerateAvailableRowViews { rowView, index in
            guard let row = outlineView.item(atRow: index) as? Row else { return }
            for (position, column) in columns.enumerated() {
                guard let column, let cell = rowView.view(atColumn: position) as? NSView else { continue }
                configure(cell, column: column, row: row)
            }
        }
    }

    /// Each row's rate: the sum of its hosts'.
    private func workOutRates() {
        var rates: [String: (sent: Double, received: Double)] = [:]
        func rate(_ row: Row) -> (sent: Double, received: Double) {
            let value: (sent: Double, received: Double)
            if let host = row.node.host {
                value = monitor.rates[host.id] ?? (0, 0)
            } else {
                value = row.children.map(rate).reduce((0, 0)) { ($0.0 + $1.sent, $0.1 + $1.received) }
            }
            rates[row.id] = value
            return value
        }
        let top = rows.map(rate)
        rowRates = rates
        if usesRates {
            meterScale = max(1, top.map { max($0.sent, $0.received) }.max() ?? 1)
        } else {
            meterScale = max(1, Double(rows.map { max($0.node.sent, $0.node.received) }.max() ?? 1))
        }
    }

    /// Whether the meters show rates: live, and set to.
    private var usesRates: Bool { settings.meterStyle == .rate && !monitor.showsHistory }

    /// A row whose denied connections went up flashes red.
    private func flashNewDenials() {
        var counts: [String: Int] = [:]
        for row in rowsByID.values {
            counts[row.id] = row.node.verdicts.denied
            guard let before = deniedCounts[row.id], row.node.verdicts.denied > before, !monitor.showsHistory else { continue }
            let index = outlineView.row(forItem: row)
            if index >= 0, let view = outlineView.rowView(atRow: index, makeIfNecessary: false) as? MonitorRowView { view.flash() }
        }
        deniedCounts = counts
    }

    /// Opens an app's row (and macOS's, when it's under it), to show what's under it.
    func expand(appID: String) {
        guard let row = rowsByID.values.first(where: { $0.node.scope == .app(appID) }) else { return }
        if let parent = row.parent { outlineView.expandItem(parent) }
        outlineView.expandItem(row)
    }

    /// macOS's row, when it's listed.
    var macOSRow: Row? { rowsByID[TrafficTree.macOSID] }

    /// Whether a row is open.
    func isExpanded(_ row: Row) -> Bool { outlineView.isItemExpanded(row) }

    /// How many rows show.
    var visibleRowCount: Int { outlineView.numberOfRows }

    /// What a row's badges say, as VoiceOver reads them ("App Extension", "Denied by a blocklist"), opening macOS's row
    /// for one of its programs; none for a row that doesn't show.
    func badges(for scope: MonitorSelection) -> [String] {
        guard let row = rowsByID.values.first(where: { !$0.node.isMacOS && $0.node.scope == scope }) else { return [] }
        if let parent = row.parent, parent.node.isMacOS, !outlineView.isItemExpanded(parent) { outlineView.expandItem(parent) }
        let index = outlineView.row(forItem: row)
        let column = outlineView.column(withIdentifier: NSUserInterfaceItemIdentifier(Column.name.rawValue))
        guard index >= 0, column >= 0 else { return [] }
        return (outlineView.view(atColumn: column, row: index, makeIfNecessary: true) as? NameCell)?.badgeTexts ?? []
    }

    /// The rows for the selections, opening the rows above them so they show. macOS's row is chosen when every one of its
    /// programs is, in place of them. The list scrolls only when what's chosen changes, to the row added last, so a
    /// reload doesn't move it.
    private func select(_ selections: [MonitorSelection]) {
        let wanted = Set(selections)
        var found = rowsByID.values.filter { !$0.node.isMacOS && wanted.contains($0.node.scope) }
        if let macOS = rowsByID[TrafficTree.macOSID], !macOS.children.isEmpty, macOS.node.scopes.allSatisfy(wanted.contains) {
            found.removeAll { $0.parent === macOS }
            found.append(macOS)
        }
        for row in found {
            var ancestors: [Row] = []
            var parent = row.parent
            while let next = parent {
                ancestors.insert(next, at: 0)
                parent = next.parent
            }
            for ancestor in ancestors where !outlineView.isItemExpanded(ancestor) { outlineView.expandItem(ancestor) }
        }
        let indexes = IndexSet(found.map { outlineView.row(forItem: $0) }.filter { $0 >= 0 })
        let before = outlineView.selectedRowIndexes
        guard indexes != before else { return }
        outlineView.selectRowIndexes(indexes, byExtendingSelection: false)
        if let index = indexes.subtracting(before).last ?? indexes.last { outlineView.scrollRowToVisible(index) }
    }

    // MARK: Data source

    func outlineView(_ outlineView: NSOutlineView, numberOfChildrenOfItem item: Any?) -> Int {
        guard let row = item as? Row else { return rows.count }
        return row.children.count
    }

    func outlineView(_ outlineView: NSOutlineView, child index: Int, ofItem item: Any?) -> Any {
        guard let row = item as? Row else { return rows[index] }
        return row.children[index]
    }

    func outlineView(_ outlineView: NSOutlineView, isItemExpandable item: Any) -> Bool {
        (item as? Row)?.children.isEmpty == false
    }

    func outlineView(_ outlineView: NSOutlineView, sortDescriptorsDidChange oldDescriptors: [NSSortDescriptor]) {
        guard let key = outlineView.sortDescriptors.first?.key, let column = Column(rawValue: key) else { return }
        monitor.order = column.order
        settings.order = column.order
    }

    /// View ▸ Sort By: the order clicking a column's title sets, shown on that column's title.
    func sort(by order: TrafficOrder) {
        monitor.order = order
        settings.order = order
        guard let column = Column.allCases.first(where: { $0.sorts && $0.order == order }) else { return }
        outlineView.sortDescriptors = [NSSortDescriptor(key: column.rawValue, ascending: column == .name)]
    }

    func outlineView(_ outlineView: NSOutlineView, rowViewForItem item: Any) -> NSTableRowView? {
        MonitorRowView.reused(in: outlineView)
    }

    // MARK: Cells

    func outlineView(_ outlineView: NSOutlineView, viewFor tableColumn: NSTableColumn?, item: Any) -> NSView? {
        guard let row = item as? Row, let identifier = tableColumn?.identifier, let column = Column(rawValue: identifier.rawValue) else { return nil }
        let cell: NSTableCellView = switch column {
        case .name: outlineView.makeView(withIdentifier: NameCell.identifier, owner: self) as? NameCell ?? NameCell()
        case .rule: outlineView.makeView(withIdentifier: RuleStateCell.identifier, owner: self) as? RuleStateCell ?? RuleStateCell()
        case .meter: outlineView.makeView(withIdentifier: MeterCell.identifier, owner: self) as? MeterCell ?? MeterCell()
        default: outlineView.makeView(withIdentifier: ValueCell.identifier, owner: self) as? ValueCell ?? ValueCell()
        }
        configure(cell, column: column, row: row)
        return cell
    }

    /// What a row shows in a column, in its cell: as the cell is made, and as the row's figures change.
    private func configure(_ view: NSView, column: Column, row: Row) {
        let node = row.node
        switch column {
        case .name:
            guard let cell = view as? NameCell else { return }
            let look = appearance(of: node)
            cell.configure(title: look.title, detail: look.detail, image: look.image, monospaced: look.monospaced)
            configureBadges(cell, node: node)
            return
        case .rule:
            guard let cell = view as? RuleStateCell else { return }
            cell.configure(ruleState(node), canDecide: canDecide(node)) { [weak self, weak row] button in
                guard let self, let row else { return }
                showRuleMenu(for: row, from: button)
            }
            return
        case .meter:
            guard let cell = view as? MeterCell else { return }
            if usesRates {
                let rate = rowRates[row.id] ?? (0, 0)
                cell.configure(sent: rate.sent / meterScale, received: rate.received / meterScale,
                               help: "Sending \(settings.rateUnit.string(rate.sent)), receiving \(settings.rateUnit.string(rate.received))")
            } else {
                cell.configure(sent: Double(node.sent) / meterScale, received: Double(node.received) / meterScale,
                               help: "Sent \(ByteText.string(node.sent)), received \(ByteText.string(node.received))")
            }
            return
        default:
            break
        }
        guard let cell = view as? ValueCell else { return }
        var help: String?
        let open = node.openConnections, total = node.totalConnections
        switch column {
        case .connections:
            cell.configure(open > 0 ? "\(open) open · \(total)" : "\(total)", color: .labelColor)
        case .sent:
            cell.configure(ByteText.string(node.sent), color: .labelColor)
        case .received:
            cell.configure(ByteText.string(node.received), color: .labelColor)
        case .country:
            let countries = Self.countries(of: node)
            switch countries.count {
            case 0: cell.configure("", color: .secondaryLabelColor, centered: true)
            case 1: cell.configure(Countries.flag(countries[0]) + " " + countries[0], color: .secondaryLabelColor, centered: true)
            default:
                cell.configure(Countries.flag(countries[0]) + " +\(countries.count - 1)", color: .secondaryLabelColor, centered: true)
            }
            help = countries.map { Countries.name($0) }.joined(separator: ", ")
        case .last:
            let recent = open > 0 && !monitor.showsHistory
            let now = Date()
            // Activity within the last second (or stamped a moment after this reload began) is now, not "in 0 sec.".
            let text = recent || now.timeIntervalSince(node.lastActivity) < 1 ? "Now" : relative.localizedString(for: node.lastActivity, relativeTo: now)
            cell.configure(text, color: recent ? Theme.successNS : .secondaryLabelColor)
        case .name, .rule, .meter:
            break
        }
        if cell.toolTip != help { cell.toolTip = help }
    }

    /// The countries of a row's hosts, the busiest first.
    static func countries(of node: TrafficNode) -> [String] {
        if let country = node.country { return country.isEmpty ? [] : [country] }
        var bytes: [String: UInt64] = [:]
        for case let .host(host) in node.flattened().map(\.kind) {
            if let country = host.geo?.country { bytes[country, default: 0] += host.sent + host.received + 1 }
        }
        return bytes.sorted { $0.value > $1.value || ($0.value == $1.value && $0.key < $1.key) }.map(\.key)
    }

    private func appearance(of node: TrafficNode) -> (title: String, detail: String, image: NSImage?, monospaced: Bool) {
        let hosts = node.hostCount == 1 ? "1 host" : "\(node.hostCount) hosts"
        switch node.kind {
        case let .app(key):
            let identity = monitor.identity(key)
            return (identity?.displayName ?? "Unknown", "\(identity?.signer.title ?? "") · \(hosts)", identity.map(AppIcons.icon(for:)), false)
        case .macOS:
            return (MacOSRow.title, "\(MacOSRow.programs(node.children.count)) · \(hosts)", MacOSRow.icon, false)
        case let .domain(domain):
            return (DomainName.unicode(domain), hosts, AppIcons.symbol("globe"), IPAddress(domain) != nil)
        case let .country(code):
            let title = code.isEmpty ? "No Known Place" : "\(Countries.flag(code)) \(Countries.name(code))"
            return (title, hosts, code.isEmpty ? AppIcons.symbol("mappin.slash") : nil, false)
        case let .group(group):
            let symbol = group == .incoming ? "arrow.down.left.circle" : "house"
            return (group.title, hosts, AppIcons.symbol(symbol), false)
        case let .host(host):
            return (DomainName.unicode(host.name), hostDetail(host), hostImage(host), IPAddress(host.name) != nil)
        }
    }

    /// An app that's an extension says so; a host a blocklist denied says so, with what can be done about it.
    private func configureBadges(_ cell: NameCell, node: TrafficNode) {
        var badges: [NameCell.Badge] = []
        if case let .app(key) = node.kind, let identity = monitor.identity(key), let kind = identity.extensionKind {
            badges.append(NameCell.Badge(text: "Extension", symbol: "puzzlepiece.extension", tint: Theme.shieldTextNS,
                                         help: monitor.extensions.help(for: identity) ?? kind.title, spoken: kind.title, menu: nil))
        }
        if let host = node.host, !host.verdicts.entries.isEmpty {
            let entries = host.verdicts.entries
            let identity = monitor.identity(host.app)
            let help = entries.count == 1 ? "Denied by the blocklist entry “\(entries[0])”. Click for what to do about it."
                : "Denied by the blocklist entries \(entries.map { "“\($0)”" }.joined(separator: ", ")). Click for what to do about them."
            badges.append(NameCell.Badge(text: "Blocklist", symbol: SidebarSymbols.blocklist, tint: Theme.deniedNS, help: help,
                                         spoken: "Denied by a blocklist", menu: { [weak self] in
                guard let self else { return nil }
                let menu = NSMenu()
                let header = NSMenuItem(title: entries.count == 1 ? "Denied by “\(entries[0])”" : "Denied by \(entries.count) entries", action: nil,
                                        keyEquivalent: "")
                header.isEnabled = false
                menu.addItem(header)
                actions.blocklistItems(entries, identity: identity).forEach(menu.addItem)
                return menu
            }))
        }
        cell.show(badges)
    }

    // MARK: Rules

    /// What the rules did with a row's connections.
    private func ruleState(_ node: TrafficNode) -> RuleState {
        let tally = node.verdicts
        if tally.waiting > 0 { return .waiting }
        if tally.allowed == 0, tally.denied == 0 { return .none }
        if tally.allowed > 0, tally.denied > 0 { return .partial }
        let rules = tally.ruleIDs.compactMap { state.rule($0) }
        if rules.contains(where: { $0.priority == .override }) { return .override }
        if rules.contains(where: \.needsReview) { return .toReview(allowed: tally.allowed > 0) }
        return tally.denied > 0 ? .denied : .allowed
    }

    /// Whether a rule can be made for a row: not for a country, or for a program that couldn't be identified; for macOS's
    /// row, for any of the programs a decision for it covers.
    private func canDecide(_ node: TrafficNode) -> Bool {
        if node.isMacOS { return !decisionScopes(node).isEmpty }
        return actions.rule(for: node.scope, action: .allow, duration: nil) != nil
    }

    /// What Allow and Deny make rules for, for a row: its own connections; for macOS's row, those of its programs a
    /// decision for the whole row covers, as its control in the Map view's panel does (`MonitorModel.macOSDecided`), so
    /// not mDNSResponder's name lookups, which are always allowed.
    private func decisionScopes(_ node: TrafficNode) -> [MonitorSelection] {
        guard node.isMacOS else { return [node.scope] }
        let decided = Set(monitor.macOSDecided(node.children.compactMap(\.scope.app)))
        return node.scopes.filter { $0.app.map(decided.contains) ?? false }
    }

    /// The rule button's menu: allow or deny what its row shows, forever or for a while. The button is its row's alone:
    /// it chooses its row, unless the row is already one of several chosen. macOS's row's allows or denies its programs
    /// together (see `decisionScopes`).
    private func showRuleMenu(for row: Row, from view: NSView) {
        let node = row.node
        guard canDecide(node) else { return }
        let index = outlineView.row(forItem: row)
        if index >= 0, !outlineView.selectedRowIndexes.contains(index) {
            outlineView.selectRowIndexes(IndexSet(integer: index), byExtendingSelection: false)
        }
        let menu = NSMenu()
        addDecisions(to: menu, scopes: decisionScopes(node), asksBeforeDenying: node.isMacOS)
        if !node.isMacOS {
            let scope = node.scope
            menu.addItem(.separator())
            menu.addItem(closureMenuItem("New Rule…") { [weak self] in
                self?.monitor.selection = scope
                self?.actions.newRule()
            })
        }
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: view.bounds.height + 4), in: view)
    }

    /// Allow and Deny, each forever, for 5 minutes, for an hour, or until logout: a rule for each row.
    private func addDecisions(to menu: NSMenu, scope: MonitorSelection) {
        addDecisions(to: menu, scopes: [scope])
    }

    /// `asksBeforeDenying`: the scopes take in macOS's row's programs, which denying asks about first.
    private func addDecisions(to menu: NSMenu, scopes: [MonitorSelection], asksBeforeDenying: Bool = false) {
        for action in [RuleAction.allow, .deny] {
            let item = NSMenuItem(title: action.title, action: nil, keyEquivalent: "")
            let sub = NSMenu()
            let decide = { [weak self] (decision: @escaping (RuleActions) -> Void) in
                guard let self else { return }
                let actions = actions
                guard action == .deny, asksBeforeDenying else { return decision(actions) }
                MacOSRow.confirmDenying(actions: actions) { decision(actions) }
            }
            sub.addItem(closureMenuItem("Forever") { decide { $0.decide(scopes, action) } })
            sub.addItem(closureMenuItem("For 5 Minutes") { decide { $0.decide(scopes, action, duration: 300) } })
            sub.addItem(closureMenuItem("For 1 Hour") { decide { $0.decide(scopes, action, duration: 3_600) } })
            sub.addItem(closureMenuItem("Until Logout") { decide { $0.decideUntilLogout(scopes, action) } })
            item.submenu = sub
            menu.addItem(item)
        }
    }

    private func hostDetail(_ host: HostSummary) -> String {
        var parts: [String] = []
        if host.direction == .incoming { parts.append("Incoming") }
        let ports = host.ports.prefix(3).map(String.init).joined(separator: ", ") + (host.ports.count > 3 ? "…" : "")
        parts.append(host.transports.map(\.title).joined(separator: "/") + " " + ports)
        if host.scope == .localNetwork { parts.append("Local network") }
        if let via = host.viaNames.first { parts.append("via " + via) }
        if let org = host.geo?.organization { parts.append(org) }
        return parts.joined(separator: " · ")
    }

    private func hostImage(_ host: HostSummary) -> NSImage? {
        let symbol = host.direction == .incoming ? "arrow.down.left.circle" : (host.scope == .localNetwork ? "house" : "globe")
        return AppIcons.symbol(symbol)
    }

    // MARK: Choosing

    func outlineViewSelectionDidChange(_ notification: Notification) {
        guard !isReloading else { return }
        // macOS's row chooses its programs.
        var seen = Set<MonitorSelection>()
        let chosen = outlineView.selectedRowIndexes.flatMap { (outlineView.item(atRow: $0) as? Row)?.node.scopes ?? [] }.filter { seen.insert($0).inserted }
        isReloading = true
        // In the order they were chosen: those already chosen first.
        let kept = monitor.selections.filter(chosen.contains)
        monitor.selections = kept + chosen.filter { !kept.contains($0) }
        isReloading = false
    }

    /// A click in the list: the inspector shows the row again, rather than a line of the log. (A plain click on one of
    /// several rows chosen chooses it alone: `ChoosingOutlineView`.)
    @objc func rowClicked(_ sender: Any?) {
        if monitor.logChoice != nil { monitor.logChoice = nil }
    }

    @objc func toggleRow(_ sender: Any?) {
        guard let row = outlineView.item(atRow: outlineView.clickedRow) as? Row, !row.children.isEmpty else { return }
        if outlineView.isItemExpanded(row) { outlineView.collapseItem(row) } else { outlineView.expandItem(row) }
    }

    // MARK: The context menu

    private func makeContextMenu() -> NSMenu {
        let menu = NSMenu()
        menu.delegate = contextMenuDelegate
        return menu
    }

    private lazy var contextMenuDelegate = ContextMenuDelegate(owner: self)

    /// Builds the context menu for the row right-clicked, as it opens.
    final class ContextMenuDelegate: NSObject, NSMenuDelegate {
        weak var owner: ConnectionListController?

        init(owner: ConnectionListController) { self.owner = owner }

        func menuNeedsUpdate(_ menu: NSMenu) {
            MainActor.assumeIsolated { owner?.fill(menu) }
        }
    }

    fileprivate func fill(_ menu: NSMenu) {
        menu.removeAllItems()
        let rows = targetRows
        // macOS's row: what can be done to all of its programs together.
        if rows.count > 1 || rows.first?.node.isMacOS == true {
            fill(menu, many: rows)
            return
        }
        guard let row = rows.first else { return }
        let node = row.node
        let scope = node.scope
        if canDecide(node) {
            addDecisions(to: menu, scope: scope)
            menu.addItem(closureMenuItem("New Rule…") { [weak self] in
                self?.monitor.selection = scope
                self?.actions.newRule()
            })
        }
        if let app = scope.app, let identity = monitor.identity(app) {
            let show = closureMenuItem("Show Rules") { [weak self] in
                self?.monitor.selection = scope
                NSApp.sendAction(#selector(MainWindowController.showRulesForSelection(_:)), to: nil, from: nil)
            }
            show.keyEquivalentModifierMask = []
            menu.addItem(show)
            // Holding ⌥: the rules that decided the row's connections.
            let recent = closureMenuItem("Show Recently Used Rules") { [weak self] in
                self?.monitor.selection = scope
                self?.actions.showRecentlyUsedRules(node.verdicts, app: identity)
            }
            recent.isAlternate = true
            recent.keyEquivalentModifierMask = .option
            menu.addItem(recent)
        }
        addRuleRemovals(to: menu, node: node)
        if !node.verdicts.entries.isEmpty {
            let item = NSMenuItem(title: "Blocklist", action: nil, keyEquivalent: "")
            let sub = NSMenu(title: "Blocklist")
            actions.blocklistItems(node.verdicts.entries, identity: scope.app.flatMap { monitor.identity($0) }).forEach(sub.addItem)
            item.submenu = sub
            menu.addItem(item)
        }
        menu.addItem(.separator())
        menu.addItem(closureMenuItem("Focus on This") { [weak self] in self?.focus(on: node) })
        menu.addItem(.separator())
        let identity = scope.app.flatMap { monitor.identity($0) }
        menu.addItem(closureMenuItem(node.host == nil ? "Copy Name" : "Copy Host Name") { [weak self] in
            self?.put(self?.appearance(of: node).title.replacingOccurrences(of: "^\\S+ ", with: "", options: .regularExpression,
                                                                            range: nil).isEmpty == false ? self?.name(of: node) : nil)
        })
        if let host = node.host {
            if IPAddress(host.name) == nil { menu.addItem(closureMenuItem("Copy Domain") { [weak self] in self?.put(host.domain) }) }
            if !host.addresses.isEmpty {
                menu.addItem(closureMenuItem(host.addresses.count == 1 ? "Copy IP Address" : "Copy IP Addresses") { [weak self] in
                    self?.put(host.addresses.joined(separator: "\n"))
                })
            }
        } else if case let .domain(domain) = node.kind {
            menu.addItem(closureMenuItem("Copy Domain") { [weak self] in self?.put(domain) })
        }
        if let identity, !identity.path.isEmpty {
            menu.addItem(closureMenuItem("Copy Path") { [weak self] in self?.put(identity.path) })
            menu.addItem(closureMenuItem("Show in Finder") {
                NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: identity.appPath ?? identity.path)])
            })
        }
        if let words = webSearchWords(for: node) {
            menu.addItem(closureMenuItem("Search the Web for “\(Self.short(words, 40))”") { WebSearch.search(words) })
        }
        // An app's row: its traffic into a pcap file.
        if scope.isSingleApp, let identity, CaptureController.shared.canCapture(identity) {
            menu.addItem(closureMenuItem(CaptureController.title) { CaptureController.shared.capture(identity) })
        }
        if let identity, let item = HealthyPaws.menuItem(for: [identity]) { menu.addItem(item) }
        menu.addItem(.separator())
        if actions.rule(for: scope, action: .hide, duration: nil) != nil {
            menu.addItem(closureMenuItem("Hide Connections…") { [weak self] in self?.actions.hide(scope) })
        }
        menu.addItem(closureMenuItem("Remove from List…") { [weak self] in self?.actions.removeFromList(scope) })
    }

    /// The context menu of several rows chosen at once (right-clicking one of them), or of macOS's row, which stands for
    /// its programs: what can be done to all of them together. Allow and Deny make a rule each (for macOS's row, for the
    /// programs a decision for it covers; denying them asks first), Reset deletes the rules about nothing but any of
    /// them, Copy Names copies a name a line, and Hide Connections and Remove from List ask once.
    private func fill(_ menu: NSMenu, many rows: [Row]) {
        var seen = Set<MonitorSelection>()
        let scopes = rows.flatMap(\.node.scopes).filter { seen.insert($0).inserted }
        var seenDeciding = Set<MonitorSelection>()
        let deciding = rows.flatMap { decisionScopes($0.node) }.filter { seenDeciding.insert($0).inserted }
        let macOS = rows.first { $0.node.isMacOS }
        let title = rows.count == 1 && macOS != nil ? "\(MacOSRow.title): \(MacOSRow.programs(scopes.count))" : "\(rows.count) Rows Chosen"
        let header = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        header.isEnabled = false
        menu.addItem(header)
        if !actions.rules(for: deciding, action: .allow, duration: nil).isEmpty {
            addDecisions(to: menu, scopes: deciding, asksBeforeDenying: macOS != nil)
        }
        if !actions.resetRules(for: scopes).isEmpty {
            let item = closureMenuItem("Reset…") { [weak self] in self?.actions.reset(scopes) }
            item.toolTip = "Delete the rules about nothing but these connections, so GuardDog asks about them again"
            menu.addItem(item)
        }
        menu.addItem(.separator())
        menu.addItem(closureMenuItem("Copy Names") { [weak self] in
            guard let self else { return }
            put(names(of: rows).joined(separator: "\n"))
        })
        // (Not for macOS's row, whose programs are macOS's own.)
        if macOS == nil, let item = HealthyPaws.menuItem(for: scopes.compactMap { $0.app.flatMap { monitor.identity($0) } }) {
            menu.addItem(item)
        }
        menu.addItem(.separator())
        if !actions.rules(for: scopes, action: .hide, duration: nil).isEmpty {
            menu.addItem(closureMenuItem("Hide Connections…") { [weak self] in self?.actions.hide(scopes) })
        }
        menu.addItem(closureMenuItem("Remove from List…") { [weak self] in self?.actions.removeFromList(scopes) })
    }

    /// Delete Rule (the rule that decided the row, or a choice of them) and Reset (the rules about nothing but the row).
    private func addRuleRemovals(to menu: NSMenu, node: TrafficNode) {
        let deciding = actions.decidingRules(node.verdicts)
        if deciding.count == 1, let rule = deciding.first {
            let item = closureMenuItem("Delete Rule…") { [weak self] in self?.actions.deleteDecidingRule(rule) }
            item.toolTip = rule.sentence
            menu.addItem(item)
        } else if deciding.count > 1 {
            let item = NSMenuItem(title: "Delete Rule", action: nil, keyEquivalent: "")
            let sub = NSMenu(title: "Delete Rule")
            for rule in deciding.prefix(12) {
                sub.addItem(closureMenuItem(Self.short(rule.sentence) + "…") { [weak self] in self?.actions.deleteDecidingRule(rule) })
            }
            item.submenu = sub
            menu.addItem(item)
        }
        if !actions.resetRules(for: node.scope).isEmpty {
            let scope = node.scope
            let item = closureMenuItem("Reset…") { [weak self] in self?.actions.reset(scope) }
            item.toolTip = "Delete the rules about nothing but these connections, so GuardDog asks about them again"
            menu.addItem(item)
        }
    }

    /// A rule's sentence (or a name), short enough for a menu.
    static func short(_ sentence: String, _ limit: Int = 70) -> String {
        sentence.count > limit ? String(sentence.prefix(limit - 1)) + "…" : sentence
    }

    /// What Search the Web looks up for a row: a host's or a domain's name, or an app's. Nothing for a country or a group.
    private func webSearchWords(for node: TrafficNode) -> String? {
        switch node.kind {
        case let .app(key): monitor.identity(key).flatMap { $0.isUnknown ? nil : $0.displayName }
        case let .domain(domain): DomainName.unicode(domain)
        case let .host(host): DomainName.unicode(host.name)
        case .macOS, .country, .group: nil
        }
    }

    /// The rows' names, for copying, a line each: macOS's row's are its programs'.
    private func names(of rows: [Row]) -> [String] {
        rows.flatMap { $0.node.isMacOS ? $0.children : [$0] }.map { name(of: $0.node) }.filter { !$0.isEmpty }
    }

    /// What a row is called, for copying.
    private func name(of node: TrafficNode) -> String {
        switch node.kind {
        case let .app(key): monitor.identity(key)?.displayName ?? key
        case .macOS: MacOSRow.title
        case let .domain(domain): domain
        case let .country(code): code.isEmpty ? "" : Countries.name(code)
        case let .group(group): group.title
        case let .host(host): host.name
        }
    }

    /// Connection ▸ Focus on This: the search, narrowed to what a row shows.
    func focus(on node: TrafficNode) {
        let token: String
        switch node.kind {
        case let .app(key):
            let name = monitor.identity(key)?.displayName ?? key
            token = name.contains(" ") ? "app:\"\(name)\"" : "app:\(name)"
        case let .domain(domain): token = "host:\(domain)"
        case let .country(code): token = code.isEmpty ? "" : "country:\(code.lowercased())"
        case .macOS, .group: return
        case let .host(host): token = IPAddress(host.name) == nil ? "host:\(host.name)" : "ip:\(host.name)"
        }
        guard !token.isEmpty else { return }
        NSApp.sendAction(#selector(MainWindowController.searchFor(_:)), to: nil, from: token as NSString)
    }

    /// Focus on what's chosen (Connection ▸ Focus on This).
    func focusOnSelection() {
        guard let selection = monitor.selection, let row = rowsByID.values.first(where: { $0.node.scope == selection }) else { return }
        focus(on: row.node)
    }

    /// The rows a context menu acts on: every row chosen, when the one right-clicked is one of them (or none was); else
    /// the row right-clicked alone, as in the Finder.
    private var targetRows: [Row] {
        let chosen = outlineView.selectedRowIndexes
        let clicked = outlineView.clickedRow
        let indexes = clicked >= 0 && !chosen.contains(clicked) ? IndexSet(integer: clicked) : chosen
        return indexes.compactMap { outlineView.item(atRow: $0) as? Row }
    }

    /// The rows chosen, in the list's order.
    private var chosenRows: [Row] {
        outlineView.selectedRowIndexes.compactMap { outlineView.item(atRow: $0) as? Row }
    }

    /// Edit ▸ Copy (⌘C): the chosen rows' names, a line each.
    @objc func copy(_ sender: Any?) {
        let names = names(of: chosenRows)
        guard !names.isEmpty else { return }
        put(names.joined(separator: "\n"))
    }

    private func put(_ text: String?) {
        guard let text, !text.isEmpty else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        switch menuItem.action {
        case #selector(copy(_:)): return !chosenRows.isEmpty
        default: return true
        }
    }
}

/// A row of the list, which flashes red when one of its connections is denied.
final class MonitorRowView: NSTableRowView {
    private static let identifier = NSUserInterfaceItemIdentifier("MonitorRowView")
    private var flashLayer: CALayer?

    /// A row view the outline put by when its row left the screen, or a new one. (One made anew for every row that
    /// scrolls in leaves AppKit holding the old one's disclosure triangle: see `OutlineUpdates`.)
    static func reused(in outlineView: NSOutlineView) -> MonitorRowView {
        if let view = outlineView.makeView(withIdentifier: identifier, owner: nil) as? MonitorRowView { return view }
        let view = MonitorRowView()
        view.identifier = identifier
        return view
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        flashLayer?.removeAllAnimations()
        flashLayer?.opacity = 0
    }

    func flash() {
        wantsLayer = true
        let layer = flashLayer ?? CALayer()
        if flashLayer == nil {
            self.layer?.addSublayer(layer)
            flashLayer = layer
        }
        layer.frame = bounds
        layer.backgroundColor = Theme.deniedNS.withAlphaComponent(0.28).cgColor
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = 1
        fade.toValue = 0
        fade.duration = 1.2
        fade.timingFunction = CAMediaTimingFunction(name: .easeOut)
        layer.opacity = 0
        layer.add(fade, forKey: "flash")
    }

    override func layout() {
        super.layout()
        flashLayer?.frame = bounds
    }
}

/// Two short bars: data sent (orange, above) and received (blue, below), as shares of the busiest row's.
final class MeterCell: NSTableCellView {
    static let identifier = NSUserInterfaceItemIdentifier("MeterCell")
    private var sent: Double = 0
    private var received: Double = 0

    init() {
        super.init(frame: .zero)
        identifier = Self.identifier
        setAccessibilityElement(true)
        setAccessibilityRole(.levelIndicator)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func configure(sent: Double, received: Double, help: String) {
        let sent = min(1, max(0, sent)), received = min(1, max(0, received))
        if sent != self.sent || received != self.received {
            self.sent = sent
            self.received = received
            needsDisplay = true
        }
        if toolTip != help {
            toolTip = help
            setAccessibilityLabel(help)
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        let width = bounds.width - 8
        let height: CGFloat = 4
        let middle = bounds.midY
        NSColor.tertiaryLabelColor.withAlphaComponent(0.18).setFill()
        NSBezierPath(roundedRect: NSRect(x: 2, y: middle + 1, width: width, height: height), xRadius: 2, yRadius: 2).fill()
        NSBezierPath(roundedRect: NSRect(x: 2, y: middle - 1 - height, width: width, height: height), xRadius: 2, yRadius: 2).fill()
        // A share too small to see still shows as a sliver.
        if sent > 0 {
            Theme.sentNS.setFill()
            NSBezierPath(roundedRect: NSRect(x: 2, y: middle + 1, width: max(3, width * sent), height: height), xRadius: 2, yRadius: 2).fill()
        }
        if received > 0 {
            Theme.receivedNS.setFill()
            NSBezierPath(roundedRect: NSRect(x: 2, y: middle - 1 - height, width: max(3, width * received), height: height), xRadius: 2, yRadius: 2).fill()
        }
    }

    override var isFlipped: Bool { false }
}

/// The first column: an icon, a name, its badges, and a line about it beside the name.
final class NameCell: NSTableCellView {
    static let identifier = NSUserInterfaceItemIdentifier("NameCell")
    private let icon = NSImageView()
    private let title = NSTextField(labelWithString: "")
    private let detail = NSTextField(labelWithString: "")
    private let badgeStack = NSStackView()
    private var badgeViews: [RowBadge] = []
    private var badgeGap: NSLayoutConstraint?
    private var spoken = ""

    /// A badge beside the name: what it says, and the menu clicking it opens, if any.
    struct Badge {
        var text: String
        var symbol: String?
        var tint: NSColor
        var help: String
        var spoken: String
        var menu: (() -> NSMenu?)?
    }

    init() {
        super.init(frame: .zero)
        identifier = Self.identifier
        imageView = icon
        textField = title
        title.lineBreakMode = .byTruncatingTail
        detail.lineBreakMode = .byTruncatingTail
        detail.textColor = .secondaryLabelColor
        detail.font = .systemFont(ofSize: 11)
        title.setContentCompressionResistancePriority(.defaultHigh, for: .horizontal)
        detail.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        // The cell's own label names the row: the icon would only add "image".
        icon.setAccessibilityElement(false)
        badgeStack.orientation = .horizontal
        badgeStack.spacing = 4
        badgeStack.detachesHiddenViews = true
        badgeStack.setContentCompressionResistancePriority(.required, for: .horizontal)
        badgeStack.setHuggingPriority(.required, for: .horizontal)
        for view in [icon, title, badgeStack, detail] {
            view.translatesAutoresizingMaskIntoConstraints = false
            addSubview(view)
        }
        let gap = badgeStack.leadingAnchor.constraint(equalTo: title.trailingAnchor, constant: 0)
        badgeGap = gap
        NSLayoutConstraint.activate([
            icon.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 2),
            icon.centerYAnchor.constraint(equalTo: centerYAnchor),
            icon.widthAnchor.constraint(equalToConstant: 18),
            icon.heightAnchor.constraint(equalToConstant: 18),
            title.leadingAnchor.constraint(equalTo: icon.trailingAnchor, constant: 6),
            title.centerYAnchor.constraint(equalTo: centerYAnchor),
            gap,
            badgeStack.centerYAnchor.constraint(equalTo: title.centerYAnchor),
            detail.leadingAnchor.constraint(equalTo: badgeStack.trailingAnchor, constant: 8),
            detail.firstBaselineAnchor.constraint(equalTo: title.firstBaselineAnchor),
            detail.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -4),
        ])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func configure(title text: String, detail line: String, image: NSImage?, monospaced: Bool) {
        if title.stringValue != text { title.stringValue = text }
        let font = monospaced ? Theme.codeFont(12.5) : .systemFont(ofSize: 13)
        if title.font != font { title.font = font }
        if detail.stringValue != line { detail.stringValue = line }
        if icon.image !== image {
            icon.image = image
            icon.contentTintColor = image?.isTemplate == true ? .secondaryLabelColor : nil
        }
        let spoken = "\(text), \(line)"
        if spoken != self.spoken || accessibilityLabel() != spoken {
            self.spoken = spoken
            setAccessibilityLabel(spoken)
        }
    }

    /// The badges beside the name (none: no room taken).
    func show(_ badges: [Badge]) {
        while badgeViews.count < badges.count {
            let view = RowBadge()
            badgeViews.append(view)
            badgeStack.addArrangedSubview(view)
        }
        for (index, view) in badgeViews.enumerated() {
            guard index < badges.count else {
                view.isHidden = true
                view.menuProvider = nil
                continue
            }
            let badge = badges[index]
            view.isHidden = false
            view.configure(badge.text, symbol: badge.symbol, tint: badge.tint, help: badge.help, spoken: badge.spoken)
            view.menuProvider = badge.menu
            view.isEmphasized = backgroundStyle == .emphasized
        }
        let gap: CGFloat = badges.isEmpty ? 0 : 6
        if badgeGap?.constant != gap { badgeGap?.constant = gap }
        if !badges.isEmpty { setAccessibilityLabel(([spoken] + badges.map(\.spoken)).joined(separator: ", ")) }
    }

    /// The words of the badges on screen, for the self-test.
    var badgeTexts: [String] { badgeViews.filter { !$0.isHidden }.compactMap { $0.accessibilityLabel() } }

    override var backgroundStyle: NSView.BackgroundStyle {
        didSet { for view in badgeViews { view.isEmphasized = backgroundStyle == .emphasized } }
    }
}

/// A number, on the right of its column.
final class ValueCell: NSTableCellView {
    static let identifier = NSUserInterfaceItemIdentifier("ValueCell")
    private let field = NSTextField(labelWithString: "")

    init() {
        super.init(frame: .zero)
        identifier = Self.identifier
        textField = field
        field.alignment = .right
        field.font = .monospacedDigitSystemFont(ofSize: 12, weight: .regular)
        field.lineBreakMode = .byTruncatingHead
        field.translatesAutoresizingMaskIntoConstraints = false
        addSubview(field)
        NSLayoutConstraint.activate([
            field.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 2),
            field.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -4),
            field.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func configure(_ text: String, color: NSColor, centered: Bool = false) {
        if field.stringValue != text { field.stringValue = text }
        if field.textColor != color { field.textColor = color }
        let alignment: NSTextAlignment = centered ? .center : .right
        if field.alignment != alignment { field.alignment = alignment }
    }
}

/// What the rules did with a row's connections, as its rule button shows it.
enum RuleState: Equatable {
    /// Nothing decided them yet (the filter was off, or they're macOS's own lookups).
    case none
    case allowed
    case denied
    /// Decided by a rule made without asking, waiting to be reviewed.
    case toReview(allowed: Bool)
    /// Some allowed, some denied.
    case partial
    /// Waiting for an answer.
    case waiting
    /// Denied by the rule GuardDog made when a program's code changed and the person chose to deny it.
    case override

    var symbol: String {
        switch self {
        case .none: "circle"
        case .allowed: "checkmark.circle.fill"
        case .denied: "xmark.circle.fill"
        case .toReview: "questionmark.circle.fill"
        case .partial: "circle.lefthalf.filled"
        case .waiting: "ellipsis.circle.fill"
        case .override: "exclamationmark.octagon.fill"
        }
    }

    var color: NSColor {
        switch self {
        case .none: .tertiaryLabelColor
        case .allowed: Theme.allowedNS
        case .denied: Theme.deniedNS
        case .toReview: Theme.shieldNS
        case .partial: .secondaryLabelColor
        case .waiting: Theme.accentNS
        case .override: Theme.deniedNS
        }
    }

    var title: String {
        switch self {
        case .none: "No rule yet"
        case .allowed: "Allowed"
        case .denied: "Denied"
        case let .toReview(allowed): allowed ? "Allowed, to review" : "Denied, to review"
        case .partial: "Some allowed, some denied"
        case .waiting: "Waiting for an answer"
        case .override: "Denied: its code changed"
        }
    }
}

/// The rule button: what the rules did, and a menu to allow or deny.
final class RuleStateCell: NSTableCellView {
    static let identifier = NSUserInterfaceItemIdentifier("RuleStateCell")
    private let button = NSButton()
    private var onClick: ((NSView) -> Void)?
    private(set) var ruleState: RuleState = .none
    /// What the button shows, once it's shown something: set again only when it changes.
    private var shown: (state: RuleState, canDecide: Bool)?

    init() {
        super.init(frame: .zero)
        identifier = Self.identifier
        button.isBordered = false
        button.imagePosition = .imageOnly
        button.target = self
        button.action = #selector(clicked(_:))
        button.translatesAutoresizingMaskIntoConstraints = false
        addSubview(button)
        NSLayoutConstraint.activate([
            button.centerXAnchor.constraint(equalTo: centerXAnchor),
            button.centerYAnchor.constraint(equalTo: centerYAnchor),
            button.widthAnchor.constraint(equalToConstant: 22),
            button.heightAnchor.constraint(equalToConstant: 20),
        ])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func configure(_ state: RuleState, canDecide: Bool = true, onClick: @escaping (NSView) -> Void) {
        ruleState = state
        self.onClick = onClick
        if let shown, shown.state == state, shown.canDecide == canDecide { return }
        shown = (state, canDecide)
        let configuration = NSImage.SymbolConfiguration(pointSize: 14, weight: .regular)
        button.image = NSImage(systemSymbolName: state.symbol, accessibilityDescription: state.title)?.withSymbolConfiguration(configuration)
        button.contentTintColor = state.color
        button.isEnabled = canDecide
        button.toolTip = canDecide ? state.title + ". Click to allow or deny." : state.title + "."
        button.setAccessibilityLabel(state.title)
        button.setAccessibilityHelp(canDecide ? "Allow or deny these connections" : "")
        // Waiting for an answer: the button pulses.
        button.wantsLayer = true
        if state == .waiting {
            if button.layer?.animation(forKey: "pulse") == nil {
                let pulse = CABasicAnimation(keyPath: "opacity")
                pulse.fromValue = 1
                pulse.toValue = 0.35
                pulse.duration = 0.8
                pulse.autoreverses = true
                pulse.repeatCount = .infinity
                button.layer?.add(pulse, forKey: "pulse")
            }
        } else {
            button.layer?.removeAnimation(forKey: "pulse")
        }
    }

    @objc private func clicked(_ sender: NSButton) {
        onClick?(sender)
    }
}
