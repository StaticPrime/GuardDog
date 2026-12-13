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
    /// Rules to tidy up: redundant, unused, ended, for code that changed, or without an identity check.
    case cleanUp
    /// The rule groups, and one group's rules.
    case groups
    case group(UUID)
    /// The blocklists, and one list's entries.
    case blocklists
    case blocklist(UUID)
    /// The profiles, and one profile's rules.
    case profiles
    case profile(UUID)
    /// The networks GuardDog knows.
    case networks
    /// GuardDog's DNS proxy: how it's doing, and the lookups it answered.
    case dns

    /// Whether it's about rules (anything but the connections).
    var isRules: Bool {
        switch self {
        case .allConnections, .app: false
        default: true
        }
    }

    /// Whether it shows a list of rules (with their cards in the inspector).
    var listsRules: Bool {
        switch self {
        case .rules, .group, .profile, .cleanUp: true
        default: false
        }
    }
}

/// Which rules the Rules list shows.
enum RulesScope: String, CaseIterable, Hashable {
    case all, toReview, temporary, recentChanges, denied

    /// How far back Recent Changes looks: the rules added or changed in the last week.
    static let recentWindow: TimeInterval = 7 * 24 * 60 * 60

    var title: String {
        switch self {
        case .all: "All Rules"
        case .toReview: "To Review"
        case .temporary: "Temporary"
        case .recentChanges: "Recent Changes"
        case .denied: "Denied"
        }
    }

    var symbol: String {
        switch self {
        case .all: "list.bullet.rectangle"
        case .toReview: "tray.full"
        case .temporary: "timer"
        case .recentChanges: "clock.arrow.circlepath"
        case .denied: "hand.raised.slash"
        }
    }

    func includes(_ rule: Rule, now: Date = Date()) -> Bool {
        switch self {
        case .all: true
        case .toReview: rule.needsReview
        case .temporary: rule.lifetime.isTemporary
        case .recentChanges: now.timeIntervalSince(rule.modified) < Self.recentWindow
        case .denied: rule.action == .deny
        }
    }
}

/// What the connection list has chosen: an app, a domain, a country, a group or a host.
typealias MonitorSelection = TrafficScope

/// How much time the chart shows at once, and how finely, shortest first. The chart's picker and Zoom In and Zoom Out
/// step through `steps`; the Map view's time menu also offers 2 minutes, 5 hours and 3 days, which fall between them.
enum ChartPage: String, CaseIterable, Hashable {
    case minute, twoMinutes, fiveMinutes, tenMinutes, hour, fiveHours, day, threeDays, week, month, year

    /// The pages the chart's picker offers, and Zoom In and Zoom Out step through.
    static let steps: [ChartPage] = [.minute, .fiveMinutes, .tenMinutes, .hour, .day, .week, .month, .year]

    var duration: TimeInterval {
        switch self {
        case .minute: 60
        case .twoMinutes: 120
        case .fiveMinutes: 300
        case .tenMinutes: 600
        case .hour: 3_600
        case .fiveHours: 5 * 3_600
        case .day: 86_400
        case .threeDays: 3 * 86_400
        case .week: 7 * 86_400
        case .month: 30 * 86_400
        case .year: 364 * 86_400
        }
    }

    /// One bar of the chart.
    var step: TimeInterval {
        switch self {
        case .minute: 1
        case .twoMinutes: 2
        case .fiveMinutes: 5
        case .tenMinutes: 10
        case .hour: 60
        case .fiveHours: 300
        case .day: 1_200
        case .threeDays: 3_600
        case .week: 7_200
        case .month: 43_200
        case .year: 7 * 86_400
        }
    }

    var title: String {
        switch self {
        case .minute: "1 Min"
        case .twoMinutes: "2 Min"
        case .fiveMinutes: "5 Min"
        case .tenMinutes: "10 Min"
        case .hour: "1 Hour"
        case .fiveHours: "5 Hours"
        case .day: "1 Day"
        case .threeDays: "3 Days"
        case .week: "1 Week"
        case .month: "1 Month"
        case .year: "1 Year"
        }
    }

    /// The page in a few letters, for the Map view's time button: "10m", "1h", "24h", "3d", "1w", "30d".
    var shortTitle: String {
        switch self {
        case .minute: "1m"
        case .twoMinutes: "2m"
        case .fiveMinutes: "5m"
        case .tenMinutes: "10m"
        case .hour: "1h"
        case .fiveHours: "5h"
        case .day: "24h"
        case .threeDays: "3d"
        case .week: "1w"
        case .month: "30d"
        case .year: "1y"
        }
    }

