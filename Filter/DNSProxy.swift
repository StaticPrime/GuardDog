import Foundation
import GuardDogKit
import NetworkExtension
import os

/// What GuardDog's DNS proxy does with each lookup: answers "no such name" for a name a blocklist has (when Settings
/// says to), sends local names, exceptions and a VPN's domains to the network's own servers, and the rest to the servers
/// chosen in Settings, encrypted — the first one, then also the second if the first hasn't answered within a moment —
/// falling back to the network's servers (or answering "server failure") when neither does. Each answer names the
/// addresses it gives, for the app that asked, so the filter can name their connections.
final class DNSProxy: @unchecked Sendable {
    static let shared = DNSProxy()

    let activity = DNSActivity()
    private let log = Logger(subsystem: "com.pugglesoft.GuardDog.Filter", category: "DNS")
    private let queue = DispatchQueue(label: "com.pugglesoft.GuardDog.Filter.dns", qos: .userInitiated)
    private let lock = NSLock()
    // Behind `lock`:
    private var upstreams: [DNSUpstream?] = []
    private var serversInUse: [DNSServer] = []
    private var system: [SystemResolver] = []
    private var systemRead = Date.distantPast
    weak var provider: NEDNSProxyProvider?

    private var service: FilterService { FilterService.shared }

    // MARK: Starting and stopping

    func started(_ provider: NEDNSProxyProvider) {
        self.provider = provider
        activity.setRunning(true)
        log.info("The DNS proxy started")
    }

    func stopped() {
        activity.setRunning(false)
        let closing = lock.withLock { () -> [DNSUpstream?] in
            defer { upstreams = []; serversInUse = [] }
            return upstreams
        }
        for upstream in closing { upstream?.close() }
        log.info("The DNS proxy stopped")
    }

    /// The servers the network settings give, read again every few seconds.
    private func systemResolvers() -> [SystemResolver] {
        lock.withLock {
            if Date().timeIntervalSince(systemRead) > 3, let settings = provider?.systemDNSSettings {
                system = settings.map { SystemResolver(servers: $0.servers, matchDomains: $0.matchDomains ?? []) }
                systemRead = Date()
                activity.setNetworkServers(system.first { $0.matchDomains.isEmpty }?.servers ?? [])
            }
            return system
        }
    }

    /// The chosen servers' connections, made again when Settings changes them.
    private func chosen(_ servers: [DNSServer]) -> [DNSUpstream?] {
        let (current, closing, changed) = lock.withLock { () -> ([DNSUpstream?], [DNSUpstream?], Bool) in
            guard servers != serversInUse else { return (upstreams, [], false) }
            let old = upstreams
            serversInUse = servers
            upstreams = servers.map { DNSUpstreams.make($0, queue: queue) }
            return (upstreams, old, true)
        }
        if changed { activity.setServers(servers) }
        for upstream in closing { upstream?.close() }
        return current
    }

    // MARK: Answering

    /// Answers one lookup (as it came, over UDP or TCP) for an app; nil when there's nothing to send back.
    func answer(_ data: Data, app: ProcessIdentity?, overTCP: Bool, completion: @escaping @Sendable (Data?) -> Void) {
        let started = Date()
        let settings = service.core.currentSettings.dns
        let system = systemResolvers()
        guard let query = DNSQuery(data) else {
            // Not a lookup GuardDog reads: passed to the network's servers as it is.
            if let server = system.first(where: { $0.matchDomains.isEmpty })?.servers.first {
                PlainDNS.ask(data, server: server, overTCP: overTCP, queue: queue) { completion(try? $0.get()) }
            } else {
                completion(nil)
            }
            return
        }
        let record: @Sendable (DNSOutcome, String, Bool, Bool) -> Void = { [activity] outcome, answeredBy, encrypted, fellBack in
            let entry = DNSLogEntry(date: Date(), app: app, name: query.name, type: query.typeName, outcome: outcome, answeredBy: answeredBy,
                                    encrypted: encrypted, milliseconds: Date().timeIntervalSince(started) * 1000)
            activity.record(entry, fellBack: fellBack)
        }

        if settings.isOn, let entry = service.core.dnsBlock(query.name, app: app) {
            record(.blocked(entry), "GuardDog", true, false)
            return completion(query.reply(.nameError))
        }

        let route = settings.isOn ? DNSRouting.route(query.name, settings: settings, system: system)
            : DNSRouting.route(query.name, settings: DNSSettings(), system: system)
        switch route {
        case .nowhere:
            record(.failed("There’s no DNS server to ask."), "Nobody", false, false)
            completion(query.reply(.serverFailure))
        case let .network(servers, reason):
            askNetwork(query, servers: servers, overTCP: overTCP) { [self] result in
                finish(query, result: result, app: app, answeredBy: reason.title, encrypted: false, fellBack: false, record: record,
                       completion: completion)
            }
        case .chosen:
            let upstreams = chosen(settings.servers)
            askChosen(query, upstreams: upstreams, servers: settings.servers) { [self] result in
                switch result {
                case let .success((answer, index)):
                    finish(query, result: .success(answer), app: app, answeredBy: settings.servers[index].title, encrypted: settings.servers[index].transport.isEncrypted,
                           fellBack: false, record: record, completion: completion)
                case let .failure(error):
                    let own = system.first { $0.matchDomains.isEmpty && !$0.servers.isEmpty }?.servers ?? []
                    guard settings.whenUnreachable == .networkServers, !own.isEmpty else {
                        record(.failed(error.localizedDescription), "Nobody", true, false)
                        return completion(query.reply(.serverFailure))
                    }
                    askNetwork(query, servers: own, overTCP: overTCP) { result in
                        self.finish(query, result: result, app: app, answeredBy: DNSRouteReason.unreachable.title, encrypted: false, fellBack: true,
                                    record: record, completion: completion)
                    }
                }
            }
        }
    }

