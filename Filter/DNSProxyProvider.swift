import Foundation
import GuardDogKit
import Network
import NetworkExtension
import os

/// GuardDog's DNS proxy, in the same system extension as its network filter: macOS hands it every DNS lookup on the
/// Mac (over UDP or TCP), with the app it's for, while it's turned on in GuardDog's DNS settings. Each lookup is
/// answered by `DNSProxy`.
final class DNSProxyProvider: NEDNSProxyProvider {
    private let log = Logger(subsystem: "com.pugglesoft.GuardDog.Filter", category: "DNS")
    private let proxy = DNSProxy.shared

    override func startProxy(options: [String: Any]? = nil, completionHandler: @escaping (Error?) -> Void) {
        proxy.started(self)
        completionHandler(nil)
    }

    override func stopProxy(with reason: NEProviderStopReason, completionHandler: @escaping () -> Void) {
        log.info("The DNS proxy is stopping (reason \(reason.rawValue))")
        proxy.stopped()
        completionHandler()
    }

    override func handleNewFlow(_ flow: NEAppProxyFlow) -> Bool {
        // macOS 14's flows carry endpoints of a kind Swift can no longer reach; GuardDog's DNS settings need macOS 15.
        guard #available(macOS 15.0, *) else { return false }
        let identified = FilterService.shared.identify(appToken: flow.metaData.sourceAppAuditToken, processToken: nil)
        // One macOS can't place is named by the signing identifier it passes on with the lookup, unchecked.
        let identity: ProcessIdentity? = identified.app != .unknown ? identified.app
            : ProcessIdentity.unchecked(signingIdentifier: flow.metaData.sourceAppSigningIdentifier)
        // Whose lookups they are, for Settings ▸ Security's "Hide other users' connections".
        let user = identified.userID
        switch flow {
        case let udp as NEAppProxyUDPFlow:
            nonisolated(unsafe) let udp = udp
            udp.open(withLocalFlowEndpoint: nil) { error in
                if let error { return DNSFlows.close(udp, error) }
                DNSFlows.readDatagrams(udp, app: identity, userID: user)
            }
            return true
        case let tcp as NEAppProxyTCPFlow:
            nonisolated(unsafe) let tcp = tcp
            tcp.open(withLocalFlowEndpoint: nil) { error in
                if let error { return DNSFlows.close(tcp, error) }
                DNSFlows.readStream(tcp, unframer: DNSFraming.Unframer(), app: identity, userID: user)
            }
            return true
        default:
            return false
        }
    }
}

/// Reading lookups from the flows macOS hands the proxy, and writing the answers back.
private enum DNSFlows {
    static func close(_ flow: NEAppProxyFlow, _ error: Error?) {
        flow.closeReadWithError(error)
        flow.closeWriteWithError(error)
    }

    /// Each datagram is a lookup; its answer goes back to where it came from. `userID`: who the app runs as.
    @available(macOS 15.0, *)
    static func readDatagrams(_ flow: NEAppProxyUDPFlow, app: ProcessIdentity?, userID: UInt32?) {
        nonisolated(unsafe) let flow = flow
        flow.readDatagrams { datagrams, error in
            guard error == nil, let datagrams, !datagrams.isEmpty else { return close(flow, error) }
            for (datagram, endpoint) in datagrams {
                DNSProxy.shared.answer(datagram, app: app, userID: userID, overTCP: false) { answer in
                    guard let answer else { return }
                    flow.writeDatagrams([(answer, endpoint)]) { _ in }
                }
            }
            readDatagrams(flow, app: app, userID: userID)
        }
    }

    /// Lookups over TCP, each after its two-byte length; answers are written back the same way, in any order (each
    /// carries its lookup's ID).
    static func readStream(_ flow: NEAppProxyTCPFlow, unframer: DNSFraming.Unframer, app: ProcessIdentity?, userID: UInt32?) {
        nonisolated(unsafe) let flow = flow
        flow.readData { data, error in
            guard error == nil, let data, !data.isEmpty else { return close(flow, error) }
            var unframer = unframer
            guard let messages = unframer.take(data) else { return close(flow, nil) }
            for message in messages {
                DNSProxy.shared.answer(message, app: app, userID: userID, overTCP: true) { answer in
                    guard let answer else { return }
                    flow.write(DNSFraming.framed(answer)) { _ in }
                }
            }
            readStream(flow, unframer: unframer, app: app, userID: userID)
        }
    }
}
