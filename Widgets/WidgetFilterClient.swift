import Foundation
import GuardDogKit

/// Why a widget couldn't reach GuardDog's network filter, or the filter turned it down.
enum WidgetFilterError: LocalizedError {
    case notInstalled
    case unsigned
    case unreachable
    case locked
    case failed(String)
    case unexpected

    var errorDescription: String? {
        switch self {
        case .notInstalled, .unreachable: "GuardDog’s network filter isn’t running."
        case .unsigned: "This copy of GuardDog isn’t signed by a developer, so it can’t check that it’s talking to its own filter."
        case .locked: "Settings ▸ Security says an administrator must make this change. Open GuardDog to make it."
        case let .failed(message): message
        case .unexpected: "GuardDog’s network filter answered something unexpected."
        }
    }
}

/// How GuardDog's widgets reach its network filter: over XPC, as the app and GuardDog Helper do, but a connection for
/// each question, since macOS wakes a widget only now and then. The filter is the one inside the copy of GuardDog this
/// extension is in, and must be signed by the same team; it knows the widget by its signature and lets it only read,
/// and switch the filter and its mode (`WidgetAccess`).
struct WidgetFilterClient: Sendable {
    let machServiceName: String

    /// The filter of the GuardDog this extension is inside: …/GuardDog.app/Contents/PlugIns/GuardDogWidgets.appex.
    static func forThisApp() -> WidgetFilterClient? {
        var app = Bundle.main.bundleURL
        for _ in 0..<3 { app.deleteLastPathComponent() }
        return GuardDogBundles.machServiceName(inApp: app).map(WidgetFilterClient.init)
    }

    /// Asks the filter, from the widget that's showing or the button that was clicked.
    static func send(_ request: FilterRequest) async throws -> FilterResponse {
        guard let client = forThisApp() else { throw WidgetFilterError.notInstalled }
        return try await client.send(request)
    }

    /// Says hello as a widget, asks, and lets go.
    func send(_ request: FilterRequest, timeout: TimeInterval = 8) async throws -> FilterResponse {
        guard let team = CodeIdentityResolver.ownTeamID, GuardDogBundles.isTeamID(team) else { throw WidgetFilterError.unsigned }
        let connection = NSXPCConnection(machServiceName: machServiceName, options: .privileged)
        connection.remoteObjectInterface = FilterXPC.serviceInterface
        connection.setCodeSigningRequirement(GuardDogBundles.filterRequirement(team: team))
        connection.resume()
        defer { connection.invalidate() }
        let info = Bundle.main.infoDictionary ?? [:]
        let version = "\(info["CFBundleShortVersionString"] as? String ?? "") (\(info["CFBundleVersion"] as? String ?? ""))"
        let hello = XPCCodec.encode(ClientHello(role: .widget, version: version, userID: getuid()))
        let greeting = try await Self.exchange(connection, timeout: timeout) { proxy, done in proxy.hello(hello, reply: done) }
        if case let .failure(message) = try XPCCodec.decode(FilterResponse.self, from: greeting) { throw WidgetFilterError.failed(message) }
        let data = XPCCodec.encode(request)
        let reply = try await Self.exchange(connection, timeout: timeout) { proxy, done in proxy.call(data, reply: done) }
        return try XPCCodec.decode(FilterResponse.self, from: reply)
    }

    /// Sends one message and waits for the answer, giving up after `timeout` seconds or when the connection fails.
    private static func exchange(_ connection: NSXPCConnection, timeout: TimeInterval,
                                 _ send: (FilterServiceXPC, @escaping @Sendable (Data) -> Void) -> Void) async throws -> Data {
        try await withCheckedThrowingContinuation { continuation in
            let once = ResumeOnce(continuation)
            let proxy = connection.remoteObjectProxyWithErrorHandler { _ in once.resume(throwing: WidgetFilterError.unreachable) }
            DispatchQueue.global().asyncAfter(deadline: .now() + timeout) { once.resume(throwing: WidgetFilterError.unreachable) }
            guard let service = proxy as? FilterServiceXPC else {
                once.resume(throwing: WidgetFilterError.unreachable)
                return
            }
            send(service) { data in once.resume(returning: data) }
        }
    }

    /// The filter's settings, changed by `edit` and sent back: what a widget's button does. A change Settings ▸ Security
    /// locks needs an administrator, which a widget can't ask for.
    static func changeSettings(_ edit: (inout FilterSettings) -> Void) async throws {
        guard let client = forThisApp() else { throw WidgetFilterError.notInstalled }
        guard case let .settings(settings) = try await client.send(.settings) else { throw WidgetFilterError.unexpected }
        var next = settings
        edit(&next)
        guard next != settings else { return }
        switch try await client.send(.setSettings(next)) {
        case .ok: return
        case .locked: throw WidgetFilterError.locked
        case let .failure(message): throw WidgetFilterError.failed(message)
        default: throw WidgetFilterError.unexpected
        }
    }
}

/// Resumes a continuation once: with the answer, the connection's error or the timeout, whichever comes first. XPC
/// answers on its own queues.
private final class ResumeOnce: @unchecked Sendable {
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
