import Foundation
import GuardDogKit
import NetworkExtension
import os

/// The content filter macOS hands every new connection to. Each is decided by the rules and the mode (`FilterService`,
/// `FilterCore`): allowed, with its traffic reported every few seconds and as it closes; denied; or held until someone
/// answers its alert, then resumed.
///
/// A connection is named, for the rules and the Monitor, by what the app gave macOS; else by a DNS answer seen for its
/// address (the resolver's lookups are let through untouched, and their answers to the queries they sent are read);
/// else, for TCP, by its first bytes — the server name of a TLS greeting or the Host of an HTTP request — so those
/// connections are decided once their first bytes arrive. After that, the filter sees no more of a connection's data,
/// unless someone captures its program (`CaptureService`): then every byte of the connections the rules let through is
/// looked at both ways, passed on, and sent to the one who asked. It does keep hold of each connection it let through while it's open, and drops
/// it as soon as a rule comes to deny it (`FilterService`).
///
/// macOS calls the filter on one queue at a time, so the work here stays small: the program's identity is cached by
/// audit token (each process's signature is read once), and the rules are filed so a decision takes microseconds.
final class FilterDataProvider: NEFilterDataProvider {
    private let log = Logger(subsystem: "com.pugglesoft.GuardDog.Filter", category: "Filter")
    private let service = FilterService.shared
    private let captures = CaptureService.shared

    override func startFilter(completionHandler: @escaping (Error?) -> Void) {
        service.provider = self
        captures.provider = self
        // Every connection comes here, whichever way it goes.
        let settings = NEFilterSettings(rules: [], defaultAction: .filterData)
        // macOS calls it once, from its own queue.
        nonisolated(unsafe) let completionHandler = completionHandler
        apply(settings) { [log] error in
            if let error {
                log.error("The filter's settings weren't applied: \(error.localizedDescription, privacy: .public)")
            } else {
                log.info("The filter started")
            }
            completionHandler(error)
        }
        service.filterStarted()
    }

    override func stopFilter(with reason: NEProviderStopReason, completionHandler: @escaping () -> Void) {
        log.info("The filter stopped (reason \(reason.rawValue))")
        service.filterStopped()
        completionHandler()
    }

    override func handleNewFlow(_ flow: NEFilterFlow) -> NEFilterNewFlowVerdict {
        guard let socket = flow as? NEFilterSocketFlow else { return .allow() }
        let ends = FlowAdapter.ends(of: socket)
        // Connections within the Mac aren't watched.
        if let remote = ends.remote, IPAddress(remote.address)?.scope == .loopback { return .allow() }
        var processToken: Data?
        if #available(macOS 13.0, *) { processToken = flow.sourceProcessAuditToken }
        let identified = service.identify(appToken: flow.sourceAppAuditToken, processToken: processToken)
        let given = FlowAdapter.hostname(of: socket, ends: ends)
        var facts = FlowFacts(id: flow.identifier, started: Date(), direction: FlowAdapter.direction(of: flow),
                              transport: TransportProtocol(socketProtocol: socket.socketProtocol, socketType: socket.socketType),
                              remote: ends.remote, local: ends.local, remoteHostname: given,
                              app: identified.app, via: identified.via, pid: identified.pid, appInstance: identified.instance,
                              userID: identified.userID, hostnameSource: .flow)
        // Named by a DNS answer the resolver received for its address.
        if facts.remoteHostname == nil, facts.direction == .outgoing, let address = facts.remote?.address,
           let name = service.names.name(for: address) {
            facts.remoteHostname = name
            facts.hostnameSource = .dns
        }
        if FilterCore.isResolverLookup(facts) {
            // Never held or dropped. Unencrypted (port 53), its queries and its answers are read as they come: an answer
            // to a query it sent gives names to addresses.
            _ = service.decide(facts, flow: flow)
            guard facts.servicePort == 53 else { return reporting(.allow()) }
            service.watchLookup(facts.id, isStream: socket.socketType == SOCK_STREAM)
            return reporting(.filterDataVerdict(withFilterInbound: true, peekInboundBytes: Self.answerPeek, filterOutbound: true,
                                                peekOutboundBytes: Self.answerPeek))
        }
        if facts.remoteHostname == nil, facts.direction == .outgoing, facts.transport == .tcp, facts.remote != nil {
            // Decided once its first bytes name it (a TLS greeting or an HTTP request), or the server speaks first.
            service.peek(facts)
            return reporting(.filterDataVerdict(withFilterInbound: true, peekInboundBytes: 1, filterOutbound: true,
                                                peekOutboundBytes: FirstBytes.peekLength))
        }
        switch service.decide(facts, flow: flow) {
        case .allow:
            // A capture of its program looks at every byte of it.
            if captures.adopt(facts, flow: flow) { return CaptureService.watching(fast: service.reportRate == .medium) }
            return reporting(.allow())
        case .deny:
            return .drop()
        case .pause:
            // Resumed when someone answers (or macOS gives up on it: a UDP connection after 10 seconds).
            captures.holding(facts)
            return .pause()
        }
    }

