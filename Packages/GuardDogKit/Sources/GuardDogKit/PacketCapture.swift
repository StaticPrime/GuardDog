import Foundation

// Recording a program's traffic, for `guarddog capture` and the Monitor's Capture Traffic…: who asks for what, which
// connections that covers, and the bytes the network filter sends back. Capturing reads what connections carry, so it
// happens only when someone asks for it, for the connections the rules let through that open while it runs, and the
// bytes go only to the client that asked: the filter keeps none of them, and tells no one else.

/// A program to capture: known by its code signature (`ProcessIdentity.key`, which an update keeps) or by where it is.
public struct CaptureProgram: Codable, Hashable, Sendable {
    /// The program's key in rules; nil to go by its path only.
    public var key: String?
    /// Its path: the executable, or the app it's inside of.
    public var path: String?

    public init(key: String?, path: String?) {
        self.key = key
        self.path = path
    }

    /// A program as GuardDog identified it: by its key, and by its app (or itself when it's in none).
    public init(_ identity: ProcessIdentity) {
        key = identity.isUnknown ? nil : identity.key
        let path = identity.appPath ?? identity.path
        self.path = path.isEmpty ? nil : path
    }

    /// Whether a connection's app (or the process that made it) is this program: the same signature, or the same
    /// executable, or an executable inside the same app.
    public func matches(_ identity: ProcessIdentity) -> Bool {
        if let key, !identity.isUnknown, identity.key == key { return true }
        guard let path, !path.isEmpty, !identity.path.isEmpty else { return false }
        return identity.path == path || identity.appPath == path
    }

