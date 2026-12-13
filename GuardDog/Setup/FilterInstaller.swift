import Foundation
import GuardDogKit
import NetworkExtension
import os
import SystemExtensions

/// Where GuardDog's network filter stands with macOS.
enum ExtensionState: Equatable {
    case notInstalled
    /// Installed, waiting for the person to allow it in System Settings.
    case awaitingApproval
    /// Installed and allowed, at this version (CFBundleVersion).
    case enabled(build: String)
}

/// What installing the filter came to.
enum ActivationResult: Equatable {
    case completed
    /// Installed in place of another version of the filter, which macOS was running.
    case replaced
    /// macOS finishes installing it when the Mac restarts.
    case needsRestart
}

/// Installs GuardDog's network filter and turns it on: macOS's system extensions and its content-filter setting.
@MainActor
protocol FilterInstalling: AnyObject {
    /// Called while installing, when macOS waits for the person to allow the filter in System Settings.
    var onApprovalNeeded: (() -> Void)? { get set }
    /// Called when the filter is turned on or off (in System Settings, say).
    var onFilterSettingChanged: (() -> Void)? { get set }
    func extensionState() async -> ExtensionState
    func activate() async throws -> ActivationResult
    @discardableResult func deactivate() async throws -> ActivationResult
    func isFilterEnabled() async -> Bool
    /// Turns the filter on. The first time, macOS asks the person to allow GuardDog to filter network content.
    func enableFilter() async throws
    /// Takes GuardDog's filter out of macOS's settings, for uninstalling.
    func removeFilter() async throws
}

/// The real thing: `OSSystemExtensionRequest` and `NEFilterManager`.
@MainActor
final class SystemFilterInstaller: FilterInstalling {
    var onApprovalNeeded: (() -> Void)?
    var onFilterSettingChanged: (() -> Void)?

    private let log = Logger(subsystem: "com.pugglesoft.GuardDog", category: "Setup")
    /// The requests under way, kept until they finish (macOS holds their delegates weakly).
    private var handlers: [RequestHandler] = []
    private var observer: NSObjectProtocol?

    init() {
        observer = NotificationCenter.default.addObserver(forName: .NEFilterConfigurationDidChange, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.onFilterSettingChanged?() }
        }
    }

    func extensionState() async -> ExtensionState {
        let properties: [Installed] = await withCheckedContinuation { continuation in
            let request = OSSystemExtensionRequest.propertiesRequest(forExtensionWithIdentifier: GuardDogBundles.filterIdentifier, queue: .main)
            let handler = RequestHandler()
            handler.found = { [weak self, weak handler] properties in
                self?.handlers.removeAll { $0 === handler }
                continuation.resume(returning: properties.map(Installed.init))
            }
            handler.failed = { [weak self, weak handler] error in
                self?.log.info("Asking about the filter failed: \(error.localizedDescription, privacy: .public)")
                self?.handlers.removeAll { $0 === handler }
                continuation.resume(returning: [])
            }
            submit(request, handler)
        }
        let ours = properties.filter { $0.bundleIdentifier == GuardDogBundles.filterIdentifier && !$0.isUninstalling }
        if let enabled = ours.first(where: \.isEnabled) { return .enabled(build: enabled.bundleVersion) }
        if ours.contains(where: \.isAwaitingUserApproval) { return .awaitingApproval }
        return .notInstalled
    }

    /// What macOS says about one installed copy of the filter.
    private struct Installed: Sendable {
        let bundleIdentifier: String
        let bundleVersion: String
        let isEnabled: Bool
        let isAwaitingUserApproval: Bool
        let isUninstalling: Bool

        init(_ properties: OSSystemExtensionProperties) {
            bundleIdentifier = properties.bundleIdentifier
            bundleVersion = properties.bundleVersion
            isEnabled = properties.isEnabled
            isAwaitingUserApproval = properties.isAwaitingUserApproval
            isUninstalling = properties.isUninstalling
        }
    }

    func activate() async throws -> ActivationResult {
        try await run(OSSystemExtensionRequest.activationRequest(forExtensionWithIdentifier: GuardDogBundles.filterIdentifier, queue: .main))
    }

    @discardableResult func deactivate() async throws -> ActivationResult {
        try await run(OSSystemExtensionRequest.deactivationRequest(forExtensionWithIdentifier: GuardDogBundles.filterIdentifier, queue: .main))
    }

    private func run(_ request: OSSystemExtensionRequest) async throws -> ActivationResult {
        try await withCheckedThrowingContinuation { continuation in
            let handler = RequestHandler()
            handler.needsApproval = { [weak self] in self?.onApprovalNeeded?() }
            handler.finished = { [weak self, weak handler] result in
                let replaced = handler?.replaced == true
                self?.handlers.removeAll { $0 === handler }
                continuation.resume(returning: result == .willCompleteAfterReboot ? .needsRestart : replaced ? .replaced : .completed)
            }
            handler.failed = { [weak self, weak handler] error in
                self?.handlers.removeAll { $0 === handler }
                continuation.resume(throwing: error)
            }
            submit(request, handler)
        }
    }

    private func submit(_ request: OSSystemExtensionRequest, _ handler: RequestHandler) {
        handlers.append(handler)
        request.delegate = handler
        OSSystemExtensionManager.shared.submitRequest(request)
    }

    func isFilterEnabled() async -> Bool {
        let manager = NEFilterManager.shared()
        do {
            try await manager.loadFromPreferences()
        } catch {
            log.error("The filter's setting couldn't be read: \(error.localizedDescription, privacy: .public)")
            return false
        }
        return manager.isEnabled && manager.providerConfiguration?.filterDataProviderBundleIdentifier == GuardDogBundles.filterIdentifier
    }

    func enableFilter() async throws {
        let manager = NEFilterManager.shared()
        try await manager.loadFromPreferences()
        let configuration = manager.providerConfiguration ?? NEFilterProviderConfiguration()
        configuration.filterSockets = true
        configuration.filterPackets = false
        configuration.filterDataProviderBundleIdentifier = GuardDogBundles.filterIdentifier
        manager.providerConfiguration = configuration
        manager.localizedDescription = "GuardDog"
        // A firewall's filter sees connections before other kinds of filter.
        manager.grade = .firewall
        manager.isEnabled = true
        try await manager.saveToPreferences()
    }

    func removeFilter() async throws {
        let manager = NEFilterManager.shared()
        try await manager.loadFromPreferences()
        guard manager.providerConfiguration?.filterDataProviderBundleIdentifier == GuardDogBundles.filterIdentifier else { return }
        try await manager.removeFromPreferences()
    }
}

