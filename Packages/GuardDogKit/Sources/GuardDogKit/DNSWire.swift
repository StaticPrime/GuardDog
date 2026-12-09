import Foundation

// DNS messages as GuardDog's DNS proxy handles them: the question a lookup asks, answers made up for names it blocks or
// lookups no server answered, message IDs changed and put back, and the framing DNS over TCP, TLS and QUIC use.

/// The record types a lookup asks for, by the names they're shown with.
public enum DNSRecordType {
    public static let a: UInt16 = 1
    public static let cname: UInt16 = 5
    public static let aaaa: UInt16 = 28
    public static let https: UInt16 = 65
    public static let opt: UInt16 = 41

    public static func name(_ type: UInt16) -> String {
        switch type {
        case 1: "A"
        case 2: "NS"
        case 5: "CNAME"
        case 6: "SOA"
        case 12: "PTR"
        case 15: "MX"
        case 16: "TXT"
        case 28: "AAAA"
        case 33: "SRV"
        case 64: "SVCB"
        case 65: "HTTPS"
        case 255: "ANY"
        default: "TYPE\(type)"
        }
    }
}

/// How a DNS server answered: the response code, from its header.
public enum DNSResponseCode: UInt8, Codable, Sendable {
    case noError = 0
    case formatError = 1
    case serverFailure = 2
    case nameError = 3
    case notImplemented = 4
    case refused = 5

    /// The code's name as DNS tools print it: "SERVFAIL".
    public static func mnemonic(_ code: UInt8) -> String {
        switch code {
        case 0: "NOERROR"
        case 1: "FORMERR"
        case 2: "SERVFAIL"
        case 3: "NXDOMAIN"
        case 4: "NOTIMP"
        case 5: "REFUSED"
        case 9: "NOTAUTH"
        case 16: "BADVERS"
        default: "RCODE \(code)"
        }
    }

    /// What a code other than "no error" and "no such name" says went wrong, in a sentence.
    public static func explanation(_ code: UInt8) -> String {
        switch code {
        case 1: "The server couldn’t read the lookup (FORMERR)."
        case 2: "The server couldn’t find an answer (SERVFAIL)."
        case 4: "The server doesn’t answer this kind of lookup (NOTIMP)."
        case 5: "The server refused to answer (REFUSED)."
        default: "The server answered with an error (\(mnemonic(code)))."
        }
    }
}

/// A lookup as an app's resolver sent it: its ID, its one question, and whether it asks for recursion.
public struct DNSQuery: Sendable, Equatable {
    public var id: UInt16
    /// The name asked about, lowercased, without the trailing dot.
    public var name: String
    public var type: UInt16
    public var recordClass: UInt16
    public var recursionDesired: Bool
    /// The message as it came.
    public var raw: Data

    /// Reads a query: a message that isn't a response, with exactly one question. Nil for anything else.
    public init?(_ data: Data) {
        let bytes = [UInt8](data)
        guard bytes.count >= 12, bytes.count <= 65_535 else { return nil }
        guard bytes[2] & 0x80 == 0 else { return nil }
        // Only standard queries (opcode 0).
        guard (bytes[2] >> 3) & 0x0F == 0 else { return nil }
        let questions = Int(bytes[4]) << 8 | Int(bytes[5])
        guard questions == 1 else { return nil }
        var reader = DNSReader(bytes: bytes, offset: 12)
        guard let name = reader.name(), let type = reader.uint16(), let recordClass = reader.uint16() else { return nil }
        id = UInt16(bytes[0]) << 8 | UInt16(bytes[1])
        self.name = name
        self.type = type
        self.recordClass = recordClass
        recursionDesired = bytes[2] & 0x01 != 0
        raw = data
    }

    public var typeName: String { DNSRecordType.name(type) }

    /// A query for a name, as a resolver would send it: recursion wanted, one question of class IN.
    public static func make(name: String, type: UInt16 = DNSRecordType.a, id: UInt16) -> Data {
        var bytes: [UInt8] = [UInt8(id >> 8), UInt8(id & 0xFF), 0x01, 0x00, 0, 1, 0, 0, 0, 0, 0, 0]
        for label in HostName.normalized(name).split(separator: ".") {
            let utf8 = Array(label.utf8.prefix(63))
            bytes.append(UInt8(utf8.count))
            bytes += utf8
        }
        bytes += [0, UInt8(type >> 8), UInt8(type & 0xFF), 0, 1]
        return Data(bytes)
    }

    /// The query's bytes up to the end of its question: header and question, with nothing after.
    var headerAndQuestion: [UInt8] {
        let bytes = [UInt8](raw)
        var reader = DNSReader(bytes: bytes, offset: 12)
        _ = reader.name()
        return Array(bytes[0..<min(bytes.count, reader.offset + 4)])
    }

