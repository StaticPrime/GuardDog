import Foundation
import Testing
@testable import GuardDogKit

// The Monitor's commands, run as typed against the sample filter: status, stats, apps, hosts, history, connections, log,
// traffic and dns, as text, as JSON (a JSON object a line when following), as dry runs, and given wrongly.

/// What the Monitor's tests share: the sample at a fixed time, a Resources folder with location databases, following
/// until the filter stops or Ctrl-C, and the JSON read back.
enum ToolMonitorTestSupport {
    static func sample() -> SampleChannel { SampleChannel(now: ToolHarness.now) }

    /// A Resources folder of the test's own: the catalogs, and (with `geo`) location databases made from the sample's
    /// addresses.
    static func resources(geo: Bool) throws -> URL {
        let folder = ToolHarness.folder()
        for name in ["dns-catalog.json", "blocklist-catalog.json"] {
            try FileManager.default.copyItem(at: ToolHarness.resources.appendingPathComponent(name), to: folder.appendingPathComponent(name))
        }
        guard geo else { return folder }
        var countries = GeoDatabaseBuilder()
        var places = PlaceDatabaseBuilder()
        for (address, info) in SampleTraffic.geo {
            guard let country = info.country else { continue }
            countries.addCountry(from: address, to: address, country: country)
            if let asn = info.asn, let organization = info.organization {
                countries.addNetwork(from: address, to: address, asn: asn, organization: organization)
            }
            if let place = info.place {
                places.add(from: address, to: address, country: country, region: place.region ?? "", city: place.city, latitude: place.latitude,
                           longitude: place.longitude)
            }
        }
        try countries.build().write(to: folder.appendingPathComponent("geo.dat"))
        try places.build().write(to: folder.appendingPathComponent("places.dat"))
        return folder
    }

    /// Runs guarddog against the sample with these resources (nil: none), where `ToolHarness.run` gives the repository's.
    static func run(_ line: String, sample: SampleChannel, resources: URL?, console: MemoryConsole = MemoryConsole()) async -> ToolRun {
        let environment = ToolEnvironment(console: console, connect: { sample }, now: { sample.now }, timeZone: ToolHarness.utc,
                                          version: "1.0.0 (3)", resources: resources, installedApps: { [] })
        let status = await GuardDogTool.run(ToolHarness.words(line), environment: environment)
        return ToolRun(status: status, output: console.output, error: console.error, data: console.data)
    }

    /// Runs a command that follows the filter: once it's listening, the sample runs for `seconds`; then the filter's
    /// connection ends (every event written first) or, with `interrupt`, Ctrl-C is pressed once something was written.
    static func follow(_ line: String, sample: SampleChannel, seconds: Int, interrupt: Bool = false) async -> ToolRun {
        let console = MemoryConsole()
        let (interrupts, press) = AsyncStream.makeStream(of: Void.self)
        let running = Task { await ToolHarness.run(line, sample: sample, console: console, interrupts: { interrupts }) }
        await until { console.error.contains("Ctrl-C") }
        let before = console.output.count
        sample.run(seconds: seconds)
        if interrupt {
            await until { console.output.count > before }
            press.yield(())
        } else {
            sample.end()
        }
        return await running.value
    }

    static func until(_ condition: @Sendable () -> Bool) async {
        for _ in 0..<500 {
            if condition() { return }
            try? await Task.sleep(for: .milliseconds(10))
        }
    }

    /// The lines of what a command wrote, decoded one by one.
    static func lines<Value: Decodable>(_ run: ToolRun, as type: Value.Type) throws -> [Value] {
        try run.output.split(separator: "\n").map { try ToolJSON.decoder().decode(type, from: Data($0.utf8)) }
    }

    struct App: Decodable {
        var key: String
        var name: String
    }

    struct Verdict: Decodable {
        var action: String
        var word: String
        var text: String
    }

    struct Connection: Decodable {
        var id: UUID
        var started: Date
        var closed: Date?
        var isOpen: Bool
        var app: App
        var direction: String
        var host: String
        var `protocol`: String
        var sent: UInt64
        var received: UInt64
        var verdict: Verdict
    }

    struct Counts: Decodable {
        var sent: UInt64
        var received: UInt64
        var connections: Int
        var denied: Int
    }
}

private typealias Support = ToolMonitorTestSupport

/// What the sample's DNS proxy says when macOS has it turned off: never running, whatever GuardDog's settings say.
private final class ToolMonitorProxyOffChannel: FilterChannel, @unchecked Sendable {
    let sample: SampleChannel

    init(_ sample: SampleChannel) { self.sample = sample }

    var events: AsyncStream<[FilterEvent]> { sample.events }

    func call(_ request: FilterRequest) async throws -> FilterResponse {
        if case .dnsStatus = request { return .dnsStatus(.off) }
        return try await sample.call(request)
    }

    func asAdministrator<Result: Sendable>(right: String, prompt: String,
                                           _ body: @Sendable (Data) async throws -> Result) async throws -> Result {
        try await sample.asAdministrator(right: right, prompt: prompt, body)
    }
}

// MARK: - status, stats, apps, hosts, history

struct ToolMonitorOverviewTests {
    struct Status: Decodable {
        struct Switch: Decodable {
            var state: String
            var until: Date?
            var rulesApply: Bool
        }

        struct Mode: Decodable {
            var mode: String
            var title: String
            var setByProfile: Bool
        }

        struct Profile: Decodable {
            var id: UUID
            var name: String
        }

        struct Counts: Decodable {
            var seen: Int
            var open: Int
            var denied: Int
        }

        struct Day: Decodable {
            var connections: Int
            var denied: Int
            var blockedByBlocklists: Int
            var dnsLookups: Int?
        }

        struct DNS: Decodable {
            var state: String
            var isOn: Bool
        }

        struct Changes: Decodable {
            var locked: Bool
            var locks: [String]
            var asRoot: Bool
        }

        struct Versions: Decodable {
            var filter: String
            var guarddog: String
        }

        var filter: Switch
        var mode: Mode
        var profile: Profile?
        var alertsWaiting: Int?
        var rulesToReview: Int?
        var connections: Counts
        var lastDay: Day?
        var dns: DNS
        var changes: Changes?
        var versions: Versions
    }

    @Test("status says what GuardDog is doing, as the menu bar panel and the widgets count it")
    func status() async throws {
        let sample = Support.sample()
        let text = await ToolHarness.run("status", sample: sample)
        #expect(text.status == 0)
        for line in ["Filter            On: the rules apply", "Mode              Ask", "Profile           None", "Alerts waiting    1",
                     "Identifying apps  Working", "Changes           Not locked: Settings ▸ Security locks nothing",
                     "Versions          filter 1.0.0 (1), guarddog 1.0.0 (3)"] {
            #expect(text.output.contains(line), "\(line)")
        }
        #expect(text.output.contains("Last 24 hours"))
        #expect(text.output.contains("by blocklists)"))
        #expect(text.output.contains("DNS proxy         Idle: "))

        let state = try await ToolHarness.run("status --json", sample: sample).decoded(Status.self)
        #expect(state.filter.state == "on" && state.filter.rulesApply)
        #expect(state.mode.mode == "ask" && !state.mode.setByProfile)
        #expect(state.profile == nil)
        #expect(state.alertsWaiting == 1)
        #expect(state.lastDay?.connections ?? 0 > 0)
        #expect(state.lastDay?.blockedByBlocklists ?? 0 > 0)
        #expect(state.lastDay?.dnsLookups != nil)
        #expect(state.dns.state == "idle" && state.dns.isOn)
        #expect(state.changes?.locked == false)
        #expect(state.versions.guarddog == "1.0.0 (3)")
    }

