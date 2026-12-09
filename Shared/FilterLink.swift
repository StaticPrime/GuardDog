import Foundation
import GuardDogKit
import os

/// A way to reach GuardDog's network filter: over XPC (`FilterConnection`), or, without a filter, the sample traffic
/// (`SampleFilterLink`). Events arrive on the main thread.
@MainActor
protocol FilterLink: AnyObject {
    /// What happened, batch by batch.
    var onEvents: (([FilterEvent]) -> Void)? { get set }
    /// The connection to the filter was lost (it stopped, or was replaced by a new version), with why.
    var onLost: ((String) -> Void)? { get set }
    /// Says hello, and returns the filter's status.
    func connect(role: ClientRole) async throws -> FilterStatus
    func send(_ request: FilterRequest) async throws -> FilterResponse
    func disconnect()
}

struct FilterLinkError: LocalizedError, Equatable {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }

    static let notConnected = FilterLinkError("GuardDog isn’t connected to its network filter.")
    static let unexpected = FilterLinkError("GuardDog’s network filter answered something unexpected.")
}

/// The connection to the filter's XPC service. The filter must be signed by the team that signed this app, and macOS
/// checks it before anything is sent.
@MainActor
final class FilterConnection: FilterLink {
    var onEvents: (([FilterEvent]) -> Void)?
    var onLost: ((String) -> Void)?

    let machServiceName: String
    private var connection: NSXPCConnection?
    private let log = Logger(subsystem: Bundle.main.bundleIdentifier ?? "com.pugglesoft.GuardDog", category: "XPC")

    init(machServiceName: String) {
        self.machServiceName = machServiceName
    }

    /// The filter that came with this copy of GuardDog, or nil when it has none (a copy outside its app bundle).
    static func forThisApp() -> FilterConnection? {
        GuardDogBundles.machServiceName(inApp: Self.appBundleURL).map(FilterConnection.init)
    }

    /// GuardDog.app: this app, or the app the helper is inside of.
    static var appBundleURL: URL {
        var url = Bundle.main.bundleURL
        if Bundle.main.bundleIdentifier == GuardDogBundles.helperIdentifier {
            // …/GuardDog.app/Contents/Library/LoginItems/GuardDog Helper.app
            for _ in 0..<4 { url.deleteLastPathComponent() }
        }
        return url
    }

    func connect(role: ClientRole) async throws -> FilterStatus {
        disconnect()
        let connection = NSXPCConnection(machServiceName: machServiceName, options: .privileged)
        connection.remoteObjectInterface = FilterXPC.serviceInterface
        connection.exportedInterface = FilterXPC.clientInterface
        connection.exportedObject = EventReceiver { [weak self] events in
            Task { @MainActor in self?.onEvents?(events) }
        }
        if let team = CodeIdentityResolver.ownTeamID, GuardDogBundles.isTeamID(team) {
            connection.setCodeSigningRequirement(GuardDogBundles.filterRequirement(team: team))
        } else {
            throw FilterLinkError("This copy of GuardDog isn’t signed by a developer, so it can’t check that it’s talking to its own filter.")
        }
        let name = machServiceName
        connection.interruptionHandler = { @Sendable [weak self, log] in
            log.info("The connection to the filter was interrupted (\(name, privacy: .public))")
            Task { @MainActor in self?.lost("GuardDog’s network filter stopped.") }
        }
        connection.invalidationHandler = { @Sendable [weak self, log] in
            log.info("The connection to the filter ended (\(name, privacy: .public))")
            Task { @MainActor in self?.lost("GuardDog’s network filter couldn’t be reached.") }
        }
        connection.resume()
        self.connection = connection
        let info = Bundle.main.infoDictionary ?? [:]
        let version = "\(info["CFBundleShortVersionString"] as? String ?? "") (\(info["CFBundleVersion"] as? String ?? ""))"
        let hello = ClientHello(role: role, version: version, userID: getuid())
        let reply = try await exchange(timeout: FilterXPC.helloTimeout) { proxy, done in proxy.hello(XPCCodec.encode(hello), reply: done) }
        switch try XPCCodec.decode(FilterResponse.self, from: reply) {
        case let .status(status): return status
        case let .failure(message): throw FilterLinkError(message)
        default: throw FilterLinkError("GuardDog’s network filter answered something unexpected.")
        }
    }

