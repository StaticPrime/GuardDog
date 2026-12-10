import Foundation

// What a guarddog command runs with: the network filter, the person's preferences, the console, and the time. The
// command-line tool gives the real ones (CommandLine/ in the Xcode project); tests give the sample filter and memory.

/// The way to GuardDog's network filter: over XPC from the command-line tool, or straight to the sample filter in tests.
public protocol FilterChannel: AnyObject, Sendable {
    /// Sends a request and returns the filter's answer as it is: `.locked` and `.failure` included.
    func call(_ request: FilterRequest) async throws -> FilterResponse
    /// What the filter sends once subscribed (`.subscribe(true)`), batch by batch; it ends when the connection does.
    var events: AsyncStream<[FilterEvent]> { get }
    /// Asks for an administrator's authorization for `right` (macOS's dialog, for the real channel), and runs `body` with
    /// it in the form the filter checks. Throws `CommandLineError(.notAllowed, …)` when none is given.
    func asAdministrator<Result: Sendable>(right: String, prompt: String,
                                           _ body: @Sendable (Data) async throws -> Result) async throws -> Result
}

/// The person's own preferences, kept where GuardDog's app and its helper read them (their app group's defaults).
public protocol PreferencesStore: AnyObject, Sendable {
    func data(forKey key: String) -> Data?
    func set(_ data: Data?, forKey key: String)
    /// A true-or-false preference kept as one (not as JSON); nil when it was never set.
    func bool(forKey key: String) -> Bool?
    func set(_ value: Bool?, forKey key: String)
    /// Tells GuardDog's app and helper that preferences changed, so they read them again: posts the distributed
    /// notification with this name.
    func announce(_ notification: String)
}

/// The filter, as commands ask it things: each answer checked, and a change that needs an administrator (one Settings ▸
/// Security locks, or any change while the `guarddog` command asks before it changes anything) asked of one, then sent
/// again.
public final class FilterConnection: @unchecked Sendable {
    public let channel: any FilterChannel
    private let lock = NSLock()
    /// Whether an administrator unlocked this connection: the filter lets its changes through for a while after.
    private var unlocked = false

    public init(channel: any FilterChannel) {
        self.channel = channel
    }

    /// What the filter sends once subscribed.
    public var events: AsyncStream<[FilterEvent]> { channel.events }

    /// Sends a request and returns the answer. A change the filter says needs an administrator is asked of one (once),
    /// and sent again; the filter's own failures are thrown.
    public func send(_ request: FilterRequest) async throws -> FilterResponse {
        let response = try await channel.call(request)
        guard case let .locked(prompt) = response else { return try checked(response) }
        let channel = channel
        let retried = try await channel.asAdministrator(right: AdminLock.right, prompt: prompt) { authorization in
            try await Self.unlock(channel, with: authorization)
            return try await channel.call(request)
        }
        lock.withLock { unlocked = true }
        if case .locked = retried { throw CommandLineError(.notAllowed, "The change still needs an administrator, so nothing changed.") }
        return try checked(retried)
    }

    /// Has an administrator unlock this connection, as a change the filter says needs one does: asked with macOS's
    /// dialog, unless one already said yes during this command. For what guarddog changes itself rather than through
    /// the filter (the person's own preferences), while Settings ▸ Security has the command ask before every change.
    public func unlock(prompt: String) async throws {
        guard !lock.withLock({ unlocked }) else { return }
        let channel = channel
        try await channel.asAdministrator(right: AdminLock.right, prompt: prompt) { authorization in
            try await Self.unlock(channel, with: authorization)
        }
        lock.withLock { unlocked = true }
    }

    /// Hands the filter an administrator's authorization, which it checks.
    private static func unlock(_ channel: any FilterChannel, with authorization: Data) async throws {
        switch try await channel.call(.unlock(authorization)) {
        case .access: break
        case let .failure(message): throw CommandLineError(.notAllowed, message)
        default: throw CommandLineError.unexpectedAnswer
        }
    }

    /// Sends a request whose answer is `ok`.
    public func perform(_ request: FilterRequest) async throws {
        guard case .ok = try await send(request) else { throw CommandLineError.unexpectedAnswer }
    }

    /// Sends a request and takes what it's asked for out of the answer: `try await filter.ask(.alerts) { if case let
    /// .alerts(alerts) = $0 { alerts } else { nil } }`.
    public func ask<Value>(_ request: FilterRequest, _ value: (FilterResponse) -> Value?) async throws -> Value {
        guard let found = value(try await send(request)) else { throw CommandLineError.unexpectedAnswer }
        return found
    }

    public func status() async throws -> FilterStatus {
        try await ask(.status) { if case let .status(status) = $0 { status } else { nil } }
    }

    public func settings() async throws -> FilterSettings {
        try await ask(.settings) { if case let .settings(settings) = $0 { settings } else { nil } }
    }

