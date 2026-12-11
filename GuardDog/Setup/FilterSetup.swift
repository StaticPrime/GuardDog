import AppKit
import GuardDogKit
import os
import SystemExtensions

/// Where setting up GuardDog's network filter stands, as the window shows it.
enum FilterSetupState: Equatable {
    case checking
    /// macOS runs the filter only from an app in the Applications folder.
    case notInApplications
    case notInstalled
    case installing
    /// Waiting for the person to allow the filter in System Settings.
    case awaitingApproval
    case needsRestart
    /// Installed, but the filter is turned off: never allowed, or turned off in System Settings.
    case filterOff
    case connecting
    case running(FilterStatus)
    case failed(String)

    var isRunning: Bool { if case .running = self { true } else { false } }

    /// A few words for the window's subtitle and the toolbar.
    var title: String {
        switch self {
        case .checking: "Checking the network filter…"
        case .notInApplications: "Not in Applications"
        case .notInstalled: "Filter not installed"
        case .installing: "Installing the filter…"
        case .awaitingApproval: "Waiting for your approval"
        case .needsRestart: "Restart to finish installing"
        case .filterOff: "Filter off"
        case .connecting: "Connecting to the filter…"
        case .running: "Watching"
        case .failed: "Filter not working"
        }
    }
}

/// Installs GuardDog's network filter, turns it on, and connects to it, saying where it stands at each step. When the
/// filter stops (a new version replaces it, say), it connects again.
@Observable
@MainActor
final class FilterSetup {
    private(set) var state: FilterSetupState = .checking
    /// The filter's version, as installed in this app bundle ("1.0.0 (3)").
    let bundledBuild: String?

    /// Called once connected, with the link to the filter; and when the link is lost.
    var onConnected: ((FilterLink) -> Void)?
    var onDisconnected: (() -> Void)?

    @ObservationIgnored let installer: FilterInstalling
    @ObservationIgnored private let makeLink: () -> FilterLink?
    @ObservationIgnored private let requiresApplicationsFolder: Bool
    @ObservationIgnored private(set) var link: FilterLink?
    @ObservationIgnored private let log = Logger(subsystem: "com.pugglesoft.GuardDog", category: "Setup")
    /// The person asked to install or turn on the filter, so the dialogs that follow are expected.
    @ObservationIgnored private var personAsked = false
    @ObservationIgnored private var generation = 0

    init(installer: FilterInstalling, requiresApplicationsFolder: Bool, bundledBuild: String?, makeLink: @escaping () -> FilterLink?) {
        self.installer = installer
        self.requiresApplicationsFolder = requiresApplicationsFolder
        self.bundledBuild = bundledBuild
        self.makeLink = makeLink
        installer.onApprovalNeeded = { [weak self] in self?.state = .awaitingApproval }
        installer.onFilterSettingChanged = { [weak self] in self?.filterSettingChanged() }
    }

    /// As GuardDog opens: where the filter stands. A filter that's installed at another version is replaced by this
    /// copy's (with `reinstall`, even at the same version). One that isn't installed waits for the person to ask.
    func start(reinstall: Bool = false) {
        generation += 1
        let generation = generation
        if requiresApplicationsFolder, !Bundle.main.bundlePath.hasPrefix("/Applications/") {
            state = .notInApplications
            return
        }
        state = .checking
        Task {
            let installed = await installer.extensionState()
            guard generation == self.generation else { return }
            log.info("The filter is \(String(describing: installed), privacy: .public); this copy's is \(self.bundledBuild ?? "missing", privacy: .public)")
            switch installed {
            case .notInstalled:
                if reinstall { await activate(generation) } else { state = .notInstalled }
            case .awaitingApproval:
                // Asking again follows the request through to the approval.
                await activate(generation)
            case let .enabled(build):
                if reinstall || (bundledBuild != nil && build != bundledBuild) {
                    await activate(generation)
                } else {
                    await ensureFilterOn(generation)
                }
            }
        }
    }

    /// The Install button.
    func install() {
        personAsked = true
        generation += 1
        let generation = generation
        Task { await activate(generation) }
    }

    /// The Turn On button: turns the filter on, which the first time asks to allow GuardDog to filter network content.
    func turnOnFilter() {
        personAsked = true
        generation += 1
        let generation = generation
        Task { await ensureFilterOn(generation) }
    }

    /// Takes the filter out and puts it back: for a filter that has stopped answering.
    func reinstall() {
        personAsked = true
        generation += 1
        let generation = generation
        link?.disconnect()
        link = nil
        onDisconnected?()
        state = .installing
        Task {
            do {
                try await installer.deactivate()
            } catch {
                log.info("Removing the filter first failed: \(error.localizedDescription, privacy: .public)")
            }
            await activate(generation)
        }
    }

    func retry() {
        start()
    }

