import Foundation

/// How GuardDog's DNS proxy reaches a DNS server.
public enum DNSTransport: String, Codable, Sendable, CaseIterable {
    /// DNS over HTTPS.
    case https
    /// DNS over TLS.
    case tls
    /// DNS over QUIC.
    case quic
    /// Plain DNS, unencrypted: only for a server you give by address.
    case plain

    public var title: String {
        switch self {
        case .https: "DNS over HTTPS"
        case .tls: "DNS over TLS"
        case .quic: "DNS over QUIC"
        case .plain: "Unencrypted DNS"
        }
    }

    public var shortTitle: String {
        switch self {
        case .https: "HTTPS"
        case .tls: "TLS"
        case .quic: "QUIC"
        case .plain: "Plain"
        }
    }

    public var defaultPort: UInt16 {
        switch self {
        case .https: 443
        case .tls, .quic: 853
        case .plain: 53
        }
    }

    public var isEncrypted: Bool { self != .plain }
}

/// A DNS server GuardDog's DNS proxy sends lookups to.
public struct DNSServer: Codable, Hashable, Sendable {
    /// What it's shown as: "Quad9".
    public var name: String
    public var transport: DNSTransport
    /// DNS over HTTPS: the address lookups are posted to ("https://dns.example.net/dns-query").
    public var url: URL?
    /// DNS over TLS or QUIC: the name the server's certificate must have.
    public var host: String?
    /// Where to reach it. Empty: the host (or the URL's host) is looked up through the network's DNS servers.
    public var addresses: [String]
    /// Nil: the transport's own port.
    public var port: UInt16?
    /// The catalog entry it came from, if it did.
    public var catalogID: String?

    public init(name: String, transport: DNSTransport, url: URL? = nil, host: String? = nil, addresses: [String] = [], port: UInt16? = nil,
                catalogID: String? = nil) {
        self.name = name
        self.transport = transport
        self.url = url
        self.host = host
        self.addresses = addresses
        self.port = port
        self.catalogID = catalogID
    }

    public var effectivePort: UInt16 { port ?? url?.port.map(UInt16.init) ?? transport.defaultPort }

    /// The name the server goes by on the network: the URL's host for DNS over HTTPS, else the TLS name, else its first
    /// address.
    public var serverName: String? {
        switch transport {
        case .https: url?.host?.lowercased()
        case .tls, .quic: host?.lowercased()
        case .plain: nil
        }
    }

    /// "Quad9 · HTTPS"
    public var title: String { "\(name) · \(transport.shortTitle)" }

    /// What's wrong with it, if anything: what's needed for its transport, written as GuardDog reads it.
    public var problem: String? {
        switch transport {
        case .https:
            guard let url, url.scheme?.lowercased() == "https", let host = url.host, !host.isEmpty else {
                return "A DNS-over-HTTPS server needs an https:// address."
            }
        case .tls, .quic:
            guard let host, HostName.isPlausible(host) else { return "Give the name on the server’s certificate, such as dns.example.net." }
        case .plain:
            guard !addresses.isEmpty, addresses.allSatisfy({ IPAddress($0) != nil }) else {
                return "Give an unencrypted server by its IP address."
            }
        }
        if let bad = addresses.first(where: { IPAddress($0) == nil }) { return "“\(bad)” isn’t an IP address." }
        return nil
    }
}

/// What the DNS proxy does when no server it's set to use answers.
public enum DNSUnreachable: String, Codable, Sendable, CaseIterable {
    /// Ask the network's own DNS servers, unencrypted (a café's sign-in page works).
    case networkServers
    /// Answer "server failure": nothing is looked up unencrypted.
    case fail

    public var title: String {
        switch self {
        case .networkServers: "Use the network’s DNS servers"
        case .fail: "Don’t look names up"
        }
    }
}

/// GuardDog's DNS proxy: whether it carries the Mac's DNS lookups, where it sends them, and what it answers itself.
public struct DNSSettings: Codable, Hashable, Sendable {
    /// Whether the DNS proxy should run. GuardDog's app turns macOS's DNS proxy setting on or off to match.
    public var isOn: Bool
    /// The servers, the first tried first; empty: the network's own servers.
    public var servers: [DNSServer]
    public var whenUnreachable: DNSUnreachable
    /// Names a blocklist has are answered "no such name", rather than looked up and their connections denied.
    public var blocksListedNames: Bool
    /// Domains always asked of the network's own servers (with every name under them): a router's, a company's.
    public var exceptions: [String]

