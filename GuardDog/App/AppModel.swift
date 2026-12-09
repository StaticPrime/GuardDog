import AppKit
import GuardDogKit
import os

/// GuardDog's app: its settings, setting up the network filter, the Monitor, the rules, the alerts it shows while
/// GuardDog Helper isn't running, and the main window.
@MainActor
final class AppModel {
    let settings: AppSettings
    let setup: FilterSetup
    let monitor: MonitorModel
    let state = FilterState()
    let helper: HelperRegistration
    /// Whether GuardDog runs with sample data (no filter installed): nothing asks for an administrator then.
    let isSample: Bool
    private(set) lazy var alerts = AlertPresenter(state: state, role: .app) { [weak self] destination in self?.show(destination) }
    private(set) lazy var actions = RuleActions(app: self)
    private(set) var mainWindow: MainWindowController?
    /// Whether the Monitor is on screen: its traffic is then reported every second rather than every five.
    private var monitorVisible = false
    private let log = Logger(subsystem: "com.pugglesoft.GuardDog", category: "Monitor")

    init(settings: AppSettings, setup: FilterSetup, isSample: Bool = false) {
        self.settings = settings
        self.setup = setup
        self.isSample = isSample
        helper = HelperRegistration(isSample: isSample)
        // Domains are worked out with the Public Suffix List shipped inside GuardDog (example.co.uk, not co.uk).
        _ = PublicSuffixList.load(from: .main)
        monitor = MonitorModel(geo: GeoLookup.bundled(sample: isSample))
        monitor.order = settings.order
        monitor.grouping = settings.grouping
        monitor.showsLocalNetwork = settings.showsLocalNetwork
        monitor.needsReview = { [weak state] id in state?.rule(id)?.needsReview == true }
        // GuardDog Helper shows the New Network alert; while it's turned off, the app does.
        state.onNotice = { [weak self] notice in
            guard let self, !settings.helperAtLogin, case let .newNetwork(network) = notice else { return }
            NewNetworkPanel.show(network, state: state)
        }
        setup.onConnected = { [weak self] link in self?.connected(link) }
        setup.onDisconnected = { [weak self] in
            self?.monitor.link = nil
            self?.monitor.clear()
            self?.state.detach()
        }
        _ = alerts
    }

    /// The real filter, installed from this app bundle.
    static func live(settings: AppSettings) -> AppModel {
        let build = GuardDogBundles.filterVersion(inApp: Bundle.main.bundleURL)?.build
        let setup = FilterSetup(installer: SystemFilterInstaller(), requiresApplicationsFolder: true, bundledBuild: build) {
            FilterConnection.forThisApp()
        }
        return AppModel(settings: settings, setup: setup)
    }

    /// GuardDog's main window: the one there is, or a new one.
    @discardableResult
    func showMainWindow() -> MainWindowController {
        let controller = mainWindow ?? MainWindowController(app: self)
        mainWindow = controller
        controller.showWindow(nil)
        controller.window?.makeKeyAndOrderFront(nil)
        return controller
    }

    /// Opens the window at a place: the helper's buttons and alerts ask for these (`guarddog://…`).
    func show(_ destination: AppDestination) {
        NSApp.activate()
        switch destination {
        case .monitor:
            showMainWindow()
            monitor.sidebar = .allConnections
        case .rules:
            showMainWindow()
            monitor.sidebar = .rules(.all)
        case .review:
            showMainWindow()
            monitor.sidebar = .rules(.toReview)
        case .settings:
            SettingsWindowController.show(self)
        case .groups:
            showMainWindow()
            monitor.sidebar = .groups
        case .blocklists:
            showMainWindow()
            monitor.sidebar = .blocklists
        case .profiles:
            showMainWindow()
            monitor.sidebar = .profiles
        case .networks:
            showMainWindow()
            monitor.sidebar = .networks
        }
    }

    /// Connected to the filter: hear what happens, and start from what it knows. GuardDog Helper is turned on (unless
    /// it was turned off in Settings), and the first time the filter runs, GuardDog asks how it should start.
    private func connected(_ link: FilterLink) {
        link.onEvents = { [weak self] events in
            guard let self else { return }
            monitor.apply(events)
            state.apply(events)
            for case let .status(status) in events { setup.update(status) }
        }
        Task {
            do {
                _ = try await link.send(.subscribe(true))
                _ = try await link.send(.setReportRate(monitorVisible ? .medium : .low))
                if case let .snapshot(records) = try await link.send(.snapshot) {
                    monitor.clear()
                    monitor.load(records)
                }
                monitor.link = link
            } catch {
                log.error("Starting the Monitor failed: \(error.localizedDescription, privacy: .public)")
            }
            await state.attach(link)
            if settings.helperAtLogin { helper.register() }
            if state.isLoaded, !state.settings.hasChosenMode { mainWindow?.chooseStartingMode() }
        }
    }

    func monitorVisibilityChanged(_ visible: Bool) {
        guard visible != monitorVisible else { return }
        monitorVisible = visible
        guard let link = setup.link, setup.state.isRunning else { return }
        Task { _ = try? await link.send(.setReportRate(visible ? .medium : .low)) }
    }

    /// Settings ▸ General ▸ GuardDog Helper.
    func setHelperAtLogin(_ on: Bool) {
        settings.helperAtLogin = on
        if on { helper.register() } else { helper.unregister() }
    }
}
