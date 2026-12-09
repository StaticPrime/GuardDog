import Foundation
import GuardDogKit
import NetworkExtension
import os

/// Captures, for `guarddog capture` and the Monitor's Capture Traffic…. While one runs, each new connection of its program
/// that the rules let through is looked at byte by byte both ways (`FilterDataProvider`), and the bytes are sent, a
/// batch every quarter of a second, to the client that asked for the capture: to no one else, and the filter keeps none
/// of them. A connection already open when the capture starts, a denied one, and one within the Mac aren't captured.
/// When the capture stops, or its client goes, its connections are let go and carry on unwatched.
final class CaptureService: @unchecked Sendable {
    static let shared = CaptureService()

    /// How many bytes the filter asks to see at a time of a captured connection.
    static let peek = 64 * 1024
    /// The most a capture keeps between batches: past it, bytes go uncaptured (and the file marks them missing) until
    /// the client catches up.
    static let mostPending = 32 * 1024 * 1024
    /// The most bytes in one message to a client: a larger batch is sent in parts.
    static let mostPerMessage = 4 * 1024 * 1024
    /// The most captures at once, of every client.
    static let mostCaptures = 16
    /// The most connections captured at once.
    static let mostFlows = 4_096
    /// The most held connections remembered, to be captured if they're let through.
    static let mostHeld = 1_024

    private let log = Logger(subsystem: "com.pugglesoft.GuardDog.Filter", category: "Capture")
    private let lock = NSLock()
    private let queue = DispatchQueue(label: "com.pugglesoft.GuardDog.Filter.capture")
    /// Only used on `queue`.
    private var timer: DispatchSourceTimer?

    /// The provider, to let captured connections go.
    weak var provider: NEFilterDataProvider?

    private struct Capture {
        var request: CaptureRequest
        weak var client: FilterClientSession?
        /// The user who asked, as macOS says.
        var requester: uid_t
        var started: Date
        var pending: [CaptureChunk] = []
        var pendingBytes = 0
    }

    private struct Captured {
        /// The captures it's for, oldest first (two clients can capture the same program).
        var captures: [UUID]
        let flow: NEFilterFlow
        var facts: CapturedFlow
        /// The captures that have had its first chunk, which says what it is.
        var announced: Set<UUID> = []
        /// The offset of the next byte expected each way.
        var nextSent = 0
        var nextReceived = 0
        /// Bytes a capture fell behind on, each way, to be marked missing in its next chunk.
        var owed: [String: UInt64] = [:]
    }

    /// A connection held for an answer, remembered so it's captured if it's let through.
    private struct Held {
        var facts: FlowFacts
        /// Held from a data callback: which way the bytes it was looking at went, where they started, and the bytes.
        var direction: CaptureDirection?
        var offset = 0
        var bytes = Data()
    }

    // Behind `lock`:
    private var captures: [UUID: Capture] = [:]
    private var flows: [UUID: Captured] = [:]
    private var held: [UUID: Held] = [:]

    // MARK: The clients' side