    /// A held connection is resumed (`FilterService`): one let through is captured from here if a capture covers it.
    override func resumeFlow(_ flow: NEFilterFlow, with verdict: NEFilterVerdict) {
        super.resumeFlow(flow, with: captures.resuming(flow, with: verdict))
    }

    /// The most of a lookup's bytes read at a time.
    private static let answerPeek = 4_096

    /// A lookup's bytes passed on, and the next looked at; once they can't be read as DNS, the rest of them let through.
    private func lookupVerdict(_ keepReading: Bool, passing count: Int) -> NEFilterDataVerdict {
        keepReading ? NEFilterDataVerdict(passBytes: count, peekBytes: Self.answerPeek) : FilterService.allowData(fast: service.reportRate == .medium)
    }

    private func reporting(_ verdict: NEFilterNewFlowVerdict) -> NEFilterNewFlowVerdict {
        verdict.shouldReport = true
        verdict.statisticsReportFrequency = service.reportRate == .medium ? .medium : .low
        return verdict
    }

    override func handleOutboundData(from flow: NEFilterFlow, readBytesStartOffset offset: Int, readBytes: Data) -> NEFilterDataVerdict {
        if let keepReading = service.lookupSent(flow.identifier, readBytes, at: offset) {
            return lookupVerdict(keepReading, passing: readBytes.count)
        }
        guard var facts = service.peeking(flow.identifier) else { return captured(flow, .sent, offset, readBytes) }
        // A TLS greeting can be longer than the first look: wait for the rest of it.
        if offset == 0, let needed = FirstBytes.lengthNeeded(readBytes) { return NEFilterDataVerdict(passBytes: 0, peekBytes: needed) }
        if let found = FirstBytes.serverName(in: readBytes) {
            facts.remoteHostname = found.name
            // A DNS answer that gave the address this name (since the connection started) vouches for it.
            let vouched = facts.remote.map { service.names.names(for: $0.address).contains(found.name) } ?? false
            facts.hostnameSource = vouched ? .dns : found.source
        }
        return decideFromData(facts, flow, bytes: (.sent, offset, readBytes))
    }

    override func handleInboundData(from flow: NEFilterFlow, readBytesStartOffset offset: Int, readBytes: Data) -> NEFilterDataVerdict {
        if let keepReading = service.lookupReceived(flow.identifier, readBytes, at: offset) {
            return lookupVerdict(keepReading, passing: readBytes.count)
        }
        // The server spoke first: there's no name to read.
        guard let facts = service.peeking(flow.identifier) else { return captured(flow, .received, offset, readBytes) }
        return decideFromData(facts, flow, bytes: (.received, offset, readBytes))
    }

    /// Bytes of a connection already decided: passed, and the next looked at, while a capture has it; otherwise the rest
    /// of it is let through.
    private func captured(_ flow: NEFilterFlow, _ direction: CaptureDirection, _ offset: Int, _ bytes: Data) -> NEFilterDataVerdict {
        let fast = service.reportRate == .medium
        guard captures.data(flow.identifier, direction: direction, offset: offset, bytes: bytes, flow: flow) else {
            return FilterService.allowData(fast: fast)
        }
        return CaptureService.passing(bytes.count, fast: fast)
    }

    override func handleOutboundDataComplete(for flow: NEFilterFlow) -> NEFilterDataVerdict {
        guard let facts = service.peeking(flow.identifier) else { return FilterService.allowData(fast: service.reportRate == .medium) }
        return decideFromData(facts, flow)
    }

    override func handleInboundDataComplete(for flow: NEFilterFlow) -> NEFilterDataVerdict {
        guard let facts = service.peeking(flow.identifier) else { return FilterService.allowData(fast: service.reportRate == .medium) }
        return decideFromData(facts, flow)
    }

    /// Decides a connection from its first bytes (`bytes`: which way they went, where they start, and them), or as one
    /// way of it ends with none.
    private func decideFromData(_ facts: FlowFacts, _ flow: NEFilterFlow,
                                bytes: (direction: CaptureDirection, offset: Int, data: Data)? = nil) -> NEFilterDataVerdict {
        switch service.decide(facts, flow: flow, fromData: true) {
        case .allow:
            // A capture of its program has it from these first bytes on.
            if let bytes, captures.adopt(facts, flow: flow) { return captured(flow, bytes.direction, bytes.offset, bytes.data) }
            return FilterService.allowData(fast: service.reportRate == .medium)
        case .deny:
            return .drop()
        case .pause:
            captures.holding(facts, direction: bytes?.direction, offset: bytes?.offset ?? 0, bytes: bytes?.data ?? Data())
            return .pause()
        }
    }

    override func handle(_ report: NEFilterReport) {
        guard let flow = report.flow else { return }
        switch report.event {
        case .statistics:
            service.traffic(id: flow.identifier, received: UInt64(report.bytesInboundCount), sent: UInt64(report.bytesOutboundCount), closed: false)
        case .flowClosed:
            service.traffic(id: flow.identifier, received: UInt64(report.bytesInboundCount), sent: UInt64(report.bytesOutboundCount), closed: true)
            captures.closed(flow.identifier)
        default:
            break
        }
    }
}
