import Darwin
import Foundation
import GuardDogKit
import os
import SystemConfiguration

/// Tells which network the Mac is on, by its router's hardware (MAC) address: every device on a network sees the same
/// one, and reading it needs no permission. Watches macOS's network state for the default route changing, then looks
/// the router up in the Mac's address table (asking it to fill the entry in if it hasn't yet).
final class NetworkWatcher: @unchecked Sendable {
    private let log = Logger(subsystem: "com.pugglesoft.GuardDog.Filter", category: "Networks")
    private let queue = DispatchQueue(label: "com.pugglesoft.GuardDog.Filter.networks")
    private var store: SCDynamicStore?
    private var generation = 0
    private let changed: @Sendable (NetworkSighting?) -> Void

    init(changed: @escaping @Sendable (NetworkSighting?) -> Void) {
        self.changed = changed
    }

    private static let keys = ["State:/Network/Global/IPv4", "State:/Network/Global/IPv6"]

    func start() {
        queue.async { [self] in
            var context = SCDynamicStoreContext(version: 0, info: Unmanaged.passUnretained(self).toOpaque(), retain: nil, release: nil,
                                                copyDescription: nil)
            let callback: SCDynamicStoreCallBack = { _, _, info in
                guard let info else { return }
                Unmanaged<NetworkWatcher>.fromOpaque(info).takeUnretainedValue().networkChanged()
            }
            guard let store = SCDynamicStoreCreate(nil, "GuardDog Filter Networks" as CFString, callback, &context) else {
                log.error("Networks can't be watched: \(String(cString: SCErrorString(SCError())), privacy: .public)")
                return
            }
            SCDynamicStoreSetNotificationKeys(store, Self.keys as CFArray, nil)
            SCDynamicStoreSetDispatchQueue(store, queue)
            self.store = store
            check(generation: generation, attempt: 0)
        }
    }

    private func networkChanged() {
        generation += 1
        let current = generation
        // The router's entry comes a moment after the route does.
        queue.asyncAfter(deadline: .now() + 1) { [self] in check(generation: current, attempt: 0) }
    }

    /// Looks for the router: up to six tries, two seconds apart, prompting the address table after the first.
    private func check(generation current: Int, attempt: Int) {
        guard current == generation else { return }
        guard let store, let global = SCDynamicStoreCopyValue(store, Self.keys[0] as CFString) as? [String: Any],
              let router = global["Router"] as? String else {
            changed(nil)
            return
        }
        let interface = global["PrimaryInterface"] as? String
        if let mac = Self.hardwareAddress(of: router), let normalized = KnownNetwork.normalizedMAC(mac) {
            log.info("On the network with router \(normalized, privacy: .private) on \(interface ?? "?", privacy: .public)")
            changed(NetworkSighting(routerMAC: normalized, routerAddress: router, interface: interface))
            return
        }
        guard attempt < 5 else {
            log.info("The router's hardware address couldn't be read: the network isn't told")
            changed(nil)
            return
        }
        if attempt == 0 { Self.nudge(router) }
        queue.asyncAfter(deadline: .now() + 2) { [self] in check(generation: current, attempt: attempt + 1) }
    }

    /// Sends one empty datagram to the router's discard port, so the Mac looks up its hardware address.
    private static func nudge(_ router: String) {
        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = in_port_t(9).bigEndian
        guard inet_pton(AF_INET, router, &address.sin_addr) == 1 else { return }
        let socket = Darwin.socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP)
        guard socket >= 0 else { return }
        defer { close(socket) }
        _ = withUnsafePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { sendto(socket, nil, 0, 0, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
        }
    }

    /// The hardware address the Mac's address table (ARP) has for an IPv4 address: "a4:2b:b0:12:34:56", or nil.
    static func hardwareAddress(of ip: String) -> String? {
        var target = in_addr()
        guard inet_pton(AF_INET, ip, &target) == 1 else { return nil }
        // CTL_NET, PF_ROUTE, 0, AF_INET, NET_RT_FLAGS, RTF_LLINFO: the entries with link-layer addresses.
        var mib: [Int32] = [CTL_NET, PF_ROUTE, 0, AF_INET, 2, 0x400]
        var size = 0
        guard sysctl(&mib, UInt32(mib.count), nil, &size, nil, 0) == 0, size > 0 else { return nil }
        var buffer = [UInt8](repeating: 0, count: size)
        guard sysctl(&mib, UInt32(mib.count), &buffer, &size, nil, 0) == 0 else { return nil }
        return buffer.withUnsafeBytes { raw -> String? in
            var offset = 0
            let headerSize = MemoryLayout<rt_msghdr>.size
            while offset + headerSize <= size {
                let header = raw.loadUnaligned(fromByteOffset: offset, as: rt_msghdr.self)
                let length = Int(header.rtm_msglen)
                guard length > 0 else { break }
                defer { offset += length }
                let inOffset = offset + headerSize
                guard inOffset + MemoryLayout<sockaddr_in>.size <= size else { break }
                let address = raw.loadUnaligned(fromByteOffset: inOffset, as: sockaddr_in.self)
                guard address.sin_addr.s_addr == target.s_addr else { continue }
                // The link-layer address follows, at the next 4-byte boundary.
                let inLength = Int(address.sin_len)
                let linkOffset = inOffset + (inLength > 0 ? ((inLength - 1) | 3) + 1 : 4)
                guard linkOffset + 8 <= size else { continue }
                let link = raw.loadUnaligned(fromByteOffset: linkOffset, as: sockaddr_dl.self)
                guard link.sdl_alen == 6 else { continue }
                let start = linkOffset + 8 + Int(link.sdl_nlen)
                guard start + 6 <= size else { continue }
                return (0..<6).map { String(format: "%02x", raw[start + $0]) }.joined(separator: ":")
            }
            return nil
        }
    }
}

/// Restoring a backup needs an administrator: the app asks for one (an administrator's name and password) and sends
/// the authorization; the filter checks it has the right.
enum AdminCheck {
    static let restoreRight = "com.pugglesoft.GuardDog.restore"

    /// Whether the authorization a client sent (`AuthorizationExternalForm`) holds the right, without asking anyone.
    static func verify(_ external: Data, right: String = restoreRight) -> Bool {
        guard external.count == MemoryLayout<AuthorizationExternalForm>.size else { return false }
        var form = AuthorizationExternalForm()
        withUnsafeMutableBytes(of: &form) { $0.copyBytes(from: external) }
        var authorization: AuthorizationRef?
        guard AuthorizationCreateFromExternalForm(&form, &authorization) == errAuthorizationSuccess, let authorization else { return false }
        defer { AuthorizationFree(authorization, []) }
        return right.withCString { name in
            var item = AuthorizationItem(name: name, valueLength: 0, value: nil, flags: 0)
            return withUnsafeMutablePointer(to: &item) { pointer in
                var rights = AuthorizationRights(count: 1, items: pointer)
                return AuthorizationCopyRights(authorization, &rights, nil, [.extendRights], nil) == errAuthorizationSuccess
            }
        }
    }
}
