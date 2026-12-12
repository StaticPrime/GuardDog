import Foundation
@testable import GuardDogKit

// Running guarddog commands in tests: the console, the preferences and the filter in memory, so a command can be run
// with its arguments, exactly as typed, and what it writes, where, and its exit status checked.

/// The console, in memory: what's written on the output and on standard error, and what's typed.
final class MemoryConsole: ToolConsole, @unchecked Sendable {
    private let lock = NSLock()
    private var outputText = ""
    private var errorText = ""
    private var bytes = Data()
    private var lines: [String]
    private let input: Data
    let outputIsTerminal: Bool
    let inputIsTerminal: Bool
    let errorIsTerminal: Bool
    let columns: Int

    /// `lines`: what's typed at the terminal, a line at a time; `input`: what's piped to standard input.
    init(terminal: Bool = false, lines: [String] = [], input: Data = Data(), columns: Int = 100) {
        outputIsTerminal = terminal
        inputIsTerminal = terminal
        errorIsTerminal = terminal
        self.lines = lines
        self.input = input
        self.columns = columns
    }

    var output: String { lock.withLock { outputText } }
    var error: String { lock.withLock { errorText } }
    var data: Data { lock.withLock { bytes } }

    func write(_ text: String, toError: Bool) {
        lock.withLock {
            if toError { errorText += text } else { outputText += text }
        }
    }

    func write(_ data: Data) {
        lock.withLock { bytes += data }
    }

    func readLine() -> String? {
        lock.withLock { lines.isEmpty ? nil : lines.removeFirst() }
    }

    func readInput() -> Data { input }
}

/// The person's preferences, in memory, with the notifications announced.
final class MemoryPreferences: PreferencesStore, @unchecked Sendable {
    private let lock = NSLock()
    private var values: [String: Data] = [:]
    private var flags: [String: Bool] = [:]
    private var announced: [String] = []

    var announcements: [String] { lock.withLock { announced } }

    func data(forKey key: String) -> Data? { lock.withLock { values[key] } }

    func set(_ data: Data?, forKey key: String) {
        lock.withLock { values[key] = data }
    }

    func bool(forKey key: String) -> Bool? { lock.withLock { flags[key] } }

    func set(_ value: Bool?, forKey key: String) {
        lock.withLock { flags[key] = value }
    }

    func announce(_ notification: String) {
        lock.withLock { announced.append(notification) }
    }
}

/// A filter that answers as it's told: the requests it was sent are kept, in order.
final class ScriptedChannel: FilterChannel, @unchecked Sendable {
    private let lock = NSLock()
    private var sent: [FilterRequest] = []
    private let answer: @Sendable (FilterRequest) -> FilterResponse
    /// Whether an administrator says yes when asked.
    let administratorSaysYes: Bool
    private var asked = 0
    let events: AsyncStream<[FilterEvent]>
    private let sink: AsyncStream<[FilterEvent]>.Continuation

    init(administratorSaysYes: Bool = true, answer: @escaping @Sendable (FilterRequest) -> FilterResponse) {
        self.answer = answer
        self.administratorSaysYes = administratorSaysYes
        (events, sink) = AsyncStream.makeStream(of: [FilterEvent].self)
    }

    var requests: [FilterRequest] { lock.withLock { sent } }
    var administratorAsked: Int { lock.withLock { asked } }

    /// Sends events, as the filter would once subscribed.
    func deliver(_ batch: [FilterEvent]) { sink.yield(batch) }

    /// Ends the events, as when the connection ends.
    func end() { sink.finish() }

    func call(_ request: FilterRequest) async throws -> FilterResponse {
        lock.withLock { sent.append(request) }
        return answer(request)
    }

    func asAdministrator<Result: Sendable>(right: String, prompt: String,
                                           _ body: @Sendable (Data) async throws -> Result) async throws -> Result {
        lock.withLock { asked += 1 }
        guard administratorSaysYes else { throw CommandLineError(.notAllowed, "No administrator’s authorization was given, so nothing changed.") }
        return try await body(Data("administrator".utf8))
    }
}

/// What a command did: its exit status, and what it wrote on the output and on standard error.
struct ToolRun {
    var status: Int32
    var output: String
    var error: String
    /// The bytes written as they are (a capture).
    var data: Data

    /// The output read as JSON.
    func json() throws -> Any {
        try JSONSerialization.jsonObject(with: Data(output.utf8), options: [.fragmentsAllowed])
    }

    /// The output decoded as `type`, dates read as guarddog writes them.
    func decoded<Value: Decodable>(_ type: Value.Type) throws -> Value {
        try ToolJSON.decoder().decode(type, from: Data(output.utf8))
    }
}