    @Test("status: the filter off for a while, a profile on, changes locked, and the DNS proxy off")
    func statusChanged() async throws {
        let sample = Support.sample()
        sample.change {
            $0.filterSwitch = .offUntil(ToolHarness.now.addingTimeInterval(1_800))
            $0.security.locksRules = true
            $0.dns.isOn = false
        }
        sample.answer(.activateProfile(SampleTraffic.publicWiFiID))
        let text = await ToolHarness.run("status", sample: sample)
        #expect(text.output.contains("every connection is allowed"))
        #expect(text.output.contains("Off until"))
        #expect(text.output.contains("Profile           Public Wi-Fi"))
        #expect(text.output.contains("Locked: Settings ▸ Security asks an administrator"))
        #expect(text.output.contains("DNS proxy         Off"))
        let state = try await ToolHarness.run("status --json", sample: sample).decoded(Status.self)
        #expect(state.filter.state == "offUntil" && !state.filter.rulesApply)
        #expect(state.filter.until == ToolHarness.now.addingTimeInterval(1_800))
        #expect(state.profile?.id == SampleTraffic.publicWiFiID)
        #expect(state.changes?.locked == true && state.changes?.locks == ["rules"])
        #expect(state.dns.state == "off" && !state.dns.isOn)
        #expect(state.lastDay?.dnsLookups == nil)
    }

    struct Stats: Decodable {
        struct Totals: Decodable {
            var sent: UInt64
            var connections: Int
            var denied: Int
            var apps: Int
            var hosts: Int
            var countries: Int?
            var places: Int?
        }

        struct Ranked: Decodable {
            var id: String
            var name: String
            var connections: Int
        }

        struct Ranking: Decodable {
            var top: [Ranked]
        }

        struct Bar: Decodable {
            var start: Date
            var connections: Int
        }

        var range: String?
        var title: String
        var start: Date
        var end: Date
        var onlyApps: [ToolMonitorTestSupport.App]?
        var totals: Totals
        var bars: [Bar]
        var apps: Ranking
        var domains: Ranking
        var countries: Ranking
        var places: Ranking
        var locationDatabase: Bool
    }

    @Test("stats: the Statistics as text and JSON, a range, a time, an app, and the places from the location database")
    func stats() async throws {
        let sample = Support.sample()
        let text = await ToolHarness.run("stats", sample: sample)
        #expect(text.status == 0)
        #expect(text.output.hasPrefix("Last 24 Hours, "))
        for heading in ["Apps by traffic", "Domains by traffic", "Ports and protocols of outgoing connections", "Busiest times"] {
            #expect(text.output.contains(heading), "\(heading)")
        }
        #expect(text.output.contains("Countries and towns aren’t shown"))

        let day = try await ToolHarness.run("stats --json --top 2", sample: sample).decoded(Stats.self)
        #expect(day.range == "day")
        #expect(day.totals.connections > 0 && day.totals.apps > 2)
        #expect(day.apps.top.count == 2)
        #expect(day.apps.top.first?.name == "Safari")
        #expect(!day.locationDatabase && day.totals.countries == nil)
        #expect(day.bars.count >= 24)

        let week = try await ToolHarness.run("stats --range week --json", sample: sample).decoded(Stats.self)
        #expect(week.range == "week" && week.totals.connections > day.totals.connections)

        let hours = try await ToolHarness.run("stats --since 2h --json", sample: sample).decoded(Stats.self)
        #expect(hours.range == nil && hours.title == "The last 2 hours")
        #expect(hours.end.timeIntervalSince(hours.start) <= 2 * 3_600 + 3_600)

        let safari = try await ToolHarness.run("stats --app safari --json", sample: sample).decoded(Stats.self)
        #expect(safari.onlyApps?.map(\.name) == ["Safari"])
        #expect(safari.apps.top.map(\.name) == ["Safari"])
        #expect(safari.totals.connections < day.totals.connections)

        let located = try await Support.run("stats --json", sample: sample, resources: try Support.resources(geo: true)).decoded(Stats.self)
        #expect(located.locationDatabase)
        #expect(located.totals.countries ?? 0 >= 3)
        #expect(located.countries.top.contains { $0.id == "US" && $0.name == "United States" })
        #expect(located.places.top.contains { $0.name.contains("Amsterdam") })
        let placesText = await Support.run("stats", sample: sample, resources: try Support.resources(geo: true))
        #expect(placesText.output.contains("Countries by traffic"))
        #expect(placesText.output.contains("Towns and cities by traffic"))

        let both = await ToolHarness.run("stats --range week --since 2h", sample: sample)
        #expect(both.status == 2 && both.error.contains("Give --range, or --since and --until, not both."))
        let nobody = await ToolHarness.run("stats --app Nobody", sample: sample)
        #expect(nobody.status == 1 && nobody.error.contains("No app “Nobody” made or took a connection in the last 24 hours."))
        let backwards = await ToolHarness.run("stats --since 1h --until 2h", sample: sample)
        #expect(backwards.status == 2 && backwards.error.contains("has to be before the end"))
    }

    struct AppRow: Decodable {
        var key: String
        var name: String
        var sent: UInt64
        var received: UInt64
        var connections: Int
        var denied: Int
        var hosts: Int
    }

    @Test("apps: each app's traffic, sorted as asked, limited, and none in an empty time")
    func apps() async throws {
        let sample = Support.sample()
        let text = await ToolHarness.run("apps", sample: sample)
        #expect(text.output.hasPrefix("App "))
        #expect(text.output.contains("Safari"))
        let rows = try await ToolHarness.run("apps --json", sample: sample).decoded([AppRow].self)
        #expect(rows.count >= 8)
        let traffic = rows.map { $0.sent + $0.received }
        #expect(traffic == traffic.sorted(by: >))
        let named = try await ToolHarness.run("apps --sort name --json", sample: sample).decoded([AppRow].self)
        #expect(named.map(\.name) == named.map(\.name).sorted { $0.localizedStandardCompare($1) == .orderedAscending })
        let denied = try await ToolHarness.run("apps --sort denied --limit 2 --json", sample: sample).decoded([AppRow].self)
        #expect(denied.count == 2 && denied[0].denied >= denied[1].denied && denied[0].denied > 0)
        let empty = await ToolHarness.run("apps --since 2025-01-01 --until 2025-01-02", sample: sample)
        #expect(empty.output == "No app made or took a connection from 2025-01-01 00:00 to 2025-01-02 00:00.\n")
        let wrong = await ToolHarness.run("apps --sort size", sample: sample)
        #expect(wrong.status == 2)
    }

    struct HostRow: Decodable {
        var host: String?
        var domain: String?
        var country: String?
        var countryName: String?
        var place: String?
        var direction: String?
        var hosts: Int?
        var apps: [ToolMonitorTestSupport.App]
        var connections: Int
    }