    /// Starts a capture for a client. The listener has checked it may (`CapturePolicy`).
    func start(_ request: CaptureRequest, for client: FilterClientSession) -> FilterResponse {
        let started: Bool = lock.withLock {
            guard captures[request.id] == nil else { return true }
            guard captures.count < Self.mostCaptures else { return false }
            captures[request.id] = Capture(request: request, client: client, requester: client.userID, started: Date())
            return true
        }
        guard started else { return .failure("Too many captures are running. Stop one, then try again.") }
        log.info("A capture started (the \(client.greeting?.role.rawValue ?? "client", privacy: .public), user \(client.userID), \(request.includesOthers ? "everyone's programs" : "its own programs", privacy: .public))")
        queue.async { self.startTimer() }
        return .ok
    }

    /// Stops one of a client's captures: its connections are let go, and what it had left is sent with the end.
    func stop(_ id: UUID, for client: FilterClientSession) -> FilterResponse {
        guard let (capture, released) = remove(id, client: client) else { return .failure("That capture isn’t running.") }
        release(released)
        queue.async { self.send(CaptureBatch(captureID: id, chunks: capture.pending, ended: true), to: client) }
        log.info("A capture stopped")
        return .ok
    }

    /// A client went away: its captures stop, and their connections are let go.
    func clientGone(_ client: FilterClientSession) {
        let ids = lock.withLock { captures.filter { $0.value.client == nil || $0.value.client === client }.map(\.key) }
        for id in ids {
            guard let (_, released) = remove(id, client: nil) else { continue }
            release(released)
            log.info("A capture stopped: its client went away")
        }
    }

    /// Takes a capture out, with the connections no other capture has. `client`: only if it's that client's.
    private func remove(_ id: UUID, client: FilterClientSession?) -> (Capture, [NEFilterFlow])? {
        lock.withLock {
            guard let capture = captures[id], client == nil || capture.client === client else { return nil }
            captures.removeValue(forKey: id)
            var released: [NEFilterFlow] = []
            for (flowID, var captured) in flows where captured.captures.contains(id) {
                captured.captures.removeAll { $0 == id }
                if captured.captures.isEmpty {
                    flows.removeValue(forKey: flowID)
                    released.append(captured.flow)
                } else {
                    flows[flowID] = captured
                }
            }
            if captures.isEmpty { held.removeAll() }
            return (capture, released)
        }
    }

    /// Lets connections go: the rest of their data passes unwatched, as any connection's the rules let through does.
    private func release(_ released: [NEFilterFlow]) {
        guard let provider, !released.isEmpty else { return }
        let fast = FilterService.shared.reportRate == .medium
        for case let socket as NEFilterSocketFlow in released {
            provider.update(socket, using: FilterService.allowData(fast: fast), for: .any)
        }
    }

    // MARK: The connections' side

    /// A connection the rules let through: whether a capture covers it. One that does is watched from now on.
    func adopt(_ facts: FlowFacts, flow: NEFilterFlow) -> Bool {
        guard CaptureTarget.isCapturable(facts) else { return false }
        return lock.withLock {
            guard !captures.isEmpty, flows[facts.id] == nil, flows.count < Self.mostFlows else { return false }
            let covering = captures.filter { _, capture in
                capture.client != nil && capture.request.target.matches(facts)
                    && CapturePolicy.covers(user: facts.userID, requester: capture.requester, includesOthers: capture.request.includesOthers)
            }.sorted { $0.value.started < $1.value.started }.map(\.key)
            guard !covering.isEmpty else { return false }
            flows[facts.id] = Captured(captures: covering, flow: flow, facts: CapturedFlow(facts))
            return true
        }
    }

    /// Bytes a connection carried one way, starting at `offset`: kept for its captures. Returns whether it's captured,
    /// so the provider passes them and looks at the next.
    func data(_ id: UUID, direction: CaptureDirection, offset: Int, bytes: Data, flow: NEFilterFlow) -> Bool {
        lock.withLock {
            guard var captured = flows[id] else { return false }
            let now = Date()
            let expected = direction == .sent ? captured.nextSent : captured.nextReceived
            // Bytes already kept aren't kept again; bytes that went by unseen are marked missing.
            let fresh = offset < expected ? Data(bytes.dropFirst(expected - offset)) : bytes
            let gap = UInt64(max(0, offset - expected))
            let next = max(expected, offset + bytes.count)
            if direction == .sent { captured.nextSent = next } else { captured.nextReceived = next }
            // The local end is often known only once the connection has started.
            if captured.announced.isEmpty, captured.facts.local?.port ?? 0 == 0, let socket = flow as? NEFilterSocketFlow,
               let local = FlowAdapter.ends(of: socket).local, local.port != 0 {
                captured.facts.local = local
            }
            for captureID in captured.captures {
                guard var capture = captures[captureID] else { continue }
                let key = "\(captureID.uuidString)/\(direction.rawValue)"
                let skipped = (captured.owed[key] ?? 0) + gap
                guard capture.pendingBytes + fresh.count <= Self.mostPending else {
                    captured.owed[key] = skipped + UInt64(fresh.count)
                    continue
                }
                guard !fresh.isEmpty || skipped > 0 || !captured.announced.contains(captureID) else { continue }
                captured.owed[key] = nil
                capture.pending.append(CaptureChunk(flowID: id, direction: direction, bytes: fresh, time: now,
                                                    flow: captured.announced.contains(captureID) ? nil : captured.facts, skipped: skipped))
                capture.pendingBytes += fresh.count
                captured.announced.insert(captureID)
                captures[captureID] = capture
            }
            flows[id] = captured
            return true
        }
    }

    /// A captured connection closed: its captures are told, so the file ends it.
    func closed(_ id: UUID) {
        lock.withLock {
            held.removeValue(forKey: id)
            guard let captured = flows.removeValue(forKey: id) else { return }
            let now = Date()
            for captureID in captured.captures {
                guard var capture = captures[captureID] else { continue }
                // One that carried nothing still shows: opened, then closed.
                if !captured.announced.contains(captureID) {
                    capture.pending.append(CaptureChunk(flowID: id, direction: .sent, time: now, flow: captured.facts))
                }
                capture.pending.append(CaptureChunk(flowID: id, direction: .sent, time: now, isEnd: true))
                captures[captureID] = capture
            }
        }
    }

    /// A connection held for an answer, while captures run: remembered, so it's captured if it's let through. One held
    /// from a data callback brings the bytes it held up.
    func holding(_ facts: FlowFacts, direction: CaptureDirection? = nil, offset: Int = 0, bytes: Data = Data()) {
        lock.withLock {
            guard !captures.isEmpty, CaptureTarget.isCapturable(facts) else { return }
            if held.count >= Self.mostHeld { held.removeAll() }
            held[facts.id] = Held(facts: facts, direction: direction, offset: offset, bytes: bytes)
        }
    }

    /// The verdict to resume a held connection with: as decided, unless it's let through and a capture covers it, which
    /// then watches it. The filter's allow verdicts are the ones that report (`FilterService`); a drop doesn't.
    func resuming(_ flow: NEFilterFlow, with verdict: NEFilterVerdict) -> NEFilterVerdict {
        guard let held = lock.withLock({ held.removeValue(forKey: flow.identifier) }), verdict.shouldReport else { return verdict }
        let fast = FilterService.shared.reportRate == .medium
        if verdict is NEFilterNewFlowVerdict {
            guard adopt(held.facts, flow: flow) else { return verdict }
            return Self.watching(fast: fast)
        }
        // Held from a data callback: the bytes it held are captured and passed, and every byte after them looked at.
        guard let direction = held.direction, adopt(held.facts, flow: flow) else { return verdict }
        _ = data(flow.identifier, direction: direction, offset: held.offset, bytes: held.bytes, flow: flow)
        return Self.passing(held.bytes.count, fast: fast)
    }

    // MARK: Verdicts

    /// A new connection being captured: every byte both ways is looked at.
    static func watching(fast: Bool) -> NEFilterNewFlowVerdict {
        let verdict = NEFilterNewFlowVerdict.filterDataVerdict(withFilterInbound: true, peekInboundBytes: peek, filterOutbound: true,
                                                                peekOutboundBytes: peek)
        verdict.shouldReport = true
        verdict.statisticsReportFrequency = fast ? .medium : .low
        return verdict
    }

    /// Bytes of a captured connection: they pass, and the next are looked at.
    static func passing(_ count: Int, fast: Bool) -> NEFilterDataVerdict {
        let verdict = NEFilterDataVerdict(passBytes: count, peekBytes: peek)
        verdict.shouldReport = true
        verdict.statisticsReportFrequency = fast ? .medium : .low
        return verdict
    }

    // MARK: Sending

    /// Only on `queue`.
    private func startTimer() {
        guard timer == nil else { return }
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + 0.25, repeating: 0.25, leeway: .milliseconds(50))
        timer.setEventHandler { [weak self] in self?.flush() }
        timer.resume()
        self.timer = timer
    }

