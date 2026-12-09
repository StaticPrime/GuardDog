import Foundation
import GuardDogKit
import os

/// The filter's XPC service, which GuardDog's app connects to. Its name is in the filter's Info.plist
/// (`NetworkExtension` ▸ `NEMachServiceName`), where the app reads it too. Only GuardDog's own app, helper and
/// command-line tool, signed by the team that signed the filter, may connect: macOS checks each one's signature before
/// the connection is accepted.
final class FilterXPCListener: NSObject, NSXPCListenerDelegate, @unchecked Sendable {
    static let shared = FilterXPCListener()

    private let log = Logger(subsystem: "com.pugglesoft.GuardDog.Filter", category: "XPC")
    private var listener: NSXPCListener?
    private var team: String?

    func start() {
        guard let info = Bundle.main.object(forInfoDictionaryKey: "NetworkExtension") as? [String: Any],
              let name = info[GuardDogBundles.machServiceKey] as? String else {
            log.fault("The filter's Info.plist names no XPC service")
            return
        }
        guard let team = CodeIdentityResolver.ownTeamID, GuardDogBundles.isTeamID(team) else {
            // Without a team there's no telling GuardDog's app from any other program: no client is let in.
            log.fault("The filter isn't signed by a team, so it accepts no clients")
            return
        }
        self.team = team
        let listener = NSXPCListener(machServiceName: name)
        listener.setConnectionCodeSigningRequirement(GuardDogBundles.clientRequirement(team: team))
        listener.delegate = self
        listener.resume()
        self.listener = listener
        log.info("Listening as \(name, privacy: .public)")
    }

    func listener(_ listener: NSXPCListener, shouldAcceptNewConnection connection: NSXPCConnection) -> Bool {
        guard team != nil else { return false }
        let client = FilterClientSession(connection: connection)
        connection.exportedInterface = FilterXPC.serviceInterface
        connection.exportedObject = client
        connection.remoteObjectInterface = FilterXPC.clientInterface
        connection.invalidationHandler = { [log] in
            FilterService.shared.remove(client)
            log.info("A client went away")
        }
        connection.resume()
        log.info("A client connected: process \(connection.processIdentifier), user \(connection.effectiveUserIdentifier)")
        return true
    }
}

/// One client's connection to the filter.
final class FilterClientSession: NSObject, FilterServiceXPC, @unchecked Sendable {
    private let log = Logger(subsystem: "com.pugglesoft.GuardDog.Filter", category: "XPC")
    private weak var connection: NSXPCConnection?
    private let lock = NSLock()
    private var storedGreeting: ClientHello?
    private var subscribed = false
    private var liveTraffic = false

    init(connection: NSXPCConnection) {
        self.connection = connection
    }

    var isSubscribed: Bool { lock.withLock { subscribed } }
    /// Who the client said it is, once it has.
    var greeting: ClientHello? { lock.withLock { storedGreeting } }
    var wantsLiveTraffic: Bool { lock.withLock { subscribed && liveTraffic } }

    func hello(_ request: Data, reply: @escaping @Sendable (Data) -> Void) {
        guard let hello = try? XPCCodec.decode(ClientHello.self, from: request) else {
            reply(XPCCodec.encode(FilterResponse.failure("The filter didn’t understand the hello.")))
            return
        }
        lock.withLock { storedGreeting = hello }
        FilterService.shared.add(self)
        log.info("Hello from the \(hello.role.rawValue, privacy: .public), version \(hello.version, privacy: .public)")
        reply(XPCCodec.encode(FilterResponse.status(FilterService.shared.status())))
    }

    func call(_ request: Data, reply: @escaping @Sendable (Data) -> Void) {
        guard let hello = greeting else {
            reply(XPCCodec.encode(FilterResponse.failure("Say hello first.")))
            return
        }
        guard let request = try? XPCCodec.decode(FilterRequest.self, from: request) else {
            reply(XPCCodec.encode(FilterResponse.failure("The filter didn’t understand the request.")))
            return
        }
        switch request {
        case .status:
            reply(XPCCodec.encode(FilterResponse.status(FilterService.shared.status())))
        case .snapshot:
            reply(XPCCodec.encode(FilterResponse.snapshot(FilterService.shared.snapshot())))
        case let .setReportRate(rate):
            lock.withLock { liveTraffic = rate == .medium }
            FilterService.shared.clientChangedRate()
            reply(XPCCodec.encode(FilterResponse.ok))
        case let .subscribe(on):
            lock.withLock { subscribed = on }
            FilterService.shared.clientChangedRate()
            reply(XPCCodec.encode(FilterResponse.ok))
        case .rules:
            reply(XPCCodec.encode(FilterResponse.rules(core.currentRules)))
        case .settings:
            reply(XPCCodec.encode(FilterResponse.settings(core.currentSettings)))
        case .alerts:
            reply(XPCCodec.encode(FilterResponse.alerts(core.currentAlerts)))
        case let .addRules(rules):
            change(reply, "Added \(rules.count) rules") { try core.addRules(rules) }
        case let .updateRules(rules):
            change(reply, "Changed \(rules.count) rules") { try core.updateRules(rules) }
        case let .deleteRules(ids):
            change(reply, "Deleted \(ids.count) rules") { core.deleteRules(ids) }
        case let .setSettings(settings):
            change(reply, "Settings changed: mode \(settings.mode.rawValue)") { core.setSettings(settings) }
        case let .history(query):
            reply(XPCCodec.encode(FilterService.shared.history(query)))
        case let .chart(query):
            reply(XPCCodec.encode(FilterService.shared.chart(query)))
        case let .log(query):
            reply(XPCCodec.encode(FilterService.shared.log(query)))
        case let .forgetHistory(scope):
            log.info("History deleted for \(scope.isEverything ? "everything" : "\(scope.apps.count) apps and \(scope.hosts.count) hosts", privacy: .public)")
            reply(XPCCodec.encode(FilterService.shared.forgetHistory(scope)))
        case let .answer(answer):
            change(reply, "An alert was answered: \(answer.action.rawValue), \(answer.lifetime.rawValue)") {
                try core.answer(answer, userID: hello.userID)
            }
        }
    }

    private var core: FilterCore { FilterService.shared.core }

    /// Makes a change the client asked for, says how it went, and acts on it at once.
    private func change(_ reply: @escaping @Sendable (Data) -> Void, _ summary: String, _ body: () throws -> Void) {
        do {
            try body()
            log.info("\(summary, privacy: .public) (by the \(self.greeting?.role.rawValue ?? "client", privacy: .public))")
            reply(XPCCodec.encode(FilterResponse.ok))
        } catch {
            reply(XPCCodec.encode(FilterResponse.failure(error.localizedDescription)))
        }
        FilterService.shared.decisionsChanged()
    }

    /// Sends a batch of events; a client that has gone just misses it.
    func deliver(_ events: Data) {
        guard let proxy = connection?.remoteObjectProxyWithErrorHandler({ _ in }) as? FilterClientXPC else { return }
        proxy.deliver(events)
    }
}
