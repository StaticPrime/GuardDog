import CryptoKit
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
    /// The keys the server may show, each the SHA-256 of a certificate's public key (its SubjectPublicKeyInfo) in base64.
    /// With any here, a server whose certificates carry none of them is turned down, however trusted they are; a pin
    /// for the server's own key is enough by itself, so a server with a certificate it made itself can be used
    /// (`DNSPins` says how each is checked).
    public var pins: [String]
    /// DNS over HTTPS: the user name to sign in with (HTTP Basic), for a server that asks for one.
    public var username: String?
    /// The password that goes with it. Only GuardDog's network filter keeps it, in its own folder, which only macOS's
    /// system account can read: what the filter tells GuardDog's app, its helper and the `guarddog` command leaves it out
    /// and sets `passwordWithheld` (`withholdingPassword`), and a server sent back that way keeps the password the filter
    /// has for it (`keepingPassword(from:)`).
    public var password: String?
    /// The filter has a password for this server and didn't say what it is.
    public var passwordWithheld: Bool

    public init(name: String, transport: DNSTransport, url: URL? = nil, host: String? = nil, addresses: [String] = [], port: UInt16? = nil,
                catalogID: String? = nil, pins: [String] = [], username: String? = nil, password: String? = nil) {
        self.name = name
        self.transport = transport
        self.url = url
        self.host = host
        self.addresses = addresses
        self.port = port
        self.catalogID = catalogID
        self.pins = pins
        self.username = username
        self.password = password
        passwordWithheld = false
    }

    private enum CodingKeys: String, CodingKey {
        case name, transport, url, host, addresses, port, catalogID, pins, username, password, passwordWithheld
    }

    /// Reads servers kept before pins and sign-ins existed too: what's missing takes its default.
    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        name = try values.decode(String.self, forKey: .name)
        transport = try values.decode(DNSTransport.self, forKey: .transport)
        url = try values.decodeIfPresent(URL.self, forKey: .url)
        host = try values.decodeIfPresent(String.self, forKey: .host)
        addresses = try values.decodeIfPresent([String].self, forKey: .addresses) ?? []
        port = try values.decodeIfPresent(UInt16.self, forKey: .port)
        catalogID = try values.decodeIfPresent(String.self, forKey: .catalogID)
        pins = (try? values.decodeIfPresent([String].self, forKey: .pins)) ?? []
        username = try? values.decodeIfPresent(String.self, forKey: .username)
        password = try? values.decodeIfPresent(String.self, forKey: .password)
        passwordWithheld = (try? values.decodeIfPresent(Bool.self, forKey: .passwordWithheld)) ?? false
    }

    /// What isn't set is left out.
    public func encode(to encoder: Encoder) throws {
        var values = encoder.container(keyedBy: CodingKeys.self)
        try values.encode(name, forKey: .name)
        try values.encode(transport, forKey: .transport)
        try values.encodeIfPresent(url, forKey: .url)
        try values.encodeIfPresent(host, forKey: .host)
        try values.encode(addresses, forKey: .addresses)
        try values.encodeIfPresent(port, forKey: .port)
        try values.encodeIfPresent(catalogID, forKey: .catalogID)
        if !pins.isEmpty { try values.encode(pins, forKey: .pins) }
        try values.encodeIfPresent(username, forKey: .username)
        try values.encodeIfPresent(password, forKey: .password)
        if passwordWithheld { try values.encode(true, forKey: .passwordWithheld) }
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

    /// Whether it signs in, with a user name and (perhaps) a password: DNS over HTTPS only.
    public var signsIn: Bool { transport == .https && !(username ?? "").isEmpty }

    /// Whether the person has a password set for it, kept here or by the filter.
    public var hasPassword: Bool { passwordWithheld || !(password ?? "").isEmpty }

    /// The `Authorization` header that signs in to a DNS-over-HTTPS server, when it has a user name.
    public var basicAuthorization: String? {
        guard signsIn, let username else { return nil }
        return "Basic " + Data("\(username):\(password ?? "")".utf8).base64EncodedString()
    }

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
        if transport == .plain, !pins.isEmpty { return "An unencrypted server has no key to pin." }
        if let bad = pins.first(where: { DNSPins.normalized($0) == nil }) {
            return "“\(bad)” isn’t a key pin: a pin is a SHA-256 in base64, 44 characters ending in “=”."
        }
        let name = username ?? ""
        if transport != .https, !name.isEmpty || hasPassword { return "Only a DNS-over-HTTPS server signs in with a name and password." }
        if name.isEmpty, hasPassword { return "Give the user name that goes with the password." }
        if name.contains(":") { return "A user name can’t have a colon in it." }
        return nil
    }

    /// Whether a test of `other` reaches this server, as GuardDog uses it: the same transport, place, port, pins and
    /// sign-in, whatever either is called.
    public func isReached(like other: DNSServer) -> Bool {
        transport == other.transport && url == other.url && host == other.host && addresses == other.addresses
            && effectivePort == other.effectivePort && Set(pins) == Set(other.pins)
            && (username ?? "") == (other.username ?? "") && password == other.password
    }

    // MARK: Keeping the password in the filter

    /// The server as the filter tells its clients about it: its password left out, and said to be there.
    public var withholdingPassword: DNSServer {
        var copy = self
        if copy.password != nil { copy.passwordWithheld = true }
        copy.password = nil
        return copy
    }

    /// The server as a client sent it back: a password it was told the filter has is the one the filter has for the same
    /// server and user name. After a change to either, there's none: a password never follows a server to another
    /// address, or to another user.
    public func keepingPassword(from current: [DNSServer]) -> DNSServer {
        guard passwordWithheld else { return self }
        var copy = self
        copy.passwordWithheld = false
        if copy.password == nil {
            copy.password = current.first {
                $0.password != nil && $0.transport == transport && $0.url == url && $0.username == username
            }?.password
        }
        return copy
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

/// A domain whose lookups skip the chosen servers: they go, unencrypted, to the network's own DNS servers or to a
/// server of the exception's own (a router's names, an office's, a captive Wi-Fi page's), in every profile or in one.
public struct DNSException: Codable, Hashable, Sendable, Identifiable, ExpressibleByStringLiteral {
    public var id: UUID
    /// The domain, with every name under it: "fritz.box".
    public var domain: String
    /// The IP address of a DNS server to ask instead of the network's, unencrypted on port 53; nil: the network's own.
    public var server: String?
    /// The profile it applies in, while that profile is on; nil: in every profile, and while none is on.
    public var profileID: UUID?

    public init(id: UUID = UUID(), domain: String, server: String? = nil, profileID: UUID? = nil) {
        self.id = id
        self.domain = domain
        self.server = server
        self.profileID = profileID
    }

    /// An exception as earlier versions kept them, by its domain alone: to the network's servers, in every profile. Its
    /// identifier comes from the domain, so the same settings read twice are the same.
    public init(stringLiteral domain: String) {
        let digest = Array(SHA256.hash(data: Data("dns-exception:\(HostName.normalized(domain))".utf8)))
        var bytes = Array(digest.prefix(16))
        bytes[6] = (bytes[6] & 0x0F) | 0x50
        bytes[8] = (bytes[8] & 0x3F) | 0x80
        let id = UUID(uuid: (bytes[0], bytes[1], bytes[2], bytes[3], bytes[4], bytes[5], bytes[6], bytes[7],
                             bytes[8], bytes[9], bytes[10], bytes[11], bytes[12], bytes[13], bytes[14], bytes[15]))
        self.init(id: id, domain: domain)
    }

    private enum CodingKeys: String, CodingKey {
        case id, domain, server, profileID
    }

    /// Reads a bare domain too, as earlier versions kept exceptions.
    public init(from decoder: Decoder) throws {
        if let domain = try? decoder.singleValueContainer().decode(String.self) {
            self.init(stringLiteral: domain)
            return
        }
        let values = try decoder.container(keyedBy: CodingKeys.self)
        let domain = try values.decode(String.self, forKey: .domain)
        self.init(id: (try? values.decodeIfPresent(UUID.self, forKey: .id)) ?? DNSException(stringLiteral: domain).id, domain: domain,
                  server: try? values.decodeIfPresent(String.self, forKey: .server),
                  profileID: try? values.decodeIfPresent(UUID.self, forKey: .profileID))
    }

    public func encode(to encoder: Encoder) throws {
        var values = encoder.container(keyedBy: CodingKeys.self)
        try values.encode(id, forKey: .id)
        try values.encode(domain, forKey: .domain)
        try values.encodeIfPresent(server, forKey: .server)
        try values.encodeIfPresent(profileID, forKey: .profileID)
    }

    /// The domain as lookups are compared with it.
    public var normalizedDomain: String { HostName.normalized(domain) }

    /// Whether it applies while `profile` is on (nil: none is).
    public func applies(in profile: UUID?) -> Bool { profileID == nil || profileID == profile }

    /// Whether it sends its domain to a server of its own.
    public var hasServer: Bool { server.map { IPAddress($0.trimmingCharacters(in: .whitespaces)) != nil } ?? false }

    /// What's wrong with it, if anything.
    public var problem: String? {
        guard HostName.isPlausible(normalizedDomain) else { return "Give a domain, such as fritz.box or corp.example.com." }
        if let server, IPAddress(server.trimmingCharacters(in: .whitespaces)) == nil {
            return "Give the DNS server by its IP address, such as 192.168.1.53."
        }
        return nil
    }
}

extension [DNSException] {
    /// Whether one of them sends this domain to the network's own servers in every profile.
    public func contains(_ domain: String) -> Bool {
        let domain = HostName.normalized(domain)
        return contains { $0.normalizedDomain == domain && $0.server == nil && $0.profileID == nil }
    }

    /// Adds an exception sending this domain to the network's own servers, in every profile.
    public mutating func append(_ domain: String) {
        append(DNSException(stringLiteral: HostName.normalized(domain)))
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
    /// Domains whose lookups skip the chosen servers, for the network's own or a server of their own (with every name
    /// under them): a router's, a company's.
    public var exceptions: [DNSException]
    /// Profiles in which lookups aren't encrypted: while one of them is on, they go to the network's own DNS servers (an
    /// office's network that wants its own asked, say).
    public var unencryptedProfiles: [UUID]

    public init(isOn: Bool = false, servers: [DNSServer] = [], whenUnreachable: DNSUnreachable = .networkServers,
                blocksListedNames: Bool = false, exceptions: [DNSException] = [], unencryptedProfiles: [UUID] = []) {
        self.isOn = isOn
        self.servers = servers
        self.whenUnreachable = whenUnreachable
        self.blocksListedNames = blocksListedNames
        self.exceptions = exceptions
        self.unencryptedProfiles = unencryptedProfiles
    }

    /// Whether lookups go to servers of the person's choosing (else to the network's own).
    public var usesOwnServers: Bool { !servers.isEmpty }

    /// Whether lookups go to the chosen servers, encrypted, while `profile` is on (nil: none is).
    public func encrypts(in profile: UUID?) -> Bool {
        guard let profile else { return true }
        return !unencryptedProfiles.contains(profile)
    }

    /// At most two servers are used: the first, and the one tried when it's slow or fails.
    public static let maximumServers = 2

    private enum CodingKeys: String, CodingKey {
        case isOn, servers, whenUnreachable, blocksListedNames, exceptions, unencryptedProfiles
    }

    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        let defaults = DNSSettings()
        isOn = (try? values.decodeIfPresent(Bool.self, forKey: .isOn)) ?? defaults.isOn
        servers = (try? values.decodeIfPresent([DNSServer].self, forKey: .servers)) ?? defaults.servers
        whenUnreachable = (try? values.decodeIfPresent(DNSUnreachable.self, forKey: .whenUnreachable)) ?? defaults.whenUnreachable
        blocksListedNames = (try? values.decodeIfPresent(Bool.self, forKey: .blocksListedNames)) ?? defaults.blocksListedNames
        // One exception that can't be read doesn't take the others with it.
        exceptions = ((try? values.decodeIfPresent([Lossy<DNSException>].self, forKey: .exceptions)) ?? []).compactMap(\.value)
        unencryptedProfiles = (try? values.decodeIfPresent([UUID].self, forKey: .unencryptedProfiles)) ?? defaults.unencryptedProfiles
    }

    /// The settings as the filter tells its clients about them: the servers' passwords left out.
    public var withholdingPasswords: DNSSettings {
        var copy = self
        copy.servers = servers.map(\.withholdingPassword)
        return copy
    }

    /// The settings as a client sent them back: each server keeps the password the filter has for it.
    public func keepingPasswords(from current: DNSSettings) -> DNSSettings {
        var copy = self
        copy.servers = servers.map { $0.keepingPassword(from: current.servers) }
        return copy
    }
}

/// A value that may not be readable: nil then, rather than failing what it's in.
private struct Lossy<Value: Decodable>: Decodable {
    var value: Value?

    init(from decoder: Decoder) throws {
        value = try? Value(from: decoder)
    }
}

// MARK: Passwords stay in the filter

extension FilterSettings {
    /// The settings as the filter sends them to its clients: DNS servers' passwords left out.
    public var withholdingDNSPasswords: FilterSettings {
        var copy = self
        copy.dns = dns.withholdingPasswords
        return copy
    }

    /// Settings a client sent: DNS servers it was told have a password keep the one the filter has.
    public func keepingDNSPasswords(from current: FilterSettings) -> FilterSettings {
        var copy = self
        copy.dns = dns.keepingPasswords(from: current.dns)
        return copy
    }
}

extension FilterBackup {
    /// A backup as the app saves it to a file: DNS servers' passwords left out (the filter's own backups, in its own
    /// folder, keep them).
    public var withholdingDNSPasswords: FilterBackup {
        var copy = self
        copy.settings = settings.withholdingDNSPasswords
        return copy
    }
}

extension FilterRequest {
    /// The request as the filter acts on it: the passwords of DNS servers the client was told have one are the
    /// filter's own, so they're never lost by being left out, and a client never needs to know them.
    public func keepingDNSPasswords(from current: FilterSettings) -> FilterRequest {
        switch self {
        case let .setSettings(settings):
            .setSettings(settings.keepingDNSPasswords(from: current))
        case let .testDNS(server):
            .testDNS(server.keepingPassword(from: current.dns.servers))
        case let .testDNSName(server, name):
            .testDNSName(server.keepingPassword(from: current.dns.servers), name: name)
        case let .restore(backup, authorization):
            .restore(backup.keepingDNSPasswords(from: current), authorization: authorization)
        default:
            self
        }
    }
}

extension FilterBackup {
    /// A backup being restored: servers whose passwords were left out of it keep the ones the filter has.
    public func keepingDNSPasswords(from current: FilterSettings) -> FilterBackup {
        var copy = self
        copy.settings = settings.keepingDNSPasswords(from: current)
        return copy
    }
}

extension FilterResponse {
    /// The answer as a client gets it: no DNS server's password in it.
    public var withholdingDNSPasswords: FilterResponse {
        switch self {
        case let .settings(settings): .settings(settings.withholdingDNSPasswords)
        case let .backup(backup): .backup(backup.withholdingDNSPasswords)
        default: self
        }
    }
}

extension FilterEvent {
    /// The event as a client gets it: no DNS server's password in it.
    public var withholdingDNSPasswords: FilterEvent {
        if case let .settings(settings) = self { return .settings(settings.withholdingDNSPasswords) }
        return self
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
