import Foundation

/// This Mac's address on the internet, which places it on the map when no place is chosen. It's learned from the Mac
/// itself or its router, never from a server on the internet: a global IPv6 address on one of the Mac's own network
/// interfaces, else a public IPv4 address on one (no router between the Mac and the internet), else the address the
/// router says it has. These are the parts that don't touch the network: which addresses are public, which interfaces
/// are the Mac's own, which address to take, and what the router's answer means.
public enum PublicAddress {
    /// An address on one of the Mac's network interfaces ("en0"), as `getifaddrs` lists them.
    public struct InterfaceAddress: Hashable, Sendable {
        public var interface: String
        public var address: IPAddress

        public init(interface: String, address: IPAddress) {
            self.interface = interface
            self.address = address
        }

        /// Nil for text that isn't an address.
        public init?(_ interface: String, _ text: String) {
            guard let address = IPAddress(text) else { return nil }
            self.init(interface: interface, address: address)
        }
    }

    /// Whether the internet can reach an address. An IPv4 address mustn't be private, shared by a provider's NAT
    /// (100.64.0.0/10), link-local, loopback, multicast, for documentation or benchmarks, or otherwise reserved. An IPv6
    /// address must be global unicast (2000::/3), and not one of the protocols' own (2001::/23, Teredo's among them), for
    /// documentation, or 6to4, whose real address is the IPv4 one it carries (`sixToFour`).
    public static func isPublic(_ address: IPAddress) -> Bool {
        if address.isIPv4 { return !reservedIPv4.contains { address.bytes.hasPrefix($0.network, bits: $0.bits) } }
        return address.bytes.hasPrefix([0x20], bits: 3) && !reservedIPv6.contains { address.bytes.hasPrefix($0.network, bits: $0.bits) }
    }

    /// IPv4's ranges that aren't on the internet: "this network", private, shared, loopback, link-local, the protocols'
    /// own, documentation, the old 6to4 relays, benchmarking, and multicast with everything above it.
    private static let reservedIPv4: [(network: [UInt8], bits: Int)] = [
        ([0, 0, 0, 0], 8), ([10, 0, 0, 0], 8), ([100, 64, 0, 0], 10), ([127, 0, 0, 0], 8), ([169, 254, 0, 0], 16),
        ([172, 16, 0, 0], 12), ([192, 0, 0, 0], 24), ([192, 0, 2, 0], 24), ([192, 88, 99, 0], 24), ([192, 168, 0, 0], 16),
        ([198, 18, 0, 0], 15), ([198, 51, 100, 0], 24), ([203, 0, 113, 0], 24), ([224, 0, 0, 0], 3),
    ]

    /// Global unicast IPv6's ranges that don't place a Mac: the protocols' own (Teredo, benchmarking, ORCHID and the
    /// like), documentation (both blocks), and 6to4.
    private static let reservedIPv6: [(network: [UInt8], bits: Int)] = [
        ([0x20, 0x01, 0x00, 0x00], 23), ([0x20, 0x01, 0x0D, 0xB8], 32), ([0x20, 0x02], 16), ([0x3F, 0xFF, 0x00], 20),
    ]

    /// The IPv4 address a 6to4 address (2002::/16) carries in its next 32 bits: the public address of the router that
    /// made it. Nil for any other address.
    public static func sixToFour(_ address: IPAddress) -> IPAddress? {
        guard !address.isIPv4, address.bytes.hasPrefix([0x20, 0x02], bits: 16) else { return nil }
        return IPAddress(networkBytes: Array(address.bytes[2..<6]))
    }

    /// Whether an interface is one of the Mac's own ways onto a network: Ethernet or Wi-Fi ("en0", "en7", an iPhone
    /// over USB too). Tunnels and VPNs (utun, ipsec, ppp, gif, stf), Apple's links between devices (awdl, llw, anpi, ap,
    /// nan), bridges to virtual machines and loopback aren't: their addresses say where something else is.
    public static func isOwnInterface(_ name: String) -> Bool {
        guard name.hasPrefix("en") else { return false }
        let number = name.dropFirst(2)
        return !number.isEmpty && number.allSatisfy { $0.isASCII && $0.isNumber }
    }