    private func finish(_ query: DNSQuery, result: Result<Data, Error>, app: ProcessIdentity?, answeredBy: String, encrypted: Bool, fellBack: Bool,
                        record: @Sendable (DNSOutcome, String, Bool, Bool) -> Void, completion: @Sendable (Data?) -> Void) {
        switch result {
        case let .success(answer):
            let summary = DNSAnswerSummary(answer)
            if let message = DNSMessage(answer) { service.names.learn(message, app: app?.key) }
            let outcome: DNSOutcome = summary?.code == .nameError ? .noSuchName : .answered(summary?.addresses.map(\.address) ?? [])
            record(outcome, answeredBy, encrypted, fellBack)
            completion(answer)
        case let .failure(error):
            record(.failed(error.localizedDescription), answeredBy, encrypted, fellBack)
            completion(query.reply(.serverFailure))
        }
    }

    /// The network's servers, one after another until one answers.
    private func askNetwork(_ query: DNSQuery, servers: [String], overTCP: Bool, completion: @escaping @Sendable (Result<Data, Error>) -> Void) {
        guard let server = servers.first else { return completion(.failure(DNSUpstreamError.noAddress)) }
        PlainDNS.ask(query.raw, server: server, overTCP: overTCP, queue: queue) { [self] result in
            if case .failure = result, servers.count > 1 {
                askNetwork(query, servers: Array(servers.dropFirst()), overTCP: overTCP, completion: completion)
            } else {
                completion(result)
            }
        }
    }

    /// The chosen servers, the one doing best first; if it hasn't answered after a moment the next is asked too, and the
    /// first answer wins. Each server's answer (or failure) counts for its health.
    private func askChosen(_ query: DNSQuery, upstreams: [DNSUpstream?], servers: [DNSServer],
                           completion: @escaping @Sendable (Result<(Data, Int), Error>) -> Void) {
        let order = activity.order().filter { upstreams.indices.contains($0) && upstreams[$0] != nil }
        guard !order.isEmpty else { return completion(.failure(DNSUpstreamError.noAddress)) }
        let race = Race(count: order.count, completion: completion)
        for (position, index) in order.enumerated() {
            let start: @Sendable () -> Void = { [activity] in
                guard !race.isDone, let upstream = upstreams[index] else { return }
                let began = Date()
                upstream.ask(query.raw) { result in
                    switch result {
                    case let .success(answer):
                        activity.succeeded(index, milliseconds: Date().timeIntervalSince(began) * 1000)
                        race.won((answer, index))
                    case let .failure(error):
                        activity.failed(index, reason: error.localizedDescription)
                        race.lost(error)
                    }
                }
            }
            if position == 0 {
                start()
            } else {
                queue.asyncAfter(deadline: .now() + ResolverPool.hedgeDelay * Double(position)) { start() }
            }
        }
    }

    // MARK: Testing a server

    /// Looks a well-known name up through a server, as the proxy would.
    func test(_ server: DNSServer, completion: @escaping @Sendable (DNSTestResult) -> Void) {
        if let problem = server.problem { return completion(DNSTestResult(succeeded: false, message: problem)) }
        guard let upstream = DNSUpstreams.make(server, queue: queue) else {
            return completion(DNSTestResult(succeeded: false, message: "GuardDog can’t reach that kind of server."))
        }
        let began = Date()
        let query = DNSQuery.make(name: "example.com", type: DNSRecordType.a, id: UInt16.random(in: 1...UInt16.max))
        upstream.ask(query) { result in
            let took = Date().timeIntervalSince(began) * 1000
            upstream.close()
            switch result {
            case let .success(answer):
                let addresses = DNSAnswerSummary(answer)?.addresses.map(\.address) ?? []
                completion(DNSTestResult(succeeded: !addresses.isEmpty, milliseconds: took, addresses: addresses,
                                         message: addresses.isEmpty ? "The server answered, but gave no address for example.com." : "The server answered."))
            case let .failure(error):
                completion(DNSTestResult(succeeded: false, milliseconds: nil, message: error.localizedDescription))
            }
        }
    }
}

/// The first of several servers to answer; a failure ends it only when every server has failed.
private final class Race: @unchecked Sendable {
    private let lock = NSLock()
    private var remaining: Int
    private var done = false
    private let completion: @Sendable (Result<(Data, Int), Error>) -> Void

    init(count: Int, completion: @escaping @Sendable (Result<(Data, Int), Error>) -> Void) {
        remaining = count
        self.completion = completion
    }

    var isDone: Bool { lock.withLock { done } }

    func won(_ answer: (Data, Int)) {
        let first = lock.withLock { () -> Bool in
            defer { done = true }
            return !done
        }
        if first { completion(.success(answer)) }
    }

    func lost(_ error: Error) {
        let last = lock.withLock { () -> Bool in
            remaining -= 1
            guard remaining == 0, !done else { return false }
            done = true
            return true
        }
        if last { completion(.failure(error)) }
    }
}
