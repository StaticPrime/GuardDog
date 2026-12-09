import Foundation
import os

/// An IPv4 or IPv6 address, parsed from text, with what kind of place it points to.
public struct IPAddress: Hashable, Sendable, CustomStringConvertible {
    /// 4 bytes for IPv4, 16 for IPv6, in network order.
    public let bytes: [UInt8]

    public var isIPv4: Bool { bytes.count == 4 }

    /// Parses "192.0.2.1", "2001:db8::1", "fe80::1%en0" (the zone is dropped) and IPv4-mapped IPv6 addresses
    /// ("::ffff:192.0.2.1", which is read as the IPv4 address it carries). Nil for anything else.
    public init?(_ text: String) {
        var text = text
        if text.hasPrefix("["), text.hasSuffix("]") { text = String(text.dropFirst().dropLast()) }
        if let percent = text.firstIndex(of: "%") { text = String(text[..<percent]) }
        var v4 = in_addr()
        if inet_pton(AF_INET, text, &v4) == 1 {
            bytes = withUnsafeBytes(of: &v4) { Array($0) }
            return
        }
        var v6 = in6_addr()
        guard inet_pton(AF_INET6, text, &v6) == 1 else { return nil }
        let all = withUnsafeBytes(of: &v6) { Array($0) }
        if all[0..<10].allSatisfy({ $0 == 0 }), all[10] == 0xFF, all[11] == 0xFF {
            bytes = Array(all[12..<16])
        } else {
            bytes = all
        }
    }

    public var description: String {
        var buffer = [CChar](repeating: 0, count: Int(INET6_ADDRSTRLEN))
        if isIPv4 {
            var address = in_addr()
            withUnsafeMutableBytes(of: &address) { $0.copyBytes(from: bytes) }
            inet_ntop(AF_INET, &address, &buffer, socklen_t(buffer.count))
        } else {
            var address = in6_addr()
            withUnsafeMutableBytes(of: &address) { $0.copyBytes(from: bytes) }
            inet_ntop(AF_INET6, &address, &buffer, socklen_t(buffer.count))
        }
        let end = buffer.firstIndex(of: 0) ?? buffer.endIndex
        return String(decoding: buffer[..<end].map { UInt8(bitPattern: $0) }, as: UTF8.self)
    }

    /// What kind of place an address points to.
    public enum Scope: String, Sendable, Codable {
        /// This Mac itself.
        case loopback
        /// A device on the same network as this Mac (private ranges, link-local, unique local).
        case localNetwork
        /// Many devices at once (multicast, including Bonjour's).
        case multicast
        /// Every device on the network.
        case broadcast
        /// Anywhere else: the internet.
        case internet
    }

    public var scope: Scope {
        if isIPv4 {
            let (a, b) = (bytes[0], bytes[1])
            if a == 127 { return .loopback }
            if bytes == [255, 255, 255, 255] { return .broadcast }
            if a >= 224 && a <= 239 { return .multicast }
            if a == 10 || (a == 172 && (16...31).contains(b)) || (a == 192 && b == 168) || (a == 169 && b == 254)
                || (a == 100 && (64...127).contains(b)) || a == 0 {
                return .localNetwork
            }
            return LocalNetworks.contains(self) ? .localNetwork : .internet
        }
        if bytes == [UInt8](repeating: 0, count: 15) + [1] { return .loopback }
        if bytes[0] == 0xFF { return .multicast }
        if bytes[0] == 0xFE && (bytes[1] & 0xC0) == 0x80 { return .localNetwork }
        if (bytes[0] & 0xFE) == 0xFC { return .localNetwork }
        if bytes.allSatisfy({ $0 == 0 }) { return .localNetwork }
        return LocalNetworks.contains(self) ? .localNetwork : .internet
    }
}

/// The networks besides the private ranges that count as the local network (Settings ▸ Advanced), for every address
/// this process judges: set from the filter's settings wherever they're read.
public enum LocalNetworks {
    private static let patterns = OSAllocatedUnfairLock<[AddressPattern]>(initialState: [])

    /// Sets them from the settings' list; entries that aren't addresses, ranges or networks are left out.
    public static func set(_ entries: [String]) {
        let parsed = entries.compactMap(AddressPattern.init)
        patterns.withLock { $0 = parsed }
    }

    public static func contains(_ address: IPAddress) -> Bool {
        patterns.withLock { list in list.contains { $0.contains(address) } }
    }
}
