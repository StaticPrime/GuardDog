import AppKit
import GuardDogKit
import Observation

/// The Monitor's Statistics: what the history kept for a time range ending now, worked out into figures, charts and the
/// busiest apps, domains, countries, towns and ports (`TrafficStatistics`). It asks the filter on its own, so the
/// Monitor's chart page, its range and its list stay as they are. It follows the app the Monitor is focused on and the
/// search, which show in every layout, but not the filter bar, which shows only in Details. While it's on screen it asks
/// again now and then: every 10 seconds for the last hour or day, less often for longer ranges, which change slowly.
@Observable
@MainActor
final class StatisticsModel {
    /// What the figures depend on.
    struct Inputs: Equatable {
        var range: StatisticsRange
        /// The app the Monitor is focused on (its key); nil: every app.
        var app: String?
        var search: String
        /// Settings ▸ Security's "Hide other users' connections".
        var hidesOtherUsers: Bool
        /// The rows chosen in the Monitor (⌘-click, ⇧-click): only what they cover counts; none, everything.
        var chosen: [TrafficScope] = []
    }

    /// What's shown; nil until the history first answers.
    private(set) var statistics: TrafficStatistics?
    /// What it was worked out for.
    private(set) var shown: Inputs?
    /// The programs behind the apps, by their keys: their names and icons.
    private(set) var identities: [String: ProcessIdentity] = [:]
    private(set) var isLoading = false
    /// Whether what's asked for differs from what's shown (another range, app or search), rather than being the same
    /// asked for again: the bar shows it's coming.
    private(set) var isChanging = false
    /// Why the history can't be shown, when it can't.
    private(set) var problem: String?
    /// How many answers have come: for the self-test.
    private(set) var loads = 0

    @ObservationIgnored private let monitor: MonitorModel
    @ObservationIgnored private let settings: AppSettings
    @ObservationIgnored private let state: FilterState
    @ObservationIgnored private let setup: FilterSetup
    @ObservationIgnored private var request = 0
    /// What was asked for last, and when.
    @ObservationIgnored private var asked: Inputs?
    @ObservationIgnored private var askedAt = Date.distantPast
    /// Set when the figures were wanted before the filter could be asked: they're asked for as soon as it can be.
    @ObservationIgnored private var waitsForFilter = false
    @ObservationIgnored private var timer: Timer?
    /// Asking again once the typing in the search field pauses.
    @ObservationIgnored private var pending: Task<Void, Never>?
    /// Choosing an app in Details once the history for the time has come.
    @ObservationIgnored private var navigation: Task<Void, Never>?

    init(monitor: MonitorModel, settings: AppSettings, state: FilterState, setup: FilterSetup) {
        self.monitor = monitor
        self.settings = settings
        self.state = state
        self.setup = setup
        #if DEBUG
        // `-GDStatisticsRange hour|day|week|month|year`: the range a sample run (a snapshot) shows.
        if let range = UserDefaults.standard.string(forKey: "GDStatisticsRange").flatMap(StatisticsRange.init) { settings.statisticsRange = range }
        #endif
        follow(self, read: { model in
            _ = model.inputs
            _ = model.isShown
        }, changed: { $0.inputsChanged() })
        // Made as the view first shows: asked for right after, not while it's drawn.
        DispatchQueue.main.async { [weak self] in self?.inputsChanged() }
    }

    // MARK: What's shown

    /// The ranges offered: those the history Settings keeps fills.
    var ranges: [StatisticsRange] { StatisticsRange.available(keeping: historyDays) }

    /// The range shown: the one chosen (and remembered), or, when Settings keeps less history than it needs, the longest
    /// one the history fills.
    var range: StatisticsRange {
        get { settings.statisticsRange.limited(keeping: historyDays) }
        set { settings.statisticsRange = newValue }
    }

    private var historyDays: Int { state.settings.historyRetention.days }

    var inputs: Inputs {
        var app: String?
        if case let .app(key) = monitor.sidebar { app = key }
        return Inputs(range: range, app: app, search: monitor.search.trimmingCharacters(in: .whitespaces),
                      hidesOtherUsers: state.settings.security.hidesOtherUsers, chosen: monitor.selections)
    }

    /// Whether the Statistics are on screen: their layout, while the Monitor shows connections and the filter runs.
    var isShown: Bool {
        settings.monitorLayout == .statistics && !monitor.sidebar.isRules && setup.state.isRunning
    }

    /// The name of an app listed.
    func name(of app: String) -> String {
        identities[app]?.displayName ?? monitor.identity(app)?.displayName ?? app
    }

    // MARK: Asking the filter

    private func inputsChanged() {
        updateTimer()
        guard isShown else { return }
        let wanted = inputs
        if let asked, asked == wanted, problem == nil, !waitsForFilter, Date().timeIntervalSince(askedAt) < wanted.range.refreshInterval { return }
        var typed = wanted
        typed.search = asked?.search ?? wanted.search
        if let asked, asked.search != wanted.search, typed == asked {
            // Only the search changed: asked once the typing pauses.
            pending?.cancel()
            pending = Task { [weak self] in
                try? await Task.sleep(for: .milliseconds(300))
                guard !Task.isCancelled else { return }
                self?.reload()
            }
        } else {
            reload()
        }
    }

