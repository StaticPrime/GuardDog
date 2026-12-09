import Foundation
import GuardDogKit
import Network
import os

// The ways GuardDog's DNS proxy reaches a DNS server: plain DNS to the network's servers (UDP, or TCP for a lookup that
// came over TCP), DNS over TLS on one connection kept open, DNS over HTTPS through URLSession (HTTP/2), and DNS over QUIC
// with a stream for each lookup.

enum DNSUpstreamError: Error, LocalizedError {
    case timedOut
    case closed
    case notDNS
    case noAddress

    var errorDescription: String? {
        switch self {
        case .timedOut: "The server didn’t answer in time."
        case .closed: "The server closed the connection."
        case .notDNS: "The server’s answer isn’t a DNS message."
        case .noAddress: "The server has no address to reach it at."
        }
    }
}

typealias DNSCompletion = @Sendable (Result<Data, Error>) -> Void

/// A server lookups can be sent to: the answer comes back with the query's own ID.
protocol DNSUpstream: AnyObject, Sendable {
    func ask(_ query: Data, completion: @escaping DNSCompletion)
    func close()
}

/// Calls a completion once, whatever finishes first (the answer, a failure, the timer), then cleans up.
final class Once: @unchecked Sendable {
    private let lock = NSLock()
    private var completion: DNSCompletion?
    var onFinish: (@Sendable () -> Void)?

    init(_ completion: @escaping DNSCompletion) {
        self.completion = completion
    }

    func finish(_ result: Result<Data, Error>) {
        let (call, cleanup) = lock.withLock { () -> (DNSCompletion?, (@Sendable () -> Void)?) in
            defer { completion = nil; onFinish = nil }
            return (completion, onFinish)
        }
        guard let call else { return }
        cleanup?()
        call(result)
    }
}

enum DNSEndpoints {
    /// The server's endpoint: its first address (so its name needn't be looked up), else its name.
    static func endpoint(_ server: DNSServer) -> NWEndpoint? {
        let port = NWEndpoint.Port(rawValue: server.effectivePort) ?? 853
        if let address = server.addresses.first(where: { IPAddress($0) != nil }) {
            return .hostPort(host: NWEndpoint.Host(address), port: port)
        }
        guard let name = server.serverName else { return nil }
        return .hostPort(host: NWEndpoint.Host(name), port: port)
    }

    static func tlsOptions(_ options: sec_protocol_options_t, serverName: String?) {
        if let serverName { sec_protocol_options_set_tls_server_name(options, serverName) }
        sec_protocol_options_set_min_tls_protocol_version(options, .TLSv12)
    }
}

// MARK: Plain DNS

/// One lookup to one of the network's servers, unencrypted, on a connection of its own.
enum PlainDNS {
    static func ask(_ query: Data, server: String, overTCP: Bool, timeout: TimeInterval = ResolverPool.timeout, queue: DispatchQueue,
                    completion: @escaping DNSCompletion) {
        let once = Once(completion)
        guard let id = DNSMessageID.read(query) else { return once.finish(.failure(DNSUpstreamError.notDNS)) }
        let connection = NWConnection(host: NWEndpoint.Host(server), port: 53, using: overTCP ? .tcp : .udp)
        once.onFinish = { connection.cancel() }
        connection.stateUpdateHandler = { state in
            switch state {
            case let .failed(error), let .waiting(error): once.finish(.failure(error))
            case .cancelled: once.finish(.failure(DNSUpstreamError.closed))
            default: break
            }
        }
        connection.start(queue: queue)
        connection.send(content: overTCP ? DNSFraming.framed(query) : query, completion: .contentProcessed { error in
            if let error { once.finish(.failure(error)) }
        })
        if overTCP {
            receiveStream(connection, unframer: DNSFraming.Unframer(), id: id, once: once)
        } else {
            receiveDatagram(connection, id: id, once: once)
        }
        queue.asyncAfter(deadline: .now() + timeout) { once.finish(.failure(DNSUpstreamError.timedOut)) }
    }

    private static func receiveDatagram(_ connection: NWConnection, id: UInt16, once: Once) {
        connection.receiveMessage { data, _, _, error in
            if let error { return once.finish(.failure(error)) }
            guard let data else { return once.finish(.failure(DNSUpstreamError.closed)) }
            // An answer to something else (a late one, or a spoof): keep waiting.
            guard DNSMessageID.read(data) == id, DNSAnswerSummary(data) != nil else { return receiveDatagram(connection, id: id, once: once) }
            once.finish(.success(data))
        }
    }