    /// The programs among `identities` called `name` (as GuardDog shows them, or by their executable's name), apart from
    /// capitals and accents, each once.
    public static func named(_ name: String, among identities: [ProcessIdentity]) -> [ProcessIdentity] {
        let wanted = name.trimmingCharacters(in: .whitespaces)
        var found: [ProcessIdentity] = []
        for identity in identities where !identity.isUnknown && !found.contains(where: { $0.key == identity.key }) {
            let names = [identity.displayName, identity.executableName, ((identity.appPath ?? "") as NSString).lastPathComponent]
            if names.contains(where: { $0.compare(wanted, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame
                    || $0.compare(wanted + ".app", options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame }) {
                found.append(identity)
            }
        }
        return found
    }
}

/// What a capture records: a program's connections, or only those a given process makes for it.
public struct CaptureTarget: Codable, Hashable, Sendable {
    /// What to call it: "Safari", "Terminal via curl".
    public var name: String
    public var program: CaptureProgram
    /// Only the connections this process makes for the program; nil for all of them.
    public var via: CaptureProgram?

    public init(name: String, program: CaptureProgram, via: CaptureProgram? = nil) {
        self.name = name
        self.program = program
        self.via = via
    }

    /// The program GuardDog identified, optionally through a process connecting for it.
    public init(_ identity: ProcessIdentity, via: ProcessIdentity? = nil) {
        name = via.map { "\(identity.displayName) via \($0.displayName)" } ?? identity.displayName
        program = CaptureProgram(identity)
        self.via = via.map(CaptureProgram.init)
    }

    /// Whether a connection is the program's: its app is the program, or (with no process given) the process that made
    /// it is, so capturing curl catches curl run from Terminal too; with a process given, the app is the program and
    /// the process is the one given.
    public func matches(app: ProcessIdentity, via: ProcessIdentity?) -> Bool {
        if let wanted = self.via {
            guard program.matches(app), let via else { return false }
            return wanted.matches(via)
        }
        return program.matches(app) || via.map(program.matches) == true
    }

    public func matches(_ facts: FlowFacts) -> Bool { matches(app: facts.app, via: facts.via) }

    /// Whether a connection can be captured at all: TCP or UDP, to somewhere known.
    public static func isCapturable(_ facts: FlowFacts) -> Bool {
        (facts.transport == .tcp || facts.transport == .udp) && facts.remote != nil
    }
}

/// Asking the filter to capture.
public struct CaptureRequest: Codable, Hashable, Sendable {
    public var id: UUID
    public var target: CaptureTarget
    /// Other people's programs' connections, and macOS's own (programs run as root or a system account), too. Needs an
    /// administrator; without it, only the connections of the asker's own programs are captured.
    public var includesOthers: Bool

    public init(id: UUID = UUID(), target: CaptureTarget, includesOthers: Bool = false) {
        self.id = id
        self.target = target
        self.includesOthers = includesOthers
    }
}

/// Who may capture what. A person may capture their own programs: the connections made by programs running as them.
/// Other people's programs, and macOS's own (running as root or a system account), take an administrator: the
/// administrator lock's dialog, or `sudo`. The filter checks each new connection's user against the capture's.
public enum CapturePolicy {
    /// What the administrator dialog says when a capture reaches beyond the asker's own programs.
    public static let prompt = "GuardDog wants to record the network traffic of other people’s programs or of macOS’s own."

    /// Whether a connection made by a program running as `user` is captured for `requester`.
    public static func covers(user: UInt32?, requester: UInt32, includesOthers: Bool) -> Bool {
        if includesOthers || requester == 0 { return true }
        guard let user else { return false }
        return user == requester
    }

    /// Whether starting a capture needs an administrator's say-so first: when it reaches beyond the asker's own
    /// programs, unless the asker is root.
    public static func needsAdministrator(_ request: CaptureRequest, requester: UInt32) -> Bool {
        request.includesOthers && requester != 0
    }

    /// Whether capturing a program means capturing beyond `person`'s own programs: it has been seen connecting as
    /// someone else, or, not seen yet, it's one of macOS's programs outside an app (those run as root or a system
    /// account).
    public static func reachesOthers(_ identity: ProcessIdentity?, users: Set<UInt32>, person: UInt32) -> Bool {
        if users.contains(where: { $0 != person }) { return true }
        guard users.isEmpty, let identity else { return false }
        return identity.isMacOSComponent && identity.appPath == nil
    }
}

/// Which way captured bytes went.
public enum CaptureDirection: String, Codable, Sendable {
    /// From the Mac's program to the other computer.
    case sent
    /// From the other computer to the Mac's program.
    case received
}

/// What writing a connection out needs to know about it: sent once, with its first chunk.
public struct CapturedFlow: Codable, Hashable, Sendable {
    public var transport: TransportProtocol
    /// Who opened it: a program on the Mac (outgoing), or the other computer (incoming).
    public var direction: FlowDirection
    public var local: NetworkEndpoint?
    public var remote: NetworkEndpoint?
    /// When it opened.
    public var opened: Date

    public init(transport: TransportProtocol, direction: FlowDirection, local: NetworkEndpoint?, remote: NetworkEndpoint?, opened: Date) {
        self.transport = transport
        self.direction = direction
        self.local = local
        self.remote = remote
        self.opened = opened
    }

    public init(_ facts: FlowFacts) {
        self.init(transport: facts.transport, direction: facts.direction, local: facts.local, remote: facts.remote, opened: facts.started)
    }
}

/// Bytes one connection carried one way, as the filter saw them.
public struct CaptureChunk: Codable, Hashable, Sendable {
    public var flowID: UUID
    public var direction: CaptureDirection
    public var bytes: Data
    public var time: Date
    /// The connection's ends, on its first chunk (which may carry no bytes: the connection opened).
    public var flow: CapturedFlow?
    /// The connection closed: no more chunks come for it.
    public var isEnd: Bool
    /// Bytes that went this way before these and weren't kept (the capture fell behind, or began after they went): the
    /// file shows them as missing rather than running on as if nothing was.
    public var skipped: UInt64

    public init(flowID: UUID, direction: CaptureDirection, bytes: Data = Data(), time: Date, flow: CapturedFlow? = nil, isEnd: Bool = false,
                skipped: UInt64 = 0) {
        self.flowID = flowID
        self.direction = direction
        self.bytes = bytes
        self.time = time
        self.flow = flow
        self.isEnd = isEnd
        self.skipped = skipped
    }
}

/// What the filter sends the client that asked for a capture, and no one else: its chunks, oldest first.
public struct CaptureBatch: Codable, Hashable, Sendable {
    public var captureID: UUID
    public var chunks: [CaptureChunk]
    /// The capture ended (it was stopped): nothing more comes for it.
    public var ended: Bool

    public init(captureID: UUID, chunks: [CaptureChunk], ended: Bool = false) {
        self.captureID = captureID
        self.chunks = chunks
        self.ended = ended
    }

    /// How many bytes its chunks carry.
    public var byteCount: Int { chunks.reduce(0) { $0 + $1.bytes.count } }
}

/// How a capture is going, in words: "no connections yet", "1 connection, 312 bytes", "12 connections, 1.2 MB".
public enum CaptureText {
    public static func summary(connections: Int, bytes: UInt64) -> String {
        guard connections > 0 else { return "no connections yet" }
        let formatter = ByteCountFormatter()
        formatter.countStyle = .file
        formatter.allowsNonnumericFormatting = false
        return "\(CommandLineTool.count(connections, "connection")), \(formatter.string(fromByteCount: Int64(clamping: bytes)))"
    }
}

/// A capture being written to a pcap file, for `guarddog capture` and Capture Traffic…: its batches become packets, in
/// order, and its end closes the connections it left open.
public struct CaptureRecording: Sendable {
    public let captureID: UUID
    public private(set) var writer = PcapWriter()
    public private(set) var hasEnded = false

    public init(captureID: UUID) {
        self.captureID = captureID
    }

    /// What the file starts with.
    public var header: Data { PcapWriter.header() }

    /// The packets a batch makes, to add to the file: none for another capture's, or once it has ended. The batch that
    /// says it ended closes the connections still open.
    public mutating func take(_ batch: CaptureBatch, now: Date = Date()) -> Data {
        guard batch.captureID == captureID, !hasEnded else { return Data() }
        var data = Data()
        for chunk in batch.chunks { data += writer.write(chunk) }
        if batch.ended { data += finish(at: now) }
        return data
    }

    /// Ends it: the connections still open are closed in the file. Nothing more is taken after.
    public mutating func finish(at date: Date = Date()) -> Data {
        guard !hasEnded else { return Data() }
        hasEnded = true
        return writer.finish(at: date)
    }

    public var connectionCount: Int { writer.connectionCount }
    public var byteCount: UInt64 { writer.byteCount }
    /// "12 connections, 1.2 MB".
    public var summary: String { CaptureText.summary(connections: writer.connectionCount, bytes: writer.byteCount) }
}

// MARK: The sample's captures

/// Captures of the sample traffic (`-GDSampleData`), made up as the filter would send them: each new connection a capture
/// covers opens with a request and an answer, then carries some of the traffic the sample reports for it, then ends.
public struct SampleCaptures: Sendable {
    private struct Running: Sendable {
        var request: CaptureRequest
        var started: Date
    }

    private struct Flow: Sendable {
        var captureID: UUID
        var sent: UInt64
        var received: UInt64
    }

    private var captures: [UUID: Running] = [:]
    private var flows: [UUID: Flow] = [:]
    /// The most made-up bytes a connection carries each way in a second, so a capture of the sample stays small.
    static let mostPerTick: UInt64 = 48 * 1024

    public init() {}

    public var isEmpty: Bool { captures.isEmpty }

    public mutating func start(_ request: CaptureRequest, at now: Date) {
        captures[request.id] = Running(request: request, started: now)
    }

    /// Stops a capture: the batch that says it ended, or nil when there was none.
    public mutating func stop(_ id: UUID) -> CaptureBatch? {
        guard captures.removeValue(forKey: id) != nil else { return nil }
        flows = flows.filter { $0.value.captureID != id }
        return CaptureBatch(captureID: id, chunks: [], ended: true)
    }

    /// The user a sample connection's program runs as: macOS's programs outside an app run as root, the rest as the
    /// person running the sample.
    public static func userID(of facts: FlowFacts, person: UInt32) -> UInt32 {
        if let user = facts.userID { return user }
        return facts.app.isMacOSComponent && facts.app.appPath == nil ? 0 : person
    }

    /// The batches the sample's events make, one for each capture they concern.
    public mutating func batches(for events: [FilterEvent], person: UInt32, now: Date) -> [CaptureBatch] {
        guard !captures.isEmpty else { return [] }
        var chunks: [UUID: [CaptureChunk]] = [:]
        for event in events {
            switch event {
            case let .opened(facts, verdict):
                guard verdict.action == .allowed, CaptureTarget.isCapturable(facts), flows[facts.id] == nil,
                      let capture = captures.values.sorted(by: { $0.started < $1.started }).first(where: { running in
                          running.request.target.matches(facts)
                              && CapturePolicy.covers(user: Self.userID(of: facts, person: person), requester: person,
                                                      includesOthers: running.request.includesOthers)
                      }) else { continue }
                let id = capture.request.id
                let request = Self.request(for: facts)
                let answer = Self.answer(for: facts)
                flows[facts.id] = Flow(captureID: id, sent: UInt64(request.count), received: UInt64(answer.count))
                chunks[id, default: []] += [
                    CaptureChunk(flowID: facts.id, direction: .sent, bytes: request, time: facts.started, flow: CapturedFlow(facts)),
                    CaptureChunk(flowID: facts.id, direction: .received, bytes: answer, time: facts.started.addingTimeInterval(0.02)),
                ]
            case let .traffic(traffic), let .closed(traffic):
                guard var flow = flows[traffic.id], captures[flow.captureID] != nil else { continue }
                var made: [CaptureChunk] = []
                if traffic.sent > flow.sent {
                    let count = min(traffic.sent - flow.sent, Self.mostPerTick)
                    made.append(CaptureChunk(flowID: traffic.id, direction: .sent, bytes: Self.filler(Int(count)), time: traffic.at))
                    flow.sent = traffic.sent
                }
                if traffic.received > flow.received {
                    let count = min(traffic.received - flow.received, Self.mostPerTick)
                    made.append(CaptureChunk(flowID: traffic.id, direction: .received, bytes: Self.filler(Int(count)), time: traffic.at))
                    flow.received = traffic.received
                }
                if case .closed = event {
                    made.append(CaptureChunk(flowID: traffic.id, direction: .sent, time: traffic.at, isEnd: true))
                    flows.removeValue(forKey: traffic.id)
                } else {
                    flows[traffic.id] = flow
                }
                chunks[flow.captureID, default: []] += made
            default:
                continue
            }
        }
        return chunks.keys.sorted { $0.uuidString < $1.uuidString }.map { CaptureBatch(captureID: $0, chunks: chunks[$0] ?? []) }
    }

    /// What a sample connection starts with: a web request to its host.
    static func request(for facts: FlowFacts) -> Data {
        guard facts.transport == .tcp else { return Data("GuardDog sample datagram to \(facts.remoteName)".utf8) }
        return Data("GET / HTTP/1.1\r\nHost: \(facts.remoteName)\r\nUser-Agent: GuardDog-Sample/1.0\r\nAccept: */*\r\n\r\n".utf8)
    }

    /// And what it gets back.
    static func answer(for facts: FlowFacts) -> Data {
        guard facts.transport == .tcp else { return Data("GuardDog sample datagram from \(facts.remoteName)".utf8) }
        let body = "<html><body>A made-up page from \(facts.remoteName).</body></html>\n"
        return Data("HTTP/1.1 200 OK\r\nContent-Type: text/html\r\nContent-Length: \(body.utf8.count)\r\n\r\n\(body)".utf8)
    }

    /// Made-up bytes, readable as text.
    static func filler(_ count: Int) -> Data {
        let line = Array("GuardDog sample traffic, made up for trying GuardDog without its network filter.\n".utf8)
        var bytes = [UInt8]()
        bytes.reserveCapacity(count)
        while bytes.count < count { bytes += line.prefix(count - bytes.count) }
        return Data(bytes)
    }
}