    public init(isOn: Bool = false, servers: [DNSServer] = [], whenUnreachable: DNSUnreachable = .networkServers,
                blocksListedNames: Bool = false, exceptions: [String] = []) {
        self.isOn = isOn
        self.servers = servers
        self.whenUnreachable = whenUnreachable
        self.blocksListedNames = blocksListedNames
        self.exceptions = exceptions
    }

    /// Whether lookups go to servers of the person's choosing (else to the network's own).
    public var usesOwnServers: Bool { !servers.isEmpty }

    /// At most two servers are used: the first, and the one tried when it's slow or fails.
    public static let maximumServers = 2

    private enum CodingKeys: String, CodingKey {
        case isOn, servers, whenUnreachable, blocksListedNames, exceptions
    }

    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        let defaults = DNSSettings()
        isOn = (try? values.decodeIfPresent(Bool.self, forKey: .isOn)) ?? defaults.isOn
        servers = (try? values.decodeIfPresent([DNSServer].self, forKey: .servers)) ?? defaults.servers
        whenUnreachable = (try? values.decodeIfPresent(DNSUnreachable.self, forKey: .whenUnreachable)) ?? defaults.whenUnreachable
        blocksListedNames = (try? values.decodeIfPresent(Bool.self, forKey: .blocksListedNames)) ?? defaults.blocksListedNames
        exceptions = (try? values.decodeIfPresent([String].self, forKey: .exceptions)) ?? defaults.exceptions
    }
}

/// A DNS service in the catalog that comes with GuardDog: who runs it, under which country's law, what it filters, and
/// the ways to reach it.
public struct DNSCatalogEntry: Codable, Hashable, Sendable, Identifiable {
    public struct Jurisdiction: Codable, Hashable, Sendable {
        /// ISO 3166 code: "CH".
        public var code: String
        public var name: String
    }

    public enum Filtering: String, Codable, Sendable {
        case none
        case malware
        case malwareAdult = "malware-adult"
        case adsTrackers = "ads-trackers"

        public var title: String {
            switch self {
            case .none: "Blocks nothing"
            case .malware: "Blocks malware"
            case .malwareAdult: "Blocks malware and adult content"
            case .adsTrackers: "Blocks ads and trackers"
            }
        }
    }

    public var id: String
    public var name: String
    public var `operator`: String
    public var jurisdiction: Jurisdiction
    public var filtering: Filtering
    public var description: String
    public var doh: URL?
    public var dot: String?
    public var doq: String?
    public var addresses: [String]
    public var privacyPolicy: URL?

    /// The transports it offers, most private first as GuardDog prefers them.
    public var transports: [DNSTransport] {
        var found: [DNSTransport] = []
        if doh != nil { found.append(.https) }
        if dot != nil { found.append(.tls) }
        if doq != nil { found.append(.quic) }
        return found
    }

    /// The server to use for one of its transports.
    public func server(_ transport: DNSTransport) -> DNSServer? {
        switch transport {
        case .https: doh.map { DNSServer(name: name, transport: .https, url: $0, addresses: addresses, catalogID: id) }
        case .tls: dot.map { DNSServer(name: name, transport: .tls, host: $0, addresses: addresses, catalogID: id) }
        case .quic: doq.map { DNSServer(name: name, transport: .quic, host: $0, addresses: addresses, catalogID: id) }
        case .plain: nil
        }
    }
}

/// The DNS services GuardDog offers, from the catalog that comes with it.
public enum DNSCatalog {
    public struct File: Codable, Sendable {
        public var version: Int
        public var resolvers: [DNSCatalogEntry]
    }

    public static func load(from url: URL) throws -> [DNSCatalogEntry] {
        try JSONDecoder().decode(File.self, from: Data(contentsOf: url)).resolvers
    }
}

extension HostName {
    /// A name a server could have: two labels or more, of letters, digits and hyphens.
    public static func isPlausible(_ name: String) -> Bool {
        let labels = name.lowercased().split(separator: ".", omittingEmptySubsequences: false)
        guard labels.count >= 2, name.count <= 253 else { return false }
        return labels.allSatisfy { label in
            !label.isEmpty && label.count <= 63 && !label.hasPrefix("-") && !label.hasSuffix("-")
                && label.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-") }
        }
    }
}
