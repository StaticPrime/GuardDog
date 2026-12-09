import Foundation

/// The DNS servers the Mac's network settings give: its own (no match domains), and those a VPN sets for its domains.
public struct SystemResolver: Codable, Hashable, Sendable {
    public var servers: [String]
    /// The domains it answers for, with every name under them; empty for the network's own servers.
    public var matchDomains: [String]

    public init(servers: [String], matchDomains: [String] = []) {
        self.servers = servers
        self.matchDomains = matchDomains.map(HostName.normalized).filter { !$0.isEmpty }
    }
}

/// Where a lookup goes.
public enum DNSRoute: Hashable, Sendable {
    /// To the servers chosen in Settings.
    case chosen
    /// To these servers of the network's (or a VPN's, or an exception's own), unencrypted, for this reason.
    case network([String], DNSRouteReason)
    /// Nowhere: there's no server to ask.
    case nowhere
}

public enum DNSRouteReason: String, Codable, Sendable {
    /// No servers are chosen: lookups go where they always have.
    case networkServers
    /// A name on the local network, or one of the private addresses' reverse lookups.
    case localName
    /// A domain in Settings' exceptions, for the network's own servers.
    case exception
    /// A domain in Settings' exceptions with a server of its own.
    case exceptionServer
    /// A domain a VPN (or another network setting) has servers for.
    case splitDNS
    /// The chosen server's own name, looked up to reach it.
    case serverName
    /// The chosen servers didn't answer.
    case unreachable
    /// The profile that's on has encryption turned off.
    case unencryptedProfile

    public var title: String {
        switch self {
        case .networkServers: "Network’s DNS"
        case .localName: "Local name"
        case .exception: "Exception"
        case .exceptionServer: "Exception’s server"
        case .splitDNS: "VPN’s DNS"
        case .serverName: "Server’s own name"
        case .unreachable: "Network’s DNS (servers unreachable)"
        case .unencryptedProfile: "Network’s DNS (profile unencrypted)"
        }
    }
}

/// Decides where each lookup goes: an exception's own server for its domain, local names, exceptions and a VPN's
/// domains to the network's servers, everything while a profile with encryption turned off is on too; the rest to the
/// chosen servers, when there are any.
public enum DNSRouting {
    /// Names that only mean something on the local network, and the reverse lookups of private addresses: never sent
    /// to a server on the internet. (A Wi-Fi sign-in page's check goes this way too, so it works before the internet
    /// does.)
    public static let localDomains: [String] = [
        "local", "localhost", "localdomain", "lan", "home", "home.arpa", "internal", "intranet", "private", "corp",
        "captive.apple.com",
        "10.in-addr.arpa", "168.192.in-addr.arpa", "254.169.in-addr.arpa",
    ] + (16...31).map { "\($0).172.in-addr.arpa" } + [
        "c.f.ip6.arpa", "d.f.ip6.arpa", "8.e.f.ip6.arpa", "9.e.f.ip6.arpa", "a.e.f.ip6.arpa", "b.e.f.ip6.arpa",
    ]

    /// Where a lookup for `name` goes, with `profile` on (nil: none is).
    public static func route(_ name: String, settings: DNSSettings, system: [SystemResolver], profile: UUID? = nil) -> DNSRoute {
        let name = HostName.normalized(name)
        let own = system.first { $0.matchDomains.isEmpty && !$0.servers.isEmpty }?.servers ?? []
        let toNetwork: (DNSRouteReason) -> DNSRoute = { reason in own.isEmpty ? .nowhere : .network(own, reason) }
        // The exception for the name: the one for the longest domain that covers it, of those for the profile that's on.
        let exception = settings.exceptions
            .filter { $0.applies(in: profile) && !$0.normalizedDomain.isEmpty && covers($0.normalizedDomain, name) }
            .max { $0.normalizedDomain.count < $1.normalizedDomain.count }

        // A VPN's domains go to its servers, and an exception's domain to its own server: the longest match wins, and
        // of a VPN's domain and an exception as long, the exception, which the person set.
        var vpn: (servers: [String], length: Int)?
        for resolver in system where !resolver.servers.isEmpty {
            for domain in resolver.matchDomains where covers(domain, name) && domain.count > (vpn?.length ?? -1) {
                vpn = (resolver.servers, domain.count)
            }
        }
        if let exception, exception.hasServer, let server = exception.server?.trimmingCharacters(in: .whitespaces),
           exception.normalizedDomain.count >= (vpn?.length ?? -1) {
            return .network([server], .exceptionServer)
        }
        if let vpn { return .network(vpn.servers, .splitDNS) }

        guard settings.usesOwnServers else { return toNetwork(.networkServers) }
        if settings.servers.contains(where: { $0.serverName == name }) { return toNetwork(.serverName) }
        if !name.contains(".") || localDomains.contains(where: { covers($0, name) }) { return toNetwork(.localName) }
        if exception != nil { return toNetwork(.exception) }
        if !settings.encrypts(in: profile) { return toNetwork(.unencryptedProfile) }
        return .chosen
    }

    /// Whether a domain covers a name: the name itself, or one under it.
    public static func covers(_ domain: String, _ name: String) -> Bool {
        name == domain || name.hasSuffix("." + domain)
    }
}
