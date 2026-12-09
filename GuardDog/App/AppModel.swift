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
    /// Where this Mac's public address puts it, for the map's lines while no place is chosen.
    let myPlace: MyPlace
    let state = FilterState()
    let helper: HelperRegistration
    /// GuardDog's DNS proxy, as macOS has it set.
    let dnsProxy: DNSProxySetup
    private(set) lazy var dns = DNSModel(state: state)
    /// The Monitor's Statistics, made the first time they show.
    private(set) lazy var statistics = StatisticsModel(monitor: monitor, settings: settings, state: state, setup: setup)
    /// Whether GuardDog runs with sample data (no filter installed): nothing asks for an administrator then.
    let isSample: Bool
    private(set) lazy var alerts = AlertPresenter(state: state, role: .app) { [weak self] destination in self?.show(destination) }
    private(set) lazy var actions = RuleActions(app: self)
    /// How the rules list is searched and filtered.
    let ruleList = RuleListOptions()
    /// Sound and notification rules' cues, which the filter sends the app only while GuardDog Helper isn't running.
    let chimes = TrafficChimes()
    private(set) lazy var notifier = Notifier(records: isSample)
    private(set) var mainWindow: MainWindowController?
    /// Whether the Monitor is on screen: its traffic is then reported every second rather than every five.
    private var monitorVisible = false
    private let log = Logger(subsystem: "com.pugglesoft.GuardDog", category: "Monitor")

    init(settings: AppSettings, setup: FilterSetup, isSample: Bool = false) {
        self.settings = settings
        self.setup = setup
        self.isSample = isSample
        helper = HelperRegistration(isSample: isSample)
        dnsProxy = isSample ? DNSProxySetup(configuration: SampleDNSProxy()) : DNSProxySetup.live()
        // Domains are worked out with the Public Suffix List shipped inside GuardDog (example.co.uk, not co.uk).
        _ = PublicSuffixList.load(from: .main)
        let geo = GeoLookup.bundled(sample: isSample)
        monitor = MonitorModel(geo: geo)
        var pretendedAddress: String?
        #if DEBUG
        pretendedAddress = DebugLaunchOptions.publicAddress
        #endif
        myPlace = MyPlace(settings: settings, geo: geo, isSample: isSample, pretend: pretendedAddress)
        monitor.order = settings.order
        monitor.grouping = settings.grouping
        monitor.showsLocalNetwork = settings.showsLocalNetwork
        // Changed with `guarddog settings`, it moves the filter bar's switch too, as Settings ▸ Monitor does.
        settings.preferencesChangedElsewhere = { [weak self] old, new in
            if old.showsLocalNetwork != new.showsLocalNetwork { self?.monitor.showsLocalNetwork = new.showsLocalNetwork }
        }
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
        alerts.onNewAlert = { [weak self] in self?.playAlertSound() }
        alerts.passesAlerts = { [weak self] in (self?.settings.helper.skipsAlertsInFullScreen ?? false) && FullScreen.isAppInFront() }
        #if DEBUG
        // The self-test and snapshots play no sounds.
        if isSample, DebugLaunchOptions.isAutomated { Chimes.shared.isSilent = true }
        #endif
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
        case .dns:
            showMainWindow()
            monitor.sidebar = .dns
        }
    }

    /// Connected to the filter: hear what happens, and start from what it knows. GuardDog Helper is turned on (unless
    /// it was turned off in Settings), and the first time the filter runs, GuardDog asks how it should start.
    private func connected(_ link: FilterLink) {
        link.onEvents = { [weak self] events in
            guard let self else { return }
            monitor.apply(events)
            state.apply(events)
            cues(events)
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
            if state.isLoaded { await followDNSSetting() }
            if settings.helperAtLogin { helper.register() }
            if state.isLoaded, !state.settings.hasChosenMode { mainWindow?.chooseStartingMode() }
        }
    }

    /// "Play Sound" and "Show Notification" rules, while GuardDog Helper isn't running: played and shown as the
    /// person's preferences (Settings ▸ Notifications) ask.
    private func cues(_ events: [FilterEvent]) {
        let preferences = settings.helper
        // Tones that follow traffic go on only while sounds are on.
        if preferences.playsSoundRules { chimes.apply(events) } else { chimes.stopAll() }
        let cues = events.compactMap { event -> ConnectionCue? in if case let .cue(cue) = event { cue } else { nil } }
        guard !cues.isEmpty else { return }
        chimes.chimes.volume = Float(preferences.soundVolume)
        for cue in cues {
            switch cue.kind {
            case .notification:
                notifier.cue(cue, preferences: preferences)
            case let .sound(id):
                guard preferences.playsSoundRules else { continue }
                chimes.cue(RuleSound.named(id), for: cue.facts.id, allowed: cue.allowed)
            }
        }
    }

    private func playAlertSound() {
        let preferences = settings.helper
        guard let id = preferences.alertSound else { return }
        chimes.chimes.play(RuleSound.named(id), volume: Float(preferences.soundVolume), limited: false)
    }

    func monitorVisibilityChanged(_ visible: Bool) {
        guard visible != monitorVisible else { return }
        monitorVisible = visible
        // The map may show: where this Mac is is checked again, if it wasn't lately.
        if visible { myPlace.refresh() }
        guard let link = setup.link, setup.state.isRunning else { return }
        Task { _ = try? await link.send(.setReportRate(visible ? .medium : .low)) }
    }

    // MARK: DNS

    /// macOS's DNS proxy setting follows GuardDog's: now, and whenever the setting changes (a backup restored, say).
    private func followDNSSetting() async {
        await dnsProxy.check(wanted: state.settings.dns.isOn)
        follow(self, read: { app in _ = app.state.settings.dns.isOn }, changed: { app in
            Task { await app.dnsProxy.check(wanted: app.state.settings.dns.isOn) }
        })
    }

    /// Settings ▸ DNS ▸ the switch: macOS's setting first (it asks the first time), then GuardDog's.
    func setDNS(_ on: Bool) {
        let failure = on ? "GuardDog’s DNS proxy couldn’t be turned on." : "GuardDog’s DNS proxy couldn’t be turned off."
        actions.run(failure) { [self] in
            if on {
                try await dnsProxy.setEnabled(true)
                try await state.change { $0.dns.isOn = true }
            } else {
                try await state.change { $0.dns.isOn = false }
                try await dnsProxy.setEnabled(false)
            }
        }
    }

    /// Changes the DNS settings: `edit` is applied to them as they are now.
    func changeDNS(_ edit: @escaping (inout DNSSettings) -> Void) {
        actions.run("The DNS setting couldn’t be changed.") { [self] in
            try await state.change { edit(&$0.dns) }
        }
    }

    /// Sends a domain's lookups to the network's own servers.
    func addDNSException(_ domain: String) {
        changeDNS { dns in
            guard !dns.exceptions.contains(domain) else { return }
            dns.exceptions.append(domain)
        }
    }

    /// Settings ▸ General ▸ GuardDog Helper.
    func setHelperAtLogin(_ on: Bool) {
        settings.helperAtLogin = on
        if on { helper.register() } else { helper.unregister() }
    }
}
