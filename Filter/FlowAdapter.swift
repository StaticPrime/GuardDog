import Foundation
import GuardDogKit
import Network
import NetworkExtension

/// Reads what the system says about a connection into GuardDog's terms (`FlowFacts`). macOS 15 describes a connection's
/// ends with Network.framework's endpoints; macOS 14 with older endpoint classes, which today's SDK no longer declares,
/// so they're read by name. Everything that differs between them stays in here.
enum FlowAdapter {
    struct Ends {
        var remote: NetworkEndpoint?
        var local: NetworkEndpoint?
        /// A name the remote end was given as, when it was a name rather than an address.
        var remoteName: String?
    }

    static func ends(of flow: NEFilterSocketFlow) -> Ends {
        if #available(macOS 15.0, *) {
            let remote = endpoint(flow.remoteFlowEndpoint)
            let local = endpoint(flow.localFlowEndpoint)
            return Ends(remote: remote.endpoint, local: local.endpoint, remoteName: remote.name)
        }
        let remote = legacyEndpoint(of: flow, key: "remoteEndpoint")
        let local = legacyEndpoint(of: flow, key: "localEndpoint")
        return Ends(remote: remote.endpoint, local: local.endpoint, remoteName: remote.name)
    }

    /// The name the app asked for, when the system passes it on: a URL's host, the host name an app connected to
    /// through URLSession or Network.framework, or an endpoint given as a name.
    static func hostname(of flow: NEFilterSocketFlow, ends: Ends) -> String? {
        if let host = flow.url?.host(), !host.isEmpty { return host }
        if let name = flow.remoteHostname, !name.isEmpty { return name }
        return ends.remoteName
    }

    static func direction(of flow: NEFilterFlow) -> FlowDirection {
        flow.direction == .inbound ? .incoming : .outgoing
    }

    @available(macOS 15.0, *)
    private static func endpoint(_ endpoint: Network.NWEndpoint?) -> (endpoint: NetworkEndpoint?, name: String?) {
        guard case let .hostPort(host, port) = endpoint else { return (nil, nil) }
        switch host {
        case let .ipv4(address):
            return (NetworkEndpoint(address: Self.address("\(address)"), port: port.rawValue), nil)
        case let .ipv6(address):
            return (NetworkEndpoint(address: Self.address("\(address)"), port: port.rawValue), nil)
        case let .name(name, _):
            return (NetworkEndpoint(address: name, port: port.rawValue), name)
        @unknown default:
            return (nil, nil)
        }
    }

    /// macOS 14: the flow's `remoteEndpoint` or `localEndpoint`, a host endpoint with a `hostname` (an address or a
    /// name) and a `port` written as text.
    private static func legacyEndpoint(of flow: NEFilterSocketFlow, key: String) -> (endpoint: NetworkEndpoint?, name: String?) {
        guard let endpoint = flow.value(forKey: key) as? NSObject,
              endpoint.responds(to: NSSelectorFromString("hostname")), endpoint.responds(to: NSSelectorFromString("port")),
              let hostname = endpoint.value(forKey: "hostname") as? String else { return (nil, nil) }
        let port = UInt16(endpoint.value(forKey: "port") as? String ?? "") ?? 0
        if IPAddress(hostname) != nil {
            return (NetworkEndpoint(address: Self.address(hostname), port: port), nil)
        }
        return (NetworkEndpoint(address: hostname, port: port), hostname)
    }

    /// An address as GuardDog writes it: an IPv4 address carried in IPv6 is written as IPv4, and a zone is dropped.
    private static func address(_ text: String) -> String {
        IPAddress(text)?.description ?? text
    }
}