    @Test("hosts: by host, domain or country, for an app or under a name")
    func hosts() async throws {
        let sample = Support.sample()
        let text = await ToolHarness.run("hosts", sample: sample)
        #expect(text.output.hasPrefix("Host "))
        #expect(text.output.contains("video.example.org"))
        let rows = try await ToolHarness.run("hosts --json", sample: sample).decoded([HostRow].self)
        #expect(rows.contains { $0.host == "ads.example.net" })
        #expect(rows.contains { $0.direction == "incoming" })
        let safari = try await ToolHarness.run("hosts --app Safari --json", sample: sample).decoded([HostRow].self)
        #expect(!safari.isEmpty && safari.allSatisfy { $0.apps.map(\.name) == ["Safari"] })
        let under = try await ToolHarness.run("hosts --host example.com --json", sample: sample).decoded([HostRow].self)
        #expect(!under.isEmpty && under.allSatisfy { $0.host == "example.com" || $0.host?.hasSuffix(".example.com") == true })
        let domains = try await ToolHarness.run("hosts --by domain --json", sample: sample).decoded([HostRow].self)
        #expect(domains.contains { $0.domain == "example.net" && ($0.hosts ?? 0) > 1 })
        let none = await ToolHarness.run("hosts --host nowhere.example", sample: sample)
        #expect(none.output == "No host “nowhere.example” was reached in the last 24 hours.\n")

        let missing = await ToolHarness.run("hosts --by country", sample: sample)
        #expect(missing.status == 1 && missing.error.contains("location database"))
        let resources = try Support.resources(geo: true)
        let countries = try await Support.run("hosts --by country --json", sample: sample, resources: resources).decoded([HostRow].self)
        #expect(countries.contains { $0.country == "CH" && $0.countryName == "Switzerland" })
        let located = try await Support.run("hosts --json", sample: sample, resources: resources).decoded([HostRow].self)
        #expect(located.first { $0.host == "www.pugglesoft.com" }?.place?.contains("Frankfurt") == true)
        let table = await Support.run("hosts", sample: sample, resources: resources)
        #expect(table.output.contains("Where"))
    }

    struct History: Decodable {
        var keptFor: String
        var keptForTitle: String
        var keptDays: Int
        var since: Date?
        var connections: Int
    }

    @Test("history: how much is kept, and forgetting an app's, a host's or all of it, asking first")
    func history() async throws {
        let sample = Support.sample()
        let text = await ToolHarness.run("history", sample: sample)
        #expect(text.output.hasPrefix("Kept for      1 Month (Settings ▸ Monitor ▸ Keep history for)"))
        let shown = try await ToolHarness.run("history show --json", sample: sample).decoded(History.self)
        #expect(shown.keptFor == "month" && shown.keptDays == 31 && shown.connections > 0 && shown.since != nil)

        let nothing = await ToolHarness.run("history forget", sample: sample)
        #expect(nothing.status == 2 && nothing.error.contains("Say what to forget"))
        let mixed = await ToolHarness.run("history forget --all --app Safari", sample: sample)
        #expect(mixed.status == 2)
        let unknown = await ToolHarness.run("history forget --app Nobody --yes", sample: sample)
        #expect(unknown.status == 1 && unknown.error.contains("GuardDog has no history of an app “Nobody”"))

        let dryRun = await ToolHarness.run("history forget --app Safari --dry-run", sample: sample)
        #expect(dryRun.output == "Would delete Safari’s history. Nothing changed: this was a dry run.\n")
        let unasked = await ToolHarness.run("history forget --app Safari", sample: sample)
        #expect(unasked.status == 2 && unasked.error.contains("Delete Safari’s history? Nothing changed"))
        #expect(!sample.requests.contains { if case .forgetHistory = $0 { true } else { false } })

        let apps = try await ToolHarness.run("apps --json", sample: sample).decoded([AppRow].self)
        let safariKey = try #require(apps.first { $0.name == "Safari" }?.key)
        let forgotten = await ToolHarness.run("history forget --app Safari --yes", sample: sample)
        #expect(forgotten.status == 0)
        #expect(forgotten.output.hasPrefix("Deleted Safari’s history: the traffic, the connections and where they were reached."))
        #expect(sample.requests.contains(.forgetHistory(HistoryScope(apps: [safariKey]))))
        let after = try await ToolHarness.run("apps --json", sample: sample).decoded([AppRow].self)
        #expect(!after.contains { $0.name == "Safari" })

        let host = await ToolHarness.run("history forget --host imap.mail.example.net --yes --json", sample: sample)
        let hostJSON = try #require(try host.json() as? [String: Any])
        #expect(hostJSON["changed"] as? Bool == true)
        #expect((hostJSON["hosts"] as? [[String: Any]])?.first?["name"] as? String == "imap.mail.example.net")

        let all = await ToolHarness.run("history forget --all --yes", sample: sample)
        #expect(all.output.hasPrefix("Deleted GuardDog’s history"))
        #expect(sample.requests.contains(.forgetHistory(.everything)))
        let empty = await ToolHarness.run("history", sample: sample)
        #expect(empty.output.contains("The history is empty"))
    }
}

// MARK: - connections, log, traffic

struct ToolMonitorLiveTests {
    @Test("connections: the filter's snapshot as a table, oldest first, chosen by app, host, verdict, way and openness")
    func connections() async throws {
        let sample = Support.sample()
        let text = await ToolHarness.run("connections", sample: sample)
        #expect(text.status == 0)
        #expect(text.output.hasPrefix("Started   App"))
        #expect(text.output.contains("→ ads.example.net:443"))
        #expect(text.output.contains("Denied"))

        let all = try await ToolHarness.run("connections --json", sample: sample).decoded([Support.Connection].self)
        #expect(all.count > 10)
        #expect(all.map(\.started) == all.map(\.started).sorted())
        let denied = try await ToolHarness.run("connections --denied --json", sample: sample).decoded([Support.Connection].self)
        #expect(!denied.isEmpty && denied.allSatisfy { $0.verdict.action == "denied" && !$0.isOpen })
        let waiting = try await ToolHarness.run("connections --waiting --json", sample: sample).decoded([Support.Connection].self)
        #expect(!waiting.isEmpty && waiting.allSatisfy { $0.verdict.word == "Waiting" && $0.isOpen && $0.app.name == "sync-tool" })
        let open = try await ToolHarness.run("connections --open --json", sample: sample).decoded([Support.Connection].self)
        #expect(!open.isEmpty && open.allSatisfy { $0.isOpen && $0.closed == nil })
        let incoming = try await ToolHarness.run("connections --incoming --json", sample: sample).decoded([Support.Connection].self)
        #expect(!incoming.isEmpty && incoming.allSatisfy { $0.direction == "incoming" })
        let safari = try await ToolHarness.run("connections --app Safari --json", sample: sample).decoded([Support.Connection].self)
        #expect(!safari.isEmpty && safari.allSatisfy { $0.app.name == "Safari" })
        let under = try await ToolHarness.run("connections --host example.com --json", sample: sample).decoded([Support.Connection].self)
        #expect(!under.isEmpty && under.allSatisfy { $0.host == "example.com" || $0.host.hasSuffix(".example.com") })

        let limited = await ToolHarness.run("connections --limit 3 --json", sample: sample)
        let three = try limited.decoded([Support.Connection].self)
        #expect(three.count == 3 && three.last?.id == all.last?.id)
        #expect(limited.error.contains("Showing the newest 3 of \(all.count): --limit \(all.count) shows them all."))

        let none = await ToolHarness.run("connections --host nowhere.example", sample: sample)
        #expect(none.output == "No connections match. Run “guarddog connections” to see them all.\n")
        let two = await ToolHarness.run("connections --denied --allowed", sample: sample)
        #expect(two.status == 2 && two.error.contains("Give only one of --denied and --allowed."))
        let followLimit = await ToolHarness.run("connections --follow --limit 3", sample: sample)
        #expect(followLimit.status == 2 && followLimit.error.contains("leave out --limit"))
    }

    struct Event: Decodable {
        var event: String
        var at: Date
        var connection: ToolMonitorTestSupport.Connection
    }