    /// Sends each capture what it gathered since the last time. Runs on `queue`.
    private func flush() {
        let (batches, orphaned, idle): ([(FilterClientSession, CaptureBatch)], [UUID], Bool) = lock.withLock {
            var batches: [(FilterClientSession, CaptureBatch)] = []
            var orphaned: [UUID] = []
            for (id, var capture) in captures {
                guard let client = capture.client else {
                    orphaned.append(id)
                    continue
                }
                guard !capture.pending.isEmpty else { continue }
                batches.append((client, CaptureBatch(captureID: id, chunks: capture.pending)))
                capture.pending = []
                capture.pendingBytes = 0
                captures[id] = capture
            }
            return (batches, orphaned, captures.isEmpty)
        }
        for (client, batch) in batches { send(batch, to: client) }
        for id in orphaned {
            guard let (_, released) = remove(id, client: nil) else { continue }
            release(released)
        }
        if idle, lock.withLock({ captures.isEmpty }) {
            timer?.cancel()
            timer = nil
        }
    }

    /// Sends a batch to its client alone, in parts when it's large (the last part says when it ended).
    private func send(_ batch: CaptureBatch, to client: FilterClientSession) {
        var part: [CaptureChunk] = []
        var size = 0
        for chunk in batch.chunks {
            if size + chunk.bytes.count > Self.mostPerMessage, !part.isEmpty {
                client.deliver(XPCCodec.encode([FilterEvent.capture(CaptureBatch(captureID: batch.captureID, chunks: part))]))
                part = []
                size = 0
            }
            part.append(chunk)
            size += chunk.bytes.count
        }
        client.deliver(XPCCodec.encode([FilterEvent.capture(CaptureBatch(captureID: batch.captureID, chunks: part, ended: batch.ended))]))
    }
}