    func send(_ request: FilterRequest) async throws -> FilterResponse {
        let data = XPCCodec.encode(request)
        let reply = try await exchange(timeout: 30) { proxy, done in proxy.call(data, reply: done) }
        return try XPCCodec.decode(FilterResponse.self, from: reply)
    }

    func disconnect() {
        guard let connection else { return }
        self.connection = nil
        connection.invalidationHandler = nil
        connection.interruptionHandler = nil
        connection.invalidate()
    }

    private func lost(_ reason: String) {
        guard connection != nil else { return }
        disconnect()
        onLost?(reason)
    }

    /// Sends one message and waits for the answer, giving up after `timeout` seconds or when the connection fails.
    private func exchange(timeout: TimeInterval,
                          _ send: @escaping (FilterServiceXPC, @escaping @Sendable (Data) -> Void) -> Void) async throws -> Data {
        guard let connection else { throw FilterLinkError("GuardDog isn’t connected to its network filter.") }
        return try await withCheckedThrowingContinuation { continuation in
            let once = Once(continuation)
            let proxy = connection.remoteObjectProxyWithErrorHandler { @Sendable error in
                once.resume(throwing: FilterLinkError("GuardDog’s network filter couldn’t be reached. \(error.localizedDescription)"))
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + timeout) {
                once.resume(throwing: FilterLinkError("GuardDog’s network filter didn’t answer."))
            }
            guard let service = proxy as? FilterServiceXPC else {
                once.resume(throwing: FilterLinkError("GuardDog’s network filter couldn’t be reached."))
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

/// The sample traffic in place of the filter: for the self-tests, screenshots and trying GuardDog without installing
/// its filter (`-GDSampleData YES`). A batch arrives every second, as the filter would send one, and the sample's
/// connections are decided as the filter would decide them (`FilterCore`), with the sample's rules: the alerts are
/// shown by whoever `presenter` names. The sample itself is GuardDogKit's `SampleFilter`: this link keeps its time
/// and sends on what it does.
@MainActor
final class SampleFilterLink: FilterLink {
    var onEvents: (([FilterEvent]) -> Void)?
    var onLost: ((String) -> Void)?

    private let filter: SampleFilter
    private var timer: Timer?
    private var flushScheduled = false

    var core: FilterCore { filter.core }
    /// Who shows the alerts: the app, as when GuardDog Helper isn't running; nil for no one (the fallback decides).
    var presenter: ClientRole? {
        get { filter.presenter }
        set { filter.presenter = newValue }
    }

    init(mode: FilterMode = .ask, presenter: ClientRole? = .app, hasChosenMode: Bool = true, rules: [Rule]? = nil) {
        filter = SampleFilter(mode: mode, presenter: presenter, hasChosenMode: hasChosenMode, rules: rules)
    }

    /// The Mac joining a network, as the filter would tell it.
    func joinNetwork(_ routerMAC: String?) {
        filter.joinNetwork(routerMAC)
        flushSoon()
    }

    func connect(role: ClientRole) async throws -> FilterStatus {
        let status = filter.start(now: Date())
        let timer = Timer(timeInterval: 1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
        return status
    }

    private func tick() {
        onEvents?(filter.tick(now: Date()))
    }

    /// A change was made: what it did is sent at once, not with the next batch.
    private func flushSoon() {
        guard !flushScheduled else { return }
        flushScheduled = true
        DispatchQueue.main.async { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.flushScheduled = false
                let events = self.filter.drained(now: Date())
                if !events.isEmpty { self.onEvents?(events) }
            }
        }
    }

    func send(_ request: FilterRequest) async throws -> FilterResponse {
        defer { flushSoon() }
        let response = filter.answer(request, userID: getuid(), now: Date())
        let followUp = filter.takeFollowUp()
        if !followUp.isEmpty {
            // The last batch comes after the answer, as the filter's does.
            DispatchQueue.main.async { [weak self] in MainActor.assumeIsolated { self?.onEvents?(followUp) } }
        }
        switch request {
        case .testDNS, .testDNSName:
            // A server takes a moment to answer.
            do { try await Task.sleep(for: .milliseconds(150)) } catch { return .failure(error.localizedDescription) }
        default:
            break
        }
        return response
    }

    /// Who shows the alerts changed (the helper started, say).
    func setPresenter(_ presenter: ClientRole?) {
        filter.setPresenter(presenter)
        flushSoon()
    }

    func disconnect() {
        timer?.invalidate()
        timer = nil
    }
}