    /// An answer made up here, with no records: "no such name" for a blocked name, "server failure" when no server
    /// answered, "refused" for what isn't answered at all. The question is repeated; anything after it is left out.
    public func reply(_ code: DNSResponseCode) -> Data {
        var bytes = headerAndQuestion
        guard bytes.count >= 12 else { return Data() }
        // QR, the query's opcode and RD kept, AA off, TC off; RA on; the response code.
        bytes[2] = 0x80 | (bytes[2] & 0x79)
        bytes[3] = 0x80 | code.rawValue
        // One question, no answers, authorities or additional records.
        bytes[4] = 0; bytes[5] = 1
        for index in 6..<12 { bytes[index] = 0 }
        return Data(bytes)
    }
}

/// A server's answer, as much of it as the proxy needs: the response code and the addresses it gives.
public struct DNSAnswerSummary: Sendable, Equatable {
    public var id: UInt16
    public var code: DNSResponseCode?
    /// The response code as it came, whether GuardDog knows it or not.
    public var rawCode: UInt8
    public var truncated: Bool
    /// The addresses, with the name each was asked for (aliases followed back).
    public var addresses: [DNSMessage.Answer]

    public init?(_ data: Data) {
        let bytes = [UInt8](data)
        guard bytes.count >= 12, bytes[2] & 0x80 != 0 else { return nil }
        id = UInt16(bytes[0]) << 8 | UInt16(bytes[1])
        rawCode = bytes[3] & 0x0F
        code = DNSResponseCode(rawValue: rawCode)
        truncated = bytes[2] & 0x02 != 0
        addresses = DNSMessage(data)?.answers ?? []
    }
}

/// Message IDs: a lookup goes to the server with an ID of the proxy's choosing, and its answer goes back with the ID the
/// app's resolver gave it.
public enum DNSMessageID {
    public static func read(_ data: Data) -> UInt16? {
        guard data.count >= 2 else { return nil }
        return UInt16(data[data.startIndex]) << 8 | UInt16(data[data.startIndex + 1])
    }

    public static func replacing(_ id: UInt16, in data: Data) -> Data {
        guard data.count >= 2 else { return data }
        var copy = Data(data)
        copy[copy.startIndex] = UInt8(id >> 8)
        copy[copy.startIndex + 1] = UInt8(id & 0xFF)
        return copy
    }
}

/// DNS over TCP, TLS and QUIC: each message after its length, in two bytes.
public enum DNSFraming {
    public static func framed(_ message: Data) -> Data {
        var data = Data([UInt8(message.count >> 8 & 0xFF), UInt8(message.count & 0xFF)])
        data.append(message)
        return data
    }

    /// Takes in a stream's bytes as they arrive, and gives back each whole message once all of it has.
    public struct Unframer: Sendable {
        private var buffer = Data()
        /// The most a stream may hold back before giving a message: more is an error.
        public static let limit = 65_537

        public init() {}

        /// The messages completed by these bytes. Nil if the stream can't be DNS (a message of length zero, or too much
        /// waiting).
        public mutating func take(_ data: Data) -> [Data]? {
            buffer.append(data)
            var messages: [Data] = []
            while buffer.count >= 2 {
                let length = Int(buffer[buffer.startIndex]) << 8 | Int(buffer[buffer.startIndex + 1])
                guard length > 0 else { return nil }
                guard buffer.count >= 2 + length else { break }
                messages.append(Data(buffer[buffer.startIndex + 2..<buffer.startIndex + 2 + length]))
                buffer = Data(buffer.dropFirst(2 + length))
            }
            guard buffer.count <= Self.limit else { return nil }
            return messages
        }

        public var isEmpty: Bool { buffer.isEmpty }
    }
}

/// DNS over HTTPS (RFC 8484): a lookup POSTed as `application/dns-message`, its ID set to 0 so answers can be cached
/// alike, and the answer read back only from a 200 response of that type.
public enum DNSOverHTTPS {
    public static let contentType = "application/dns-message"

