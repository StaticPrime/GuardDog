import Foundation
import GuardDogKit
import Observation

/// What the sidebar has chosen.
enum SidebarItem: Hashable {
    /// Every app's connections.
    case allConnections
    /// One app's (by its key).
    case app(String)
    /// The rules, or some of them.
    case rules(RulesScope)

    var isRules: Bool { if case .rules = self { true } else { false } }
}

/// Which rules the Rules list shows.
enum RulesScope: String, CaseIterable, Hashable {
    case all, toReview, temporary

    var title: String {
        switch self {
        case .all: "All Rules"
        case .toReview: "To Review"
        case .temporary: "Temporary"
        }
    }

    var symbol: String {
        switch self {
        case .all: "list.bullet.rectangle"
        case .toReview: "tray.full"
        case .temporary: "timer"
        }
    }

    func includes(_ rule: Rule) -> Bool {
        switch self {
        case .all: true
        case .toReview: rule.needsReview
        case .temporary: rule.lifetime.isTemporary
        }
    }
}

/// What the connection list has chosen: an app, or one of its hosts.
enum MonitorSelection: Hashable {
    case app(String)
    case host(app: String, host: String)

    var appID: String {
        switch self {
        case let .app(id), let .host(id, _): id
        }
    }
}

/// The Monitor: the connections the filter reports, summed up by app and host, as the sidebar, the list and the
/// inspector show them. Events arrive often; what's shown is worked out again at most twice a second.
@Observable
@MainActor
final class MonitorModel {
    /// Every app, whatever the search: the sidebar's list.
    private(set) var allApps: [AppSummary] = []
    /// The apps the list shows: the sidebar's choice, and what matches the search.
    private(set) var apps: [AppSummary] = []
    /// Changes whenever what's shown does, for the AppKit views to reload.
    private(set) var revision = 0
    private(set) var totals: (sent: UInt64, received: UInt64, open: Int) = (0, 0, 0)

    var search = "" { didSet { if search != oldValue { refreshSoon(immediately: true) } } }
    var order: TrafficOrder = .name { didSet { if order != oldValue { refreshSoon(immediately: true) } } }
    var sidebar: SidebarItem = .allConnections { didSet { if sidebar != oldValue { refreshSoon(immediately: true) } } }
    var selection: MonitorSelection?
    /// The rules chosen in the Rules list.
    var ruleSelection: Set<UUID> = []

    @ObservationIgnored private var ledger = TrafficLedger()
    @ObservationIgnored private var refreshScheduled = false
    @ObservationIgnored private var lastRefresh = Date.distantPast
    @ObservationIgnored private var pruneTimer: Timer?

    init() {
        let timer = Timer(timeInterval: 60, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.ledger.prune(now: Date())
                self?.refreshSoon()
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        pruneTimer = timer
    }

    // MARK: Taking in what the filter says

    func load(_ records: [FlowRecord]) {
        ledger.load(records)
        refreshSoon(immediately: true)
    }

    func apply(_ events: [FilterEvent]) {
        ledger.apply(events)
        refreshSoon()
    }

    func clear() {
        ledger.removeAll()
        refreshSoon(immediately: true)
    }

    /// Works out what's shown again: at once, or within half a second of the last time.
    func refreshSoon(immediately: Bool = false) {
        if immediately {
            refresh()
            return
        }
        guard !refreshScheduled else { return }
        refreshScheduled = true
        let wait = max(0, 0.5 - Date().timeIntervalSince(lastRefresh))
        DispatchQueue.main.asyncAfter(deadline: .now() + wait) { [weak self] in
            MainActor.assumeIsolated { self?.refresh() }
        }
    }

    private func refresh() {
        refreshScheduled = false
        lastRefresh = Date()
        allApps = ledger.summaries(order: .name)
        var shown = ledger.summaries(matching: search, order: order)
        if case let .app(key) = sidebar { shown = shown.filter { $0.id == key } }
        apps = shown
        totals = ledger.totals
        revision += 1
    }

    // MARK: Looking things up

    func app(_ id: String) -> AppSummary? {
        apps.first { $0.id == id } ?? allApps.first { $0.id == id }
    }

    func host(app: String, host: String) -> HostSummary? {
        self.app(app)?.hosts.first { $0.id == host }
    }

    /// The flows behind the selection, newest first: for the inspector.
    func flows(for selection: MonitorSelection) -> [LiveFlow] {
        let flows = ledger.flows.values.filter { $0.facts.app.key == selection.appID }
        guard case let .host(_, hostID) = selection, let host = host(app: selection.appID, host: hostID) else {
            return flows.sorted { $0.facts.started > $1.facts.started }
        }
        return flows.filter { $0.facts.remoteName == host.name && $0.facts.direction == host.direction }.sorted { $0.facts.started > $1.facts.started }
    }

    var connectionCount: Int { ledger.flows.count }

    /// The newest connection behind the selection: what its rules are worked out for.
    func latestFacts(for selection: MonitorSelection) -> FlowFacts? {
        flows(for: selection).first?.facts
    }
}