    private static func receiveStream(_ connection: NWConnection, unframer: DNSFraming.Unframer, id: UInt16, once: Once) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65_537) { data, _, isComplete, error in
            if let error { return once.finish(.failure(error)) }
            var unframer = unframer
            if let data, let messages = unframer.take(data) {
                if let answer = messages.first(where: { DNSMessageID.read($0) == id }) { return once.finish(.success(answer)) }
            } else if data != nil {
                return once.finish(.failure(DNSUpstreamError.notDNS))
            }
            if isComplete { return once.finish(.failure(DNSUpstreamError.closed)) }
            receiveStream(connection, unframer: unframer, id: id, once: once)
        }
    }
}

// MARK: DNS over TLS

/// A DNS-over-TLS server, on one connection kept open while it's used: lookups are sent one after another, each with an
/// ID of this connection's, and answers matched back by it.
final class TLSUpstream: DNSUpstream, @unchecked Sendable {
    private let server: DNSServer
    private let queue: DispatchQueue
    private let log = Logger(subsystem: "com.pugglesoft.GuardDog.Filter", category: "DNS")
    // On `queue`:
    private var connection: NWConnection?
    private var isReady = false
    private var unsent: [Data] = []
    private var pending: [UInt16: (id: UInt16, once: Once)] = [:]
    private var unframer = DNSFraming.Unframer()
    private var nextID = UInt16.random(in: 0...UInt16.max)
    private var lastUsed = Date()
    /// A connection unused this long is closed.
    private static let idle: TimeInterval = 30

    init(server: DNSServer, queue: DispatchQueue) {
        self.server = server
        self.queue = queue
    }

    func ask(_ query: Data, completion: @escaping DNSCompletion) {
        let once = Once(completion)
        queue.async { [self] in
            guard let id = DNSMessageID.read(query) else { return once.finish(.failure(DNSUpstreamError.notDNS)) }
            nextID &+= 1
            let wire = nextID
            pending[wire] = (id, once)
            lastUsed = Date()
            once.onFinish = { [weak self] in
                guard let self else { return }
                self.queue.async { self.pending.removeValue(forKey: wire) }
            }
            let framed = DNSFraming.framed(DNSMessageID.replacing(wire, in: query))
            if isReady, let connection {
                send(framed, on: connection)
            } else {
                unsent.append(framed)
                connect()
            }
            queue.asyncAfter(deadline: .now() + ResolverPool.timeout) { once.finish(.failure(DNSUpstreamError.timedOut)) }
        }
    }

    private func connect() {
        guard connection == nil else { return }
        guard let endpoint = DNSEndpoints.endpoint(server) else { return failAll(DNSUpstreamError.noAddress) }
        let tls = NWProtocolTLS.Options()
        DNSEndpoints.tlsOptions(tls.securityProtocolOptions, serverName: server.serverName)
        let tcp = NWProtocolTCP.Options()
        tcp.noDelay = true
        let connection = NWConnection(to: endpoint, using: NWParameters(tls: tls, tcp: tcp))
        self.connection = connection
        unframer = DNSFraming.Unframer()
        connection.stateUpdateHandler = { [weak self, weak connection] state in
            guard let self, let connection else { return }
            switch state {
            case .ready:
                isReady = true
                for framed in unsent { send(framed, on: connection) }
                unsent.removeAll()
                receive(on: connection)
                scheduleIdleCheck()
            case let .failed(error), let .waiting(error):
                log.error("DNS over TLS to \(self.server.name, privacy: .public): \(error.localizedDescription, privacy: .public)")
                drop(connection, error: error)
            case .cancelled:
                drop(connection, error: DNSUpstreamError.closed)
            default:
                break
            }
        }
        connection.start(queue: queue)
    }

    private func send(_ framed: Data, on connection: NWConnection) {
        connection.send(content: framed, completion: .contentProcessed { [weak self] error in
            if let error { self?.drop(connection, error: error) }
        })
    }