    /// Whether the live list (the last hour of connections) covers the page when it ends now.
    var isLive: Bool { duration <= 3_600 }

    /// The page ending at `end` (or now), its end on a step's boundary so the bars stay put as time passes.
    func interval(endingAt end: Date?, now: Date = Date()) -> DateInterval {
        let last = end ?? now
        let aligned = (last.timeIntervalSince1970 / step).rounded(.up) * step
        let stop = Date(timeIntervalSince1970: aligned)
        return DateInterval(start: stop.addingTimeInterval(-duration), end: stop)
    }
}

/// The Monitor: the connections the filter reports, live or from its history, filtered by the search and the filter
/// bar, arranged by app, domain or country, as the sidebar, the list, the chart, the map, the log and the inspector show
/// them. Events arrive often; what's shown is worked out again at most twice a second.
@Observable
@MainActor
final class MonitorModel {
    /// Every app, whatever the search or the focus on one app.
    private(set) var allApps: [AppSummary] = []
    /// The apps the list shows: all of them or the one focused on (`sidebar`), and what passes the filter.
    private(set) var apps: [AppSummary] = []
    /// The hosts the list shows, with where they are.
    private(set) var hosts: [HostSummary] = []
    /// The hosts the map shows: those the list would show if no place were chosen on the map, so every place stays on
    /// the map to be chosen.
    private(set) var mapHosts: [HostSummary] = []
    /// The list's rows, arranged by `grouping`.
    private(set) var nodes: [TrafficNode] = []
    /// Changes whenever what's shown does, for the AppKit views to reload.
    private(set) var revision = 0
    private(set) var totals: (sent: UInt64, received: UInt64, open: Int) = (0, 0, 0)
    /// Bytes a second, sent and received, by host id: the live list's meters.
    private(set) var rates: [String: (sent: Double, received: Double)] = [:]
    /// The chart's bars for the page shown.
    private(set) var chart: [ChartBucket] = []
    /// How long each of the chart's bars is: the page's step, or a minute for an older page of a few minutes (the
    /// filter keeps seconds for the last 15 minutes only).
    private(set) var chartStep: TimeInterval = ChartPage.fiveMinutes.step
    /// From Now (⌘K): only what happens from this moment on is listed, live; nil: everything.
    private(set) var fromNow: Date?
    /// The line of the log chosen, which the inspector shows.
    var logChoice: LoggedConnection?
    /// The log: the connections that started in the time shown, newest first.
    private(set) var log: [LoggedConnection] = []
    /// Whether the list shows the history (a past page, a longer one, or a chosen range) rather than live connections.
    private(set) var showsHistory = false
    private(set) var isLoadingHistory = false
    /// Why the history can't be shown, when it can't.
    private(set) var historyProblem: String?

    var search = "" { didSet { if search != oldValue { refreshSoon(immediately: true) } } }
    var order: TrafficOrder = .name { didSet { if order != oldValue { refreshSoon(immediately: true) } } }
    var grouping: TrafficGrouping = .app { didSet { if grouping != oldValue { refreshSoon(immediately: true) } } }
    var direction: FlowDirection? { didSet { if direction != oldValue { filterChanged() } } }
    var verdict: VerdictFilter = .all { didSet { if verdict != oldValue { filterChanged() } } }
    var showsLocalNetwork = true { didSet { if showsLocalNetwork != oldValue { filterChanged() } } }
    var showsOtherUsers = true { didSet { if showsOtherUsers != oldValue { filterChanged() } } }
    /// Connections network extensions made (VPN, proxy and content filter providers), which mostly carry other apps'
    /// traffic again.
    var showsNetworkExtensions = true { didSet { if showsNetworkExtensions != oldValue { filterChanged() } } }
    var sidebar: SidebarItem = .allConnections { didSet { if sidebar != oldValue { filterChanged() } } }
    /// The rows chosen in the lists (the Map view's and Details'), in the lists' order: the inspector, the chart, the
    /// log, the map and the statistics show what they cover together. None chosen: everything shown.
    var selections: [MonitorSelection] = [] { didSet { if selections != oldValue { selectionChanged() } } }