    @Test("connections --follow: each connection as it opens, is decided and closes, until the filter stops or Ctrl-C")
    func followConnections() async throws {
        let run = await Support.follow("connections --follow", sample: Support.sample(), seconds: 120)
        #expect(run.status == 1)
        #expect(run.error.contains("Showing each connection as it opens, is decided and closes. Press Ctrl-C to stop."))
        #expect(run.error.contains("The connection to GuardDog’s network filter ended."))
        let lines = run.output.split(separator: "\n")
        #expect(lines.contains { $0.contains("  opened   ") })
        #expect(lines.contains { $0.contains("  closed   ") && $0.contains(" sent, ") })

        let json = await Support.follow("connections -f --json --outgoing", sample: Support.sample(), seconds: 120)
        let events = try Support.lines(json, as: Event.self)
        #expect(events.contains { $0.event == "opened" } && events.contains { $0.event == "closed" })
        #expect(events.allSatisfy { $0.connection.direction == "outgoing" })
        #expect(events.filter { $0.event == "closed" }.allSatisfy { $0.connection.closed == $0.at && !$0.connection.isOpen })

        let stopped = await Support.follow("connections --follow", sample: Support.sample(), seconds: 120, interrupt: true)
        #expect(stopped.status == 0)
        #expect(!stopped.error.contains("ended"))
    }

    @Test("log: the latest connections, oldest first, as guarddog log always wrote them; chosen; and none")
    func log() async throws {
        let sample = Support.sample()
        let text = await ToolHarness.run("log", sample: sample)
        #expect(text.status == 0)
        let lines = text.output.split(separator: "\n").map(String.init)
        #expect(lines.count == 100)
        #expect(lines.map { String($0.prefix(19)) } == lines.map { String($0.prefix(19)) }.sorted())
        #expect(lines.contains { $0.hasSuffix("  →  ads.example.net:443  TCP  denied (blocklist)") })
        #expect(text.error.contains("Showing the latest 100"))

        let json = try await ToolHarness.run("log --json --limit 20", sample: sample).decoded([Support.Connection].self)
        #expect(json.count == 20)
        #expect(json.map(\.started) == json.map(\.started).sorted())
        #expect(json.last.map { CommandLineTool.timestamp($0.started, timeZone: ToolHarness.utc) } == lines.last.map { String($0.prefix(19)) })

        let denied = try await ToolHarness.run("log --denied --limit 500 --json", sample: sample).decoded([Support.Connection].self)
        #expect(denied.count > 20 && denied.allSatisfy { $0.verdict.action == "denied" })
        let allowed = try await ToolHarness.run("log --allowed --json", sample: sample).decoded([Support.Connection].self)
        #expect(allowed.count == 100 && allowed.allSatisfy { $0.verdict.action == "allowed" })
        let safari = try await ToolHarness.run("log --app Safari --since 2h --json", sample: sample).decoded([Support.Connection].self)
        #expect(!safari.isEmpty && safari.allSatisfy { $0.app.name == "Safari" && $0.started >= ToolHarness.now.addingTimeInterval(-7_200) })
        let ads = try await ToolHarness.run("log --host ads.example.net --json", sample: sample).decoded([Support.Connection].self)
        #expect(!ads.isEmpty && ads.allSatisfy { $0.host == "ads.example.net" })
        let incoming = try await ToolHarness.run("log --incoming --json", sample: sample).decoded([Support.Connection].self)
        #expect(!incoming.isEmpty && incoming.allSatisfy { $0.direction == "incoming" })

        let nobody = await ToolHarness.run("log --app Nobody", sample: sample)
        #expect(nobody.status == 1 && nobody.error.contains("No app “Nobody” made or took a connection in the last 24 hours."))
        let nowhere = await ToolHarness.run("log --host nowhere.example", sample: sample)
        #expect(nowhere.output == "No connections match in the last 24 hours. Run “guarddog log” to see them all.\n")
        let old = await ToolHarness.run("log --since 2025-01-01 --until 2025-01-02", sample: sample)
        #expect(old.output == "No connections from 2025-01-01 00:00 to 2025-01-02 00:00.\n")
        let followSince = await ToolHarness.run("log --follow --since 1h", sample: sample)
        #expect(followSince.status == 2 && followSince.error.contains("leave out --since"))

        _ = await ToolHarness.run("history forget --all --yes", sample: sample)
        let empty = await ToolHarness.run("log", sample: sample)
        #expect(empty.output == "No connections in the last day.\n")
    }

    @Test("log --follow: each new connection as it starts, as text or a JSON object a line")
    func followLog() async throws {
        let run = await Support.follow("log --follow", sample: Support.sample(), seconds: 90)
        #expect(run.error.hasPrefix("Showing each new connection as it starts. Press Ctrl-C to stop."))
        let lines = run.output.split(separator: "\n")
        #expect(!lines.isEmpty)
        #expect(lines.allSatisfy { $0.contains("  →  ") || $0.contains("  ←  ") })
        #expect(run.status == 1)

        let json = await Support.follow("log -f --json --app Safari", sample: Support.sample(), seconds: 120)
        let connections = try Support.lines(json, as: Support.Connection.self)
        #expect(!connections.isEmpty && connections.allSatisfy { $0.app.name == "Safari" && $0.sent == 0 })

        let stopped = await Support.follow("log --follow", sample: Support.sample(), seconds: 90, interrupt: true)
        #expect(stopped.status == 0)
    }

    struct Traffic: Decodable {
        struct Step: Decodable {
            var start: Date
            var connections: Int
        }

        var start: Date
        var end: Date
        var step: Double
        var onlyApps: [ToolMonitorTestSupport.App]?
        var steps: [Step]
        var total: ToolMonitorTestSupport.Counts
    }

    @Test("traffic: step by step as the chart has it, in the steps asked for, for an app; and given wrongly")
    func traffic() async throws {
        let sample = Support.sample()
        let text = await ToolHarness.run("traffic", sample: sample)
        #expect(text.status == 0)
        let lines = text.output.split(separator: "\n").map(String.init)
        #expect(lines.first == "Traffic in the last 24 hours, hour by hour")
        #expect(lines.last?.hasPrefix("Total ") == true)
        #expect(lines.contains { $0.hasPrefix("2025-12-05 05:00 ") })

        let day = try await ToolHarness.run("traffic --json", sample: sample).decoded(Traffic.self)
        #expect(day.step == 3_600 && day.steps.count == 25)
        #expect(day.start == CommandLineTool.parseDate("2025-12-05T05:00:00Z"))
        #expect(day.total.connections == day.steps.reduce(0) { $0 + $1.connections } && day.total.connections > 0)

        let week = try await ToolHarness.run("traffic --since 7d --every 1d --json", sample: sample).decoded(Traffic.self)
        #expect(week.step == 86_400 && week.steps.count == 8)
        #expect(week.start == CommandLineTool.parseDate("2025-11-29T00:00:00Z"))
        let weekText = await ToolHarness.run("traffic --since 7d --every 1d", sample: sample)
        #expect(weekText.output.hasPrefix("Traffic in the last 7 days, day by day\n\nDay "))

        let short = try await ToolHarness.run("traffic --since 2h --json", sample: sample).decoded(Traffic.self)
        #expect(short.step == 300)
        let safari = try await ToolHarness.run("traffic --app Safari --json", sample: sample).decoded(Traffic.self)
        #expect(safari.onlyApps?.map(\.name) == ["Safari"])
        #expect(safari.total.connections > 0 && safari.total.connections < day.total.connections)
        let safariText = await ToolHarness.run("traffic --app Safari --since today", sample: sample)
        #expect(safariText.output.hasPrefix("Traffic of Safari today, hour by hour"))

        let old = await ToolHarness.run("traffic --since 2025-01-01 --until 2025-01-02", sample: sample)
        #expect(old.output == "No traffic from 2025-01-01 00:00 to 2025-01-02 00:00.\n")
        let many = await ToolHarness.run("traffic --since 30d --every 1m", sample: sample)
        #expect(many.status == 2 && many.error.contains("steps, and guarddog writes at most 5,000"))
        let twice = await ToolHarness.run("traffic --since 1h --from 2h", sample: sample)
        #expect(twice.status == 2 && twice.error.contains("Give --since or --from (an older spelling of it), not both."))
        let nobody = await ToolHarness.run("traffic --app Nobody", sample: sample)
        #expect(nobody.status == 1)
    }