    /// The request for a lookup. `authorization` signs in (HTTP Basic, `DNSServer.basicAuthorization`), sent with the
    /// first request rather than after the server asks, so a lookup doesn't wait a round trip longer.
    public static func request(_ query: Data, to url: URL, timeout: TimeInterval = 5, authorization: String? = nil) -> URLRequest {
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: timeout)
        request.httpMethod = "POST"
        request.setValue(contentType, forHTTPHeaderField: "Content-Type")
        request.setValue(contentType, forHTTPHeaderField: "Accept")
        if let authorization { request.setValue(authorization, forHTTPHeaderField: "Authorization") }
        request.httpBody = DNSMessageID.replacing(0, in: query)
        return request
    }

    public enum Failure: Error, Equatable, LocalizedError {
        case status(Int)
        case notDNS
        case notHTTP

        public var errorDescription: String? {
            switch self {
            case .status(401): "The server wants a user name and password, or didn’t take the ones given (HTTP status 401)."
            case .status(403): "The server turned the lookup down (HTTP status 403)."
            case let .status(code): "The server answered with HTTP status \(code)."
            case .notDNS: "The server’s answer isn’t a DNS message."
            case .notHTTP: "The server didn’t answer over HTTP."
            }
        }
    }

    /// The answer in an HTTP response, with the lookup's own ID put back.
    public static func answer(_ data: Data, response: URLResponse?, id: UInt16) -> Result<Data, Failure> {
        guard let http = response as? HTTPURLResponse else { return .failure(.notHTTP) }
        guard http.statusCode == 200 else { return .failure(.status(http.statusCode)) }
        let type = http.value(forHTTPHeaderField: "Content-Type")?.lowercased() ?? ""
        guard type.hasPrefix(contentType), DNSAnswerSummary(data) != nil else { return .failure(.notDNS) }
        return .success(DNSMessageID.replacing(id, in: data))
    }
}

/// DNS over QUIC (RFC 9250): one lookup on each stream, framed as over TCP, with its ID set to 0.
public enum DNSOverQUIC {
    public static let alpn = "doq"

    public static func request(_ query: Data) -> Data {
        DNSFraming.framed(DNSMessageID.replacing(0, in: query))
    }
}

/// The names Settings ▸ DNS's Test looks up: a well-known one, one made up each time (which no server can have kept an
/// answer for, so it's looked up all the way), or one the person types.
public enum DNSTestName {
    /// The well-known name: it has an address, and every server knows it.
    public static let wellKnown = "example.com"
    /// Where made-up names go: a domain set aside for examples, so a made-up name reaches no one's server but its own.
    public static let randomDomain = "example.com"

    /// A name made up now: twelve random letters and digits under the example domain.
    public static func random() -> String {
        var generator = SystemRandomNumberGenerator()
        return random(using: &generator)
    }

    public static func random(using generator: inout some RandomNumberGenerator) -> String {
        let characters = Array("abcdefghijklmnopqrstuvwxyz0123456789")
        let label = String((0..<12).map { _ in characters[Int.random(in: 0..<characters.count, using: &generator)] })
        return "\(label).\(randomDomain)"
    }

    /// A name someone typed, as a lookup asks for it: trimmed, lowercased, without the root's dot, international labels
    /// in Punycode. Nil if it can't be a name.
    public static func ascii(_ typed: String) -> String? {
        let name = HostName.normalized(typed.trimmingCharacters(in: .whitespacesAndNewlines))
        let labels = name.split(separator: ".", omittingEmptySubsequences: false).map { label -> String? in
            guard !label.allSatisfy(\.isASCII) else { return String(label) }
            return Punycode.encode(String(label)).map { "xn--" + $0 }
        }
        guard !labels.contains(where: { $0 == nil }) else { return nil }
        let ascii = labels.compactMap { $0 }.joined(separator: ".")
        return HostName.isPlausible(ascii) ? ascii : nil
    }
}

/// Reads names and numbers from a message, following compression pointers.
struct DNSReader {
    let bytes: [UInt8]
    var offset: Int

    mutating func uint16() -> UInt16? {
        guard offset + 2 <= bytes.count else { return nil }
        defer { offset += 2 }
        return UInt16(bytes[offset]) << 8 | UInt16(bytes[offset + 1])
    }

    mutating func name() -> String? {
        var labels: [String] = []
        var position = offset
        var jumped = false
        var jumps = 0
        var length = 0
        while true {
            guard position < bytes.count else { return nil }
            let count = Int(bytes[position])
            if count == 0 {
                if !jumped { offset = position + 1 }
                break
            }
            if count & 0xC0 == 0xC0 {
                guard position + 1 < bytes.count, jumps < 32 else { return nil }
                if !jumped { offset = position + 2 }
                jumped = true
                jumps += 1
                position = (count & 0x3F) << 8 | Int(bytes[position + 1])
                continue
            }
            guard count <= 63, position + 1 + count <= bytes.count else { return nil }
            length += count + 1
            guard length <= 255 else { return nil }
            labels.append(String(decoding: bytes[position + 1..<position + 1 + count], as: UTF8.self))
            position += 1 + count
        }
        return labels.joined(separator: ".").lowercased()
    }
}
