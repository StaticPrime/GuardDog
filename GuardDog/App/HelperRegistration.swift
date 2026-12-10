import AppKit
import GuardDogKit
import Observation
import os
import ServiceManagement

/// GuardDog Helper as GuardDog's app sees it. GuardDog's installer puts the helper's launch agent in /Library/LaunchAgents
/// (`GuardDogBundles.helperAgentPath`), so macOS opens the helper for everyone who logs in and opens it again whenever it
/// quits; only uninstalling GuardDog removes it. The app has no switch for it: it tells whether the helper runs and what
/// keeps it from running, takes back the registration versions before 1.0.2 made from inside the app, and, where the
/// launch agent isn't installed (a build run from Xcode), opens the helper itself as it opens, so the menu bar and the
/// alerts still work.
@Observable
@MainActor
final class HelperRegistration {
    enum Status: String, CaseIterable {
        /// The launch agent is installed, and the helper runs for the person using GuardDog.
        case running
        /// The launch agent is installed, but switched off in System Settings ▸ General ▸ Login Items & Extensions,
        /// which macOS always lets people do.
        case switchedOff
        /// The launch agent is installed, and the helper isn't running at the moment: macOS opens it again shortly.
        case notRunning
        /// The launch agent isn't installed: GuardDog wasn't installed with its installer.
        case notInstalled

        var title: String {
            switch self {
            case .running: "Running"
            case .switchedOff: "Switched off in System Settings"
            case .notRunning: "Not running"
            case .notInstalled: "Not installed"
            }
        }

        /// What it means, and what to do about it, while the helper isn't running as it should; nil while it is.
        var warning: String? {
            switch self {
            case .running:
                nil
            case .switchedOff:
                "GuardDog Helper is switched off in System Settings ▸ General ▸ Login Items & Extensions, so GuardDog isn’t in the menu bar and alerts appear only while GuardDog is open. Switch it on there to bring them back."
            case .notRunning:
                "GuardDog Helper isn’t running right now. macOS opens it again in a moment; if it doesn’t, make sure it’s switched on in System Settings ▸ General ▸ Login Items & Extensions."
            case .notInstalled:
                "GuardDog wasn’t installed with its installer, so macOS doesn’t open GuardDog Helper when you log in, and GuardDog opens it only as GuardDog opens. Install GuardDog with its installer to put GuardDog Helper in place."
            }
        }

        /// Whether System Settings ▸ General ▸ Login Items & Extensions is where the helper is switched back on.
        var offersLoginItems: Bool { self == .switchedOff || self == .notRunning }
    }

    /// What the helper is, in a line: Settings ▸ General shows it under the status.
    static let explanation = "GuardDog Helper opens for everyone who logs in to this Mac, and keeps GuardDog’s shield in the menu bar and the connection alerts going, even while GuardDog is closed. Only uninstalling GuardDog removes it."

    /// Where the launch agent stands.
    enum Installation: Equatable {
        case installed, switchedOff, notInstalled
    }

    /// Whether GuardDog Helper runs now, for the person using GuardDog.
    private(set) var isRunning = false
    /// Whether its launch agent is in /Library/LaunchAgents, and not switched off.
    private(set) var installation = Installation.installed

    var status: Status {
        switch installation {
        case .switchedOff: .switchedOff
        case .notInstalled: .notInstalled
        case .installed: isRunning ? .running : .notRunning
        }
    }

    /// Sample runs never touch the Mac's launch agents or open the helper: the helper runs, as far as they know.
    @ObservationIgnored private let isSample: Bool
    @ObservationIgnored private var runningApps: NSKeyValueObservation?
    @ObservationIgnored private let log = Logger(subsystem: "com.pugglesoft.GuardDog", category: "Helper")

    /// The launch agent versions before 1.0.2 registered from inside the app (`Contents/Library/LaunchAgents`). It stays in
    /// the app, so its registration can be taken back.
    nonisolated static let legacyPlistName = "com.pugglesoft.GuardDog.Helper.plist"

