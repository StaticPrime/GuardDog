import Foundation
import GuardDogKit

/// The connection to GuardDog's network filter, made as the app makes its own (Shared/FilterLink.swift): over XPC, to
/// the filter that came with the GuardDog.app this tool is inside of, which must be signed by the team that signed the
/// tool. A change the filter says needs an administrator is asked of one, then sent again.
final class FilterClient {
    /// What the filter sends once subscribed, batch by batch. It ends when the connection does.
    let events: AsyncStream<[FilterEvent]>
    private let connection: NSXPCConnection

    /// Finds the filter, connects to it and says hello. `keepsEveryEvent`: no batch is dropped however far behind the
    /// command falls (a capture's bytes); otherwise only the latest thousand wait.
    static func connect(keepsEveryEvent: Bool = false) async throws -> FilterClient {
        let client = try FilterClient(machServiceName: try locateFilter(), keepsEveryEvent: keepsEveryEvent)
        try await client.hello()
        return client
    }

    /// The name of the filter's XPC service, read from the GuardDog.app this tool is inside of.
    static func locateFilter() throws -> String {
        let path = executablePath()
        guard let app = CommandLineTool.enclosingApp(ofExecutable: path), Bundle(path: app)?.bundleIdentifier == GuardDogBundles.appIdentifier else {
            throw CommandLineError(.failure, "This guarddog (\(path)) isn’t inside GuardDog.app, so it can’t find GuardDog’s network filter. "
                                   + "Run the one in GuardDog.app/Contents/Helpers, or a link to it.")
        }
        guard let name = GuardDogBundles.machServiceName(inApp: URL(fileURLWithPath: app)) else {
            throw CommandLineError(.failure, "\(app) has no network filter for guarddog to reach.")
        }
        return name
    }

    /// The tool's own executable, through any links to it: it's normally run through one in /usr/local/bin.
    static func executablePath() -> String {
        var size: UInt32 = 0
        _ = _NSGetExecutablePath(nil, &size)
        var buffer = [CChar](repeating: 0, count: Int(size) + 1)
        let path = buffer.withUnsafeMutableBufferPointer { pointer -> String in
            guard let base = pointer.baseAddress, _NSGetExecutablePath(base, &size) == 0 else { return CommandLine.arguments[0] }
            return String(cString: base)
        }
        guard let resolved = realpath(path, nil) else { return path }
        defer { free(resolved) }
        return String(cString: resolved)
    }

    private init(machServiceName: String, keepsEveryEvent: Bool) throws {
        let (events, sink) = AsyncStream.makeStream(of: [FilterEvent].self, bufferingPolicy: keepsEveryEvent ? .unbounded : .bufferingNewest(1_000))
        self.events = events
        connection = NSXPCConnection(machServiceName: machServiceName, options: .privileged)
        connection.remoteObjectInterface = FilterXPC.serviceInterface
        connection.exportedInterface = FilterXPC.clientInterface
        connection.exportedObject = EventReceiver { batch in sink.yield(batch) }
        guard let team = CodeIdentityResolver.ownTeamID, GuardDogBundles.isTeamID(team) else {
            throw CommandLineError(.failure, "This guarddog isn’t signed by a developer, so it can’t check that it’s talking to GuardDog’s own filter.")
        }
        connection.setCodeSigningRequirement(GuardDogBundles.filterRequirement(team: team))
        connection.interruptionHandler = { @Sendable in sink.finish() }
        connection.invalidationHandler = { @Sendable in sink.finish() }
        connection.resume()
    }

    private func hello() async throws {
        let info = Bundle.main.infoDictionary ?? [:]
        let version = "\(info["CFBundleShortVersionString"] as? String ?? "") (\(info["CFBundleVersion"] as? String ?? ""))"
        let hello = ClientHello(role: .commandLine, version: version, userID: getuid())
        let reply = try await exchange(timeout: FilterXPC.helloTimeout) { proxy, done in proxy.hello(XPCCodec.encode(hello), reply: done) }
        guard case .status = try checked(try decode(reply)) else { throw CommandLineError.unexpectedAnswer }
    }

    // MARK: Requests

    /// Sends a request and returns the answer. A change that needs an administrator is asked of one, and sent again
    /// once. The command being turned off, and the filter's own failures, are thrown.
    func send(_ request: FilterRequest) async throws -> FilterResponse {
        let response = try await call(request)
        guard case let .locked(prompt) = response else { return try checked(response) }
        let retried = try await asAdministrator(right: AdminLock.right, prompt: prompt) { authorization in
            switch try await call(.unlock(authorization)) {
            case .access: break
            case .commandLineOff: throw CommandLineError.commandLineOff
            case let .failure(message): throw CommandLineError(.notAllowed, message)
            default: throw CommandLineError.unexpectedAnswer
            }
            return try await call(request)
        }
        if case .locked = retried { throw CommandLineError(.notAllowed, "The change still needs an administrator, so nothing changed.") }
        return try checked(retried)
    }

