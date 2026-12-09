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
    /// The app's running instance, which a rule that lasts until the app quits is about.
    public var appInstance: ProcessInstance?
    /// The user the process that made the connection runs as.
    public var userID: UInt32?
    /// Where `remoteHostname` came from when GuardDog found it rather than the system passing it on: a DNS answer it
    /// saw, or the connection's first bytes.
    public var hostnameSource: HostnameSource?

    public init(id: UUID, started: Date, direction: FlowDirection, transport: TransportProtocol, remote: NetworkEndpoint?,
                local: NetworkEndpoint?, remoteHostname: String?, app: ProcessIdentity, via: ProcessIdentity?, pid: Int32,
                appInstance: ProcessInstance? = nil, userID: UInt32? = nil, hostnameSource: HostnameSource? = nil) {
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
        self.appInstance = appInstance
        self.userID = userID
        self.hostnameSource = remoteHostname == nil ? nil : hostnameSource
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

/// The usual names of well-known ports, for saying what a connection is for: "https" for TCP 443.
public enum ServiceNames {
    public static func name(port: UInt16, transport: TransportProtocol) -> String? {
        switch (port, transport) {
        case (443, .udp): "QUIC"
        case (53, _): "DNS"
        case (853, _): "DNS over TLS"
        case (5353, _): "Bonjour"
        case (123, .udp): "time"
        case (3478, _), (19302, _): "STUN"
        case (_, .udp), (_, .icmp), (_, .other): nil
        case (22, _): "ssh"
        case (21, _): "ftp"
        case (23, _): "telnet"
        case (25, _): "smtp"
        case (80, _): "http"
        case (110, _): "pop3"
        case (143, _): "imap"
        case (443, _): "https"
        case (445, _): "smb"
        case (465, _): "smtps"
        case (548, _): "afp"
        case (587, _): "submission"
        case (631, _): "ipp"
        case (993, _): "imaps"
        case (995, _): "pop3s"
        case (3389, _): "rdp"
        case (5900, _): "vnc"
        case (8080, _): "http-alt"
        case (8443, _): "https-alt"
        default: nil
        }
    }

    /// "TCP port 443 (https)".
    public static func describe(port: UInt16?, transport: TransportProtocol) -> String {
        guard let port else { return transport.title }
        let name = self.name(port: port, transport: transport).map { " (\($0))" } ?? ""
        return "\(transport.title) port \(port)\(name)"
    }
}
