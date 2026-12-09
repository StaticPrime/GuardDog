import Foundation

/// Which way a connection was opened: by an app on this Mac (outgoing), or by another computer reaching an app here
/// (incoming).
public enum FlowDirection: String, Codable, Sendable, CaseIterable {
    case outgoing, incoming
}

/// The transport a connection uses.
public enum TransportProtocol: String, Codable, Sendable, CaseIterable {
    case tcp, udp, icmp, other

    /// From a socket's protocol and type, as the network filter is given them (`IPPROTO_*`, `SOCK_*`).
    public init(socketProtocol: Int32, socketType: Int32) {
        switch socketProtocol {
        case 6: self = .tcp
        case 17: self = .udp
        case 1, 58: self = .icmp
        default:
            switch socketType {
            case 1: self = .tcp
            case 2: self = .udp
            default: self = .other
            }
        }
    }

    /// "TCP", "UDP", "ICMP", or "IP" for anything else.
    public var title: String {
        switch self {
        case .tcp: "TCP"
        case .udp: "UDP"
        case .icmp: "ICMP"
        case .other: "IP"
        }
    }
}

/// One end of a connection: an IP address (or, rarely, a name the system had not yet resolved) and a port.
public struct NetworkEndpoint: Codable, Hashable, Sendable {
    public var address: String
    public var port: UInt16

    public init(address: String, port: UInt16) {
        self.address = address
        self.port = port
    }

    /// "192.0.2.1:443", or "[2001:db8::1]:443" for IPv6.
    public var description: String {
        address.contains(":") ? "[\(address)]:\(port)" : "\(address):\(port)"
    }
}

/// What the network filter knows about one connection as it starts: where it goes, which app made it, and which process
/// did the work when another process connected for the app.
public struct FlowFacts: Codable, Hashable, Sendable, Identifiable {
    /// The system's identifier for the connection, the same in every report about it.
    public let id: UUID
    public var started: Date
    public var direction: FlowDirection
    public var transport: TransportProtocol
    /// The other computer. Missing only for the rare connection the system hands over without one.
    public var remote: NetworkEndpoint?
    public var local: NetworkEndpoint?
    /// The name the app asked for, when the system passes it on (connections made through URLSession or
    /// Network.framework, and a URL's host).
    public var remoteHostname: String?
    /// The app the connection is for: the one people see, and the one rules are about.
    public var app: ProcessIdentity
    /// The process that actually made the connection, when it isn't the app itself (a system service fetching for it,
    /// such as a browser's networking process).
    public var via: ProcessIdentity?
    /// The process ID of the process that made the connection.
    public var pid: Int32

    public init(id: UUID, started: Date, direction: FlowDirection, transport: TransportProtocol, remote: NetworkEndpoint?,
                local: NetworkEndpoint?, remoteHostname: String?, app: ProcessIdentity, via: ProcessIdentity?, pid: Int32) {
        self.id = id
        self.started = started
        self.direction = direction
        self.transport = transport
        self.remote = remote
        self.local = local
        self.remoteHostname = remoteHostname.flatMap { Self.cleanHostname($0) }
        self.app = app
        self.via = via
        self.pid = pid
    }

    /// The other end's name if it's known, else its address: what the Monitor lists the connection under.
    public var remoteName: String {
        if let remoteHostname { return remoteHostname }
        return remote?.address ?? "Unknown address"
    }

    /// A host name as people write it: lower case, without the root's trailing dot, and nil when it's really an
    /// address (the filter is sometimes given the address as the "name").
    public static func cleanHostname(_ name: String) -> String? {
        var name = name.trimmingCharacters(in: .whitespaces).lowercased()
        if name.hasSuffix(".") { name.removeLast() }
        guard !name.isEmpty, IPAddress(name) == nil else { return nil }
        return name
    }
}