    private func receive(on connection: NWConnection) {
        connection.receive(minimumIncompleteLength: 2, maximumLength: 65_537) { [weak self] data, _, isComplete, error in
            guard let self, connection === self.connection else { return }
            if let data {
                guard let messages = unframer.take(data) else { return drop(connection, error: DNSUpstreamError.notDNS) }
                for message in messages {
                    guard let wire = DNSMessageID.read(message), let waiting = pending.removeValue(forKey: wire) else { continue }
                    waiting.once.finish(.success(DNSMessageID.replacing(waiting.id, in: message)))
                }
            }
            if let error { return drop(connection, error: error) }
            if isComplete { return drop(connection, error: DNSUpstreamError.closed) }
            receive(on: connection)
        }
    }

    private func drop(_ connection: NWConnection, error: Error) {
        guard connection === self.connection else { return }
        connection.stateUpdateHandler = nil
        connection.cancel()
        self.connection = nil
        isReady = false
        failAll(error)
    }

    private func failAll(_ error: Error) {
        let waiting = pending.values.map(\.once)
        pending.removeAll()
        unsent.removeAll()
        for once in waiting { once.finish(.failure(error)) }
    }

    private func scheduleIdleCheck() {
        queue.asyncAfter(deadline: .now() + Self.idle) { [weak self] in
            guard let self, let connection else { return }
            if pending.isEmpty, Date().timeIntervalSince(lastUsed) >= Self.idle {
                drop(connection, error: DNSUpstreamError.closed)
            } else {
                scheduleIdleCheck()
            }
        }
    }

    func close() {
        queue.async { [self] in
            if let connection { drop(connection, error: DNSUpstreamError.closed) }
        }
    }
}

// MARK: DNS over HTTPS

/// A DNS-over-HTTPS server, through URLSession (which keeps the connection open and speaks HTTP/2).
final class HTTPSUpstream: DNSUpstream, @unchecked Sendable {
    private let url: URL
    private let session: URLSession

    init?(server: DNSServer) {
        guard let url = server.url, url.scheme?.lowercased() == "https" else { return nil }
        self.url = url
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = ResolverPool.timeout
        configuration.timeoutIntervalForResource = ResolverPool.timeout
        configuration.waitsForConnectivity = false
        configuration.httpMaximumConnectionsPerHost = 2
        configuration.urlCache = nil
        configuration.httpCookieStorage = nil
        configuration.httpAdditionalHeaders = ["User-Agent": "GuardDog"]
        session = URLSession(configuration: configuration, delegate: NoRedirects(), delegateQueue: nil)
    }

    func ask(_ query: Data, completion: @escaping DNSCompletion) {
        guard let id = DNSMessageID.read(query) else { return completion(.failure(DNSUpstreamError.notDNS)) }
        session.dataTask(with: DNSOverHTTPS.request(query, to: url, timeout: ResolverPool.timeout)) { data, response, error in
            if let error { return completion(.failure(error)) }
            completion(DNSOverHTTPS.answer(data ?? Data(), response: response, id: id).mapError { $0 })
        }.resume()
    }

    func close() {
        session.invalidateAndCancel()
    }
}

/// DNS over HTTPS answers where it's asked: a redirect isn't followed.
private final class NoRedirects: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

// MARK: DNS over QUIC

/// A DNS-over-QUIC server: one QUIC connection, a stream for each lookup.
final class QUICUpstream: DNSUpstream, @unchecked Sendable {
    private let server: DNSServer
    private let queue: DispatchQueue
    private let log = Logger(subsystem: "com.pugglesoft.GuardDog.Filter", category: "DNS")
    // On `queue`:
    private var group: NWConnectionGroup?
    private var isReady = false
    private var unsent: [(Data, UInt16, Once)] = []

    init(server: DNSServer, queue: DispatchQueue) {
        self.server = server
        self.queue = queue
    }

    func ask(_ query: Data, completion: @escaping DNSCompletion) {
        let once = Once(completion)
        queue.async { [self] in
            guard let id = DNSMessageID.read(query) else { return once.finish(.failure(DNSUpstreamError.notDNS)) }
            queue.asyncAfter(deadline: .now() + ResolverPool.timeout) { once.finish(.failure(DNSUpstreamError.timedOut)) }
            if isReady, let group {
                stream(query, id: id, once: once, in: group)
            } else {
                unsent.append((query, id, once))
                connect()
            }
        }
    }

