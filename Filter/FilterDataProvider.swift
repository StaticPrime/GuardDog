import Foundation
import GuardDogKit
import NetworkExtension
import os

/// The content filter macOS hands every new connection to. Each is decided by the rules and the mode (`FilterService`,
/// `FilterCore`): allowed, with its traffic reported every few seconds and as it closes; denied; or held until someone
/// answers its alert, then resumed.
///
/// macOS calls the filter on one queue at a time, so the work here stays small: the program's identity is cached by
/// audit token (each process's signature is read once), and the rules are filed so a decision takes microseconds.
final class FilterDataProvider: NEFilterDataProvider {
    private let log = Logger(subsystem: "com.pugglesoft.GuardDog.Filter", category: "Filter")
    private let service = FilterService.shared

    override func startFilter(completionHandler: @escaping (Error?) -> Void) {
        service.provider = self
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
        let facts = FlowFacts(id: flow.identifier, started: Date(), direction: FlowAdapter.direction(of: flow),
                              transport: TransportProtocol(socketProtocol: socket.socketProtocol, socketType: socket.socketType),
                              remote: ends.remote, local: ends.local, remoteHostname: FlowAdapter.hostname(of: socket, ends: ends),
                              app: identified.app, via: identified.via, pid: identified.pid, appInstance: identified.instance,
                              userID: identified.userID)
        switch service.decide(facts, flow: flow) {
        case .allow:
            let verdict = NEFilterNewFlowVerdict.allow()
            verdict.shouldReport = true
            verdict.statisticsReportFrequency = service.reportRate == .medium ? .medium : .low
            return verdict
        case .deny:
            return .drop()
        case .pause:
            // Resumed when someone answers (or macOS gives up on it: a UDP connection after 10 seconds).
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
        default:
            break
        }
    }
}
