import Foundation

// The network filter runs as root, in a process of its own. GuardDog's app (and in time its helper and its command-line
// tool) talk to it over XPC: the app sends requests and gets answers, and the filter sends what happens (connections
// opening, their traffic, their closing) in batches. Every message is a Codable value carried as Data, so the XPC
// interface itself stays tiny and new messages need no change to it.

/// What the filter offers its clients.
@objc public protocol FilterServiceXPC {
    /// The first message on a connection: who the client is (`ClientHello`). The answer is the filter's status
    /// (`FilterStatus`), or a `FilterResponse.failure`.
    func hello(_ request: Data, reply: @escaping @Sendable (Data) -> Void)
    /// Any other request (`FilterRequest`), answered with a `FilterResponse`.
    func call(_ request: Data, reply: @escaping @Sendable (Data) -> Void)
}

/// What a client offers the filter: somewhere to send what happens.
@objc public protocol FilterClientXPC {
    /// A batch of `FilterEvent`s, oldest first.
    func deliver(_ events: Data)
}

/// The XPC interfaces, for both ends.
public enum FilterXPC {
    public static var serviceInterface: NSXPCInterface { NSXPCInterface(with: FilterServiceXPC.self) }
    public static var clientInterface: NSXPCInterface { NSXPCInterface(with: FilterClientXPC.self) }

    /// How long a client waits for the filter to answer its hello before it gives up.
    public static let helloTimeout: TimeInterval = 20
}

/// What kind of client is connecting.
public enum ClientRole: String, Codable, Sendable {
    case app, helper, commandLine
}

public struct ClientHello: Codable, Sendable, Equatable {
    public var role: ClientRole
    /// The client's version ("1.0.0 (3)"), for the filter's log.
    public var version: String
    /// The user the client runs as.
    public var userID: UInt32

    public init(role: ClientRole, version: String, userID: UInt32) {
        self.role = role
        self.version = version
        self.userID = userID
    }
}

/// How often the filter reports each connection's traffic. Set when a connection starts, so a change applies to new
/// connections.
public enum ReportRate: String, Codable, Sendable {
    /// About every 5 seconds: when nothing shows traffic live.
    case low
    /// About every second: while the Monitor shows.
    case medium
}

/// What the filter is doing about connections.
public enum FilterMode: String, Codable, Sendable {
    /// Every connection is allowed and shown: GuardDog watches, and decides nothing yet.
    case watching
}

/// Whether the filter can tell which program made a connection.
public enum IdentityHealth: Codable, Sendable, Equatable {
    /// No connection has been looked at yet.
    case untested
    /// Code signatures are read.
    case working
    /// Reading them failed: the reason, for the log and the status.
    case failing(String)
}

/// The filter's state, as it tells a client that says hello (and again when it changes).
public struct FilterStatus: Codable, Sendable, Equatable {
    public var version: String
    public var build: String
    public var startedAt: Date
    public var mode: FilterMode
    /// Connections seen since the filter started.
    public var connectionsSeen: Int
    /// Connections open now.
    public var connectionsOpen: Int
    public var identity: IdentityHealth
    /// Whether the filter runs in a sandbox.
    public var isSandboxed: Bool

    public init(version: String, build: String, startedAt: Date, mode: FilterMode, connectionsSeen: Int, connectionsOpen: Int,
                identity: IdentityHealth, isSandboxed: Bool) {
        self.version = version
        self.build = build
        self.startedAt = startedAt
        self.mode = mode
        self.connectionsSeen = connectionsSeen
        self.connectionsOpen = connectionsOpen
        self.identity = identity
        self.isSandboxed = isSandboxed
    }
}

/// A connection's traffic so far.
public struct FlowTraffic: Codable, Sendable, Equatable {
    public var id: UUID
    /// Bytes received from the other computer.
    public var received: UInt64
    /// Bytes sent to it.
    public var sent: UInt64
    public var at: Date

    public init(id: UUID, received: UInt64, sent: UInt64, at: Date) {
        self.id = id
        self.received = received
        self.sent = sent
        self.at = at
    }
}

/// A connection the filter knows, with its traffic: what a snapshot lists.
public struct FlowRecord: Codable, Sendable, Equatable {
    public var facts: FlowFacts
    public var traffic: FlowTraffic
    /// When it closed; nil while it's open.
    public var closed: Date?

    public init(facts: FlowFacts, traffic: FlowTraffic, closed: Date?) {
        self.facts = facts
        self.traffic = traffic
        self.closed = closed
    }
}

/// Something a client asks the filter.
public enum FilterRequest: Codable, Sendable, Equatable {
    /// The filter's status now.
    case status
    /// The connections open now and those closed lately, so a client that has just connected can show them.
    case snapshot
    /// How often to report traffic, from now on.
    case setReportRate(ReportRate)
    /// Whether to send this client what happens.
    case subscribe(Bool)
}

/// The filter's answer.
public enum FilterResponse: Codable, Sendable, Equatable {
    case status(FilterStatus)
    case snapshot([FlowRecord])
    case ok
    case failure(String)
}

/// Something that happened, sent to subscribed clients.
public enum FilterEvent: Codable, Sendable, Equatable {
    case opened(FlowFacts)
    case traffic(FlowTraffic)
    /// The connection closed, with its traffic in the end.
    case closed(FlowTraffic)
    case status(FilterStatus)
}

/// Turns messages into Data and back: binary property lists, which are compact and quick to read.
public enum XPCCodec {
    public static func encode<Value: Codable>(_ value: Value) -> Data {
        let encoder = PropertyListEncoder()
        encoder.outputFormat = .binary
        // Values are wrapped so a top-level enum or array encodes the same way as any other value.
        return (try? encoder.encode(Envelope(value: value))) ?? Data()
    }

    public static func decode<Value: Codable>(_ type: Value.Type, from data: Data) throws -> Value {
        try PropertyListDecoder().decode(Envelope<Value>.self, from: data).value
    }

    private struct Envelope<Value>: Codable where Value: Codable {
        var value: Value
    }
}