    /// The row chosen, while just one is; nil with none or several. Setting it chooses that row alone, or none.
    var selection: MonitorSelection? {
        get { selections.count == 1 ? selections[0] : nil }
        set { selections = newValue.map { [$0] } ?? [] }
    }
    /// The places chosen on the map (their `MapLocation` keys): only their hosts are listed. Empty: every place.
    var mapPlaces: Set<String> = [] { didSet { if mapPlaces != oldValue { filterChanged() } } }
    /// The rules chosen in the Rules list.
    var ruleSelection: Set<UUID> = []
    /// The app whose rules the Rules list shows alone (its key), when it's focused on one.
    var ruleFocus: ProcessIdentity?

    /// The chart's page, where it ends (nil: now), and the range dragged across it.
    var page: ChartPage = .fiveMinutes { didSet { if page != oldValue, !holdsTimeChanges { timeChanged() } } }
    var pageEnd: Date? { didSet { if pageEnd != oldValue, !holdsTimeChanges { timeChanged() } } }
    var chosenRange: DateInterval? { didSet { if chosenRange != oldValue, !holdsTimeChanges { timeChanged() } } }
    /// Whether the list and the map cover only the time shown while it's live, too: the hosts busy since its start, or
    /// with a connection open now. Set while the Map view shows (its time menu narrows what it lists); Details lists
    /// every live connection, whatever the chart's page.
    var narrowsLiveToTime = false { didSet { if narrowsLiveToTime != oldValue { refreshSoon(immediately: true) } } }
    /// Whether the log is on screen, so it's kept up to date.
    var logVisible = false {
        didSet {
            if logVisible, !oldValue { reloadLog() }
            if !logVisible { logChoice = nil }
        }
    }

    /// How to reach the filter, to ask about its history.
    @ObservationIgnored var link: FilterLink? { didSet { reloadAll() } }
    /// Whether a rule is listed under To Review, for the filter bar's To Review.
    @ObservationIgnored var needsReview: (UUID) -> Bool = { _ in false }
    /// The rules that apply now, for the filter bar's Sound or Notification.
    @ObservationIgnored var currentRules: () -> CompiledRules? = { nil }
    /// How many days the history keeps: how far back the chart goes.
    @ObservationIgnored var historyDays: () -> Int = { 366 }
    /// Which programs are network extensions.
    @ObservationIgnored var extensions = ExtensionLookup()
    /// What apps' developers say about their connections, for the inspector.
    @ObservationIgnored let policies = AccessPolicies()
    @ObservationIgnored let geo: GeoLookup
    @ObservationIgnored private var ledger = TrafficLedger()
    @ObservationIgnored private var historyHosts: [HostSummary] = []
    @ObservationIgnored private var historyIdentities: [String: ProcessIdentity] = [:]
    @ObservationIgnored private var identities: [String: ProcessIdentity] = [:]
    @ObservationIgnored private var refreshScheduled = false
    @ObservationIgnored private var lastRefresh = Date.distantPast
    @ObservationIgnored private var timer: Timer?
    @ObservationIgnored private var ticks = 0
    @ObservationIgnored private var lastBytes: [String: (sent: UInt64, received: UInt64)] = [:]
    @ObservationIgnored private var lastRateAt = Date.distantPast
    @ObservationIgnored private var historyRequest = 0
    @ObservationIgnored private var chartRequest = 0
    @ObservationIgnored private var logRequest = 0
    /// What each connection had carried when From Now was chosen.
    @ObservationIgnored private var mark: LedgerMark?
    /// Set while the page, its end and the range change together, so what's shown is worked out once.
    @ObservationIgnored private var holdsTimeChanges = false

