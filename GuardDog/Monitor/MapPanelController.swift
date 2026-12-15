import AppKit
import GuardDogKit

/// The list in the Map view's panel: the apps the Monitor lists (all of them, or the one it's focused on, as the search,
/// the filters and the places chosen on the map leave them), each opening to its hosts, with their traffic and an
/// allow-or-deny control. macOS's own background programs are listed together under a macOS row, which sums them up and
/// whose control acts on all of them. Rows are kept by id; twice a second only the rows on screen are drawn again,
/// unless the rows themselves changed. Several rows can be chosen (⇧-click for the rows between, ⌘-click to add or take
/// away one): the Monitor shows what they cover together, and with none chosen, everything. While the pointer is over
/// the list, or a row's menu is open, the rows keep their places (`held(_:under:)`).
final class MapPanelController: NSObject, NSOutlineViewDataSource, NSOutlineViewDelegate {
    let app: AppModel
    let options: MapPanelOptions
    let outlineView = MapPanelOutlineView()
    let scrollView = MapPanelScrollView()

    private var monitor: MonitorModel { app.monitor }
    private var state: FilterState { app.state }
    /// The apps listed, in order, each with its hosts, and macOS's row among them, with its programs.
    private(set) var rows: [MapPanelRow] = []
    private var rowsByID: [String: MapPanelRow] = [:]
    /// The rows that were dropped at the last reload, kept a while longer: the outline doesn't keep its items, and may
    /// still point at them until it has reloaded and the run loop has turned.
    private var retired: [MapPanelRow] = []
    /// Each row's children's ids in order, and the apps' ("" for them): when they change, the outline is told which rows
    /// came, went or moved (`OutlineUpdates`); otherwise only the rows on screen are drawn again.
    private var levels: OutlineUpdates.Levels = [:]
    /// By Traffic: when each row's traffic began, kept from one reload to the next, and each row's rank this reload.
    private var ranking = TrafficRanking()
    private var ranks: [String: TrafficRank] = [:]
    private var isSyncing = false
    private let standings = RuleStandings()
    /// What allowing each partly allowed app would change (`allowChange(for:)`), by row id, with the hosts it was worked
    /// out for, and the standings' generation it was worked out in.
    private var allowChanges: (generation: Int, changes: [String: (hosts: Set<String>, change: RuleChanges)]) = (-1, [:])
    private var lastSample = Date.distantPast
    /// The busiest app's and host's rate in the last few seconds, and data in the time shown: what fills a meter.
    private var scales = (apps: 1.0, hosts: 1.0, appTotals: 1.0, hostTotals: 1.0)
    private var deniedCounts: [String: Int] = [:]
    private var lastSidebar: SidebarItem?
    /// Set when something changed while the list was out of sight: it's worked out again when it's back.
    private var isStale = false
    /// Rows whose change is on its way to the filter: their controls wait for it.
    private var pending: Set<String> = []
    /// Rows chosen elsewhere (in Details, on the map, by a link) that weren't listed yet: the list scrolls to them once
    /// they are.
    private var scrollsToChoice = false
    private lazy var menuDelegate = ContextMenuDelegate(owner: self)
    /// The order the rows were last put in, and whether the last reload kept them where they were instead.
    private var lastOrder: MapPanelOrder?
    private var isHolding = false
    /// A row's context menu is open.
    private var isMenuOpen = false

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
        // The panel it's in lays the wash over the window's glass.
        outlineView.backgroundColor = .clear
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
        scrollView.drawsBackground = false
        reload()
        outlineView.onUnhide = { [weak self] in
            if self?.isStale == true { self?.reload() }
        }
        scrollView.onPointerExit = { [weak self] in self?.releaseHold() }
        follow(self, read: { panel in
            _ = panel.state.rules
            _ = panel.state.library
            _ = panel.state.settings
        }, changed: { panel in
            panel.standings.invalidate()
            panel.reloadIfShown()
        })
        follow(self, read: { panel in
            _ = panel.monitor.revision
            _ = panel.options.order
            _ = panel.app.settings.rateUnit
        }, changed: { $0.reloadIfShown() })
        // What's chosen elsewhere (Details, the map, a link), chosen here too; what the list itself chose needs nothing.
        follow(self, read: { _ = $0.monitor.selections }, changed: { panel in
            guard !panel.isSyncing, Set(panel.chosenRows.flatMap(\.scopes)) != Set(panel.monitor.selections) else { return }
            panel.isSyncing = true
            panel.select(panel.monitor.selections, scroll: true)
            panel.isSyncing = false
        })
    }

    // MARK: Reloading

    /// Behind the rules or another layout the rows aren't worked out: that takes a while with many rules, and the traffic
    /// would have it done every second, holding up whatever is in front.
    private func reloadIfShown() {
        if scrollView.isHiddenOrHasHiddenAncestor { isStale = true } else { reload() }
    }

    /// The rows again: what's listed, what decides it and its traffic; what's open and chosen stays.
    func reload() {
        isStale = false
        // macOS's row chosen: programs new to it are chosen with it.
        let macOSBefore = rowsByID[MapPanelRow.macOSID]
        let macOSChosen = macOSBefore.map { outlineView.isRowSelected(outlineView.row(forItem: $0)) } ?? false
        let programsBefore = Set(macOSBefore?.scopes ?? [])
        var alive: [String: MapPanelRow] = [:]
        func row(_ id: String, _ kind: MapPanelRow.Kind) -> MapPanelRow {
            let row = rowsByID[id] ?? MapPanelRow(id: id, kind: kind)
            row.kind = kind
            alive[id] = row
            return row
        }
        var listed: [MapPanelRow] = []
        var appRows: [MapPanelRow] = []
        var programs: [(row: MapPanelRow, summary: AppSummary)] = []
        var hosts: [HostSummary] = []
        rankByTraffic()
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
            appRows.append(appRow)
            if monitor.isUnderMacOS(summary.id) { programs.append((appRow, summary)) } else { listed.append(appRow) }
        }
        // macOS's background programs, under a row of their own that sorts among the apps.
        var macOSRow: MapPanelRow?
        if !programs.isEmpty {
            let group = row(MapPanelRow.macOSID, .macOS(MacOSSummary(programs.map(\.summary))))
            group.parent = nil
            group.children = programs.map(\.row)
            for program in group.children { program.parent = group }
            listed.insert(group, at: listed.firstIndex { precedes(group, $0) } ?? listed.count)
            macOSRow = group
        }
        let states = standings.states(for: hosts, monitor: monitor, state: state)
        for appRow in appRows {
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
        if let macOSRow {
            // Its programs' states together; it acts on those it can (not one listed only for macOS's DNS lookups, which
            // are always allowed). A press allows when that would allow any of them, as their own controls would.
            let deciding = self.deciding(macOSRow)
            macOSRow.toggle = RuleToggleState.combined(macOSRow.children.map(\.toggle))
            macOSRow.canDecide = !deciding.isEmpty
            macOSRow.flipAction = macOSRow.toggle.side != .allow && deciding.contains { $0.flipAction == .allow } ? .allow : .deny
        }
        // The pointer over the list, or a row's menu open: the rows keep their places, so the one about to be clicked
        // doesn't move from under the pointer as something else gets busy. A new order chosen is taken at once.
        isHolding = options.order == lastOrder && (isMenuOpen || scrollView.isPointerInside)
        lastOrder = options.order
        if isHolding {
            listed = held(listed, under: "")
            for row in alive.values where row.children.count > 1 { row.children = held(row.children, under: row.id) }
        }
        rows = listed
        retired = rowsByID.values.filter { alive[$0.id] == nil }
        rowsByID = alive
        workOutTraffic()

        isSyncing = true
        if macOSChosen, let macOSRow {
            // (Only while the Monitor still has every program it had: else something else was chosen in the meantime.)
            let programs = macOSRow.scopes, selected = monitor.selections
            let added = programs.filter { !programsBefore.contains($0) && !selected.contains($0) }
            if !added.isEmpty, programs.filter(programsBefore.contains).allSatisfy(selected.contains) { monitor.selections += added }
        }
        let levels = OutlineUpdates.levels(listed, id: \.id, children: \.children)
        if levels == self.levels {
            refreshVisibleRows()
        } else if self.levels.isEmpty {
            self.levels = levels
            outlineView.reloadData()
            select(monitor.selections, scroll: scrollsToChoice)
        } else {
            // Rows came, went or moved (By Traffic, something just got busy): the outline is told which, and when only
            // the order changed, the rows slide to their places.
            let reordered = OutlineUpdates.sameRows(levels, self.levels)
            OutlineUpdates.apply(outlineView, from: self.levels, to: levels, item: { [rowsByID] in rowsByID[$0] }, animated: reordered)
            self.levels = levels
            refreshVisibleRows()
            select(monitor.selections, scroll: reordered ? false : scrollsToChoice)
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

    /// Rows in the places they had at the last reload, under the row with this id ("" for the apps' level): those that
    /// were there keep their order, and those that came go after them, in the order chosen, so no row moves while the
    /// pointer is over the list. (Rows that went still go.)
    private func held(_ rows: [MapPanelRow], under parent: String) -> [MapPanelRow] {
        guard let before = levels[parent] else { return rows }
        var places: [String: Int] = [:]
        for (index, id) in before.enumerated() { places[id] = index }
        let kept = rows.compactMap { row in places[row.id].map { (row: row, place: $0) } }.sorted { $0.place < $1.place }.map(\.row)
        return kept + rows.filter { places[$0.id] == nil }
    }

    /// The pointer left the list, or the row's menu closed: the rows go to their places, now.
    private func releaseHold() {
        if isHolding { reloadIfShown() }
    }

    /// macOS's programs its control acts on: those a decision for the whole row covers in Details too
    /// (`MonitorModel.macOSDecided`), so not one whose connections are only macOS's DNS lookups, always allowed.
    func deciding(_ macOS: MapPanelRow) -> [MapPanelRow] {
        let decided = Set(monitor.macOSDecided(macOS.children.map(\.appKey)))
        return macOS.children.filter { decided.contains($0.appKey) }
    }

    /// Whether a row comes before another at the apps' level, as the apps are ordered.
    private func precedes(_ a: MapPanelRow, _ b: MapPanelRow) -> Bool {
        comesFirst(a.id, b.id, bytes: (a.sent + a.received, b.sent + b.received),
                   names: (MapPanelText.name(of: a, monitor: monitor), MapPanelText.name(of: b, monitor: monitor)))
    }

    /// Whether a row comes before another, by their ids, in the order chosen: By Traffic (`TrafficRank`), by the data
    /// they sent and received in the time shown, or by name; by name when they're alike.
    private func comesFirst(_ a: String, _ b: String, bytes: (UInt64, UInt64), names: @autoclosure () -> (String, String)) -> Bool {
        switch options.order {
        case .traffic:
            if let rankA = ranks[a], let rankB = ranks[b], let first = rankA.precedes(rankB) { return first }
        case .data:
            if bytes.0 != bytes.1 { return bytes.0 > bytes.1 }
        case .name:
            break
        }
        let (nameA, nameB) = names()
        let order = nameA.localizedStandardCompare(nameB)
        return order == .orderedSame ? a < b : order == .orderedAscending
    }

    /// Each app's, host's and macOS's row's rank By Traffic, for this reload (worked out once, before they're sorted).
    private func rankByTraffic() {
        ranks = [:]
        guard options.order == .traffic else {
            ranking = TrafficRanking()
            return
        }
        ranking.begin(now: Date(), live: !monitor.showsHistory)
        var programs: [AppSummary] = []
        for summary in monitor.apps {
            let id = "a:" + summary.id
            ranks[id] = ranking.rank(id, last: summary.lastActivity, bytes: summary.sent + summary.received)
            for host in summary.hosts {
                let id = "h:" + host.id
                ranks[id] = ranking.rank(id, last: host.lastActivity, bytes: host.sent + host.received)
            }
            if monitor.isUnderMacOS(summary.id) { programs.append(summary) }
        }
        if !programs.isEmpty {
            let macOS = MacOSSummary(programs)
            ranks[MapPanelRow.macOSID] = ranking.rank(MapPanelRow.macOSID, last: macOS.lastActivity, bytes: macOS.sent + macOS.received)
        }
        ranking.end()
    }

    /// What pressing an app's control does: allows what's denied or not decided, denies what's allowed. An app that's
    /// partly allowed is allowed if that would allow any more of its hosts, and denied if not (its own rule allows it
    /// already, and a blocklist or a rule for a host denies the rest, say), so a press always changes what it shows.
    private func flipAction(for row: MapPanelRow) -> RuleAction {
        guard row.canDecide, case .mixed = row.toggle else { return row.toggle.flipAction }
        let change = allowChange(for: row)
        guard !change.isEmpty else { return .deny }
        return standings.allows(change, any: row.children.compactMap(\.host), state: state) ? .allow : .deny
    }

    /// What allowing an app's row would change (`RuleActions.switchChange`; empty when no rule can be made for it). That
    /// compares the row's rule with every rule, twice: worked out at every reload for each app that's partly allowed, it
    /// kept the main thread busy and the list slow to answer. So it's kept until the standings work everything out again
    /// (the rules changed, or now and then, for rules that ended) or the app's hosts change; the press itself works the
    /// change out afresh.
    private func allowChange(for row: MapPanelRow) -> RuleChanges {
        if allowChanges.generation != standings.generation { allowChanges = (standings.generation, [:]) }
        let hosts = Set(row.children.map(\.id))
        if let kept = allowChanges.changes[row.id], kept.hosts == hosts { return kept.change }
        let change = app.actions.switchChange(row.scope, allow: true) ?? RuleChanges()
        allowChanges.changes[row.id] = (hosts, change)
        return change
    }

    /// The apps in order, each one's row id and name worked out once, not at every comparison (a name is worked out from
    /// the program's path).
    private func sortedApps(_ apps: [AppSummary]) -> [AppSummary] {
        var names: [String: String] = [:]
        func name(_ app: AppSummary) -> String {
            if let name = names[app.id] { return name }
            let name = app.identity.displayName
            names[app.id] = name
            return name
        }
        return apps.map { (app: $0, id: "a:" + $0.id) }
            .sorted { a, b in
                comesFirst(a.id, b.id, bytes: (a.app.sent + a.app.received, b.app.sent + b.app.received), names: (name(a.app), name(b.app)))
            }
            .map(\.app)
    }

    private func sortedHosts(_ hosts: [HostSummary]) -> [HostSummary] {
        hosts.map { (host: $0, id: "h:" + $0.id) }
            .sorted { a, b in
                comesFirst(a.id, b.id, bytes: (a.host.sent + a.host.received, b.host.sent + b.host.received), names: (a.host.name, b.host.name))
            }
            .map(\.host)
    }

    /// Each row's rate now (an app's is its hosts', macOS's its programs'), a bar a second for its meter, and what fills a
    /// meter.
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
        func appLevel(_ row: MapPanelRow, _ rate: RateSample) {
            keep(row, rate)
            most.apps = max(most.apps, row.history.map { max($0.sent, $0.received) }.max() ?? 0)
            most.appTotals = max(most.appTotals, Double(max(row.sent, row.received)))
        }
        func app(_ appRow: MapPanelRow) -> RateSample {
            var sum = RateSample.zero
            for child in appRow.children {
                let rate = live ? monitor.rates[child.host?.id ?? ""].map { RateSample(sent: $0.sent, received: $0.received) } ?? .zero : .zero
                sum.sent += rate.sent
                sum.received += rate.received
                keep(child, rate)
                most.hosts = max(most.hosts, child.history.map { max($0.sent, $0.received) }.max() ?? 0)
                most.hostTotals = max(most.hostTotals, Double(max(child.sent, child.received)))
            }
            appLevel(appRow, sum)
            return sum
        }
        for row in rows {
            guard row.isMacOS else {
                _ = app(row)
                continue
            }
            var sum = RateSample.zero
            for program in row.children {
                let rate = app(program)
                sum.sent += rate.sent
                sum.received += rate.received
            }
            appLevel(row, sum)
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
        let rateScale = row.isAppLevel ? scales.apps : scales.hosts
        let totalScale = row.isAppLevel ? scales.appTotals : scales.hostTotals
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
        case .macOS:
            image = MacOSRow.icon
            monospaced = false
        case let .host(host):
            image = host.direction == .incoming ? Self.incoming : (host.scope == .localNetwork ? Self.localNetwork : Self.internet)
            monospaced = IPAddress(host.name) != nil
        }
        var detail: String?, explanation: String?
        if case let .macOS(summary) = row.kind {
            detail = MacOSRow.programs(summary.programs)
            explanation = MacOSRow.explanation(row.toggle, programs: row.children.map(\.toggle))
        }
        return MapPanelCell.Content(title: title, detail: detail, isHost: row.host != nil, monospaced: monospaced, image: image, badges: badges(for: row),
                                    samples: samples, totals: totals, figures: figures,
                                    traffic: MapPanelText.traffic(row, live: live, unit: unit), toggle: row.toggle, canDecide: row.canDecide,
                                    flipAction: row.flipAction, allowLabel: MapPanelText.decision(.allow, row: row, monitor: monitor),
                                    denyLabel: MapPanelText.decision(.deny, row: row, monitor: monitor), toggleExplanation: explanation)
    }

    /// A host's picture: made once, as the rows are drawn again twice a second.
    private static let incoming = NSImage(systemSymbolName: "arrow.down.left.circle", accessibilityDescription: nil)
    private static let localNetwork = NSImage(systemSymbolName: "house", accessibilityDescription: nil)
    private static let internet = NSImage(systemSymbolName: "globe", accessibilityDescription: nil)

    /// An app that's an extension, or whose developer explains its connections; a host a blocklist denies, and an app
    /// with hosts a blocklist denies.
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
            let listed = row.children.compactMap { $0.toggle == .blocklisted ? $0.host : nil }
            if let badge = blocklistBadge(listed, of: row.children.count, identity: identity) { badges.append(badge) }
        case .macOS:
            break
        case let .host(host):
            if row.toggle == .blocklisted, let badge = blocklistBadge([host], identity: monitor.identity(host.app)) { badges.append(badge) }
        }
        return badges
    }

    /// The Blocklist badge, for the hosts a blocklist denies: a host's own, or an app's for those of its `count` hosts.
    /// It names the entries, and clicking it gives what can be done about them. Nil when none named an entry.
    private func blocklistBadge(_ listed: [HostSummary], of count: Int? = nil, identity: ProcessIdentity?) -> MapPanelCell.Badge? {
        var entries: [String] = []
        for entry in listed.flatMap(\.verdicts.entries) where !entries.contains(entry) { entries.append(entry) }
        guard !entries.isEmpty else { return nil }
        let named = entries.count == 1 ? "the blocklist entry “\(entries[0])”" : "the blocklist entries \(entries.map { "“\($0)”" }.joined(separator: ", "))"
        let what = entries.count == 1 ? "it" : "them"
        let help: String, spoken: String
        if let count {
            let names = listed.prefix(3).map { DomainName.unicode($0.name) }.joined(separator: ", ") + (listed.count > 3 ? " and \(listed.count - 3) more" : "")
            let hosts = listed.count == count ? (count == 1 ? "its host" : "all \(count) of its hosts") : "\(listed.count) of its \(count) hosts"
            help = "Denied by \(named) for \(hosts): \(names). Click for what to do about \(what)."
            spoken = listed.count == count ? "Denied by a blocklist" : (listed.count == 1 ? "1 host" : "\(listed.count) hosts") + " denied by a blocklist"
        } else {
            help = "Denied by \(named). Click for what to do about \(what)."
            spoken = "Denied by a blocklist"
        }
        return MapPanelCell.Badge(symbol: SidebarSymbols.blocklist, tint: Theme.deniedNS, help: help, spoken: spoken, word: "Blocklist") { [weak self] in
            guard let self else { return nil }
            let menu = NSMenu()
            let header = NSMenuItem(title: entries.count == 1 ? "Denied by “\(entries[0])”" : "Denied by \(entries.count) entries", action: nil,
                                    keyEquivalent: "")
            header.isEnabled = false
            menu.addItem(header)
            app.actions.blocklistItems(entries, identity: identity).forEach(menu.addItem)
            return menu
        }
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
        (item as? MapPanelRow)?.isAppLevel == true ? 28 : 24
    }

    func outlineView(_ outlineView: NSOutlineView, rowViewForItem item: Any) -> NSTableRowView? {
        MonitorRowView.reused(in: outlineView)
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
        // macOS's row chooses its programs.
        let chosen = Self.unique(chosenRows.flatMap(\.scopes))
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

    /// The rows for what's chosen in the Monitor (opening the rows above them), leaving out what the panel has no row for
    /// (a domain chosen in the Details list, say). macOS's row is chosen when every one of its programs is, in place of
    /// them. `scroll`: the row just chosen is scrolled to, now or once it's listed.
    private func select(_ selections: [MonitorSelection], scroll: Bool) {
        var rows = selections.compactMap(row(for:))
        if let macOS = rowsByID[MapPanelRow.macOSID], !macOS.children.isEmpty {
            let wanted = Set(selections)
            if macOS.children.allSatisfy({ wanted.contains($0.scope) }) {
                rows.removeAll { $0.parent === macOS }
                rows.append(macOS)
            }
        }
        for row in rows {
            var ancestors: [MapPanelRow] = []
            var parent = row.parent
            while let next = parent {
                ancestors.insert(next, at: 0)
                parent = next.parent
            }
            for ancestor in ancestors where !outlineView.isItemExpanded(ancestor) { outlineView.expandItem(ancestor) }
        }
        let indexes = IndexSet(rows.map { outlineView.row(forItem: $0) }.filter { $0 >= 0 })
        let before = outlineView.selectedRowIndexes
        if before != indexes { outlineView.selectRowIndexes(indexes, byExtendingSelection: false) }
        guard scroll else { return }
        if let index = indexes.subtracting(before).last ?? indexes.last { outlineView.scrollRowToVisible(index) }
        scrollsToChoice = indexes.isEmpty && selections.contains(where: Self.isListable)
    }

    /// The panel's row for a selection: an app's (under macOS's row or not) or a host's.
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

    /// macOS's row, when it's listed.
    var macOSRow: MapPanelRow? { rowsByID[MapPanelRow.macOSID] }

    /// Every app's row, under macOS's row or not.
    var appRows: [MapPanelRow] { rows.flatMap { $0.isMacOS ? $0.children : [$0] } }

    // MARK: Allowing and denying

    /// The control's click: its row allowed or denied (see `RuleActions.switchChange`).
    func set(_ row: MapPanelRow, allow: Bool) {
        set([row], allow: allow)
    }

    /// Space, or the menu's Forever: the rows allowed or denied together, in one change. macOS's row stands for its
    /// programs; denying it asks first.
    func set(_ rows: [MapPanelRow], allow: Bool) {
        let rows = rows.filter { $0.canDecide && !pending.contains($0.id) }
        guard !rows.isEmpty else { return }
        confirmingMacOS(rows, allow: allow) { [weak self] in
            guard let self else { return }
            let targets = rows.flatMap { $0.isMacOS ? deciding($0) : [$0] }
            let ids = Set(rows.map(\.id) + targets.map(\.id))
            pending.formUnion(ids)
            app.actions.setSwitches(Self.unique(targets.map(\.scope)), allow: allow) { [weak self] in self?.pending.subtract(ids) }
        }
    }

    /// Runs `act`, after asking when it denies macOS's row.
    private func confirmingMacOS(_ rows: [MapPanelRow], allow: Bool, _ act: @escaping () -> Void) {
        guard !allow, rows.contains(where: \.isMacOS) else {
            act()
            return
        }
        MacOSRow.confirmDenying(actions: app.actions, deny: act)
    }

    /// The scopes rules are made for, for the rows: each row's, and for macOS's row, its programs' (see `deciding`).
    private func decisionScopes(_ rows: [MapPanelRow]) -> [MonitorSelection] {
        Self.unique(rows.flatMap { $0.isMacOS ? deciding($0).map(\.scope) : [$0.scope] })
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

        /// While it's open, the rows keep their places, as with the pointer over them.
        func menuWillOpen(_ menu: NSMenu) {
            MainActor.assumeIsolated { owner?.isMenuOpen = true }
        }

        func menuDidClose(_ menu: NSMenu) {
            MainActor.assumeIsolated {
                owner?.isMenuOpen = false
                owner?.releaseHold()
            }
        }
    }

    /// The list's main commands, for the rows chosen. Right-clicking a row that isn't chosen chooses it alone first; one
    /// that is, or the keyboard's menu (no row clicked), acts on every row chosen. What's about one thing only (New
    /// Rule…, Focus on This, Search the Web, Capture Traffic…) is there for one row, not for macOS's, which stands for
    /// several programs; denying macOS's row asks first.
    func fill(_ menu: NSMenu, clickedRow clicked: Int) {
        menu.removeAllItems()
        if clicked >= 0, !outlineView.selectedRowIndexes.contains(clicked) {
            outlineView.selectRowIndexes(IndexSet(integer: clicked), byExtendingSelection: false)
        }
        let rows = chosenRows
        guard let first = rows.first else { return }
        let one = rows.count == 1 && !first.isMacOS
        let actions = app.actions
        let identities = Self.unique(rows.flatMap(\.appKeys)).compactMap { monitor.identity($0) }
        // The app the rows are about, when they're all about one.
        let identity = identities.count == 1 ? identities[0] : nil
        let decidable = rows.filter(\.canDecide)
        if !decidable.isEmpty {
            // Forever is the controls' (in place of the rules the other way); for a while, the list's own Allow and Deny.
            let deciding = decisionScopes(decidable)
            for action in [RuleAction.allow, .deny] {
                let item = NSMenuItem(title: action.title, action: nil, keyEquivalent: "")
                let sub = NSMenu(title: action.title)
                let allow = action == .allow
                sub.addItem(closureMenuItem("Forever") { [weak self] in self?.set(decidable, allow: allow) })
                sub.addItem(closureMenuItem("For 5 Minutes") { [weak self] in
                    self?.confirmingMacOS(decidable, allow: allow) { actions.decide(deciding, action, duration: 300) }
                })
                sub.addItem(closureMenuItem("For 1 Hour") { [weak self] in
                    self?.confirmingMacOS(decidable, allow: allow) { actions.decide(deciding, action, duration: 3_600) }
                })
                sub.addItem(closureMenuItem("Until Logout") { [weak self] in
                    self?.confirmingMacOS(decidable, allow: allow) { actions.decideUntilLogout(deciding, action) }
                })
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
        let scopes = Self.unique(rows.flatMap(\.scopes))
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
        // (Not for macOS's row: its programs are all over the system's folders.)
        let paths = Self.unique(identities.filter { !$0.path.isEmpty }.map { $0.appPath ?? $0.path })
        if !paths.isEmpty, !rows.contains(where: \.isMacOS) {
            menu.addItem(closureMenuItem("Show in Finder") {
                NSWorkspace.shared.activateFileViewerSelecting(paths.map { URL(fileURLWithPath: $0) })
            })
        }
        if !rows.contains(where: \.isMacOS), let item = HealthyPaws.menuItem(for: identities) { menu.addItem(item) }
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
        let title = names.count > 1 ? "Copy Names" : rows[0].isAppLevel ? "Copy Name" : "Copy Host Name"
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

    /// The rows' names, as Copy copies them: a host's as it was asked for, an app's as the list shows it, and for macOS's
    /// row, its programs'.
    static func names(of rows: [MapPanelRow], monitor: MonitorModel) -> [String] {
        rows.flatMap { row in (row.isMacOS ? row.children : [row]).map { $0.host?.name ?? MapPanelText.name(of: $0, monitor: monitor) } }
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
        case .macOS:
            return nil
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

    /// Opens or closes an app's row, or macOS's.
    func expand(_ row: MapPanelRow, _ open: Bool = true) {
        if open { outlineView.expandItem(row) } else { outlineView.collapseItem(row) }
    }
}