    public func library() async throws -> RuleLibrary {
        try await ask(.library) { if case let .library(library) = $0 { library } else { nil } }
    }

    public func rules() async throws -> [Rule] {
        try await ask(.rules) { if case let .rules(rules) = $0 { rules } else { nil } }
    }

    public func alerts() async throws -> [PendingAlert] {
        try await ask(.alerts) { if case let .alerts(alerts) = $0 { alerts } else { nil } }
    }

    /// Asks for an administrator's authorization for `right`, and runs `body` with it.
    public func asAdministrator<Result: Sendable>(right: String, prompt: String,
                                                  _ body: @Sendable (Data) async throws -> Result) async throws -> Result {
        try await channel.asAdministrator(right: right, prompt: prompt, body)
    }

    /// Turns the filter's failures into errors.
    private func checked(_ response: FilterResponse) throws -> FilterResponse {
        if case let .failure(message) = response { throw CommandLineError(.failure, message) }
        return response
    }
}

/// Everything outside a command that it may use: the real ones from the command-line tool, made-up ones in tests.
public struct ToolEnvironment: Sendable {
    public var console: any ToolConsole
    /// Connects to the filter and says hello; throws when it can't be reached.
    public var connect: @Sendable () async throws -> any FilterChannel
    /// Where the person's preferences are kept; nil when they can't be reached.
    public var preferences: (any PreferencesStore)?
    public var now: @Sendable () -> Date
    public var timeZone: TimeZone
    /// Who runs the command.
    public var userID: UInt32
    /// The tool's version: "1.0.0 (3)".
    public var version: String
    /// GuardDog.app's Resources folder, with its blocklist and DNS server catalogs; nil when the tool isn't inside it.
    public var resources: URL?
    /// The environment variables (NO_COLOR, TERM).
    public var variables: [String: String]
    /// The apps in /Applications and /System/Applications, as `InstalledApps.scan()` finds them.
    public var installedApps: @Sendable () -> [ProcessIdentity]
    /// Becomes macOS's log tool with these arguments (`guarddog syslog`); returns only by throwing.
    public var runSystemLog: @Sendable ([String]) throws -> Void
    /// Ctrl-C, each time it's pressed, for the commands that follow along until it is.
    public var interrupts: @Sendable () -> AsyncStream<Void>
    /// A folder of the person's own for what one run leaves for the next (the alerts `guarddog alerts` numbered); nil
    /// when there's none.
    public var stateDirectory: URL?

    public init(console: any ToolConsole, connect: @escaping @Sendable () async throws -> any FilterChannel,
                preferences: (any PreferencesStore)? = nil, now: @escaping @Sendable () -> Date = { Date() }, timeZone: TimeZone = .current,
                userID: UInt32 = getuid(), version: String = "", resources: URL? = nil, variables: [String: String] = [:],
                installedApps: @escaping @Sendable () -> [ProcessIdentity] = { InstalledApps.scan() },
                runSystemLog: @escaping @Sendable ([String]) throws -> Void = { _ in },
                interrupts: @escaping @Sendable () -> AsyncStream<Void> = { AsyncStream { _ in } }, stateDirectory: URL? = nil) {
        self.console = console
        self.connect = connect
        self.preferences = preferences
        self.now = now
        self.timeZone = timeZone
        self.userID = userID
        self.version = version
        self.resources = resources
        self.variables = variables
        self.installedApps = installedApps
        self.runSystemLog = runSystemLog
        self.interrupts = interrupts
        self.stateDirectory = stateDirectory
    }
}

/// What a command runs with.
public final class CommandContext: @unchecked Sendable {
    public let environment: ToolEnvironment
    public let options: GlobalOptions
    public let output: CommandOutput
    private let lock = NSLock()
    private var connection: FilterConnection?

    public init(environment: ToolEnvironment, options: GlobalOptions) {
        self.environment = environment
        self.options = options
        output = CommandOutput(console: environment.console, isJSON: options.json,
                               style: options.json ? TextStyle(isOn: false) : TextStyle(console: environment.console, variables: environment.variables))
    }

    public var now: Date { environment.now() }
    public var timeZone: TimeZone { environment.timeZone }
    /// --dry-run was given: say what would change, and change nothing.
    public var isDryRun: Bool { options.dryRun }

    /// The filter, connected the first time it's asked for.
    public func filter() async throws -> FilterConnection {
        if let connection = lock.withLock({ connection }) { return connection }
        let made = FilterConnection(channel: try await environment.connect())
        lock.withLock { connection = made }
        return made
    }

    /// The person's preferences, or why they can't be reached.
    public func preferences() throws -> any PreferencesStore {
        guard let store = environment.preferences else {
            throw CommandLineError(.failure, "GuardDog’s preferences can’t be reached from this guarddog: run the one inside GuardDog.app.")
        }
        return store
    }