    init(geo: GeoLookup = GeoLookup(database: nil)) {
        self.geo = geo
        let timer = Timer(timeInterval: 1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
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
        historyHosts = []
        chart = []
        log = []
        refreshSoon(immediately: true)
    }

    /// Lets go of what's listed about some hosts, as their history is deleted ("Remove from List").
    func forget(_ scope: HistoryScope) {
        ledger.forget(scope)
        historyHosts.removeAll { scope.contains($0.key) }
        log.removeAll { scope.contains($0.key) }
        selection = nil
        refreshSoon(immediately: true)
        reloadChart()
    }

    private func tick() {
        ticks += 1
        if ticks % 60 == 0 { ledger.prune(now: Date()) }
        let atNow = pageEnd == nil && chosenRange == nil
        // The chart moves with time while it shows now: every second for the shortest pages, else less often.
        if atNow, ticks % (page.step < 60 ? 2 : 10) == 0 { reloadChart() }
        if logVisible, atNow, ticks % 3 == 0 { reloadLog() }
        if showsHistory, atNow, ticks % 15 == 0 { reloadHistory() }
        if !showsHistory { refreshSoon() }
    }

    // MARK: Time

    /// The time the list, the map and the log cover: the chosen range, else the chart's page.
    var timeRange: DateInterval {
        chosenRange ?? page.interval(endingAt: pageEnd)
    }

    /// The oldest time the history keeps (as long as Settings says, a year at most).
    var oldestKept: Date { Date().addingTimeInterval(-Double(min(366, historyDays())) * 86_400) }

    /// Whether the chart can go back a page.
    var canGoBack: Bool {
        page.interval(endingAt: pageEnd).start > oldestKept
    }

    func pageBack() {
        changeTime {
            chosenRange = nil
            pageEnd = page.interval(endingAt: pageEnd).start
        }
    }

    func pageForward() {
        changeTime {
            chosenRange = nil
            let next = page.interval(endingAt: pageEnd).end.addingTimeInterval(page.duration)
            pageEnd = next >= Date() ? nil : next
        }
    }

    func jumpToNow() {
        changeTime {
            chosenRange = nil
            pageEnd = nil
        }
    }

    /// ⌘-clicking Back: the oldest page the history keeps. Pages end on a bar's edge, so it ends on the edge before a
    /// page after the oldest time kept: it starts at that time or before it.
    func jumpToFirstPage() {
        changeTime {
            chosenRange = nil
            let first = oldestKept.addingTimeInterval(page.duration).timeIntervalSince1970
            let end = Date(timeIntervalSince1970: (first / page.step).rounded(.down) * page.step)
            pageEnd = end >= Date() ? nil : end
        }
    }

    var canZoomIn: Bool { zoomed(in: true) != nil }
    var canZoomOut: Bool { zoomed(in: false) != nil }

    /// The next shorter or longer of the chart's pages (`ChartPage.steps`): from a page the time menu chose between
    /// them, the nearest that way.
    private func zoomed(in zoomingIn: Bool) -> ChartPage? {
        zoomingIn ? ChartPage.steps.last { $0.duration < page.duration } : ChartPage.steps.first { $0.duration > page.duration }
    }

    /// View ▸ Zoom In (⌘+) and Zoom Out (⌘−): the next shorter or longer page, around the middle of the one shown; a
    /// page at now stays at now.
    func zoom(in zoomingIn: Bool) {
        guard let next = zoomed(in: zoomingIn) else { return }
        let shown = page.interval(endingAt: pageEnd)
        changeTime {
            chosenRange = nil
            if pageEnd != nil {
                let end = shown.start.addingTimeInterval((shown.duration + next.duration) / 2)
                pageEnd = end >= Date() ? nil : end
            }
            page = next
        }
    }

    /// The Map view's time menu: the last `page` of time, up to now, with no range dragged across the chart and not
    /// From Now. Show All is the longest page, a year, which reaches as far back as the history keeps anything.
    func showLast(_ page: ChartPage) {
        showAll()
        changeTime {
            chosenRange = nil
            pageEnd = nil
            self.page = page
        }
    }

    /// Changes the page, where it ends and the range together, then works out what's shown once.
    private func changeTime(_ change: () -> Void) {
        let before = (page, pageEnd, chosenRange)
        holdsTimeChanges = true
        change()
        holdsTimeChanges = false
        if before != (page, pageEnd, chosenRange) { timeChanged() }
    }

    // MARK: From Now

    /// View ▸ From Now (⌘K): lists only what happens from now on (live, so a past page goes back to now); chosen again,
    /// everything.
    func toggleFromNow() {
        if fromNow == nil { startFromNow() } else { showAll() }
    }

    func startFromNow(at date: Date = Date()) {
        changeTime {
            chosenRange = nil
            pageEnd = nil
            if !page.isLive { page = .hour }
        }
        mark = ledger.mark(at: date)
        fromNow = date
        lastBytes = [:]
        refreshSoon(immediately: true)
        reloadLog()
    }

    /// Show All: everything listed again, not only what happened since From Now.
    func showAll() {
        guard fromNow != nil else { return }
        mark = nil
        fromNow = nil
        lastBytes = [:]
        refreshSoon(immediately: true)
        reloadLog()
    }

    private func timeChanged() {
        let history = chosenRange != nil || pageEnd != nil || !page.isLive
        if history != showsHistory { showsHistory = history }
        // From Now lists live connections: the history ends it.
        if history, fromNow != nil {
            mark = nil
            fromNow = nil
        }
        if history { reloadHistory() } else { historyHosts = [] }
        refreshSoon(immediately: true)
        reloadChart()
        reloadLog()
    }

    private func filterChanged() {
        refreshSoon(immediately: true)
        reloadChart()
        reloadLog()
    }

    private func selectionChanged() {
        logChoice = nil
        reloadChart()
        reloadLog()
    }

    private func reloadAll() {
        timeChanged()
    }

    // MARK: Asking the filter

    func reloadHistory() {
        guard showsHistory, let link else { return }
        historyRequest += 1
        let request = historyRequest
        let interval = timeRange
        isLoadingHistory = true
        Task {
            let response = try? await link.send(.history(HistoryQuery(interval: interval)))
            guard request == historyRequest else { return }
            isLoadingHistory = false
            switch response {
            case let .history(found)?:
                historyProblem = nil
                historyHosts = found.map(HostSummary.init)
                for host in found { historyIdentities[host.key.app] = host.app }
            case let .failure(message)?:
                historyProblem = message
                historyHosts = []
            default:
                historyProblem = "GuardDog’s network filter didn’t answer."
            }
            refreshSoon(immediately: true)
            // The chart's and the log's scope come from the hosts listed, which have just come.
            if !selections.isEmpty || !search.isEmpty || isFiltered || sidebar != .allConnections {
                reloadChart()
                reloadLog()
            }
        }
    }

    /// The history's scope for what's chosen, else for what the filter lets through, else everything; nil when that is
    /// no host at all (as while the history loads), which the history would read as everything.
    private var chosenScope: HistoryScope? {
        let scope: HistoryScope
        if !selections.isEmpty {
            scope = selections.historyScope(hosts)
        } else if !search.isEmpty || isFiltered || sidebar != .allConnections {
            scope = HistoryScope(hosts: hosts.map(\.key))
        } else {
            return .everything
        }
        return scope.isEverything ? nil : scope
    }

    /// Whether the filter bar narrows the list.
    var isFiltered: Bool {
        direction != nil || verdict != .all || !showsLocalNetwork || !showsOtherUsers || !showsNetworkExtensions
    }

    func reloadChart() {
        guard let link else { return }
        chartRequest += 1
        let request = chartRequest
        let interval = page.interval(endingAt: pageEnd)
        // The filter keeps seconds for the last 15 minutes: before that, a page of a few minutes is shown minute by minute.
        let step = page.step < 60 && interval.start < Date().addingTimeInterval(-14 * 60) ? 60 : page.step
        guard let scope = chosenScope else {
            chart = ChartQuery(interval: interval, step: step).starts.map { ChartBucket(start: $0, counts: HistoryCounts()) }
            chartStep = step
            return
        }
        let query = ChartQuery(interval: interval, step: step, scope: scope)
        Task {
            guard case let .chart(buckets)? = try? await link.send(.chart(query)), request == chartRequest else { return }
            chart = buckets
            chartStep = step
        }
    }

    func reloadLog() {
        guard logVisible, let link else { return }
        logRequest += 1
        let request = logRequest
        let interval = showsHistory ? timeRange
            : DateInterval(start: fromNow ?? Date().addingTimeInterval(-3_600), end: Date().addingTimeInterval(60))
        let shown = Set(hosts.map(\.id))
        let filtered = !search.isEmpty || isFiltered || sidebar != .allConnections
        var scope = HistoryScope.everything
        if !selections.isEmpty {
            scope = selections.historyScope(hosts)
            if scope.isEverything {
                log = []
                return
            }
        }
        let query = LogQuery(interval: interval, scope: scope, limit: 1_000)
        Task {
            guard case let .log(entries)? = try? await link.send(.log(query)), request == logRequest else { return }
            log = filtered ? entries.filter { shown.contains($0.key.id) } : entries
        }
    }

    // MARK: Working out what's shown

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
        let now = Date()
        lastRefresh = now
        let liveHosts = ledger.hosts(since: mark)
        identities = ledger.identities.merging(historyIdentities) { live, _ in live }
        let base = geo.annotate(showsHistory ? historyHosts : liveHosts)
        allApps = AppSummary.build(base, identities: identities, order: .name)
        var scoped = base
        if case let .app(key) = sidebar { scoped = scoped.filter { $0.app == key } }
        // The Map view, live: only what was active in the time shown (From Now has a start of its own). The history's
        // pages hold only their time already.
        if narrowsLiveToTime, !showsHistory, fromNow == nil {
            let start = timeRange.start
            scoped = scoped.filter { $0.openConnections > 0 || $0.lastActivity >= start }
        }
        let networkExtensions = showsNetworkExtensions ? [] : Set(identities.filter { extensions.isNetworkExtension($0.value) }.keys)
        let filter = MonitorFilter(search: SearchQuery(search), direction: direction, verdict: verdict, showLocalNetwork: showsLocalNetwork,
                                   showOtherUsers: showsOtherUsers, currentUser: getuid(), showNetworkExtensions: showsNetworkExtensions,
                                   networkExtensions: networkExtensions)
        mapHosts = filter.apply(scoped, identities: identities, needsReview: needsReview, tells: verdict == .told ? tellingRules() : { _ in false })
        let places = mapPlaces
        hosts = places.isEmpty ? mapHosts : mapHosts.filter { $0.mapLocation.map { places.contains($0.key) } ?? false }
        apps = AppSummary.build(hosts, identities: identities, order: order)
        let identities = identities
        nodes = TrafficTree.build(hosts, grouping: grouping, order: order, macOS: Set(apps.map(\.id).filter(isUnderMacOS))) {
            identities[$0]?.displayName ?? $0
        }
        if showsHistory {
            totals = hosts.reduce((0, 0, 0)) { ($0.0 + $1.sent, $0.1 + $1.received, 0) }
        } else {
            let all = ledger.totals(since: mark)
            totals = hosts.count == base.count ? all : hosts.reduce((0, 0, 0)) { ($0.0 + $1.sent, $0.1 + $1.received, $0.2 + $1.openConnections) }
        }
        updateRates(liveHosts, now: now)
        // (Not while the history loads: what's chosen may well be in it.)
        if !isLoadingHistory, !selections.isEmpty {
            // What was chosen and isn't listed any more stops being chosen (but not the app focused on).
            let kept = selections.filter { selection in
                if hosts.contains(where: selection.contains) || (selection.host == nil && selection.country != nil) { return true }
                if case .app = sidebar, selection.isSingleApp { return true }
                return false
            }
            if kept != selections { selections = kept }
        }
        revision += 1
    }