enum ToolHarness {
    static let utc = TimeZone(identifier: "UTC")!
    /// 2025-12-06 05:46:40 UTC.
    static let now = Date(timeIntervalSince1970: 1_765_000_000)

    /// Runs guarddog with `line` split as a shell splits it: at spaces, keeping what's in quotes together.
    static func run(_ line: String, channel: any FilterChannel, preferences: (any PreferencesStore)? = nil, console: MemoryConsole = MemoryConsole(),
                    now: Date = now, apps: [ProcessIdentity] = [], interrupts: @escaping @Sendable () -> AsyncStream<Void> = { AsyncStream { _ in } },
                    systemLog: @escaping @Sendable ([String]) throws -> Void = { _ in }, state: URL? = nil) async -> ToolRun {
        await run(words(line), channel: channel, preferences: preferences, console: console, now: now, apps: apps, interrupts: interrupts,
                  systemLog: systemLog, state: state)
    }

    /// Runs guarddog with these arguments, as the person running the tests.
    static func run(_ arguments: [String], channel: any FilterChannel, preferences: (any PreferencesStore)? = nil,
                    console: MemoryConsole = MemoryConsole(), now: Date = now, apps: [ProcessIdentity] = [],
                    interrupts: @escaping @Sendable () -> AsyncStream<Void> = { AsyncStream { _ in } },
                    systemLog: @escaping @Sendable ([String]) throws -> Void = { _ in }, state: URL? = nil) async -> ToolRun {
        let environment = ToolEnvironment(console: console, connect: { channel }, preferences: preferences, now: { now }, timeZone: utc,
                                          userID: getuid(), version: "1.0.0 (3)", resources: resources, variables: [:],
                                          installedApps: { apps }, runSystemLog: systemLog, interrupts: interrupts, stateDirectory: state)
        let status = await GuardDogTool.run(arguments, environment: environment)
        return ToolRun(status: status, output: console.output, error: console.error, data: console.data)
    }

    /// Runs guarddog against the sample filter, at the sample's time.
    static func run(_ line: String, sample: SampleChannel, preferences: (any PreferencesStore)? = nil,
                    console: MemoryConsole = MemoryConsole(), apps: [ProcessIdentity] = [],
                    interrupts: @escaping @Sendable () -> AsyncStream<Void> = { AsyncStream { _ in } }, state: URL? = nil) async -> ToolRun {
        await run(line, channel: sample, preferences: preferences, console: console, now: sample.now, apps: apps, interrupts: interrupts,
                  state: state)
    }

    /// A new, empty folder of the test's own: for files a command reads or writes, and `state`.
    static func folder() -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("guarddog-tests-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    /// A line split as a shell splits it: at spaces, keeping what's in quotes together ("rules add 'My App'").
    static func words(_ line: String) -> [String] {
        var words: [String] = []
        var current = ""
        var quote: Character?
        var started = false
        for character in line {
            if let open = quote {
                if character == open { quote = nil } else { current.append(character) }
            } else if character == "\"" || character == "'" {
                quote = character
                started = true
            } else if character == " " {
                if started || !current.isEmpty { words.append(current) }
                current = ""
                started = false
            } else {
                current.append(character)
            }
        }
        if started || !current.isEmpty { words.append(current) }
        return words
    }

    /// The app's Resources folder in the repository: the blocklist and DNS server catalogs.
    static var resources: URL {
        URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("GuardDog/Resources", isDirectory: true)
    }
}

/// GuardDog's sample filter, reached as guarddog reaches the real one: the sample's rules, settings, profiles, groups,
/// blocklists, networks, alerts, a week of history, backups and DNS lookups, all made up and kept in memory, and
/// answered as the filter answers the command line (Settings ▸ Security's lock, and its asking before any change from
/// guarddog, included). Time stands still at `now` until `run(seconds:)` moves it on; what the sample does meanwhile goes
/// to a subscriber in batches, as the filter sends them.
final class SampleChannel: FilterChannel, @unchecked Sendable {
    private let lock = NSLock()
    private let filter: SampleFilter
    private var time: Date
    private var sent: [FilterRequest] = []
    private var asked = 0
    private var subscribed = false
    /// Requests the sample answers as a filter from before them would: it doesn't know them.
    var refusing: (@Sendable (FilterRequest) -> Bool)?
    /// Whether an administrator says yes when asked.
    let administratorSaysYes: Bool
    /// Who guarddog runs as: the person running the tests, or root (0) for sudo.
    let userID: uid_t
    let events: AsyncStream<[FilterEvent]>
    private let sink: AsyncStream<[FilterEvent]>.Continuation