    @Test("traffic --csv: each app's traffic to each host as CSV, as before, with --from and --to too")
    func trafficCSV() async throws {
        let sample = Support.sample()
        let run = await ToolHarness.run("traffic --csv", sample: sample)
        #expect(run.status == 0)
        let csv = String(decoding: run.data, as: UTF8.self)
        #expect(csv.hasPrefix("app,host,direction,connections,sent,received\n"))
        #expect(csv.contains("Safari,ads.example.net,outgoing,"))
        let older = await ToolHarness.run("traffic --csv --from 2025-12-05 --to 2025-12-06", sample: sample)
        #expect(String(decoding: older.data, as: UTF8.self).split(separator: "\n").count > 3)
        let safari = String(decoding: await ToolHarness.run("traffic --csv --app Safari", sample: sample).data, as: UTF8.self)
        #expect(safari.split(separator: "\n").dropFirst().allSatisfy { $0.hasPrefix("Safari,") })

        let json = await ToolHarness.run("traffic --csv --json", sample: sample)
        #expect(json.status == 2 && json.error.contains("Give --csv or --json, not both."))
        let steps = await ToolHarness.run("traffic --csv --every 1h", sample: sample)
        #expect(steps.status == 2 && steps.error.contains("leave out --every"))
    }

    @Test("traffic --follow: a line of CSV for each connection as it closes or is denied, or a JSON object a line")
    func followTraffic() async throws {
        let run = await Support.follow("traffic --follow", sample: Support.sample(), seconds: 120)
        let lines = run.output.split(separator: "\n").map(String.init)
        #expect(lines.first == CommandLineTool.followColumns.joined(separator: ","))
        #expect(lines.count > 2)
        #expect(lines.dropFirst().allSatisfy { $0.split(separator: ",", omittingEmptySubsequences: false).count >= 11 })
        #expect(run.error.contains("Writing each connection as it closes. Press Ctrl-C to stop."))

        let csv = await Support.follow("traffic --follow --csv", sample: Support.sample(), seconds: 30)
        #expect(csv.output.hasPrefix(CommandLineTool.followColumns.joined(separator: ",")))

        let json = await Support.follow("traffic -f --json --app Safari", sample: Support.sample(), seconds: 120)
        let closed = try Support.lines(json, as: Support.Connection.self)
        #expect(!closed.isEmpty && closed.allSatisfy { $0.closed != nil && $0.app.name == "Safari" })

        let every = await ToolHarness.run("traffic --follow --every 1h", sample: Support.sample())
        #expect(every.status == 2 && every.error.contains("leave out --every"))
    }
}

// MARK: - dns

struct ToolMonitorDNSTests {
    struct Status: Decodable {
        struct Server: Decodable {
            var position: Int
            var title: String
            var status: String?
            var answered: Int
        }

        var isOn: Bool
        var isRunning: Bool
        var state: String
        var servers: [Server]
        var whenUnreachable: String
        var blocksListedNames: Bool
        var exceptions: Int
        var lookups: Int
    }

    @Test("dns and dns status: the proxy, its servers and figures; off; and off in macOS though on in GuardDog")
    func status() async throws {
        let sample = Support.sample()
        let text = await ToolHarness.run("dns", sample: sample)
        #expect(text.status == 0)
        for line in ["DNS proxy             Idle", "Servers               Quad9 · HTTPS (first): Answering", "                      Cloudflare · TLS (second)",
                     "If they don’t answer  Use the network’s DNS servers", "Blocking              On: names on a blocklist are answered “no such domain”",
                     "Exceptions            3: fritz.box, intranet.example.com and hotspot.example.net", "Network’s servers     192.168.1.1"] {
            #expect(text.output.contains(line), "\(line)")
        }
        #expect(text.output.contains("since it started:"))
        let status = try await ToolHarness.run("dns status --json", sample: sample).decoded(Status.self)
        #expect(status.isOn && status.isRunning && status.state == "idle")
        #expect(status.servers.map(\.title) == ["Quad9 · HTTPS", "Cloudflare · TLS"])
        #expect(status.servers.allSatisfy { $0.status == "answering" && $0.answered > 0 })
        #expect(status.whenUnreachable == "networkServers" && status.blocksListedNames && status.exceptions == 3 && status.lookups > 0)

        sample.change { $0.dns.isOn = false }
        let off = await ToolHarness.run("dns", sample: sample)
        #expect(off.output.hasPrefix("DNS proxy             Off: lookups go to the network’s own DNS servers. “guarddog dns on” turns it on."))
        let offJSON = try await ToolHarness.run("dns --json", sample: sample).decoded(Status.self)
        #expect(!offJSON.isOn && offJSON.state == "off")

        let elsewhere = await ToolHarness.run("dns", channel: ToolMonitorProxyOffChannel(Support.sample()))
        #expect(elsewhere.output.contains("GuardDog’s settings have it on, but macOS has it turned off. Open GuardDog ▸ Settings ▸ DNS and click Turn On Again."))
    }

    struct Lookup: Decodable {
        var date: Date
        var app: ToolMonitorTestSupport.App?
        var name: String
        var type: String
        var status: String
        var answer: String
        var blockedBy: String?
        var encrypted: Bool
    }

    @Test("dns log: the latest lookups as guarddog dns log always wrote them, chosen by kind, app, text and time")
    func log() async throws {
        let sample = Support.sample()
        let text = await ToolHarness.run("dns log --limit 10", sample: sample)
        let lines = text.output.split(separator: "\n").map(String.init)
        #expect(lines.count == 10)
        #expect(lines.map { String($0.prefix(19)) } == lines.map { String($0.prefix(19)) }.sorted())
        let all = try await ToolHarness.run("dns log --json --limit 100000", sample: sample).decoded([Lookup].self)
        #expect(all.count > 50)
        #expect(lines.last == CommandLineTool.dnsLogLine(try #require(sampleEntry(all.last, sample: sample)), timeZone: ToolHarness.utc))

        let blocked = try await ToolHarness.run("dns log --blocked --json", sample: sample).decoded([Lookup].self)
        #expect(!blocked.isEmpty && blocked.allSatisfy { $0.status == "blocked" && $0.blockedBy == "ads.example.net" })
        let blockedText = await ToolHarness.run("dns log --blocked", sample: sample)
        #expect(blockedText.output.split(separator: "\n").allSatisfy { $0.hasSuffix("  ads.example.net  A  blocked (ads.example.net)") })
        let errors = try await ToolHarness.run("dns log --errors --json", sample: sample).decoded([Lookup].self)
        #expect(!errors.isEmpty && errors.allSatisfy { ["serverError", "failed"].contains($0.status) })
        let unencrypted = try await ToolHarness.run("dns log --unencrypted --json", sample: sample).decoded([Lookup].self)
        #expect(!unencrypted.isEmpty && unencrypted.allSatisfy { !$0.encrypted })
        let safari = try await ToolHarness.run("dns log --app Safari --limit 5 --json", sample: sample).decoded([Lookup].self)
        #expect(safari.count == 5 && safari.allSatisfy { $0.app?.name == "Safari" })
        let github = try await ToolHarness.run("dns log --search github --json", sample: sample).decoded([Lookup].self)
        #expect(!github.isEmpty && github.allSatisfy { $0.name == "github.com" })
        let recent = try await ToolHarness.run("dns log --since 2m --json", sample: sample).decoded([Lookup].self)
        #expect(recent.count < all.count && recent.allSatisfy { $0.date >= ToolHarness.now.addingTimeInterval(-121) })

        let none = await ToolHarness.run("dns log --search nothing-such", sample: sample)
        #expect(none.output == "No lookups match.\n")
        let two = await ToolHarness.run("dns log --blocked --errors", sample: sample)
        #expect(two.status == 2)
    }

