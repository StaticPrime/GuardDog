import Foundation
import GuardDogKit
import Observation
import os

/// What GuardDog's DNS proxy is doing, as the DNS page and Settings show it: where it stands, the servers' health, and
/// the lookups. Read from the filter every two seconds while something shows it.
@Observable
@MainActor
final class DNSModel {
    private(set) var report: DNSStatusReport = .off
    private(set) var entries: [DNSLogEntry] = []
    var query = DNSLogQuery() {
        didSet { if query != oldValue { Task { await refresh() } } }
    }
    var selection: DNSLogEntry.ID?
    /// The log holds still while paused: lookups go on being logged, and show once it's resumed (or the search changes).
    var isPaused = false {
        didSet { if oldValue, !isPaused { Task { await refresh() } } }
    }
    /// When the log was last cleared: lookups from before then aren't listed here. The filter keeps them, and its
    /// figures count them.
    private(set) var clearedAt: Date?
    /// The well-known servers GuardDog offers, shipped inside it.
    let catalog: [DNSCatalogEntry]

    @ObservationIgnored private let state: FilterState
    @ObservationIgnored private var timer: Timer?
    @ObservationIgnored private var watchers = 0
    @ObservationIgnored private let log = Logger(subsystem: "com.pugglesoft.GuardDog", category: "DNS")

    init(state: FilterState, bundle: Bundle = .main) {
        self.state = state
        if let url = bundle.url(forResource: "dns-catalog", withExtension: "json") {
            catalog = (try? DNSCatalog.load(from: url)) ?? []
        } else {
            catalog = []
        }
    }

    var selected: DNSLogEntry? { selection.flatMap { id in entries.first { $0.id == id } } }

    func catalogEntry(_ server: DNSServer) -> DNSCatalogEntry? {
        server.catalogID.flatMap { id in catalog.first { $0.id == id } }
    }

    /// Something shows the DNS figures: they're read now, then every two seconds until nothing does.
    func watch() {
        watchers += 1
        guard timer == nil else { return }
        Task { await refresh() }
        let timer = Timer(timeInterval: 2, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                Task { await self.refresh(live: true) }
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    func unwatch() {
        watchers = max(0, watchers - 1)
        guard watchers == 0 else { return }
        timer?.invalidate()
        timer = nil
    }

    /// Reads the figures, and the lookups unless the log is paused and `live` (the timer's reading) says to leave it.
    func refresh(live: Bool = false) async {
        guard state.link != nil else {
            report = .off
            entries = []
            return
        }
        do {
            if case let .dnsStatus(report) = try await state.ask(.dnsStatus), report != self.report { self.report = report }
            guard !(live && isPaused) else { return }
            var query = query
            query.after = clearedAt
            if case let .dnsLog(entries) = try await state.ask(.dnsLog(query)), entries != self.entries { self.entries = entries }
        } catch {
            log.error("Reading the DNS figures failed: \(error.localizedDescription, privacy: .public)")
        }
    }

    /// Empties the log shown here: only lookups from now on are listed.
    func clear() {
        clearedAt = Date()
        entries = []
        selection = nil
        Task { await refresh() }
    }

    /// The names a test can look up: the well-known one, one made up now (which no cache can answer), or one typed.
    enum TestName: Hashable {
        case wellKnown
        case random
        case typed(String)
    }

    /// Looks a name up through a server, as the DNS proxy would.
    func test(_ server: DNSServer, name: TestName = .wellKnown) async -> DNSTestResult {
        let request: FilterRequest
        switch name {
        case .wellKnown:
            request = .testDNS(server)
        case .random:
            request = .testDNSName(server, name: DNSTestName.random())
        case let .typed(text):
            guard let ascii = DNSTestName.ascii(text) else {
                return DNSTestResult(succeeded: false, message: "“\(text)” isn’t a name that can be looked up.", name: text)
            }
            request = .testDNSName(server, name: ascii)
        }
        do {
            if case let .dnsTest(result) = try await state.ask(request) { return result }
            return DNSTestResult(succeeded: false, message: "GuardDog’s network filter answered something unexpected.")
        } catch {
            return DNSTestResult(succeeded: false, message: error.localizedDescription)
        }
    }
}