    /// The sample, started at `now` (a whole second, by default this one) in `mode`, with its own rules or `rules`.
    /// `allowsCommandLine`: Settings ▸ Security lets guarddog make changes without asking, as most tests want, so a
    /// change asks only when the lock covers it; off, every change asks. `userID`: who guarddog runs as.
    init(now: Date = Date(timeIntervalSince1970: Date().timeIntervalSince1970.rounded(.down)), mode: FilterMode = .ask, rules: [Rule]? = nil,
         administratorSaysYes: Bool = true, allowsCommandLine: Bool = true, userID: uid_t = getuid()) {
        time = now
        filter = SampleFilter(mode: mode, presenter: .app, rules: rules, now: now)
        filter.start(now: now)
        var settings = filter.core.currentSettings
        settings.security.allowsCommandLine = allowsCommandLine
        filter.core.setSettings(settings)
        _ = filter.drained(now: now)
        self.administratorSaysYes = administratorSaysYes
        self.userID = userID
        (events, sink) = AsyncStream.makeStream(of: [FilterEvent].self)
    }

    /// The sample's time.
    var now: Date { lock.withLock { time } }
    /// The requests guarddog sent, in order (not those a test sent with `answer(_:)`).
    var requests: [FilterRequest] { lock.withLock { sent } }
    var administratorAsked: Int { lock.withLock { asked } }

    /// Settings ▸ Security's "Let the guarddog command make changes without asking", as the sample has it: on unless the
    /// sample was made without it, or a test turns it off.
    var allowsCommandLine: Bool {
        get { settings.security.allowsCommandLine }
        set { change { $0.security.allowsCommandLine = newValue } }
    }

    /// Asks the sample straight, as a test sets something up or looks at what a command did: as root, from the app, so
    /// nothing is counted and a locked change goes through.
    @discardableResult
    func answer(_ request: FilterRequest) -> FilterResponse {
        lock.withLock {
            let response = filter.answer(request, userID: 0, now: time)
            forward(filter.drained(now: time) + filter.takeFollowUp())
            return response
        }
    }

    /// Ends an administrator's say-so, as a new guarddog's connection starts without one.
    func relock() {
        lock.withLock { _ = filter.answer(.lock, userID: 0, now: time) }
    }

    var rules: [Rule] { lock.withLock { filter.core.currentRules } }
    var settings: FilterSettings { lock.withLock { filter.core.currentSettings } }
    var library: RuleLibrary { lock.withLock { filter.core.currentLibrary } }
    var alerts: [PendingAlert] { lock.withLock { filter.core.currentAlerts } }

    /// Changes the sample's settings straight (as `answer(.setSettings(…))`).
    func change(_ body: (inout FilterSettings) -> Void) {
        var settings = settings
        body(&settings)
        answer(.setSettings(settings))
    }

    /// Moves the sample on by `seconds`, a second at a time: what it does goes to a subscriber, a batch a second.
    func run(seconds: Int) {
        lock.withLock {
            for _ in 0..<seconds {
                time = time.addingTimeInterval(1)
                forward(filter.tick(now: time))
            }
        }
    }

    /// Ends the events, as when the connection to the filter ends.
    func end() { sink.finish() }

    func call(_ request: FilterRequest) async throws -> FilterResponse {
        lock.withLock {
            sent.append(request)
            if case let .subscribe(on) = request {
                subscribed = on
                return .ok
            }
            if refusing?(request) == true { return .failure("The filter couldn’t read the request.") }
            let response = filter.answer(request, userID: userID, role: .commandLine, now: time)
            forward(filter.drained(now: time) + filter.takeFollowUp())
            return response
        }
    }

    func asAdministrator<Result: Sendable>(right: String, prompt: String,
                                           _ body: @Sendable (Data) async throws -> Result) async throws -> Result {
        lock.withLock { asked += 1 }
        guard administratorSaysYes else { throw CommandLineError(.notAllowed, "No administrator’s authorization was given, so nothing changed.") }
        return try await body(Data("administrator".utf8))
    }

    /// Sends a batch to the subscriber, if there is one. Called with the lock held.
    private func forward(_ batch: [FilterEvent]) {
        if subscribed, !batch.isEmpty { sink.yield(batch) }
    }
}

/// Whether two commands are the same one.
func same(_ a: any ToolCommand.Type, _ b: any ToolCommand.Type) -> Bool {
    ObjectIdentifier(a) == ObjectIdentifier(b)
}