    /// The sample's own entry for a lookup the command wrote, to compare with the old line.
    private func sampleEntry(_ lookup: Lookup?, sample: SampleChannel) -> DNSLogEntry? {
        guard let lookup, case let .dnsLog(entries) = sample.answer(.dnsLog(DNSLogQuery(limit: 100_000))) else { return nil }
        let when = CommandLineTool.timestamp(lookup.date, timeZone: ToolHarness.utc)
        return entries.first { CommandLineTool.timestamp($0.date, timeZone: ToolHarness.utc) == when && $0.name == lookup.name && $0.type == lookup.type }
    }

    struct Servers: Decodable {
        struct Server: Decodable {
            var position: Int?
            var name: String
            var title: String
            var transport: String
            var address: String
            var catalogID: String?
            var signsInAs: String?
        }

        struct Entry: Decodable {
            var id: String
            var name: String
            var transports: [String]
            var inUse: Bool
        }

        var servers: [Server]
        var whenUnreachable: String
        var catalog: [Entry]?
    }

    @Test("dns servers: the servers in use and the well-known ones; none of a password; and without the catalog")
    func servers() async throws {
        let sample = Support.sample()
        let text = await ToolHarness.run("dns servers", sample: sample)
        #expect(text.output.hasPrefix("Servers GuardDog uses\nChoice  Server "))
        #expect(text.output.contains("First   Quad9 · HTTPS     Quad9 Foundation · Switzerland"))
        #expect(text.output.contains("Well-known servers (“guarddog dns use <id>” chooses one)"))
        #expect(text.output.contains("quad9 (in use)"))
        #expect(text.output.contains("digitalcourage"))
        let list = try await ToolHarness.run("dns servers --json", sample: sample).decoded(Servers.self)
        #expect(list.servers.map(\.position) == [1, 2] && list.servers[0].catalogID == "quad9")
        let catalog = try #require(list.catalog)
        #expect(catalog.count > 10 && catalog.filter(\.inUse).map(\.id) == ["quad9", "cloudflare"])
        #expect(catalog.first { $0.id == "digitalcourage" }?.transports == ["tls"])

        sample.change {
            $0.dns.servers = [DNSServer(name: "Home", transport: .https, url: URL(string: "https://dns.example.net/dns-query"), username: "me",
                                        password: "secret")]
        }
        let own = await ToolHarness.run("dns servers --json", sample: sample)
        #expect(!own.output.contains("secret"))
        #expect(try own.decoded(Servers.self).servers.first?.signsInAs == "me")
        #expect(await ToolHarness.run("dns servers", sample: sample).output.contains("Home · HTTPS  Your own"))

        let bare = await Support.run("dns servers", sample: Support.sample(), resources: nil)
        #expect(bare.output.contains("The list of well-known DNS servers isn’t beside this guarddog"))
        #expect(try await Support.run("dns servers --json", sample: Support.sample(), resources: nil).decoded(Servers.self).catalog == nil)
    }

    @Test("dns use: well-known servers by ID or name, a way to reach them, servers of one's own, the network's; and wrongly")
    func use() async throws {
        let sample = Support.sample()
        let quad9 = await ToolHarness.run("dns use quad9", sample: sample)
        #expect(quad9.output == "GuardDog now sends DNS lookups to Quad9 · HTTPS.\n")
        #expect(sample.settings.dns.servers.map(\.title) == ["Quad9 · HTTPS"])
        let again = await ToolHarness.run("dns use Quad9 --json", sample: sample)
        #expect((try again.json() as? [String: Any])?["changed"] as? Bool == false)

        let tls = await ToolHarness.run("dns use quad9 cloudflare --protocol tls", sample: sample)
        #expect(tls.output == "GuardDog now sends DNS lookups to Quad9 · TLS, then Cloudflare 1.1.1.1 · TLS.\n")
        #expect(sample.settings.dns.servers.map(\.catalogID) == ["quad9", "cloudflare"])

        let dryRun = await ToolHarness.run("dns use system --dry-run", sample: sample)
        #expect(dryRun.output == "Would send DNS lookups to the network’s own DNS servers. Nothing changed: this was a dry run.\n")
        #expect(sample.settings.dns.servers.count == 2)
        let system = await ToolHarness.run("dns use system", sample: sample)
        #expect(system.output == "GuardDog now sends DNS lookups to the network’s own DNS servers.\n")
        #expect(sample.settings.dns.servers.isEmpty)

        let own = await ToolHarness.run("dns use https://dns.example.net/dns-query --name Home tls://dns.example.org:8853", sample: sample)
        #expect(own.status == 2 && own.error.contains("--name, --address and --pin are for one server of your own"))
        let home = await ToolHarness.run("dns use https://dns.example.net/dns-query --name Home --address 192.0.2.53", sample: sample)
        #expect(home.status == 0)
        let homeServer = try #require(sample.settings.dns.servers.first)
        #expect(homeServer.name == "Home" && homeServer.transport == .https && homeServer.addresses == ["192.0.2.53"] && homeServer.catalogID == nil)
        _ = await ToolHarness.run("dns use tls://dns.example.org:8853 192.0.2.53", sample: sample)
        let pair = sample.settings.dns.servers
        #expect(pair.map(\.transport) == [.tls, .plain])
        #expect(pair[0].host == "dns.example.org" && pair[0].port == 8853 && pair[1].addresses == ["192.0.2.53"])

        let unknown = await ToolHarness.run("dns use nosuch", sample: sample)
        #expect(unknown.status == 1 && unknown.error.contains("There’s no well-known DNS server “nosuch”."))
        let way = await ToolHarness.run("dns use digitalcourage --protocol https", sample: sample)
        #expect(way.status == 1 && way.error.contains("Digitalcourage can’t be reached with DNS over HTTPS: it offers DNS over TLS."))
        let three = await ToolHarness.run("dns use quad9 cloudflare adguard-default", sample: sample)
        #expect(three.status == 2 && three.error.contains("at most two"))
        let mixed = await ToolHarness.run("dns use system quad9", sample: sample)
        #expect(mixed.status == 2)
        let twice = await ToolHarness.run("dns use quad9 quad9", sample: sample)
        #expect(twice.status == 2 && twice.error.contains("is given twice"))
        let pin = await ToolHarness.run("dns use https://dns.example.net/dns-query --pin abc", sample: sample)
        #expect(pin.status == 2 && pin.error.contains("isn’t a key pin"))
        let noCatalog = await Support.run("dns use quad9", sample: sample, resources: nil)
        #expect(noCatalog.status == 1 && noCatalog.error.contains("isn’t beside this guarddog"))
    }