    private func connect() {
        guard group == nil else { return }
        guard let endpoint = DNSEndpoints.endpoint(server) else { return failAll(DNSUpstreamError.noAddress) }
        let quic = NWProtocolQUIC.Options(alpn: [DNSOverQUIC.alpn])
        DNSEndpoints.tlsOptions(quic.securityProtocolOptions, serverName: server.serverName)
        quic.idleTimeout = 30_000
        let group = NWConnectionGroup(with: NWMultiplexGroup(to: endpoint), using: NWParameters(quic: quic))
        self.group = group
        group.stateUpdateHandler = { [weak self, weak group] state in
            guard let self, let group else { return }
            switch state {
            case .ready:
                isReady = true
                let waiting = unsent
                unsent.removeAll()
                for (query, id, once) in waiting { stream(query, id: id, once: once, in: group) }
            case let .failed(error), let .waiting(error):
                log.error("DNS over QUIC to \(self.server.name, privacy: .public): \(error.localizedDescription, privacy: .public)")
                drop(group, error: error)
            case .cancelled:
                drop(group, error: DNSUpstreamError.closed)
            default:
                break
            }
        }
        group.start(queue: queue)
    }

    private func stream(_ query: Data, id: UInt16, once: Once, in group: NWConnectionGroup) {
        guard let stream = NWConnection(from: group) else { return once.finish(.failure(DNSUpstreamError.closed)) }
        once.onFinish = { stream.cancel() }
        stream.stateUpdateHandler = { state in
            switch state {
            case let .failed(error): once.finish(.failure(error))
            default: break
            }
        }
        stream.start(queue: queue)
        stream.send(content: DNSOverQUIC.request(query), contentContext: .finalMessage, isComplete: true, completion: .contentProcessed { error in
            if let error { once.finish(.failure(error)) }
        })
        receive(stream, unframer: DNSFraming.Unframer(), id: id, once: once)
    }

    private func receive(_ stream: NWConnection, unframer: DNSFraming.Unframer, id: UInt16, once: Once) {
        stream.receive(minimumIncompleteLength: 1, maximumLength: 65_537) { [weak self] data, _, isComplete, error in
            if let error { return once.finish(.failure(error)) }
            var unframer = unframer
            if let data {
                guard let messages = unframer.take(data) else { return once.finish(.failure(DNSUpstreamError.notDNS)) }
                if let answer = messages.first { return once.finish(.success(DNSMessageID.replacing(id, in: answer))) }
            }
            if isComplete { return once.finish(.failure(DNSUpstreamError.closed)) }
            self?.receive(stream, unframer: unframer, id: id, once: once)
        }
    }

    private func drop(_ group: NWConnectionGroup, error: Error) {
        guard group === self.group else { return }
        group.stateUpdateHandler = nil
        group.cancel()
        self.group = nil
        isReady = false
        failAll(error)
    }

    private func failAll(_ error: Error) {
        let waiting = unsent
        unsent.removeAll()
        for (_, _, once) in waiting { once.finish(.failure(error)) }
    }

    func close() {
        queue.async { [self] in
            if let group { drop(group, error: DNSUpstreamError.closed) }
        }
    }
}

// MARK: Plain DNS to a chosen server

/// A server given by address, unencrypted.
final class PlainUpstream: DNSUpstream, @unchecked Sendable {
    private let server: DNSServer
    private let queue: DispatchQueue

    init(server: DNSServer, queue: DispatchQueue) {
        self.server = server
        self.queue = queue
    }

    func ask(_ query: Data, completion: @escaping DNSCompletion) {
        guard let address = server.addresses.first else { return completion(.failure(DNSUpstreamError.noAddress)) }
        PlainDNS.ask(query, server: address, overTCP: false, queue: queue, completion: completion)
    }

    func close() {}
}

enum DNSUpstreams {
    static func make(_ server: DNSServer, queue: DispatchQueue) -> DNSUpstream? {
        switch server.transport {
        case .https: HTTPSUpstream(server: server)
        case .tls: TLSUpstream(server: server, queue: queue)
        case .quic: QUICUpstream(server: server, queue: queue)
        case .plain: PlainUpstream(server: server, queue: queue)
        }
    }
}
