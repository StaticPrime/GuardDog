import Foundation
import Network
import Testing
@testable import GuardDogKit

// MARK: - Framing

/// DNS over TCP, TLS and QUIC: each message after its two-byte length.
struct DNSFramingTests {
    static func message(_ size: Int, fill: UInt8 = 7) -> Data { Data(repeating: fill, count: size) }

    @Test("a message goes out after its length, in two bytes, high byte first")
    func framed() {
        #expect(DNSFraming.framed(Self.message(300)).prefix(2) == Data([0x01, 0x2C]))
        #expect(DNSFraming.framed(Self.message(300)).count == 302)
        #expect(DNSFraming.framed(Self.message(65_535)).prefix(2) == Data([0xFF, 0xFF]))
        #expect(DNSFraming.framed(Data([9])) == Data([0, 1, 9]))
    }

    @Test("a message split across reads comes out once all of it has, and the stream is empty again")
    func splitMessage() throws {
        let one = Self.message(30, fill: 1)
        let stream = DNSFraming.framed(one)
        var unframer = DNSFraming.Unframer()
        #expect(unframer.isEmpty)
        #expect(unframer.take(stream.prefix(1)) == [])
        #expect(unframer.take(stream.dropFirst(1).prefix(10)) == [])
        #expect(!unframer.isEmpty)
        #expect(unframer.take(stream.dropFirst(11)) == [one])
        #expect(unframer.isEmpty)
        #expect(unframer.take(Data()) == [])
    }

    @Test("several messages in one read all come out, in order, and the start of the next waits")
    func severalMessages() {
        let one = Self.message(12, fill: 1), two = Self.message(40, fill: 2), three = Self.message(25, fill: 3)
        let third = DNSFraming.framed(three)
        var unframer = DNSFraming.Unframer()
        #expect(unframer.take(DNSFraming.framed(one) + DNSFraming.framed(two) + third.prefix(3)) == [one, two])
        #expect(!unframer.isEmpty)
        #expect(unframer.take(third.dropFirst(3)) == [three])
        #expect(unframer.isEmpty)
    }

    @Test("a stream that can't be DNS is given up on: a message of length zero")
    func zeroLength() {
        var unframer = DNSFraming.Unframer()
        #expect(unframer.take(Data([0, 0, 1, 2])) == nil)
        var after = DNSFraming.Unframer()
        #expect(after.take(DNSFraming.framed(Self.message(12)) + Data([0, 0])) == nil, "even after a good one")
    }

    @Test("the largest message there can be still comes through, however it arrives; less than one message is ever held back")
    func largest() {
        let biggest = Self.message(65_535)
        let stream = DNSFraming.framed(biggest)
        #expect(stream.count == DNSFraming.Unframer.limit, "the limit is one whole message, length and all")
        var unframer = DNSFraming.Unframer()
        var delivered: [Data] = []
        var offset = 0
        while offset < stream.count {
            let chunk = stream[offset..<min(stream.count, offset + 4_096)]
            guard let messages = unframer.take(Data(chunk)) else { Issue.record("given up at \(offset)"); return }
            delivered += messages
            offset += chunk.count
        }
        #expect(delivered == [biggest] && unframer.isEmpty)
        // Two of them, and one byte more, in one read.
        var again = DNSFraming.Unframer()
        #expect(again.take(stream + stream + Data([0])) == [biggest, biggest])
        #expect(!again.isEmpty)
    }

    @Test("DNS over QUIC: the lookup with its ID set to 0, after its length")
    func quic() throws {
        let query = DNSQuery.make(name: "www.example.com", id: 0x4242)
        let request = DNSOverQUIC.request(query)
        #expect(request.count == query.count + 2)
        #expect(request.prefix(2) == Data([UInt8(query.count >> 8), UInt8(query.count & 0xFF)]))
        var unframer = DNSFraming.Unframer()
        let sent = try #require(unframer.take(request)?.first)
        #expect(DNSMessageID.read(sent) == 0 && sent.dropFirst(2) == query.dropFirst(2))
        #expect(DNSOverQUIC.alpn == "doq")
    }
}