    /// Sends a request that answers with `ok`.
    func perform(_ request: FilterRequest) async throws {
        guard case .ok = try await send(request) else { throw CommandLineError.unexpectedAnswer }
    }

    func settings() async throws -> FilterSettings {
        guard case let .settings(settings) = try await send(.settings) else { throw CommandLineError.unexpectedAnswer }
        return settings
    }

    func library() async throws -> RuleLibrary {
        guard case let .library(library) = try await send(.library) else { throw CommandLineError.unexpectedAnswer }
        return library
    }

    func rules() async throws -> [Rule] {
        guard case let .rules(rules) = try await send(.rules) else { throw CommandLineError.unexpectedAnswer }
        return rules
    }

    /// Asks for an administrator's authorization for `right` with macOS's dialog, and runs `body` with it. Run as root
    /// (with sudo), the tool needs none for the changes Settings ▸ Security locks: the filter takes root as an
    /// administrator.
    func asAdministrator<Result>(right: String, prompt: String, _ body: (Data) async throws -> Result) async throws -> Result {
        do {
            return try await AdminAuthorization.run(right: right, prompt: prompt, body)
        } catch is AdminAuthorization.Canceled {
            throw CommandLineError(.notAllowed, "No administrator’s authorization was given, so nothing changed.")
        } catch let error as AdminAuthorization.Failure {
            throw CommandLineError(.notAllowed, "\(error.localizedDescription) Nothing changed. Run the command with sudo to make the change as an administrator.")
        }
    }

    /// Turns the command being turned off, and the filter's failures, into errors.
    private func checked(_ response: FilterResponse) throws -> FilterResponse {
        switch response {
        case .commandLineOff: throw CommandLineError.commandLineOff
        case let .failure(message): throw CommandLineError(.failure, message)
        default: return response
        }
    }

    private func call(_ request: FilterRequest) async throws -> FilterResponse {
        let data = XPCCodec.encode(request)
        let reply = try await exchange(timeout: 30) { proxy, done in proxy.call(data, reply: done) }
        return try decode(reply)
    }

    private func decode(_ reply: Data) throws -> FilterResponse {
        guard let response = try? XPCCodec.decode(FilterResponse.self, from: reply) else { throw CommandLineError.unexpectedAnswer }
        return response
    }

    /// Sends one message and waits for the answer, giving up after `timeout` seconds or when the connection fails.
    private func exchange(timeout: TimeInterval,
                          _ send: @escaping (FilterServiceXPC, @escaping @Sendable (Data) -> Void) -> Void) async throws -> Data {
        try await withCheckedThrowingContinuation { continuation in
            let once = Once(continuation)
            let proxy = connection.remoteObjectProxyWithErrorHandler { @Sendable error in
                once.resume(throwing: CommandLineError(.failure, "GuardDog’s network filter couldn’t be reached: is it installed and turned on? "
                                                       + "(\(error.localizedDescription))"))
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + timeout) {
                once.resume(throwing: CommandLineError(.failure, "GuardDog’s network filter didn’t answer."))
            }
            guard let service = proxy as? FilterServiceXPC else {
                once.resume(throwing: CommandLineError(.failure, "GuardDog’s network filter couldn’t be reached."))
                return
            }
            send(service) { data in once.resume(returning: data) }
        }
    }
}

/// Resumes a continuation once: with the answer, the connection's error or the timeout, whichever comes first. XPC
/// answers on its own queues.
nonisolated private final class Once: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<Data, Error>?

    init(_ continuation: CheckedContinuation<Data, Error>) { self.continuation = continuation }

    func resume(returning data: Data) {
        lock.withLock { () -> CheckedContinuation<Data, Error>? in defer { continuation = nil }; return continuation }?.resume(returning: data)
    }

    func resume(throwing error: Error) {
        lock.withLock { () -> CheckedContinuation<Data, Error>? in defer { continuation = nil }; return continuation }?.resume(throwing: error)
    }
}

/// Receives the filter's batches of events, on XPC's queue.
nonisolated private final class EventReceiver: NSObject, FilterClientXPC, @unchecked Sendable {
    private let handler: @Sendable ([FilterEvent]) -> Void

    init(_ handler: @escaping @Sendable ([FilterEvent]) -> Void) { self.handler = handler }

    func deliver(_ events: Data) {
        guard let events = try? XPCCodec.decode([FilterEvent].self, from: events) else { return }
        handler(events)
    }
}
