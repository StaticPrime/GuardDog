import Foundation
import GuardDogKit
import NetworkExtension
import os

/// What GuardDog's DNS proxy does with each lookup: answers "no such name" for a name a blocklist has (when Settings
/// says to), sends local names, exceptions and a VPN's domains to the network's own servers (an exception with a server
/// of its own to that one), everything to the network's servers while a profile with encryption turned off is on, and
/// the rest to the servers chosen in Settings, encrypted — the first one, then also the second if the first hasn't
/// answered within a moment — falling back to the network's servers (or answering "server failure") when neither does.
/// Each answer names the addresses it gives, for the app that asked, so the filter can name their connections.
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
            upstreams = servers.map { [queue, activity] server in
                DNSUpstreams.make(server, queue: queue, notes: DNSUpstreamNotes(
                    sent: { reused, details in activity.sent(to: server, reused: reused, connection: details) },
                    connected: { details in activity.connected(server, details) }))
            }
            return (upstreams, old, true)
        }
        if changed { activity.setServers(servers) }
        for upstream in closing { upstream?.close() }
        return current
    }

    // MARK: Answering

    /// Answers one lookup (as it came, over UDP or TCP) for an app run by `userID`; nil when there's nothing to send back.
    /// The log notes whose lookup it was, so Settings ▸ Security can keep it from other people.
    func answer(_ data: Data, app: ProcessIdentity?, userID: UInt32?, overTCP: Bool, completion: @escaping @Sendable (Data?) -> Void) {
        let started = Date()
        let filterSettings = service.core.currentSettings
        let settings = filterSettings.dns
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
        let record: @Sendable (Logged) -> Void = { [activity] logged in
            let entry = DNSLogEntry(date: Date(), app: app, name: query.name, type: query.typeName, outcome: logged.outcome,
                                    answeredBy: logged.answeredBy, encrypted: logged.encrypted,
                                    milliseconds: Date().timeIntervalSince(started) * 1000, responseCode: logged.code, server: logged.server,
                                    userID: userID)
            activity.record(entry, fellBack: logged.fellBack, answeredBy: logged.winner)
        }

        if settings.isOn, let entry = service.core.dnsBlock(query.name, app: app) {
            record(Logged(outcome: .blocked(entry), answeredBy: "GuardDog", encrypted: true))
            return completion(query.reply(.nameError))
        }

        let route = settings.isOn ? DNSRouting.route(query.name, settings: settings, system: system, profile: filterSettings.activeProfileID)
            : DNSRouting.route(query.name, settings: DNSSettings(), system: system)
        switch route {
        case .nowhere:
            record(Logged(outcome: .failed("There’s no DNS server to ask."), answeredBy: "Nobody", encrypted: false))
            completion(query.reply(.serverFailure))
        case let .network(servers, reason):
            askNetwork(query, servers: servers, role: DNSStatusReport.PlainServer.Role(reason), overTCP: overTCP) { [self] result in
                finish(query, result: result, app: app, logged: Logged(outcome: .answered([]), answeredBy: reason.title, encrypted: false),
                       record: record, completion: completion)
            }
        case .chosen:
            let upstreams = chosen(settings.servers)
            askChosen(query, upstreams: upstreams, servers: settings.servers) { [self] result in
                switch result {
                case let .success((answer, index)):
                    let server = settings.servers[index]
                    finish(query, result: .success((answer, nil)), app: app,
                           logged: Logged(outcome: .answered([]), answeredBy: server.title, encrypted: server.transport.isEncrypted, winner: index),
                           record: record, completion: completion)
                case let .failure(error):
                    let own = system.first { $0.matchDomains.isEmpty && !$0.servers.isEmpty }?.servers ?? []
                    guard settings.whenUnreachable == .networkServers, !own.isEmpty else {
                        record(Logged(outcome: .failed(error.localizedDescription), answeredBy: "Nobody", encrypted: true))
                        return completion(query.reply(.serverFailure))
                    }
                    askNetwork(query, servers: own, role: .network, overTCP: overTCP) { result in
                        self.finish(query, result: result, app: app,
                                    logged: Logged(outcome: .answered([]), answeredBy: DNSRouteReason.unreachable.title, encrypted: false, fellBack: true),
                                    record: record, completion: completion)
                    }
                }
            }
        }
    }

    /// Logs an answer (or the failure to get one) and passes it on. `result` has the answer, and the address of the
    /// server that gave it when it went unencrypted.
    private func finish(_ query: DNSQuery, result: Result<(answer: Data, server: String?), Error>, app: ProcessIdentity?, logged: Logged,
                        record: @Sendable (Logged) -> Void, completion: @Sendable (Data?) -> Void) {
        var logged = logged
        switch result {
        case let .success((answer, server)):
            let summary = DNSAnswerSummary(answer)
            if let message = DNSMessage(answer) { service.names.learn(message, app: app?.key) }
            logged.outcome = summary?.code == .nameError ? .noSuchName : .answered(summary?.addresses.map(\.address) ?? [])
            logged.code = summary?.rawCode
            logged.server = server
            record(logged)
            completion(answer)
        case let .failure(error):
            logged.outcome = .failed(error.localizedDescription)
            logged.winner = nil
            record(logged)
            completion(query.reply(.serverFailure))
        }
    }

    /// The network's servers (or a VPN's, or an exception's own), one after another until one answers. Each one asked
    /// counts toward its own figures, as `role`'s.
    private func askNetwork(_ query: DNSQuery, servers: [String], role: DNSStatusReport.PlainServer.Role, overTCP: Bool,
                            completion: @escaping @Sendable (Result<(answer: Data, server: String?), Error>) -> Void) {
        guard let server = servers.first else { return completion(.failure(DNSUpstreamError.noAddress)) }
        let began = Date()
        let connection = ConnectionNote()
        PlainDNS.ask(query.raw, server: server, overTCP: overTCP, queue: queue, connected: { connection.set($0) }) { [self] result in
            switch result {
            case let .success(answer):
                activity.plainLookup(server, role: role, milliseconds: Date().timeIntervalSince(began) * 1000, failure: nil,
                                     connection: connection.details)
                completion(.success((answer, server)))
            case let .failure(error):
                activity.plainLookup(server, role: role, milliseconds: nil, failure: error.localizedDescription, connection: connection.details)
                if servers.count > 1 {
                    askNetwork(query, servers: Array(servers.dropFirst()), role: role, overTCP: overTCP, completion: completion)
                } else {
                    completion(.failure(error))
                }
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

    /// Looks a name up through a server, as the proxy would (its pins checked, signed in): the well-known one, which
    /// must have an address; one made up, which no cache can answer, so the server looks it up all the way and finds it
    /// doesn't exist; or one the person typed.
    func test(_ server: DNSServer, name: String = DNSTestName.wellKnown, completion: @escaping @Sendable (DNSTestResult) -> Void) {
        if let problem = server.problem { return completion(DNSTestResult(succeeded: false, message: problem, name: name)) }
        guard let ascii = DNSTestName.ascii(name) else {
            return completion(DNSTestResult(succeeded: false, message: "“\(name)” isn’t a name that can be looked up.", name: name))
        }
        guard let upstream = DNSUpstreams.make(server, queue: queue) else {
            return completion(DNSTestResult(succeeded: false, message: "GuardDog can’t reach that kind of server.", name: ascii))
        }
        let began = Date()
        let query = DNSQuery.make(name: ascii, type: DNSRecordType.a, id: UInt16.random(in: 1...UInt16.max))
        upstream.ask(query) { result in
            let took = Date().timeIntervalSince(began) * 1000
            upstream.close()
            switch result {
            case let .success(answer):
                completion(DNSTestResult.reading(answer, name: ascii, milliseconds: took, expectsName: ascii == DNSTestName.wellKnown))
            case let .failure(error):
                completion(DNSTestResult(succeeded: false, message: error.localizedDescription, name: ascii))
            }
        }
    }
}

/// What the log says of a lookup, as it's answered.
private struct Logged: Sendable {
    var outcome: DNSOutcome
    var answeredBy: String
    var encrypted: Bool
    var fellBack = false
    /// The server's response code.
    var code: UInt8?
    /// The address of the server that answered, unencrypted.
    var server: String?
    /// The chosen server whose answer was taken.
    var winner: Int?
}

/// A connection's details, heard once it's ready, kept for when its lookup ends.
private final class ConnectionNote: @unchecked Sendable {
    private let lock = NSLock()
    private var value: DNSConnectionDetails?

    var details: DNSConnectionDetails? { lock.withLock { value } }

    func set(_ details: DNSConnectionDetails) { lock.withLock { value = details } }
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