    /// Asks the history for the range, the app focused on and the search, and works the figures out from the answer.
    func reload() {
        pending?.cancel()
        pending = nil
        let wanted = inputs
        asked = wanted
        askedAt = Date()
        guard let link = monitor.link else {
            waitsForFilter = true
            return
        }
        waitsForFilter = false
        request += 1
        let request = request
        let span = StatisticsSpan(wanted.range, now: Date())
        let appScope = wanted.app.map { HistoryScope(apps: [$0]) } ?? .everything
        isLoading = true
        isChanging = wanted != shown
        Task {
            let answer = try? await link.send(.history(HistoryQuery(interval: span.interval, scope: appScope)))
            guard request == self.request else { return }
            guard case let .history(found)? = answer else { return failed(answer) }
            var identities = identities
            for host in found { identities[host.key.app] = host.app }
            var hosts = monitor.geo.annotate(found.map(HostSummary.init))
            let search = SearchQuery(wanted.search)
            if !search.isEmpty { hosts = MonitorFilter(search: search).apply(hosts, identities: identities) }
            let chosen = wanted.chosen
            if !chosen.isEmpty { hosts = hosts.filter { host in chosen.contains { $0.contains(host) } } }
            // The charts cover the hosts counted: those the search matches and, while other people's connections are
            // hidden, those the history listed (its chart doesn't leave theirs out); else the rows chosen.
            let narrowed = !search.isEmpty || wanted.hidesOtherUsers
            var buckets: [ChartBucket] = []
            if !(narrowed || !chosen.isEmpty) || !hosts.isEmpty {
                let scope = narrowed ? HistoryScope(hosts: hosts.map(\.key)) : chosen.isEmpty ? appScope : chosen.historyScope(hosts)
                let chart = try? await link.send(.chart(ChartQuery(interval: span.interval, step: span.step, scope: scope)))
                guard request == self.request else { return }
                guard case let .chart(steps)? = chart else { return failed(chart) }
                buckets = steps
            }
            self.identities = identities
            statistics = TrafficStatistics(span: span, hosts: hosts, buckets: buckets)
            shown = wanted
            problem = nil
            isLoading = false
            isChanging = false
            loads += 1
        }
    }

    private func failed(_ answer: FilterResponse?) {
        if case let .failure(message)? = answer {
            problem = message
        } else {
            problem = "GuardDog’s network filter didn’t answer."
        }
        isLoading = false
        isChanging = false
    }

    /// A timer while the Statistics are on screen: they're asked for again when they're due, and as soon as the filter can
    /// be asked if it couldn't be.
    private func updateTimer() {
        if isShown, timer == nil {
            let timer = Timer(timeInterval: 1, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.tick() }
            }
            RunLoop.main.add(timer, forMode: .common)
            self.timer = timer
        } else if !isShown {
            timer?.invalidate()
            timer = nil
        }
    }

    private func tick() {
        let since = Date().timeIntervalSince(askedAt)
        // (An answer that never comes doesn't stop the asking.)
        guard isShown, !isLoading || since > 30 else { return }
        if waitsForFilter {
            if monitor.link != nil { reload() }
        } else if since >= range.refreshInterval, Self.windowShows {
            reload()
        }
    }

    /// Whether the main window is on screen, not minimized or covered by others: the figures aren't asked for again
    /// while no one can see them.
    private static var windowShows: Bool {
        NSApp.windows.contains { $0.windowController is MainWindowController && $0.isVisible && $0.occlusionState.contains(.visible) }
    }

    // MARK: Going to the other layouts

    /// A click on an app: Details, focused on the app, over about the same time as the statistics.
    func showApp(_ key: String) {
        followTime()
        monitor.mapPlaces = []
        settings.monitorLayout = .details
        navigation?.cancel()
        let monitor = monitor
        navigation = Task {
            // The Monitor lets go of an app it doesn't list: it's chosen once the history for the time has come.
            let deadline = Date().addingTimeInterval(5)
            while !Task.isCancelled, Date() < deadline, monitor.isLoadingHistory || !monitor.allApps.contains(where: { $0.id == key }) {
                try? await Task.sleep(for: .milliseconds(50))
            }
            guard !Task.isCancelled, monitor.allApps.contains(where: { $0.id == key }) else { return }
            monitor.sidebar = .app(key)
        }
    }

    /// A click on a town: the Map, with the town chosen, over about the same time as the statistics.
    func showPlace(_ key: String) {
        showPlaces([key])
    }

    /// A click on a country: the Map, with its places chosen (each town listed, and its middle, where hosts known only to
    /// be in the country are).
    func showCountry(_ code: String) {
        showPlaces(statistics?.countryPlaces[code] ?? [])
    }

    private func showPlaces(_ keys: Set<String>) {
        guard !keys.isEmpty else { return }
        followTime()
        monitor.mapPlaces = keys
        settings.monitorLayout = .map
    }

    /// The Monitor's chart page that covers about the range, ending now: what Details and the map show after a click.
    private func followTime() {
        monitor.showAll()
        if monitor.pageEnd != nil || monitor.chosenRange != nil { monitor.jumpToNow() }
        let page = range.chartPage
        if monitor.page != page { monitor.page = page }
    }
}

extension StatisticsRange {
    /// The Monitor's chart page that shows about the same time.
    var chartPage: ChartPage {
        switch self {
        case .hour: .hour
        case .day: .day
        case .week: .week
        case .month: .month
        case .year: .year
        }
    }

    /// How often the figures are asked for again while they're on screen: the longer the range, the less an answer
    /// changes, and the more the history has to add up.
    var refreshInterval: TimeInterval {
        switch self {
        case .hour, .day: 10
        case .week: 30
        case .month, .year: 60
        }
    }
}