    /// The address that places the Mac, from those on its interfaces: a global IPv6 address first (or the public IPv4
    /// address in a 6to4 one), else a public IPv4 address, each from the primary interfaces first (`primary`, most
    /// preferred first), then in the order listed. Only the Mac's own interfaces count. Nil when it has none, as behind
    /// a router.
    public static func pick(from addresses: [InterfaceAddress], primary: [String] = []) -> IPAddress? {
        let own = addresses.enumerated().filter { isOwnInterface($0.element.interface) }
        func rank(_ entry: (offset: Int, element: InterfaceAddress)) -> (Int, Int) {
            (primary.firstIndex(of: entry.element.interface) ?? primary.count, entry.offset)
        }
        let ordered = own.sorted { rank($0) < rank($1) }.map(\.element.address)
        let fromIPv6 = ordered.lazy.filter { !$0.isIPv4 }.compactMap { address -> IPAddress? in
            if let carried = sixToFour(address) { return isPublic(carried) ? carried : nil }
            return isPublic(address) ? address : nil
        }.first
        return fromIPv6 ?? ordered.first { $0.isIPv4 && isPublic($0) }
    }

    /// What the router says its address on the internet is.
    public enum RouterAnswer: Hashable, Sendable {
        /// Its public address.
        case address(IPAddress)
        /// A private or shared address: another router, or the provider's (carrier-grade NAT), is between it and the
        /// internet, so the address the internet sees isn't known.
        case behindAnother
        /// Nothing: it doesn't speak PCP, NAT-PMP or UPnP (or has them turned off), or the Mac isn't online.
        case none
    }

    /// Reads the router's answer as macOS's mDNSResponder passes it on (`DNSServiceNATPortMappingCreate`): an IPv4
    /// address in network byte order, as it lies in memory, and 0 for none.
    public static func routerAnswer(networkOrder value: UInt32) -> RouterAnswer {
        guard value != 0, let address = IPAddress(networkBytes: withUnsafeBytes(of: value) { Array($0) }) else { return .none }
        return isPublic(address) ? .address(address) : .behindAnother
    }
}

extension IPAddress {
    /// An address from its bytes in network order: 4 for IPv4, 16 for IPv6 (one carrying IPv4 is read as that). Nil for
    /// any other count.
    public init?(networkBytes bytes: [UInt8]) {
        var buffer = [CChar](repeating: 0, count: Int(INET6_ADDRSTRLEN))
        let written: Bool
        switch bytes.count {
        case 4:
            var address = in_addr()
            withUnsafeMutableBytes(of: &address) { $0.copyBytes(from: bytes) }
            written = inet_ntop(AF_INET, &address, &buffer, socklen_t(buffer.count)) != nil
        case 16:
            var address = in6_addr()
            withUnsafeMutableBytes(of: &address) { $0.copyBytes(from: bytes) }
            written = inet_ntop(AF_INET6, &address, &buffer, socklen_t(buffer.count)) != nil
        default:
            return nil
        }
        guard written else { return nil }
        let end = buffer.firstIndex(of: 0) ?? buffer.endIndex
        self.init(String(decoding: buffer[..<end].map { UInt8(bitPattern: $0) }, as: UTF8.self))
    }
}

private extension Array where Element == UInt8 {
    /// Whether the first `bits` bits are the network's.
    func hasPrefix(_ network: [UInt8], bits: Int) -> Bool {
        guard bits <= count * 8, bits <= network.count * 8 else { return false }
        for index in 0..<(bits / 8) where self[index] != network[index] { return false }
        let rest = bits % 8
        guard rest > 0 else { return true }
        let mask = UInt8(0xFF) << (8 - rest)
        return self[bits / 8] & mask == network[bits / 8] & mask
    }
}
