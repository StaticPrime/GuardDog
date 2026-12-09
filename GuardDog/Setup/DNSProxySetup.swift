import Foundation
import GuardDogKit
import NetworkExtension
import Observation
import os

/// Where GuardDog's DNS proxy stands with macOS.
enum DNSProxyStanding: Equatable {
    case unknown
    /// The DNS proxy needs macOS 15 or later.
    case unsupported
    case off
    case on
    /// GuardDog's settings have it on, but macOS has it off: turned off in System Settings, or another app's DNS proxy
    /// took its place (a Mac runs one at a time).
    case turnedOffElsewhere
    case failed(String)

    var problem: String? {
        switch self {
        case .unsupported: "GuardDog’s DNS settings need macOS 15 or later."
        case .turnedOffElsewhere:
            "macOS has GuardDog’s DNS proxy turned off. It was turned off in System Settings, or another app’s DNS proxy took its place: a Mac runs only one at a time."
        case let .failed(message): message
        default: nil
        }
    }
}

/// Turns GuardDog's DNS proxy on and off with macOS (`NEDNSProxyManager`).
@MainActor
protocol DNSProxyConfiguring: AnyObject {
    /// Called when the setting changes, here or in System Settings.
    var onChanged: (() -> Void)? { get set }
    /// Whether GuardDog's DNS proxy is on; nil when it was never set up.
    func isEnabled() async throws -> Bool?
    /// The first time, macOS asks the person to allow GuardDog to add a DNS proxy.
    func setEnabled(_ on: Bool) async throws
    /// Takes GuardDog's DNS proxy out of macOS's settings, for uninstalling.
    func remove() async throws
}

/// Keeps macOS's DNS proxy setting in step with GuardDog's DNS settings, and says where it stands.
@Observable
@MainActor
final class DNSProxySetup {
    private(set) var standing: DNSProxyStanding = .unknown
    @ObservationIgnored private let configuration: DNSProxyConfiguring?
    @ObservationIgnored private var wanted = false
    @ObservationIgnored private let log = Logger(subsystem: "com.pugglesoft.GuardDog", category: "DNS")

    init(configuration: DNSProxyConfiguring?) {
        self.configuration = configuration
        if configuration == nil { standing = .unsupported }
        configuration?.onChanged = { [weak self] in
            guard let self else { return }
            Task { await self.check(wanted: self.wanted) }
        }
    }

    /// The real thing, where macOS has it.
    static func live() -> DNSProxySetup {
        if #available(macOS 15, *) { return DNSProxySetup(configuration: SystemDNSProxy()) }
        return DNSProxySetup(configuration: nil)
    }

    /// Where it stands, for settings that have it on (`wanted`) or off. One GuardDog's settings have off is turned off;
    /// one they have on isn't turned back on here (the person may have turned it off in System Settings): Settings
    /// offers to.
    func check(wanted: Bool) async {
        self.wanted = wanted
        guard let configuration else { return }
        do {
            let enabled = try await configuration.isEnabled() ?? false
            if !wanted, enabled {
                try await configuration.setEnabled(false)
                standing = .off
            } else {
                standing = wanted ? (enabled ? .on : .turnedOffElsewhere) : .off
            }
        } catch {
            log.error("The DNS proxy's setting couldn't be read: \(error.localizedDescription, privacy: .public)")
            standing = .failed(error.localizedDescription)
        }
    }

    /// Takes it out of macOS's settings altogether, for uninstalling.
    func remove() async throws {
        guard let configuration else { return }
        try await configuration.remove()
        wanted = false
        standing = .off
    }

    /// Turns it on or off with macOS; throws when macOS (or the person) said no.
    func setEnabled(_ on: Bool) async throws {
        guard let configuration else { throw FilterLinkError(DNSProxyStanding.unsupported.problem ?? "") }
        do {
            try await configuration.setEnabled(on)
            wanted = on
            standing = on ? .on : .off
        } catch {
            log.error("The DNS proxy couldn't be turned \(on ? "on" : "off", privacy: .public): \(error.localizedDescription, privacy: .public)")
            throw error
        }
    }
}

/// `NEDNSProxyManager`, with GuardDog's system extension as the provider.
@available(macOS 15, *)
@MainActor
final class SystemDNSProxy: DNSProxyConfiguring {
    var onChanged: (() -> Void)?
    private var observer: NSObjectProtocol?

    init() {
        observer = NotificationCenter.default.addObserver(forName: .NEDNSProxyConfigurationDidChange, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.onChanged?() }
        }
    }

    func isEnabled() async throws -> Bool? {
        let manager = NEDNSProxyManager.shared()
        try await manager.loadFromPreferences()
        guard manager.providerProtocol?.providerBundleIdentifier == GuardDogBundles.filterIdentifier else { return nil }
        return manager.isEnabled
    }

    func setEnabled(_ on: Bool) async throws {
        let manager = NEDNSProxyManager.shared()
        try await manager.loadFromPreferences()
        if !on, manager.providerProtocol == nil { return }
        let provider = manager.providerProtocol ?? NEDNSProxyProviderProtocol()
        provider.providerBundleIdentifier = GuardDogBundles.filterIdentifier
        provider.serverAddress = "GuardDog"
        manager.providerProtocol = provider
        manager.localizedDescription = "GuardDog"
        manager.isEnabled = on
        try await manager.saveToPreferences()
    }

    func remove() async throws {
        let manager = NEDNSProxyManager.shared()
        try await manager.loadFromPreferences()
        guard manager.providerProtocol?.providerBundleIdentifier == GuardDogBundles.filterIdentifier else { return }
        try await manager.removeFromPreferences()
    }
}

/// Without a filter: the sample's DNS proxy, on.
@MainActor
final class SampleDNSProxy: DNSProxyConfiguring {
    var onChanged: (() -> Void)?
    var enabled: Bool? = true

    func isEnabled() async throws -> Bool? { enabled }
    func setEnabled(_ on: Bool) async throws { enabled = on }
    func remove() async throws { enabled = nil }
}