// MARK: - DNS over HTTPS

/// A tiny HTTP/1.1 server on 127.0.0.1, on a port the system picks: it keeps each request it gets, answers as it's
/// told, and closes the connection after each answer.
final class LocalHTTPServer: @unchecked Sendable {
    struct Request: Sendable {
        var method: String
        var path: String
        /// By lowercased name.
        var headers: [String: String]
        var body: Data
    }

    struct Response: Sendable {
        var status: Int
        var contentType: String
        var body: Data
    }

    private let listener: NWListener
    private let queue = DispatchQueue(label: "LocalHTTPServer")
    private let lock = NSLock()
    private var received: [Request] = []
    private let respond: @Sendable (Request) -> Response

    init(respond: @escaping @Sendable (Request) -> Response) throws {
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        listener = try NWListener(using: parameters)
        self.respond = respond
    }

    var requests: [Request] { lock.withLock { received } }

    /// Starts listening, and gives the port once it is.
    func start() async throws -> UInt16 {
        listener.newConnectionHandler = { [self] connection in
            connection.start(queue: queue)
            receive(connection, buffer: Data())
        }
        let listener = listener
        let once = OnceFlag()
        return try await withCheckedThrowingContinuation { continuation in
            listener.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    if once.claim() { continuation.resume(returning: listener.port?.rawValue ?? 0) }
                case let .failed(error), let .waiting(error):
                    if once.claim() { continuation.resume(throwing: error) }
                case .cancelled:
                    if once.claim() { continuation.resume(throwing: CancellationError()) }
                default:
                    break
                }
            }
            listener.start(queue: queue)
        }
    }

    func stop() { listener.cancel() }

    private func receive(_ connection: NWConnection, buffer: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { [self] data, _, isComplete, error in
            var buffer = buffer
            if let data { buffer.append(data) }
            if let request = Self.parse(buffer) {
                lock.withLock { received.append(request) }
                connection.send(content: Self.encode(respond(request)), completion: .contentProcessed { _ in connection.cancel() })
            } else if isComplete || error != nil {
                connection.cancel()
            } else {
                receive(connection, buffer: buffer)
            }
        }
    }

    /// A whole request: its head, and as much body as its Content-Length says. Nil until all of it has come.
    static func parse(_ data: Data) -> Request? {
        guard let end = data.firstRange(of: Data("\r\n\r\n".utf8)) else { return nil }
        var lines = String(decoding: data[data.startIndex..<end.lowerBound], as: UTF8.self).components(separatedBy: "\r\n")
        let requestLine = lines.removeFirst().split(separator: " ")
        guard requestLine.count >= 2 else { return nil }
        var headers: [String: String] = [:]
        for line in lines {
            guard let colon = line.firstIndex(of: ":") else { continue }
            headers[line[..<colon].lowercased()] = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
        }
        let length = Int(headers["content-length"] ?? "0") ?? 0
        let body = data[end.upperBound...]
        guard body.count >= length else { return nil }
        return Request(method: String(requestLine[0]), path: String(requestLine[1]), headers: headers, body: Data(body.prefix(length)))
    }

    static func encode(_ response: Response) -> Data {
        let head = "HTTP/1.1 \(response.status) \(response.status == 200 ? "OK" : "Not OK")\r\n"
            + "Content-Type: \(response.contentType)\r\nContent-Length: \(response.body.count)\r\nConnection: close\r\n\r\n"
        return Data(head.utf8) + response.body
    }
}

/// True the first time only, from any thread.
final class OnceFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var done = false

    func claim() -> Bool {
        lock.withLock {
            defer { done = true }
            return !done
        }
    }
}