/// A system-extension request's delegate, which hands what macOS says to closures on the main thread (the requests are
/// made on the main queue).
private final class RequestHandler: NSObject, OSSystemExtensionRequestDelegate, @unchecked Sendable {
    var found: (([OSSystemExtensionProperties]) -> Void)?
    var needsApproval: (() -> Void)?
    var finished: ((OSSystemExtensionRequest.Result) -> Void)?
    var failed: ((Error) -> Void)?
    /// Whether the request replaced another version of the filter.
    private(set) var replaced = false

    /// A new version replaces the one installed: the filter that came with this copy of GuardDog is the one that runs.
    func request(_ request: OSSystemExtensionRequest, actionForReplacingExtension existing: OSSystemExtensionProperties,
                 withExtension replacement: OSSystemExtensionProperties) -> OSSystemExtensionRequest.ReplacementAction {
        Logger(subsystem: "com.pugglesoft.GuardDog", category: "Setup")
            .info("Replacing the filter \(existing.bundleVersion, privacy: .public) with \(replacement.bundleVersion, privacy: .public)")
        replaced = true
        return .replace
    }

    func requestNeedsUserApproval(_ request: OSSystemExtensionRequest) {
        MainActor.assumeIsolated { needsApproval?() }
    }

    func request(_ request: OSSystemExtensionRequest, didFinishWithResult result: OSSystemExtensionRequest.Result) {
        MainActor.assumeIsolated { finished?(result) }
    }

    func request(_ request: OSSystemExtensionRequest, didFailWithError error: Error) {
        MainActor.assumeIsolated { failed?(error) }
    }

    func request(_ request: OSSystemExtensionRequest, foundProperties properties: [OSSystemExtensionProperties]) {
        MainActor.assumeIsolated { found?(properties) }
    }
}

/// Without a filter: everything is installed and on at once, for sample runs. One that starts out waiting for approval
/// (`-GDSetup awaitingApproval`) waits for an approval that never comes, so that step stays on screen.
@MainActor
final class SampleFilterInstaller: FilterInstalling {
    var onApprovalNeeded: (() -> Void)?
    var onFilterSettingChanged: (() -> Void)?
    var state: ExtensionState = .enabled(build: "1")
    var filterEnabled = true

    func extensionState() async -> ExtensionState { state }
    func activate() async throws -> ActivationResult {
        if state == .awaitingApproval {
            onApprovalNeeded?()
            try await Task.sleep(for: .seconds(3600))
        }
        state = .enabled(build: "1")
        return .completed
    }
    @discardableResult func deactivate() async throws -> ActivationResult {
        state = .notInstalled
        return .completed
    }
    func isFilterEnabled() async -> Bool { filterEnabled }
    func enableFilter() async throws { filterEnabled = true }
    func removeFilter() async throws { filterEnabled = false }
}