    @Test("dns use asks before a server's saved password goes; with the proxy off it says so")
    func useReplacingPassword() async throws {
        let sample = Support.sample()
        sample.change {
            $0.dns.isOn = false
            $0.dns.servers = [DNSServer(name: "Home", transport: .https, url: URL(string: "https://dns.example.net/dns-query"), username: "me",
                                        password: "secret")]
        }
        let asked = await ToolHarness.run("dns use quad9", sample: sample)
        #expect(asked.status == 2 && asked.error.contains("Replace Home · HTTPS? The password GuardDog keeps for it goes too. Nothing changed"))
        #expect(sample.settings.dns.servers.first?.name == "Home")
        let kept = await ToolHarness.run("dns use https://dns.example.net/dns-query quad9", sample: sample)
        #expect(kept.status == 0)
        #expect(kept.output.contains("GuardDog’s DNS proxy is off: “guarddog dns on” turns it on."))
        #expect(sample.settings.dns.servers.first?.hasPassword == true)
        let replaced = await ToolHarness.run("dns use quad9 --yes", sample: sample)
        #expect(replaced.status == 0 && sample.settings.dns.servers.map(\.title) == ["Quad9 · HTTPS"])
    }

    @Test("dns on and off: turned, already so, a dry run, and on in GuardDog while macOS has it off")
    func onOff() async throws {
        let sample = Support.sample()
        let already = await ToolHarness.run("dns on", sample: sample)
        #expect(already.output == "GuardDog’s DNS proxy is already on.\n")
        let dryRun = await ToolHarness.run("dns off --dry-run", sample: sample)
        #expect(dryRun.output == "Would turn GuardDog’s DNS proxy off. Nothing changed: this was a dry run.\n" && sample.settings.dns.isOn)
        let off = await ToolHarness.run("dns off", sample: sample)
        #expect(off.output == "GuardDog’s DNS proxy is off: apps’ lookups go to the network’s own DNS servers, unencrypted.\n")
        #expect(!sample.settings.dns.isOn)
        let offAgain = await ToolHarness.run("dns off --json", sample: sample)
        #expect((try offAgain.json() as? [String: Any])?["changed"] as? Bool == false)
        let on = await ToolHarness.run("dns on --json", sample: sample)
        let state = try #require(try on.json() as? [String: Any])
        #expect(state["isOn"] as? Bool == true && state["isRunning"] as? Bool == true && state["changed"] as? Bool == true)
        #expect(sample.settings.dns.isOn)

        let elsewhere = Support.sample()
        let alreadyElsewhere = await ToolHarness.run("dns on", channel: ToolMonitorProxyOffChannel(elsewhere))
        #expect(alreadyElsewhere.status == 1 && alreadyElsewhere.error.contains("GuardDog’s settings have the DNS proxy on, but macOS has it turned off"))
        elsewhere.change { $0.dns.isOn = false }
        let turned = await ToolHarness.run("dns on", channel: ToolMonitorProxyOffChannel(elsewhere))
        #expect(turned.status == 1 && turned.error.contains("GuardDog’s settings now have the DNS proxy on")
                && turned.error.contains("click Turn On Again"))
        #expect(elsewhere.settings.dns.isOn)
    }

    struct TestResult: Decodable {
        struct Server: Decodable {
            var title: String
        }

        var server: Server
        var name: String
        var succeeded: Bool
        var addresses: [String]
        var noSuchName: Bool
        var text: String
    }

    @Test("dns test: each server in use, one by place or ID, a made-up or given name; a failure exits 1")
    func test() async throws {
        let sample = Support.sample()
        let both = await ToolHarness.run("dns test", sample: sample)
        #expect(both.output == "Quad9 · HTTPS: Answered in 24 ms: example.com is 93.184.215.14.\n"
                + "Cloudflare · TLS: Answered in 24 ms: example.com is 93.184.215.14.\n")
        let madeUp = try await ToolHarness.run("dns test quad9 --made-up --json", sample: sample).decoded([TestResult].self)
        #expect(madeUp.count == 1 && madeUp[0].succeeded && madeUp[0].noSuchName && madeUp[0].name.hasSuffix(".example.com"))
        #expect(madeUp[0].text.contains("as expected of a made-up name"))
        let second = await ToolHarness.run("dns test 2 --name www.pugglesoft.com", sample: sample)
        #expect(second.output == "Cloudflare · TLS: Answered in 24 ms: www.pugglesoft.com is 198.51.100.40.\n")
        #expect(sample.requests.contains { if case .testDNSName(_, name: "www.pugglesoft.com") = $0 { true } else { false } })

        let failing = await ToolHarness.run("dns test https://dns.example.net/dns-query", sample: sample)
        #expect(failing.status == 1)
        #expect(failing.output == "dns.example.net · HTTPS: A server with that name couldn’t be found.\n")
        #expect(failing.error.contains("dns.example.net · HTTPS didn’t answer as it should."))
        let third = await ToolHarness.run("dns test 3", sample: sample)
        #expect(third.status == 1 && third.error.contains("GuardDog uses 2 DNS servers: give 1 or 2."))
        let badName = await ToolHarness.run("dns test --name \"not a name\"", sample: sample)
        #expect(badName.status == 2 && badName.error.contains("isn’t a name that can be looked up"))
        let both2 = await ToolHarness.run("dns test --name example.org --made-up", sample: sample)
        #expect(both2.status == 2)
        sample.change { $0.dns.servers = [] }
        let none = await ToolHarness.run("dns test", sample: sample)
        #expect(none.status == 1 && none.error.contains("No DNS servers are chosen"))
    }

    struct Exception: Decodable {
        struct Profile: Decodable {
            var id: UUID
            var name: String
        }

        var id: UUID
        var domain: String
        var server: String?
        var sendsTo: String
        var profile: Profile?
    }

    @Test("dns exceptions: listed, added, changed, already there, removed after asking; and given wrongly")
    func exceptions() async throws {
        let sample = Support.sample()
        let text = await ToolHarness.run("dns exceptions", sample: sample)
        #expect(text.output.hasPrefix("ID        Domain                Lookups go to  Applies in"))
        #expect(text.output.contains("hotspot.example.net   Network’s DNS  Public Wi-Fi"))
        let list = try await ToolHarness.run("dns exceptions --json", sample: sample).decoded([Exception].self)
        #expect(list.map(\.domain) == ["fritz.box", "intranet.example.com", "hotspot.example.net"])
        #expect(list[1].server == "192.168.1.53" && list[2].profile?.id == SampleTraffic.publicWiFiID && list[0].sendsTo == "Network’s DNS")

        let added = await ToolHarness.run("dns exceptions add Corp.Example.com. --server 192.168.1.54", sample: sample)
        #expect(added.output == "Added an exception for corp.example.com in every profile: its lookups, and those of the names under it, go to "
                + "192.168.1.54, unencrypted.\n")
        #expect(sample.settings.dns.exceptions.last?.domain == "corp.example.com")
        let already = await ToolHarness.run("dns exceptions add fritz.box", sample: sample)
        #expect(already.output == "There’s already an exception for fritz.box in every profile: its lookups go to the network’s own DNS servers.\n")
        let dryRun = await ToolHarness.run("dns exceptions add fritz.box --server 192.168.1.1 --dry-run", sample: sample)
        #expect(dryRun.output.hasPrefix("Would change the exception for fritz.box in every profile: its lookups go to 192.168.1.1."))
        let changed = await ToolHarness.run("dns exceptions add fritz.box --server 192.168.1.1", sample: sample)
        #expect(changed.output == "Changed the exception for fritz.box in every profile: its lookups now go to 192.168.1.1.\n")
        #expect(sample.settings.dns.exceptions.filter { $0.normalizedDomain == "fritz.box" }.map(\.server) == ["192.168.1.1"])
        let inProfile = await ToolHarness.run("dns exceptions add fritz.box --profile presenting --json", sample: sample)
        #expect((try inProfile.json() as? [String: Any])?["changed"] as? Bool == true)
        #expect(sample.settings.dns.exceptions.filter { $0.normalizedDomain == "fritz.box" }.count == 2)

        let badDomain = await ToolHarness.run("dns exceptions add \"not a domain\"", sample: sample)
        #expect(badDomain.status == 2 && badDomain.error.contains("Give a domain, such as fritz.box"))
        let badServer = await ToolHarness.run("dns exceptions add corp.example.com --server nope", sample: sample)
        #expect(badServer.status == 2 && badServer.error.contains("Give the DNS server by its IP address"))
        let noProfile = await ToolHarness.run("dns exceptions add corp.example.com --profile Nowhere", sample: sample)
        #expect(noProfile.status == 1 && noProfile.error.contains("There’s no profile “Nowhere”."))

        let ambiguous = await ToolHarness.run("dns exceptions remove fritz.box --yes", sample: sample)
        #expect(ambiguous.status == 1 && ambiguous.error.contains("More than one DNS exception is for fritz.box: name it by its ID"))
        let unasked = await ToolHarness.run("dns exceptions remove corp.example.com", sample: sample)
        #expect(unasked.status == 2 && unasked.error.contains("Delete the exception for corp.example.com? Nothing changed"))
        let removeDryRun = await ToolHarness.run("dns exceptions remove intranet.example.com --dry-run", sample: sample)
        #expect(removeDryRun.output == "Would delete the exception for intranet.example.com. Nothing changed: this was a dry run.\n")
        let removed = await ToolHarness.run("dns exceptions delete intranet.example.com corp.example.com --yes", sample: sample)
        #expect(removed.output == "Deleted 2 DNS exceptions: their lookups go to the servers GuardDog uses again.\n")
        #expect(!sample.settings.dns.exceptions.contains { ["intranet.example.com", "corp.example.com"].contains($0.normalizedDomain) })
        let byID = await ToolHarness.run("dns exceptions remove \(SampleTraffic.hotspotExceptionID.uuidString) --yes", sample: sample)
        #expect(byID.output == "Deleted the exception for hotspot.example.net: its lookups go to the servers GuardDog uses again.\n")
        #expect(!sample.settings.dns.exceptions.contains { $0.id == SampleTraffic.hotspotExceptionID })
        let missing = await ToolHarness.run("dns exceptions remove nothing.example --yes", sample: sample)
        #expect(missing.status == 1 && missing.error.contains("There’s no DNS exception “nothing.example”."))

        sample.change { $0.dns.exceptions = [] }
        let empty = await ToolHarness.run("dns exceptions", sample: sample)
        #expect(empty.output.hasPrefix("No exceptions: every lookup goes to the servers GuardDog uses."))
    }

    @Test("dns blocking and dns fallback: shown, switched, already so, and dry runs")
    func blockingAndFallback() async throws {
        let sample = Support.sample()
        #expect(await ToolHarness.run("dns blocking", sample: sample).output == "On: names on a blocklist are answered “no such domain”.\n")
        #expect(await ToolHarness.run("dns blocking on", sample: sample).output == "Blocking is already on.\n")
        let dryRun = await ToolHarness.run("dns blocking off --dry-run", sample: sample)
        #expect(dryRun.output == "Would look names on a blocklist up as any other. Nothing changed: this was a dry run.\n")
        #expect(sample.settings.dns.blocksListedNames)
        let off = await ToolHarness.run("dns blocking off --json", sample: sample)
        #expect((try off.json() as? [String: Any])?["blocksListedNames"] as? Bool == false)
        #expect(!sample.settings.dns.blocksListedNames)
        #expect(await ToolHarness.run("dns blocking ON", sample: sample).output
                == "Blocking is on: names on a blocklist are answered “no such domain”.\n")

        #expect(await ToolHarness.run("dns fallback", sample: sample).output
                == "When the servers don’t answer: the network’s own DNS servers are asked, unencrypted.\n")
        let fail = await ToolHarness.run("dns fallback fail", sample: sample)
        #expect(fail.output == "When the servers don’t answer, names aren’t looked up, so nothing goes unencrypted.\n")
        #expect(sample.settings.dns.whenUnreachable == .fail)
        #expect(await ToolHarness.run("dns fallback fail", sample: sample).output.hasPrefix("That’s already so"))
        let back = await ToolHarness.run("dns fallback network --dry-run --json", sample: sample)
        let wouldChange = try #require(try back.json() as? [String: Any])
        #expect(wouldChange["dryRun"] as? Bool == true)
        #expect((wouldChange["wouldChange"] as? [String: Any])?["whenUnreachable"] as? String == "networkServers")
        #expect(await ToolHarness.run("dns fallback sometimes", sample: sample).status == 2)
    }

    @Test("dns encryption: each profile, one profile, switched off and on, and given wrongly")
    func encryption() async throws {
        let sample = Support.sample()
        let list = await ToolHarness.run("dns encryption", sample: sample)
        #expect(list.output == "Profile       Lookups\nPresenting    Encrypted\nPublic Wi-Fi  Encrypted\n")
        let off = await ToolHarness.run("dns encryption \"public wi-fi\" off", sample: sample)
        #expect(off.output == "While “Public Wi-Fi” is on, lookups now go to the network’s own DNS servers, unencrypted.\n")
        #expect(sample.settings.dns.unencryptedProfiles == [SampleTraffic.publicWiFiID])
        let one = await ToolHarness.run("dns encryption \"Public Wi-Fi\" --json", sample: sample)
        #expect((try one.json() as? [String: Any])?["encrypted"] as? Bool == false)
        #expect(await ToolHarness.run("dns encryption \"Public Wi-Fi\" off", sample: sample).output.hasPrefix("Lookups are already unencrypted"))
        let dryRun = await ToolHarness.run("dns encryption \"Public Wi-Fi\" on --dry-run", sample: sample)
        #expect(dryRun.output == "Would encrypt lookups while “Public Wi-Fi” is on. Nothing changed: this was a dry run.\n")
        _ = await ToolHarness.run("dns encryption \"Public Wi-Fi\" on", sample: sample)
        #expect(sample.settings.dns.unencryptedProfiles.isEmpty)

        let bare = await ToolHarness.run("dns encryption on", sample: sample)
        #expect(bare.status == 2 && bare.error.contains("Name the profile: guarddog dns encryption <profile> on."))
        let nowhere = await ToolHarness.run("dns encryption Nowhere off", sample: sample)
        #expect(nowhere.status == 1)
        sample.change { $0.dns.servers = [] }
        let noServers = await ToolHarness.run("dns encryption Presenting off", sample: sample)
        #expect(noServers.status == 1 && noServers.error.contains("No DNS servers are chosen"))
    }

    @Test("every dns command is in the help under DNS, and dns alone is dns status")
    func help() async throws {
        let help = await ToolHarness.run("help dns", sample: Support.sample())
        for command in ["dns [status]", "dns log", "dns servers", "dns use", "dns on", "dns off", "dns test", "dns exceptions",
                        "dns blocking", "dns fallback", "dns encryption"] {
            #expect(help.output.contains("  \(command)"), "\(command)")
        }
        let parsed = try ToolParser.parse(["dns"], now: ToolHarness.now, timeZone: ToolHarness.utc)
        #expect(same(parsed.command, ToolCommands.MonitorDNSStatus.self))
        let alias = try ToolParser.parse(["dns", "exceptions", "delete", "fritz.box"], now: ToolHarness.now, timeZone: ToolHarness.utc)
        #expect(same(alias.command, ToolCommands.MonitorDNSExceptionsRemove.self))
    }
}