    /// Asks before deleting or replacing something: --yes goes ahead; on a terminal, the person answers; otherwise the
    /// command stops, saying to add --yes. `question`: "Delete 3 rules?".
    public func confirm(_ question: String) throws {
        if options.yes { return }
        let console = environment.console
        guard console.inputIsTerminal, !options.json else {
            throw CommandLineError(.misuse, "\(question) Nothing changed: run the command again with --yes to go ahead without being asked.")
        }
        console.write("\(question) [y/N] ", toError: true)
        let answer = console.readLine()?.trimmingCharacters(in: .whitespaces).lowercased() ?? ""
        guard answer == "y" || answer == "yes" else { throw CommandLineError(.failure, "Nothing changed.") }
    }

    /// Reads a file named on the command line ("-": standard input).
    public func read(_ path: String) throws -> Data {
        if path == "-" { return environment.console.readInput() }
        do {
            return try Data(contentsOf: URL(fileURLWithPath: path))
        } catch {
            throw CommandLineError(.failure, "\(path) can’t be read: \(error.localizedDescription)")
        }
    }

    /// Writes a file named on the command line ("-": the output): the rules and backups it holds are for its owner
    /// alone (`OwnerOnlyFile`), who is, under sudo, the person who ran sudo.
    public func write(_ data: Data, to path: String) throws {
        if path == "-" {
            output.data(data)
            return
        }
        do {
            try OwnerOnlyFile.write(data, to: URL(fileURLWithPath: path),
                                    owner: OwnerOnlyFile.Owner.sudoer(userID: environment.userID, variables: environment.variables))
        } catch {
            throw CommandLineError(.failure, "\(path) can’t be written: \(error.localizedDescription)")
        }
    }
}

/// Finding what a person named on the command line: a rule, a profile, a group, a blocklist, an app.
public enum ToolLookup {
    /// The first eight characters of an identifier, as lists show it: "3f2a91c0".
    public static func shortID(_ id: UUID) -> String {
        String(id.uuidString.lowercased().prefix(8))
    }

    /// The item a person named: by its identifier (whole, or its first four characters or more, as lists show it), else
    /// by its name (exactly, else apart from capitals and accents). `kind` names what it is ("profile") for the error
    /// when there's none, or more than one.
    public static func find<Item>(_ text: String, in items: [Item], kind: String, id: (Item) -> UUID, name: (Item) -> String?) throws -> Item {
        let typed = text.trimmingCharacters(in: .whitespaces)
        let lowered = typed.lowercased()
        if let exact = items.first(where: { id($0).uuidString.lowercased() == lowered }) { return exact }
        // Spelled exactly as typed, then apart from capitals and accents: either way, one, or it's said which there are.
        let exact = items.filter { name($0) == typed }
        let named = exact.isEmpty
            ? items.filter { name($0)?.compare(typed, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame } : exact
        if named.count == 1 { return named[0] }
        if named.count > 1 {
            let ids = named.map { shortID(id($0)) }
            throw CommandLineError(.failure, "More than one \(kind) is named “\(typed)”: name it by its ID (\(CommandLineTool.list(ids))).")
        }
        if lowered.count >= 4, lowered.allSatisfy({ $0.isHexDigit || $0 == "-" }) {
            let prefixed = items.filter { id($0).uuidString.lowercased().hasPrefix(lowered) }
            if prefixed.count == 1 { return prefixed[0] }
            if prefixed.count > 1 {
                throw CommandLineError(.failure, "More than one \(kind) has an ID starting “\(typed)”: give more of it.")
            }
        }
        let names = items.compactMap(name).filter { !$0.isEmpty }
        guard !names.isEmpty, names.count <= 12 else {
            throw CommandLineError(.failure, "There’s no \(kind) “\(typed)”.")
        }
        throw CommandLineError(.failure, "There’s no \(kind) “\(typed)”. There’s \(CommandLineTool.list(names.map { "“\($0)”" })).")
    }

    /// Whether an app is the one a person typed: its name, its bundle identifier, its path (or its app's), or its
    /// program's name, apart from capitals.
    public static func app(_ identity: ProcessIdentity, matches text: String) -> Bool {
        let typed = text.trimmingCharacters(in: .whitespaces)
        guard !typed.isEmpty else { return false }
        let candidates = [identity.displayName, identity.bundleID, identity.signingID, identity.path, identity.appPath, identity.executableName]
        return candidates.contains { candidate in
            guard let candidate, !candidate.isEmpty else { return false }
            return candidate.compare(typed, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame
                || (candidate.hasSuffix(".app") && [typed, typed + ".app"].contains { name in
                    (candidate as NSString).lastPathComponent.compare(name, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame
                })
        }
    }
}
