import Foundation

/// Where a connection's host name came from.
public enum HostnameSource: String, Codable, Sendable {
    /// The app gave it to macOS (a URL, URLSession, Network.framework).
    case flow
    /// A DNS answer GuardDog saw for the connection's address.
    case dns
    /// The server name in the connection's TLS greeting.
    case tls
    /// The Host header of the connection's first HTTP request.
    case http

    public var title: String {
        switch self {
        case .flow: "Given by the app"
        case .dns: "From a DNS answer"
        case .tls: "From the TLS greeting"
        case .http: "From the HTTP request"
        }
    }
}

/// A DNS message, read from the bytes on the wire: its question, and the addresses its answers give, following any
/// aliases (CNAME records) back to the name that was asked for.
public struct DNSMessage: Sendable, Equatable {
    public struct Answer: Sendable, Equatable {
        /// The name that was asked for.
        public var name: String
        public var address: String
        public var ttl: UInt32
    }

    public var id: UInt16
    public var isResponse: Bool
    public var questions: [String]
    public var answers: [Answer]

    /// Reads one message (UDP), or nil if the bytes aren't one.
    public init?(_ data: Data) {
        let bytes = [UInt8](data)
        guard bytes.count >= 12 else { return nil }
        var reader = Reader(bytes: bytes, offset: 12)
        id = UInt16(bytes[0]) << 8 | UInt16(bytes[1])
        isResponse = bytes[2] & 0x80 != 0
        let questionCount = Int(bytes[4]) << 8 | Int(bytes[5])
        let answerCount = Int(bytes[6]) << 8 | Int(bytes[7])
        guard questionCount <= 16, answerCount <= 512 else { return nil }
        var questions: [String] = []
        for _ in 0..<questionCount {
            guard let name = reader.name(), reader.skip(4) else { return nil }
            questions.append(name)
        }
        var aliases: [String: String] = [:]
        var records: [(owner: String, address: String, ttl: UInt32)] = []
        for _ in 0..<answerCount {
            guard let owner = reader.name(), let type = reader.uint16(), reader.skip(2), let ttl = reader.uint32(),
                  let length = reader.uint16(), reader.offset + Int(length) <= bytes.count else { return nil }
            let start = reader.offset
            switch type {
            case 1 where length == 4:
                records.append((owner, bytes[start..<start + 4].map(String.init).joined(separator: "."), ttl))
            case 28 where length == 16:
                records.append((owner, IPAddress(bytes: Array(bytes[start..<start + 16])).description, ttl))
            case 5:
                var target = Reader(bytes: bytes, offset: start)
                if let alias = target.name() { aliases[alias] = owner }
            default:
                break
            }
            reader.offset = start + Int(length)
        }
        self.questions = questions
        // Each address belongs to the name that was asked for: follow aliases back from the record's owner.
        answers = records.map { record in
            var name = record.owner
            var hops = 0
            while let previous = aliases[name], hops < 16 {
                name = previous
                hops += 1
            }
            return Answer(name: name, address: record.address, ttl: record.ttl)
        }
    }

    /// Reads names (with their compression pointers) and numbers from a message.
    private struct Reader {
        let bytes: [UInt8]
        var offset: Int

        mutating func skip(_ count: Int) -> Bool {
            guard offset + count <= bytes.count else { return false }
            offset += count
            return true
        }

        mutating func uint16() -> UInt16? {
            guard offset + 2 <= bytes.count else { return nil }
            defer { offset += 2 }
            return UInt16(bytes[offset]) << 8 | UInt16(bytes[offset + 1])
        }

        mutating func uint32() -> UInt32? {
            guard let high = uint16(), let low = uint16() else { return nil }
            return UInt32(high) << 16 | UInt32(low)
        }

        mutating func name() -> String? {
            var labels: [String] = []
            var position = offset
            var jumped = false
            var jumps = 0
            while true {
                guard position < bytes.count else { return nil }
                let length = Int(bytes[position])
                if length == 0 {
                    if !jumped { offset = position + 1 }
                    break
                }
                if length & 0xC0 == 0xC0 {
                    guard position + 1 < bytes.count, jumps < 32 else { return nil }
                    let target = (length & 0x3F) << 8 | Int(bytes[position + 1])
                    if !jumped { offset = position + 2 }
                    jumped = true
                    jumps += 1
                    position = target
                    continue
                }
                guard length <= 63, position + 1 + length <= bytes.count else { return nil }
                labels.append(String(decoding: bytes[position + 1..<position + 1 + length], as: UTF8.self))
                position += 1 + length
                guard labels.count <= 127 else { return nil }
            }
            return labels.joined(separator: ".").lowercased()
        }
    }
}

/// The name a connection names in its first bytes: the server name of a TLS greeting (ClientHello), or the Host header
/// of an HTTP request.
public enum FirstBytes {
    /// The most of a connection's first bytes worth reading for a name.
    public static let peekLength = 2_048

    /// The most bytes worth waiting for: a TLS greeting fills at most one record.
    public static let longestGreeting = 16_384 + 5