    /// Uninstalling: the filter comes out of macOS's settings, then its system extension is removed (macOS asks for an
    /// administrator's password). Nothing connects again afterwards. Says whether the Mac must restart to finish.
    func uninstall() async throws -> ActivationResult {
        generation += 1
        link?.disconnect()
        link = nil
        onDisconnected?()
        state = .notInstalled
        try await installer.removeFilter()
        return try await installer.deactivate()
    }

    /// System Settings, where the filter is allowed: Login Items & Extensions on macOS 15 and later, Privacy & Security
    /// before.
    func openSystemSettings() {
        let address = if #available(macOS 15, *) {
            "x-apple.systempreferences:com.apple.LoginItems-Settings.extension"
        } else {
            "x-apple.systempreferences:com.apple.preference.security"
        }
        if let url = URL(string: address) { NSWorkspace.shared.open(url) }
    }

    private func activate(_ generation: Int) async {
        state = .installing
        do {
            let result = try await installer.activate()
            guard generation == self.generation else { return }
            switch result {
            case .needsRestart: state = .needsRestart
            case .completed:
                personAsked = true
                await ensureFilterOn(generation)
            case .replaced:
                personAsked = true
                await ensureFilterOn(generation, resaving: true)
            }
        } catch {
            guard generation == self.generation else { return }
            log.error("Installing the filter failed: \(error.localizedDescription, privacy: .public)")
            state = .failed(Self.describe(error))
        }
    }

    /// Turns the filter on in macOS's settings, unless the person turned it off there. `resaving`: the filter was just
    /// replaced, so its setting is saved again even when it's on. macOS starts a filter only if it's signed as the copy of
    /// GuardDog that saved the setting was: saving it again from this copy keeps a build signed another way (a debug
    /// build in place of a release, or the other way round) from being refused, which would leave the Mac unfiltered.
    private func ensureFilterOn(_ generation: Int, resaving: Bool = false) async {
        if await installer.isFilterEnabled() {
            guard generation == self.generation else { return }
            if resaving {
                do {
                    try await installer.enableFilter()
                } catch {
                    log.error("The filter's setting couldn't be saved again: \(error.localizedDescription, privacy: .public)")
                }
                guard generation == self.generation else { return }
            }
            await connect(generation)
            return
        }
        guard generation == self.generation else { return }
        guard personAsked else {
            // Turned off in System Settings, or never allowed: it stays off until the person turns it on here.
            state = .filterOff
            return
        }
        do {
            try await installer.enableFilter()
            guard generation == self.generation else { return }
            await connect(generation)
        } catch {
            guard generation == self.generation else { return }
            log.info("The filter wasn't turned on: \(error.localizedDescription, privacy: .public)")
            state = .filterOff
        }
    }

    /// Connects to the filter, trying for up to 20 seconds: macOS may still be starting it.
    private func connect(_ generation: Int) async {
        state = .connecting
        link?.disconnect()
        guard let link = makeLink() else {
            state = .failed("This copy of GuardDog has no network filter inside it.")
            return
        }
        self.link = link
        let deadline = Date().addingTimeInterval(FilterXPC.helloTimeout)
        var lastError = "GuardDog’s network filter didn’t answer."
        while Date() < deadline {
            do {
                let status = try await link.connect(role: .app)
                guard generation == self.generation else { return }
                link.onLost = { [weak self] reason in self?.lost(reason, generation: generation) }
                state = .running(status)
                onConnected?(link)
                return
            } catch {
                lastError = error.localizedDescription
                log.info("Connecting to the filter: \(lastError, privacy: .public)")
                try? await Task.sleep(for: .seconds(2))
                guard generation == self.generation else { return }
            }
        }
        state = .failed(lastError + " Try again, or reinstall the filter.")
    }

    /// The filter went away: a new version replaced it, or it was turned off. Connect again if it's still on.
    private func lost(_ reason: String, generation: Int) {
        guard generation == self.generation else { return }
        log.info("Lost the filter: \(reason, privacy: .public)")
        onDisconnected?()
        self.generation += 1
        let next = self.generation
        Task {
            try? await Task.sleep(for: .seconds(1))
            await ensureFilterOn(next)
        }
    }

    /// The status the filter sent with its events.
    func update(_ status: FilterStatus) {
        if state.isRunning { state = .running(status) }
    }

    private func filterSettingChanged() {
        switch state {
        case .running, .filterOff, .connecting:
            generation += 1
            let generation = generation
            Task { await ensureFilterOn(generation) }
        default:
            break
        }
    }

    private static func describe(_ error: Error) -> String {
        if let error = error as? OSSystemExtensionError {
            switch error.code {
            case .unsupportedParentBundleLocation:
                return "macOS runs GuardDog’s network filter only from the Applications folder."
            case .codeSignatureInvalid, .validationFailed:
                return "macOS didn’t accept the network filter’s signature. This copy of GuardDog may be damaged: install it again."
            case .authorizationRequired:
                return "macOS needs your approval to install the network filter."
            case .requestCanceled, .requestSuperseded:
                return "Installing the network filter was stopped. Try again."
            default:
                break
            }
        }
        return error.localizedDescription
    }
}