    /// Whether a sound or notification rule covers a host's connections, as they were allowed or denied: worked out for
    /// its newest live connection, or one made up from what the history keeps.
    private func tellingRules() -> (HostSummary) -> Bool {
        guard let rules = currentRules(), rules.tells else { return { _ in false } }
        let now = Date()
        let lasts: (Rule) -> Bool = { rule in rule.lifetime.endDate.map { now < $0 } ?? true }
        var newest: [String: FlowFacts] = [:]
        for flow in ledger.flows.values {
            let id = flow.hostID
            if (newest[id]?.started ?? .distantPast) <= flow.facts.started { newest[id] = flow.facts }
        }
        return { [weak self] host in
            guard let facts = newest[host.id] ?? self?.madeUpFacts(for: host) else { return false }
            let outcomes = (host.verdicts.allowed > 0 ? [true] : []) + (host.verdicts.denied > 0 ? [false] : [])
            return outcomes.contains { allowed in
                rules.telling(.notify, facts, allowed: allowed, isActive: lasts) != nil
                    || rules.telling(.playSound, facts, allowed: allowed, isActive: lasts) != nil
            }
        }
    }

    /// Each host's bytes a second since the last time, smoothed.
    private func updateRates(_ live: [HostSummary], now: Date) {
        let elapsed = now.timeIntervalSince(lastRateAt)
        guard elapsed >= 0.4 else { return }
        var next: [String: (sent: Double, received: Double)] = [:]
        var bytes: [String: (sent: UInt64, received: UInt64)] = [:]
        for host in live {
            bytes[host.id] = (host.sent, host.received)
            guard let before = lastBytes[host.id], elapsed < 10 else { continue }
            let sent = Double(host.sent > before.sent ? host.sent - before.sent : 0) / elapsed
            let received = Double(host.received > before.received ? host.received - before.received : 0) / elapsed
            let previous = rates[host.id] ?? (0, 0)
            let smoothed = (sent: previous.sent * 0.4 + sent * 0.6, received: previous.received * 0.4 + received * 0.6)
            if smoothed.sent >= 1 || smoothed.received >= 1 { next[host.id] = smoothed }
        }
        lastBytes = bytes
        lastRateAt = now
        rates = next
    }