    /// How many bytes the greeting the data starts with takes, when it's a TLS record that hasn't all arrived yet: a
    /// greeting with large keys can take more than `peekLength`. Nil when there's nothing more worth waiting for.
    public static func lengthNeeded(_ data: Data) -> Int? {
        let bytes = [UInt8](data.prefix(5))
        guard bytes.count == 5, bytes[0] == 0x16, bytes[1] == 0x03 else { return nil }
        let needed = 5 + (Int(bytes[3]) << 8 | Int(bytes[4]))
        return needed > data.count && needed <= longestGreeting ? needed : nil
    }

    public static func serverName(in data: Data) -> (name: String, source: HostnameSource)? {
        if let name = tlsServerName(in: data) { return (name, .tls) }
        if let name = httpHost(in: data) { return (name, .http) }
        return nil
    }

    /// The server name (SNI) in a TLS ClientHello, if the bytes start with one.
    public static func tlsServerName(in data: Data) -> String? {
        let bytes = [UInt8](data.prefix(16_384 + 5))
        // A handshake record, then a ClientHello.
        guard bytes.count > 43, bytes[0] == 0x16, bytes[1] == 0x03, bytes[5] == 0x01 else { return nil }
        var offset = 9 + 2 + 32 // record header 5, handshake header 4, version 2, random 32
        func byte(_ at: Int) -> Int? { at < bytes.count ? Int(bytes[at]) : nil }
        func short(_ at: Int) -> Int? {
            guard let high = byte(at), let low = byte(at + 1) else { return nil }
            return high << 8 | low
        }
        guard let session = byte(offset) else { return nil }
        offset += 1 + session
        guard let suites = short(offset) else { return nil }
        offset += 2 + suites
        guard let compression = byte(offset) else { return nil }
        offset += 1 + compression
        guard let extensionsLength = short(offset) else { return nil }
        offset += 2
        let end = min(bytes.count, offset + extensionsLength)
        while offset + 4 <= end {
            guard let type = short(offset), let length = short(offset + 2) else { return nil }
            let body = offset + 4
            if type == 0 {
                // server_name: a list, each entry a type (0 = host name) and a name.
                guard let listLength = short(body) else { return nil }
                var entry = body + 2
                let listEnd = min(end, body + 2 + listLength)
                while entry + 3 <= listEnd {
                    guard let kind = byte(entry), let nameLength = short(entry + 1), entry + 3 + nameLength <= bytes.count else { return nil }
                    if kind == 0 {
                        let name = String(decoding: bytes[entry + 3..<entry + 3 + nameLength], as: UTF8.self)
                        return FlowFacts.cleanHostname(name)
                    }
                    entry += 3 + nameLength
                }
                return nil
            }
            offset = body + length
        }
        return nil
    }

    /// The Host header of an HTTP/1 request, if the bytes start with one.
    public static func httpHost(in data: Data) -> String? {
        let head = String(decoding: data.prefix(peekLength), as: UTF8.self)
        let methods = ["GET ", "POST ", "HEAD ", "PUT ", "DELETE ", "OPTIONS ", "PATCH ", "CONNECT "]
        guard methods.contains(where: head.hasPrefix) else { return nil }
        for line in head.split(separator: "\r\n").dropFirst() {
            guard line.lowercased().hasPrefix("host:") else { continue }
            var host = line.dropFirst(5).trimmingCharacters(in: .whitespaces)
            // Drop a port, but not from an IPv6 address in brackets.
            if host.hasPrefix("[") {
                host = String(host.dropFirst().prefix { $0 != "]" })
            } else if let colon = host.lastIndex(of: ":") {
                host = String(host[..<colon])
            }
            return FlowFacts.cleanHostname(host)
        }
        return nil
    }
}

/// One of macOS's resolver's lookups, as the filter sees it go by: the queries the resolver sends, and what comes back.
/// An answer counts only when it answers a query sent on the same connection, by its ID and question, and only the
/// first time, as the resolver itself takes it. Over TCP each message is read whole, in order, from where the last one
/// ended, however the bytes are handed over. So no one can name an address by sending an answer nobody asked for, or by
/// hiding one inside another answer's record data.
public struct ResolverLookup: Sendable {
    /// The most queries waiting for an answer on one connection: the oldest are forgotten beyond it.
    public static let waitingLimit = 256

    private struct Query: Hashable, Sendable {
        var id: UInt16
        var questions: [String]
    }

    /// One way of a TCP connection: what's been read of it so far, and the message being put together.
    private struct Stream: Sendable {
        var read = 0
        var unframer = DNSFraming.Unframer()
    }

    private let isStream: Bool
    private var outbound = Stream()
    private var inbound = Stream()
    private var waiting: Set<Query> = []
    private var waitingOrder: [Query] = []
    /// Whether what goes by can still be read as DNS: once it can't (a gap in a stream, or bytes that aren't DNS),
    /// nothing more is learned from it.
    public private(set) var isReadable = true