/// DNS over HTTPS (RFC 8484), the request and the reading of its answer, against a server on this Mac. The server
/// speaks plain HTTP: `DNSOverHTTPS.request` takes any URL, so the test gives it an http://127.0.0.1 one; that a
/// server needs an https:// address is `DNSServer.problem`'s to say, and tested there.
struct DNSOverHTTPSTests {
    static let answer = Data(DNSBytes.answer(id: 0))

    /// The server: "/busy" is unavailable, "/portal" a Wi-Fi sign-in page, "/echo" sends the lookup back, the rest
    /// answer.
    static func server() throws -> LocalHTTPServer {
        try LocalHTTPServer { request in
            switch request.path {
            case "/busy": LocalHTTPServer.Response(status: 503, contentType: "text/plain", body: Data("busy".utf8))
            case "/portal": LocalHTTPServer.Response(status: 200, contentType: "text/html; charset=utf-8", body: Data("<html>Sign in</html>".utf8))
            case "/echo": LocalHTTPServer.Response(status: 200, contentType: DNSOverHTTPS.contentType, body: request.body)
            default: LocalHTTPServer.Response(status: 200, contentType: DNSOverHTTPS.contentType, body: answer)
            }
        }
    }

    @Test("the request's shape: POST, a DNS message both ways, the lookup with its ID set to 0, not cached")
    func requestShape() throws {
        let query = DNSQuery.make(name: "www.example.com", id: 0x4242)
        let request = DNSOverHTTPS.request(query, to: URL(string: "https://dns.example.net/dns-query")!, timeout: 4)
        #expect(request.httpMethod == "POST" && request.url?.absoluteString == "https://dns.example.net/dns-query")
        #expect(request.value(forHTTPHeaderField: "Content-Type") == "application/dns-message")
        #expect(request.value(forHTTPHeaderField: "Accept") == "application/dns-message")
        #expect(request.timeoutInterval == 4 && request.cachePolicy == .reloadIgnoringLocalCacheData)
        let body = try #require(request.httpBody)
        #expect(DNSMessageID.read(body) == 0 && body.dropFirst(2) == query.dropFirst(2))
        #expect(DNSMessageID.read(query) == 0x4242, "the lookup itself is left alone")
    }

    @Test("a lookup POSTed to a server, and its answer read back with the lookup's own ID", .timeLimit(.minutes(1)))
    func roundTrip() async throws {
        let server = try Self.server()
        let port = try await server.start()
        defer { server.stop() }
        let session = URLSession(configuration: .ephemeral)
        defer { session.invalidateAndCancel() }

        let query = DNSQuery.make(name: "www.example.com", id: 0x4242)
        let url = try #require(URL(string: "http://127.0.0.1:\(port)/dns-query"))
        let (data, response) = try await session.data(for: DNSOverHTTPS.request(query, to: url))

        let received = try #require(server.requests.first)
        #expect(received.method == "POST" && received.path == "/dns-query")
        #expect(received.headers["content-type"] == "application/dns-message")
        #expect(received.headers["accept"] == "application/dns-message")
        #expect(received.headers["content-length"] == "\(query.count)")
        #expect(received.body == DNSMessageID.replacing(0, in: query))
        let asked = try #require(DNSQuery(received.body))
        #expect(asked.id == 0 && asked.name == "www.example.com" && asked.type == DNSRecordType.a)

        let answer = try DNSOverHTTPS.answer(data, response: response, id: 0x4242).get()
        #expect(DNSMessageID.read(answer) == 0x4242)
        #expect(answer.dropFirst(2) == Self.answer.dropFirst(2))
        let summary = try #require(DNSAnswerSummary(answer))
        #expect(summary.id == 0x4242 && summary.code == .noError && summary.addresses == DNSBytes.answers)
    }

