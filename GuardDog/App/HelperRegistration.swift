import Foundation
import GuardDogKit
import Observation
import os
import ServiceManagement

/// GuardDog Helper at login: the one part of GuardDog that opens by itself, to show the menu bar icon and the connection
/// alerts. It's registered with macOS as a launch agent of the app's (its plist is in the app bundle), or, where that
/// isn't allowed, as a login item.
@Observable
@MainActor
final class HelperRegistration {
    enum Status: Equatable {
        case off
        case on
        /// Registered, waiting for the person to allow it in System Settings ▸ General ▸ Login Items & Extensions.
        case needsApproval
        case failed(String)

        var title: String {
            switch self {
            case .off: "Off"
            case .on: "On"
            case .needsApproval: "Waiting for your approval"
            case let .failed(reason): reason
            }
        }
    }

    private(set) var status: Status = .off
    /// Sample runs never touch the Mac's login items.
    @ObservationIgnored private let isSample: Bool
    @ObservationIgnored private let log = Logger(subsystem: "com.pugglesoft.GuardDog", category: "Helper")

    static let plistName = "com.pugglesoft.GuardDog.Helper.plist"

    init(isSample: Bool) {
        self.isSample = isSample
        refresh()
    }

    private var agent: SMAppService { SMAppService.agent(plistName: Self.plistName) }
    private var loginItem: SMAppService { SMAppService.loginItem(identifier: GuardDogBundles.helperIdentifier) }

    func refresh() {
        guard !isSample else { return }
        status = Self.status(agent.status) ?? Self.status(loginItem.status) ?? .off
    }

    private static func status(_ status: SMAppService.Status) -> Status? {
        switch status {
        case .enabled: .on
        case .requiresApproval: .needsApproval
        case .notRegistered, .notFound: nil
        @unknown default: nil
        }
    }

    /// Turns the helper on: as a launch agent, else as a login item. Registering again after an update starts the new
    /// copy.
    func register() {
        guard !isSample else {
            status = .on
            return
        }
        do {
            try agent.register()
            log.info("GuardDog Helper is registered as a launch agent")
        } catch {
            log.info("Registering GuardDog Helper as a launch agent failed (\(error.localizedDescription, privacy: .public)); trying as a login item")
            do {
                try loginItem.register()
            } catch {
                log.error("Registering GuardDog Helper failed: \(error.localizedDescription, privacy: .public)")
                status = .failed("GuardDog Helper couldn’t be turned on: \(error.localizedDescription)")
                return
            }
        }
        refresh()
    }

    func unregister() {
        guard !isSample else {
            status = .off
            return
        }
        for service in [agent, loginItem] where service.status == .enabled || service.status == .requiresApproval {
            do { try service.unregister() } catch { log.error("Turning GuardDog Helper off failed: \(error.localizedDescription, privacy: .public)") }
        }
        refresh()
    }

    /// System Settings ▸ General ▸ Login Items & Extensions, where the helper is allowed.
    func openLoginItemsSettings() {
        SMAppService.openSystemSettingsLoginItems()
    }
}