    // MARK: Countries

    /// The country the search is narrowed to (`country:fr`), if it is.
    var countryFilter: String? {
        SearchQuery(search).terms.first { $0.scope == .country && !$0.excluded && $0.value.count == 2 }?.value.uppercased()
    }

    /// The map's click: shows only a country's connections, or (clicking it again, or the sea) all of them.
    func toggleCountryFilter(_ code: String?) {
        let current = countryFilter
        var words = search.split(separator: " ").map(String.init).filter { !$0.lowercased().hasPrefix("country:") }
        if let code, code != current { words.append("country:" + code.lowercased()) }
        search = words.joined(separator: " ")
    }

    // MARK: Looking things up

    func app(_ id: String) -> AppSummary? {
        apps.first { $0.id == id } ?? allApps.first { $0.id == id }
    }

    func identity(_ appKey: String) -> ProcessIdentity? {
        identities[appKey]
    }

    // MARK: macOS's row

    /// Whether the lists put an app under their macOS row: it's one of macOS's own background programs (timed, apsd,
    /// Control Center; not an app that comes with macOS), and the lists show every app rather than one focused on.
    func isUnderMacOS(_ appKey: String) -> Bool {
        if case .app = sidebar { return false }
        return identities[appKey]?.isMacOSService ?? false
    }