    @Test("a server that isn't answering DNS is told apart: another status, a sign-in page, a lookup sent back", .timeLimit(.minutes(1)))
    func failures() async throws {
        let server = try Self.server()
        let port = try await server.start()
        defer { server.stop() }
        let session = URLSession(configuration: .ephemeral)
        defer { session.invalidateAndCancel() }
        let query = DNSQuery.make(name: "www.example.com", id: 0x4242)

        func ask(_ path: String) async throws -> Result<Data, DNSOverHTTPS.Failure> {
            let url = try #require(URL(string: "http://127.0.0.1:\(port)\(path)"))
            let (data, response) = try await session.data(for: DNSOverHTTPS.request(query, to: url))
            return DNSOverHTTPS.answer(data, response: response, id: 0x4242)
        }
        #expect(try await ask("/busy") == .failure(.status(503)))
        #expect(try await ask("/portal") == .failure(.notDNS))
        #expect(try await ask("/echo") == .failure(.notDNS), "a lookup isn't an answer")
        #expect(server.requests.map(\.path) == ["/busy", "/portal", "/echo"])
    }

    @Test("a server that signs in gets the user name and password with each lookup, at once (HTTP Basic); one that doesn't gets none", .timeLimit(.minutes(1)))
    func signingIn() async throws {
        let server = try Self.server()
        let port = try await server.start()
        defer { server.stop() }
        let session = URLSession(configuration: .ephemeral)
        defer { session.invalidateAndCancel() }
        let query = DNSQuery.make(name: "www.example.com", id: 0x4242)
        let url = try #require(URL(string: "http://127.0.0.1:\(port)/dns-query"))
        let account = DNSServer(name: "Home", transport: .https, url: url, username: "me", password: "pa:ss wörd")
        _ = try await session.data(for: DNSOverHTTPS.request(query, to: url, authorization: account.basicAuthorization))
        _ = try await session.data(for: DNSOverHTTPS.request(query, to: url))
        let received = server.requests
        #expect(received.count == 2)
        #expect(received.first?.headers["authorization"] == "Basic " + Data("me:pa:ss wörd".utf8).base64EncodedString())
        #expect(received.last?.headers["authorization"] == nil)
        #expect(DNSOverHTTPS.Failure.status(401).errorDescription == "The server wants a user name and password, or didn’t take the ones given (HTTP status 401).")
    }

    @Test("the answer's type is read as HTTP has it: any case, with parameters; anything but HTTP is refused")
    func headers() throws {
        let url = URL(string: "https://dns.example.net/dns-query")!
        func response(_ status: Int, _ type: String?) -> HTTPURLResponse? {
            HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/2", headerFields: type.map { ["Content-Type": $0] } ?? [:])
        }
        for type in ["application/dns-message", "Application/DNS-Message", "application/dns-message; charset=binary"] {
            let answer = try DNSOverHTTPS.answer(Self.answer, response: response(200, type), id: 7).get()
            #expect(DNSMessageID.read(answer) == 7, "\(type)")
        }
        #expect(DNSOverHTTPS.answer(Self.answer, response: response(200, nil), id: 7) == .failure(.notDNS))
        #expect(DNSOverHTTPS.answer(Self.answer, response: response(200, "application/json"), id: 7) == .failure(.notDNS))
        #expect(DNSOverHTTPS.answer(Data(), response: response(200, DNSOverHTTPS.contentType), id: 7) == .failure(.notDNS))
        #expect(DNSOverHTTPS.answer(Self.answer, response: response(404, DNSOverHTTPS.contentType), id: 7) == .failure(.status(404)))
        let notHTTP = URLResponse(url: url, mimeType: DNSOverHTTPS.contentType, expectedContentLength: 0, textEncodingName: nil)
        #expect(DNSOverHTTPS.answer(Self.answer, response: notHTTP, id: 7) == .failure(.notHTTP))
        #expect(DNSOverHTTPS.answer(Self.answer, response: nil, id: 7) == .failure(.notHTTP))
        #expect(DNSOverHTTPS.Failure.status(503).errorDescription == "The server answered with HTTP status 503.")
    }
}