    init(isSample: Bool) {
        self.isSample = isSample
        guard !isSample else {
            isRunning = true
            return
        }
        Self.takeBackEarlierRegistration()
        refresh()
        // Apps that don't show in the Dock (the helper among them) are told apart only by watching the running apps.
        runningApps = NSWorkspace.shared.observe(\.runningApplications) { @Sendable [weak self] _, _ in
            Task { @MainActor in self?.refreshRunning() }
        }
        // Back from System Settings, where the helper may have been switched on or off.
        NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.refresh() }
        }
        openIfNotInstalled()
    }

    /// Reads again whether the helper runs, and where its launch agent stands.
    func refresh() {
        guard !isSample else { return }
        refreshRunning()
        let next: Installation
        if FileManager.default.fileExists(atPath: GuardDogBundles.helperAgentPath) {
            // macOS says whether the person switched it off. Where it can't tell GuardDog's sandbox, it's taken as on, and a
            // helper that doesn't run shows as not running, pointing to the same place.
            let approval = SMAppService.statusForLegacyPlist(at: URL(fileURLWithPath: GuardDogBundles.helperAgentPath))
            next = approval == .requiresApproval ? .switchedOff : .installed
        } else {
            next = .notInstalled
        }
        if next != installation { installation = next }
    }

    private func refreshRunning() {
        guard !isSample else { return }
        let running = NSRunningApplication.runningApplications(withBundleIdentifier: GuardDogBundles.helperIdentifier).contains { !$0.isTerminated }
        if running != isRunning { isRunning = running }
    }

    /// Takes back GuardDog Helper's registration from versions before 1.0.2 (a launch agent of the app's, or a login item),
    /// which could be turned off. A helper launched by it quits at once (see the helper's main.swift).
    private static func takeBackEarlierRegistration() {
        let log = Logger(subsystem: "com.pugglesoft.GuardDog", category: "Helper")
        Task.detached(priority: .utility) {
            let services = [SMAppService.agent(plistName: legacyPlistName), SMAppService.loginItem(identifier: GuardDogBundles.helperIdentifier)]
            for service in services where service.status == .enabled || service.status == .requiresApproval {
                do {
                    try await service.unregister()
                    log.info("GuardDog Helper’s earlier registration is taken back")
                } catch {
                    log.error("Taking back GuardDog Helper’s earlier registration failed: \(error.localizedDescription, privacy: .public)")
                }
            }
        }
    }

    /// The helper inside this copy of GuardDog.
    private static var bundledHelper: URL {
        Bundle.main.bundleURL.appendingPathComponent("Contents/Library/LoginItems/GuardDog Helper.app", isDirectory: true)
    }

    /// Where the launch agent isn't installed (a build run from Xcode), GuardDog opens the helper inside it, once as it
    /// opens, so the menu bar and the alerts work all the same. A helper opened this way quits if another copy runs
    /// already, and gives way to the launch agent's when that starts.
    private func openIfNotInstalled() {
        guard installation == .notInstalled, !isRunning else { return }
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = false
        configuration.addsToRecentItems = false
        let log = log
        log.info("GuardDog Helper’s launch agent isn’t installed: opening the helper inside GuardDog")
        NSWorkspace.shared.openApplication(at: Self.bundledHelper, configuration: configuration) { _, error in
            if let error { log.error("Opening GuardDog Helper failed: \(error.localizedDescription, privacy: .public)") }
        }
    }

    /// System Settings ▸ General ▸ Login Items & Extensions, where the helper is switched on or off.
    func openLoginItemsSettings() {
        SMAppService.openSystemSettingsLoginItems()
    }

    #if DEBUG
    /// Sample runs: the helper stands as `status` says, for the self-test.
    func pretend(_ status: Status) {
        guard isSample else { return }
        isRunning = status == .running
        installation = switch status {
        case .switchedOff: .switchedOff
        case .notInstalled: .notInstalled
        case .running, .notRunning: .installed
        }
    }
    #endif
}
