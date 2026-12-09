import Foundation

/// What an app's developer says about the app's connections, in an Internet Access Policy the app carries: a file in
/// its Resources folder (InternetAccessPolicy.plist, or the same as JSON) or a dictionary in its Info.plist. GuardDog
/// shows it in connection alerts and in the Monitor's inspector, and warns before a connection the developer says the
/// app needs is denied. It's read from the app on this Mac; nothing is looked up online.
public struct InternetAccessPolicy: Equatable, Sendable {
    /// A connection the app makes (or a service it offers, for incoming ones), and why.
    public struct Connection: Equatable, Sendable {
        public var isIncoming: Bool
        /// A host or a domain ("api.example.com", "*.example.com"), an address, or a Bonjour service's name; nil for any.
        public var host: String?
        public var transport: TransportProtocol?
        public var ports: PortSet
        /// Why the app connects, in the developer's words.
        public var purpose: String
        /// What stops working if the connection is denied, in the developer's words.
        public var denyConsequences: String?

        public init(isIncoming: Bool = false, host: String? = nil, transport: TransportProtocol? = nil, ports: PortSet = .any,
                    purpose: String = "", denyConsequences: String? = nil) {
            self.isIncoming = isIncoming
            self.host = host
            self.transport = transport
            self.ports = ports
            self.purpose = purpose
            self.denyConsequences = denyConsequences
        }
    }

    public var applicationDescription: String?
    public var developerName: String?
    public var website: URL?
    public var connections: [Connection]

    public init(applicationDescription: String? = nil, developerName: String? = nil, website: URL? = nil, connections: [Connection] = []) {
        self.applicationDescription = applicationDescription
        self.developerName = developerName
        self.website = website
        self.connections = connections
    }

    /// The files in an app's Resources a policy is read from, in the order they're tried.
    public static let fileNames = ["InternetAccessPolicy.plist", "InternetAccessPolicy.json"]
    /// The Info.plist key a policy can be kept under instead.
    public static let infoKey = "InternetAccessPolicy"

    /// Reads a policy from a property list or JSON document; nil when it isn't one, or says nothing.
    public init?(data: Data) {
        let object = (try? PropertyListSerialization.propertyList(from: data, format: nil))
            ?? (try? JSONSerialization.jsonObject(with: data))
        guard let dictionary = object as? [String: Any] else { return nil }
        self.init(dictionary: dictionary)
    }

    /// Reads a policy from its dictionary. Keys are matched without regard to case.
    public init?(dictionary: [String: Any]) {
        let values = Self.lowercased(dictionary)
        applicationDescription = Self.text(values["applicationdescription"])
        developerName = Self.text(values["developername"])
        website = Self.text(values["website"]).flatMap(URL.init(string:)).flatMap { ["http", "https"].contains($0.scheme?.lowercased()) ? $0 : nil }
        var connections: [Connection] = []
        for case let entry as [String: Any] in values["connections"] as? [Any] ?? [] {
            if let connection = Self.connection(Self.lowercased(entry), service: false) { connections.append(connection) }
        }
        for case let entry as [String: Any] in values["services"] as? [Any] ?? [] {
            if let connection = Self.connection(Self.lowercased(entry), service: true) { connections.append(connection) }
        }
        self.connections = connections
        if applicationDescription == nil, developerName == nil, connections.isEmpty { return nil }
    }

    /// The policy of the app at `appURL` (a .app bundle): from its Resources, else its Info.plist; nil when it has none
    /// (or when it can't be read from here).
    public static func load(appAt appURL: URL) -> InternetAccessPolicy? {
        let resources = appURL.appendingPathComponent("Contents/Resources", isDirectory: true)
        for name in fileNames {
            if let data = try? Data(contentsOf: resources.appendingPathComponent(name)), let policy = InternetAccessPolicy(data: data) {
                return policy
            }
        }
        let info = appURL.appendingPathComponent("Contents/Info.plist")
        guard let data = try? Data(contentsOf: info),
              let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
              let embedded = plist[infoKey] as? [String: Any] else { return nil }
        return InternetAccessPolicy(dictionary: embedded)
    }

    /// The entry that describes a connection: the same direction, its server (or the service) matching, and its port
    /// and protocol; a named server before an entry for any.
    public func connection(for facts: FlowFacts) -> Connection? {
        let incoming = facts.direction == .incoming
        let host = facts.remoteHostname.map(HostName.normalized)
        let address = facts.remote?.address
        let port = facts.servicePort
        let candidates = connections.filter { entry in
            guard entry.isIncoming == incoming else { return false }
            if let transport = entry.transport, transport != facts.transport { return false }
            if !entry.ports.isAny {
                guard let port, entry.ports.contains(port) else { return false }
            }
            // A service's name is its Bonjour type ("_notes._tcp"): it says what's offered, not who may connect.
            guard let pattern = entry.host.map(HostName.normalized), !pattern.isEmpty, pattern != "*", !pattern.hasPrefix("_")
            else { return true }
            if pattern == address { return true }
            guard let host else { return false }
            let domain = pattern.hasPrefix("*.") ? String(pattern.dropFirst(2)) : pattern
            return host == domain || host.hasSuffix("." + domain)
        }
        return candidates.first { $0.host.map { $0 != "*" && !$0.hasPrefix("_") } ?? false } ?? candidates.first
    }

    // MARK: Reading

    private static func connection(_ entry: [String: Any], service: Bool) -> Connection? {
        let purpose = text(entry["purpose"]) ?? ""
        let consequences = text(entry["denyconsequences"])
        guard !purpose.isEmpty || consequences != nil else { return nil }
        let host = text(entry[service ? "name" : "host"]) ?? text(entry["host"])
        let transport: TransportProtocol? = switch text(entry["networkprotocol"])?.lowercased() {
        case "tcp": .tcp
        case "udp": .udp
        case "icmp": .icmp
        default: nil
        }
        let portText: String = if let number = entry["port"] as? Int { String(number) } else { text(entry["port"]) ?? "" }
        let incoming = (entry["isincoming"] as? Bool) ?? (text(entry["isincoming"])?.lowercased() == "true")
        return Connection(isIncoming: incoming, host: host, transport: transport, ports: PortSet(parsing: portText) ?? .any,
                          purpose: purpose, denyConsequences: consequences)
    }

    private static func lowercased(_ dictionary: [String: Any]) -> [String: Any] {
        Dictionary(dictionary.map { ($0.key.lowercased(), $0.value) }, uniquingKeysWith: { first, _ in first })
    }

    /// Text, trimmed; nil when empty. A developer's text is shown as plain text, never as markup.
    private static func text(_ value: Any?) -> String? {
        guard let string = value as? String else { return nil }
        let trimmed = string.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : String(trimmed.prefix(2_000))
    }
}