    /// Whether the rows chosen are the macOS row: every program listed under it, and nothing else.
    var choosesMacOS: Bool {
        guard selections.count > 1, selections.allSatisfy({ $0.isSingleApp }) else { return false }
        let chosen = Set(selections.compactMap(\.app))
        return chosen.allSatisfy(isUnderMacOS) && chosen == Set(apps.map(\.id).filter(isUnderMacOS))
    }

    /// Of macOS's row's programs, those a decision for the whole row covers, wherever it's made: its control and Space in
    /// the Map view's panel, its rule button and context menu in Details, and the Connection menu's Allow and Deny with it
    /// chosen. Those a rule can be made for, less one whose connections are all macOS's DNS lookups (mDNSResponder's),
    /// which the filter always allows: a rule for it wouldn't decide them.
    func macOSDecided(_ appKeys: [String]) -> [String] {
        appKeys.filter { key in identities[key].map { !$0.isUnknown } == true && !onlyLooksUpNames(key) }
    }

    /// Whether every connection a program made is one of macOS's DNS lookups, as the filter tells them apart. Only
    /// mDNSResponder's can be: any other program's first connection says no.
    private func onlyLooksUpNames(_ appKey: String) -> Bool {
        guard let identity = identities[appKey], let hosts = app(appKey)?.hosts, !hosts.isEmpty else { return false }
        return hosts.allSatisfy { host in
            !host.ports.isEmpty && host.ports.allSatisfy { port in
                FilterCore.isResolverLookup(FlowFacts(id: UUID(), started: host.lastActivity, direction: host.direction,
                                                      transport: host.transports.first ?? .udp,
                                                      remote: NetworkEndpoint(address: host.addresses.first ?? host.name, port: port),
                                                      local: nil, remoteHostname: nil, app: identity, via: nil, pid: 0))
            }
        }
    }

    func host(_ id: String) -> HostSummary? {
        hosts.first { $0.id == id }
    }

    func host(app: String, host: String) -> HostSummary? {
        self.host(host)
    }

    /// The hosts listed that are in a scope.
    func hosts(in scope: TrafficScope) -> [HostSummary] {
        hosts.filter(scope.contains)
    }

    /// The hosts listed that are in any of the scopes; for none, every host listed.
    func hosts(inAny scopes: [TrafficScope]) -> [HostSummary] {
        scopes.isEmpty ? hosts : hosts.filter { host in scopes.contains { $0.contains(host) } }
    }

    /// What a row chosen is called, for the header and the inspector: an app's name; a host's, a domain's or a group's,
    /// with its app's after it ("example.com · Safari"); a country's.
    func title(of selection: MonitorSelection) -> String {
        let appName = selection.app.map { key in identity(key)?.displayName ?? app(key)?.identity.displayName ?? "Unknown" }
        let part: String
        if let id = selection.host {
            part = host(id).map { DomainName.unicode($0.name) } ?? "A host"
        } else if let domain = selection.domain {
            part = DomainName.unicode(domain)
        } else if let group = selection.group {
            part = group.title
        } else if let country = selection.country {
            part = country.isEmpty ? "No Known Place" : Countries.name(country)
        } else {
            return appName ?? "Everything"
        }
        return appName.map { "\(part) · \($0)" } ?? part
    }

    /// The rows chosen, in words: one's name, two names, or the first two and "others", without counting them.
    var selectionsTitle: String? {
        if choosesMacOS { return TrafficTree.macOSTitle }
        return switch selections.count {
        case 0: nil
        case 1: title(of: selections[0])
        case 2: "\(title(of: selections[0])) and \(title(of: selections[1]))"
        default: "\(title(of: selections[0])), \(title(of: selections[1])) and others"
        }
    }