    /// `isStream`: DNS over TCP, each message after its length in two bytes; otherwise each datagram is one message.
    public init(isStream: Bool) {
        self.isStream = isStream
    }

    /// The resolver sent these bytes, which start `offset` bytes into what it sent.
    public mutating func sent(_ data: Data, at offset: Int) {
        guard isReadable, let messages = isStream ? Self.messages(in: data, at: offset, stream: &outbound) : Self.datagram(data) else {
            isReadable = false
            return
        }
        for message in messages where !message.isResponse {
            let query = Query(id: message.id, questions: message.questions)
            guard waiting.insert(query).inserted else { continue }
            waitingOrder.append(query)
            if waitingOrder.count > Self.waitingLimit { waiting.remove(waitingOrder.removeFirst()) }
        }
    }

    /// The resolver received these bytes, which start `offset` bytes into what it received: the answers among them to
    /// queries it sent and hasn't had answered.
    public mutating func received(_ data: Data, at offset: Int) -> [DNSMessage] {
        guard isReadable, let messages = isStream ? Self.messages(in: data, at: offset, stream: &inbound) : Self.datagram(data) else {
            isReadable = false
            return []
        }
        return messages.filter { message in
            guard message.isResponse, waiting.remove(Query(id: message.id, questions: message.questions)) != nil else { return false }
            waitingOrder.removeAll { $0.id == message.id && $0.questions == message.questions }
            return true
        }
    }

    /// The message a datagram is, if it is one.
    private static func datagram(_ data: Data) -> [DNSMessage]? {
        DNSMessage(data).map { [$0] } ?? []
    }

    /// The messages a stream's bytes complete; nil when they can't be DNS. Bytes already read are skipped, and bytes
    /// that start past what was read leave a gap that can't be followed.
    private static func messages(in data: Data, at offset: Int, stream: inout Stream) -> [DNSMessage]? {
        let end = offset + data.count
        guard offset >= 0, offset <= stream.read else { return nil }
        guard end > stream.read else { return [] }
        let fresh = Data(data.suffix(end - stream.read))
        stream.read = end
        return stream.unframer.take(fresh)?.compactMap { DNSMessage($0) }
    }
}

/// The names DNS answers gave for addresses, so a connection to an address can be named by the name that led to it.
/// Names are kept a while after their answer says to stop using them (apps hold on to addresses longer than they're
/// told), the latest first. When GuardDog's DNS proxy answered the lookup, the app it was for is kept too, so a
/// connection is named by its own app's lookup before another's (two apps can reach the same address under different
/// names). Safe to use from any thread.
public final class NameCache: @unchecked Sendable {
    private struct Entry {
        var name: String
        var until: Date
        /// The apps (by identity key) whose lookups gave it.
        var apps: Set<String> = []
    }

    private let lock = NSLock()
    private var names: [String: [Entry]] = [:]
    private var order: [String] = []
    private let capacity: Int
    /// How long a name is kept at least, whatever its answer says.
    public static let minimumKeep: TimeInterval = 60 * 60

    public init(capacity: Int = 20_000) {
        self.capacity = capacity
    }

    /// Takes in a DNS response's answers.
    public func learn(_ message: DNSMessage, app: String? = nil, at date: Date = Date()) {
        guard message.isResponse else { return }
        for answer in message.answers { learn(name: answer.name, address: answer.address, ttl: TimeInterval(answer.ttl), app: app, at: date) }
    }

    public func learn(name: String, address: String, ttl: TimeInterval, app: String? = nil, at date: Date = Date()) {
        guard let name = FlowFacts.cleanHostname(name), let address = IPAddress(address)?.description else { return }
        let until = date.addingTimeInterval(max(ttl, Self.minimumKeep))
        lock.withLock {
            var entries = names[address] ?? []
            if entries.isEmpty { order.append(address) }
            var apps = entries.first { $0.name == name }?.apps ?? []
            if let app { apps.insert(app) }
            entries.removeAll { $0.name == name }
            entries.insert(Entry(name: name, until: until, apps: apps), at: 0)
            names[address] = Array(entries.prefix(4))
            if order.count > capacity {
                for old in order.prefix(order.count - capacity) { names.removeValue(forKey: old) }
                order.removeFirst(order.count - capacity)
            }
        }
    }

    /// The latest name for an address that's still kept: the latest the app looked up, if it did.
    public func name(for address: String, app: String? = nil, at date: Date = Date()) -> String? {
        let address = IPAddress(address)?.description ?? address
        return lock.withLock {
            let kept = names[address]?.filter { $0.until > date } ?? []
            if let app, let own = kept.first(where: { $0.apps.contains(app) }) { return own.name }
            return kept.first?.name
        }
    }

    /// Every name kept for an address, the latest first.
    public func names(for address: String, at date: Date = Date()) -> [String] {
        let address = IPAddress(address)?.description ?? address
        return lock.withLock { names[address]?.filter { $0.until > date }.map(\.name) ?? [] }
    }

    public var count: Int { lock.withLock { names.count } }
}