    /// The node for a scope, wherever it is in the list. An app chosen in the Map view's panel while the list is
    /// arranged by domain or country (where the list has no row for the app alone): its node, made as the list by app
    /// would make it.
    func node(for scope: TrafficScope) -> TrafficNode? {
        for node in nodes {
            if let found = node.flattened().first(where: { $0.scope == scope }) { return found }
        }
        guard scope.isSingleApp, grouping != .app else { return nil }
        let identities = identities
        return TrafficTree.build(hosts(in: scope), grouping: .app, order: order) { identities[$0]?.displayName ?? $0 }.first
    }

    /// The live connections behind a scope (since From Now, when it's on), newest first: for the inspector.
    func flows(for scope: TrafficScope) -> [LiveFlow] {
        let ids = Set(hosts(in: scope).map(\.id))
        return ledger.flows(since: mark).filter { ids.contains($0.hostID) || (scope.isSingleApp && $0.appKey == scope.app) }
            .sorted { $0.facts.started > $1.facts.started }
    }

    var connectionCount: Int {
        if showsHistory { return hosts.reduce(0) { $0 + $1.totalConnections } }
        return mark == nil ? ledger.flows.count : ledger.flows(since: mark).count
    }

    /// A connection like the ones to a host: what its rules are worked out for. See `judged(_:own:lookup:)`.
    func facts(for host: HostSummary) -> FlowFacts? {
        facts(for: [host])[host.id]
    }

    /// A connection like the ones to each of these hosts, by the host's id, from one pass over the live connections.
    func facts(for hosts: [HostSummary]) -> [String: FlowFacts] {
        let wanted = Set(hosts.map(\.id))
        var own: [String: FlowFacts] = [:], lookups: [String: FlowFacts] = [:]
        for flow in ledger.flows.values where wanted.contains(flow.hostID) {
            let facts = flow.facts
            if FilterCore.isResolverLookup(facts) {
                if lookups[flow.hostID].map({ facts.started > $0.started }) ?? true { lookups[flow.hostID] = facts }
            } else if own[flow.hostID].map({ facts.started > $0.started }) ?? true {
                own[flow.hostID] = facts
            }
        }
        var found: [String: FlowFacts] = [:]
        for host in hosts {
            if let facts = judged(host, own: own[host.id], lookup: lookups[host.id]) { found[host.id] = facts }
        }
        return found
    }

    /// What a host is judged by, from its newest live connection of its own and the newest of the DNS lookups macOS made
    /// for it (which are listed with it, as they're for its name): the app's own connection, or, with none open, one
    /// made up from what's summed up about the host when it made any. Only when the lookups are all there is is it judged
    /// by one, which the filter always allows: otherwise a lookup made after a long-lived connection opened would show
    /// the whole host as always allowed, whatever its rules say.
    func judged(_ host: HostSummary, own: FlowFacts?, lookup: FlowFacts?) -> FlowFacts? {
        if let own { return own }
        if let lookup, !host.ports.contains(where: { !Self.lookupPorts.contains($0) }) { return lookup }
        return madeUpFacts(for: host) ?? lookup
    }

    /// The ports macOS's DNS lookups go to (`FilterCore.isResolverLookup`).
    private static let lookupPorts: Set<UInt16> = [53, 853]

    /// A connection like the ones to a host, made up from what's summed up about them: to a port the app's own
    /// connections used rather than that of the lookups made for it.
    func madeUpFacts(for host: HostSummary) -> FlowFacts? {
        guard let identity = identities[host.app] else { return nil }
        let address = host.addresses.first ?? (IPAddress(host.name) != nil ? host.name : "0.0.0.0")
        let port = host.ports.first { !Self.lookupPorts.contains($0) } ?? host.ports.first ?? 0
        return FlowFacts(id: UUID(), started: host.lastActivity, direction: host.direction, transport: host.transports.first ?? .tcp,
                         remote: NetworkEndpoint(address: address, port: port), local: nil,
                         remoteHostname: IPAddress(host.name) == nil ? host.name : nil, app: identity, via: nil, pid: 0)
    }

    /// The newest connection behind a selection: what its rules are worked out for.
    func latestFacts(for selection: MonitorSelection) -> FlowFacts? {
        guard let host = hosts(in: selection).max(by: { $0.lastActivity < $1.lastActivity }) else { return nil }
        return facts(for: host)
    }
}
