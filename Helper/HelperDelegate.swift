import AppKit
import GuardDogKit
import os
import SwiftUI

/// GuardDog Helper's app: it reaches the network filter (and keeps trying while it can't), shows the alerts the filter
/// sends it, and keeps the menu bar icon and its panel up to date.
@MainActor
final class HelperDelegate: NSObject, NSApplicationDelegate {
    let state = FilterState()
    let model = HelperModel()
    let traffic = HelperTraffic()
    private(set) var preferences = HelperPreferences.load()
    private(set) lazy var notifier = Notifier(records: Self.isSample)
    /// Sound rules' sounds, and the connections whose traffic they follow.
    let chimes = TrafficChimes()
    private let wifi = WiFiNames()
    /// The icon shows red until then, after a connection is denied.
    private var flashUntil: Date?
    private(set) lazy var alerts = AlertPresenter(state: state, role: .helper) { destination in AppDestination.open(destination) }
    private var statusItem: NSStatusItem?
    /// What the panel shows, and which tile's details are open beside it.
    let panelModel = PanelModel()
    /// The panel, under the icon or, for the panel's shortcut while the icon is hidden, at the top right of the screen;
    /// and a tile's details beside it.
    private(set) lazy var panelWindow = PanelWindow(content: { [unowned self] in
        PanelHostingController.make(HelperPanelView(model: panelModel))
    }, side: { [unowned self] in
        PanelHostingController.make(PanelDetailView(model: panelModel))
    })
    /// The icon's chart: the last five minutes, five seconds a bar.
    private(set) var iconHistory = RateHistory()
    /// The keyboard shortcuts that work in every app.
    let hotKeys = GlobalHotKeys()
    /// The update check: as GuardDog Helper starts, then once a day.
    let updates = HelperUpdates()
    /// Roughly where the Mac is, for the map, while Settings asks for it.
    private let myLocation = MyLocation()
    private var link: FilterLink?
    /// Working with HealthyPaws, when it's on the Mac.
    private lazy var healthyPaws = HealthyPawsPartner(helper: self)
    private var retryDelay: TimeInterval = 2
    /// GuardDog's app, watched so the helper quits once GuardDog is moved to the Trash or deleted.
    private var appWatch: AppRemovalWatch?
    private let log = Logger(subsystem: GuardDogBundles.helperIdentifier, category: "Helper")

    private static var isSample: Bool {
        #if DEBUG
        HelperDebug.usesSampleData
        #else
        false
        #endif
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        #if DEBUG
        // A made-up state for the panel's pictures, before anything else starts.
        PanelSnapshots.prepare(panelModel)
        #endif
        // Domains are worked out with the Public Suffix List inside GuardDog's app, which this helper is inside of.
        if let bundle = Bundle(url: FilterConnection.appBundleURL) { _ = PublicSuffixList.load(from: bundle) }
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        item.button?.target = self
        item.button?.action = #selector(iconClicked(_:))
        // A right-click (or a Control-click) opens the icon's menu: Check for Updates….
        item.button?.sendAction(on: [.leftMouseUp, .rightMouseUp])
        item.button?.setAccessibilityTitle("GuardDog")
        statusItem = item
        setUpPanel()
        forgetDetaching()
        hotKeys.onPress = { [weak self] action in self?.hotKeyPressed(action) }
        follow(self, read: { helper in
            _ = helper.state.settings
            _ = helper.state.library.profiles
            _ = helper.state.alerts
            _ = helper.model.connection
        }, changed: { $0.updateIcon() })
        // The filter's word on profiles, networks and subscriptions.
        state.onNotice = { [weak self] notice in self?.handle(notice) }
        wifi.onName = { [weak self] name in self?.noteWiFiName(name) }
        follow(self, read: { _ = $0.state.library.currentNetworkID }, changed: { helper in
            helper.wifi.report()
            // Another network: the Mac may be somewhere else.
            helper.myLocation.refresh(force: true)
        })
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.myLocation.refresh() }
        }
        applyPreferences()
        // GuardDog's Settings changed how the helper shows itself.
        DistributedNotificationCenter.default().addObserver(forName: HelperPreferences.changedNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.reloadPreferences() }
        }
        alerts.onNewAlert = { [weak self] in self?.playAlertSound() }
        alerts.passesAlerts = { [weak self] in (self?.preferences.skipsAlertsInFullScreen ?? false) && FullScreen.isAppInFront() }
        #if DEBUG
        // Snapshots run quietly.
        if HelperDebug.defaults.string(forKey: "GDSnapshot") != nil { chimes.chimes.isSilent = true }
        #endif
        connect()
        // A sample run never reaches the person's HealthyPaws.
        if !Self.isSample { healthyPaws.start() }
        updates.onInstall = { [weak self] in self?.installUpdate() }
        updates.start()
        let meterTimer = Timer(timeInterval: 1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.traffic.tick()
                self.iconHistory.add(sent: self.traffic.rate.sent, received: self.traffic.rate.received, at: Date())
                if self.preferences.iconStyle.showsTraffic { self.updateIcon() }
            }
        }
        RunLoop.main.add(meterTimer, forMode: .common)
        // The filter comes back on after "Off for 5 Minutes" without saying so: the icon looks again every few seconds.
        let timer = Timer(timeInterval: 5, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.updateIcon()
                self.model.forgetOld()
                if self.isPanelShown { self.traffic.refresh(self.link) }
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        watchApp()
        #if DEBUG
        HelperDebug.runIfRequested(self)
        #endif
    }

    // MARK: Uninstalling

    /// Watches GuardDog's app, so the helper, and its shield in the menu bar, go once GuardDog is moved to the Trash or
    /// deleted, as people uninstall apps. Sample runs and self-checks don't, nor a helper that isn't inside GuardDog.
    private func watchApp() {
        guard !Self.isSample else { return }
        let app = AppRemovalWatch.enclosingApp()
        let info = NSDictionary(contentsOf: app.appendingPathComponent("Contents/Info.plist"))
        guard info?["CFBundleIdentifier"] as? String == GuardDogBundles.appIdentifier else { return }
        let watch = AppRemovalWatch(app: app, bundleIdentifier: GuardDogBundles.appIdentifier) { [weak self] in
            self?.leave()
        }
        appWatch = watch
        watch.start()
    }

    /// GuardDog is gone: the helper quits. launchd doesn't open it again, as the helper is no longer at its place in
    /// /Applications. Should quitting not have happened within a few seconds, the helper exits all the same.
    private func leave() {
        log.info("GuardDog is gone: GuardDog Helper quits")
        closePanel()
        NSApp.terminate(nil)
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) { exit(0) }
    }

    // MARK: The filter

    /// The filter of the GuardDog this helper is inside of, or (in debug runs that ask for it) the sample traffic.
    private func makeLink() -> FilterLink? {
        #if DEBUG
        if HelperDebug.usesSampleData { return SampleFilterLink(presenter: .helper) }
        #endif
        return FilterConnection.forThisApp()
    }

    private func connect() {
        guard link == nil else { return }
        guard let link = makeLink() else {
            model.connection = .unavailable("GuardDog Helper isn’t inside GuardDog’s app.")
            return
        }
        self.link = link
        model.connection = .connecting
        link.onEvents = { [weak self] events in
            guard let self else { return }
            state.apply(events)
            noticeDenials(events)
            cues(events)
            // Before the model forgets which connections were waiting.
            healthyPaws.notice(events, waiting: model.waiting)
            model.apply(events)
            traffic.apply(events)
        }
        link.onLost = { [weak self] reason in self?.lost(reason) }
        Task {
            do {
                let status = try await link.connect(role: .helper)
                model.dnsState = status.dns
                _ = try await link.send(.subscribe(true))
                if case let .snapshot(records) = try await link.send(.snapshot) { model.load(records) }
                await seedIconHistory(link)
                await state.attach(link)
                guard self.link === link else { return }
                model.connection = .connected
                wifi.report()
                retryDelay = 2
                log.info("Connected to GuardDog’s network filter")
            } catch {
                lost(error.localizedDescription)
            }
        }
    }

    /// The filter went away (or never answered): alerts can't be shown, so the icon says so, and GuardDog Helper tries
    /// again, waiting longer each time up to a minute.
    private func lost(_ reason: String) {
        link?.disconnect()
        link = nil
        state.detach()
        model.connection = .unavailable(reason)
        log.info("The network filter isn’t reachable: \(reason, privacy: .public)")
        let delay = retryDelay
        retryDelay = min(retryDelay * 2, 60)
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in self?.connect() }
    }

    // MARK: Preferences

    private func reloadPreferences() {
        let next = HelperPreferences.load()
        guard next != preferences else { return }
        preferences = next
        applyPreferences()
    }

    /// The icon shown or hidden, the shield alone or with the traffic beside it; Wi-Fi names read or not; sounds as loud
    /// as asked; the shortcuts registered; where the Mac is asked for or forgotten; and the panel following along.
    private func applyPreferences() {
        chimes.chimes.volume = Float(preferences.soundVolume)
        if !preferences.playsSoundRules { chimes.stopAll() }
        wifi.setWanted(preferences.showsWiFiNames && !Self.isSample)
        myLocation.setWanted(preferences.usesLocationServices && !Self.isSample)
        hotKeys.set([.panel: preferences.panelHotKey, .monitor: preferences.monitorHotKey])
        model.preferences = preferences
        statusItem?.isVisible = preferences.showsIcon
        statusItem?.length = preferences.iconStyle.showsTraffic ? NSStatusItem.variableLength : NSStatusItem.squareLength
        updateIcon()
    }

    /// The icon's chart starts from the filter's history of the last five minutes, rather than empty.
    private func seedIconHistory(_ link: FilterLink) async {
        let now = Date()
        let step = RateHistory.step
        let end = Date(timeIntervalSince1970: (now.timeIntervalSince1970 / step).rounded(.down) * step)
        let query = ChartQuery(interval: DateInterval(start: end.addingTimeInterval(-step * Double(RateHistory.count)), end: end), step: step)
        guard case let .chart(buckets)? = try? await link.send(.chart(query)) else { return }
        iconHistory.seed(buckets, step: step, now: now)
    }

    // MARK: Profiles, networks and subscriptions

    /// What the filter tells about: a notification, as the preferences ask, or the New Network alert.
    func handle(_ notice: FilterNotice) {
        switch notice {
        case let .newNetwork(network):
            // The Wi-Fi name first, so the alert can say which network it is.
            wifi.report()
            DispatchQueue.main.asyncAfter(deadline: .now() + (wifi.isWanted ? 0.6 : 0)) { [weak self] in
                guard let self else { return }
                NewNetworkPanel.show(state.library.network(network.id) ?? network, state: state)
            }
        default:
            notifier.notice(notice, preferences: preferences)
        }
    }

    /// Tells the filter the Wi-Fi network's name, when it's new for the network the Mac is on.
    private func noteWiFiName(_ name: String?) {
        guard let name, !name.isEmpty, state.isLoaded, let network = state.library.currentNetwork, network.wifiName != name else { return }
        Task { try? await state.noteWiFiName(name) }
    }

    /// A denied connection flashes the icon and, if asked for, makes a notification.
    private func noticeDenials(_ events: [FilterEvent]) {
        notifier.notice(events, waiting: model.waiting, preferences: preferences)
        guard preferences.flashesOnDeny, preferences.showsIcon else { return }
        let denied = events.contains { event in
            switch event {
            case let .opened(_, verdict): verdict.action == .denied
            case let .verdict(id, verdict): verdict.action == .denied && model.waiting[id] != nil
            default: false
            }
        }
        guard denied, (flashUntil ?? .distantPast) < Date() else { return }
        flashUntil = Date().addingTimeInterval(0.8)
        updateIcon()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.85) { [weak self] in self?.updateIcon() }
    }

    // MARK: Sounds and notification rules

    /// What "Play Sound" and "Show Notification" rules covered, played and shown as the preferences ask.
    private func cues(_ events: [FilterEvent]) {
        chimes.apply(events)
        for case let .cue(cue) in events {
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
        guard let id = preferences.alertSound else { return }
        chimes.chimes.play(RuleSound.named(id), limited: false)
    }

    /// The panel's sound switch: sound rules play, or don't. Changed in what's stored, which GuardDog's app may have
    /// changed a moment ago.
    func setPlaysSounds(_ plays: Bool) {
        var next = HelperPreferences.load()
        next.playsSoundRules = plays
        next.save()
        preferences = next
        applyPreferences()
    }

    // MARK: The menu bar

    /// The icon: the shield with its paw print, filled while GuardDog asks, outlined while it decides silently, slashed
    /// while the filter is off, with a dot in its corner while a connection waits for an answer, and dimmed while the
    /// filter can't be reached.
    func updateIcon() {
        guard let button = statusItem?.button else { return }
        let glyph: MenuBarIcon.Glyph
        let status: String
        let settings = state.settings
        if model.connection != .connected {
            glyph = .silent
            status = "the network filter isn’t reachable"
        } else if !state.alerts(for: .helper).isEmpty {
            glyph = .waiting
            status = "a connection is waiting for your answer"
        } else if !settings.filterSwitch.isOn(at: Date()) {
            glyph = .off
            status = "the filter is off"
        } else if state.mode == .ask {
            glyph = .asking
            status = "asking about new connections"
        } else {
            glyph = .silent
            status = state.mode.title.lowercased()
        }
        let description = "GuardDog: \(status)"
        let flashing = (flashUntil ?? .distantPast) > Date()
        button.image = MenuBarIcon.image(glyph: glyph, description: description, style: preferences.iconStyle, inColor: preferences.iconInColor,
                                         flashing: flashing, sent: traffic.rate.sent, received: traffic.rate.received, history: iconHistory)
        // A template image is tinted red by its button; one in color draws its shield red itself.
        button.contentTintColor = flashing ? .systemRed : nil
        button.appearsDisabled = model.connection != .connected
        button.toolTip = description
        // VoiceOver reads the item's name, then its state, which changes with the icon (an image's description alone
        // isn't announced again when the image changes).
        button.setAccessibilityLabel("GuardDog")
        button.setAccessibilityValue(status)
    }

    /// The icon, clicked: the panel opens or closes; right-clicked (or Control-clicked), its menu opens.
    @objc private func iconClicked(_ sender: Any?) {
        if let event = NSApp.currentEvent,
           event.type == .rightMouseUp || (event.type == .leftMouseUp && event.modifierFlags.contains(.control)) {
            showMenu()
        } else {
            togglePanel(sender)
        }
    }

    /// The panel's window and its details: the icon's highlight follows the panel, and its details close with it.
    private func setUpPanel() {
        panelModel.helper = self
        panelModel.onDetail = { [weak self] tile in
            guard let self else { return }
            if tile == nil { panelWindow.closeSide() } else { panelWindow.showSide() }
        }
        panelWindow.onOpen = { [weak self] inCorner in self?.panelModel.inWindow = inCorner }
        panelWindow.onClose = { [weak self] in
            guard let self else { return }
            statusItem?.button?.highlight(false)
            panelModel.detail = nil
            panelModel.editingWidgets = false
        }
        panelWindow.onSideEscape = { [weak self] in self?.panelModel.detail = nil }
    }

    private func togglePanel(_ sender: Any?) {
        guard let button = statusItem?.button else { return }
        if panelWindow.isOpen {
            closePanel()
        } else {
            traffic.refresh(link)
            fitPanel(to: button.window?.screen)
            panelWindow.show(under: button)
            // Once the click that opened it is done with the button, which would take its highlight away.
            DispatchQueue.main.async { [weak self] in
                if self?.panelWindow.isOpen == true { self?.statusItem?.button?.highlight(true) }
            }
        }
    }

    /// The panel never taller than the room below the menu bar.
    private func fitPanel(to screen: NSScreen?) {
        panelModel.scrollHeight = min(620, PanelWindow.room(on: screen) - 170)
    }

    /// Closes the panel, under the icon or in its window.
    func closePanel() {
        panelWindow.close()
    }

    /// Whether the panel is open, under the icon or in its window.
    var isPanelShown: Bool { panelWindow.isOpen }

    /// Where the panel is while it's open under the icon, and the screen the icon is on (for the self-checks).
    var panelPlacement: (window: NSRect, screen: NSRect)? {
        guard panelWindow.isOpen, !panelWindow.isInCorner, let window = panelWindow.window,
              let screen = statusItem?.button?.window?.screen ?? NSScreen.main else { return nil }
        return (window.frame, screen.frame)
    }

    /// Versions before 1.0.4 could detach the panel into a window that could be moved, and remembered it: forgotten, so
    /// the panel opens under the icon.
    private func forgetDetaching() {
        #if DEBUG
        if HelperDebug.usesSampleData { return }
        #endif
        UserDefaults.standard.removeObject(forKey: "PanelDetached")
        UserDefaults.standard.removeObject(forKey: "NSWindow Frame GuardDogDetachedPanel")
    }

    // MARK: The icon's menu

    /// What a right-click on the icon shows: Check for Updates… (Checking for Updates… while it is, and not there to
    /// choose in a copy that doesn't check).
    func makeMenu() -> NSMenu {
        let menu = NSMenu()
        let checking = updates.isCheckingNow
        let item = NSMenuItem(title: checking ? "Checking for Updates…" : "Check for Updates…",
                              action: updates.checks && !checking ? #selector(checkForUpdates(_:)) : nil, keyEquivalent: "")
        item.target = self
        menu.addItem(item)
        return menu
    }

    private func showMenu() {
        guard let item = statusItem, let button = item.button else { return }
        closePanel()
        // The menu opens from the icon as a menu bar item's does, then the icon goes back to opening the panel.
        item.menu = makeMenu()
        button.performClick(nil)
        item.menu = nil
    }

    @objc private func checkForUpdates(_ sender: Any?) {
        updates.checkNow()
    }

    // MARK: Keyboard shortcuts

    /// A shortcut was pressed: the panel opens or closes (under the icon, or in its window while the icon is hidden), or
    /// GuardDog's Monitor comes forward.
    func hotKeyPressed(_ action: GlobalHotKeys.Action) {
        switch action {
        case .panel:
            if panelWindow.isOpen {
                closePanel()
            } else if statusItem?.isVisible != true {
                // No icon to open under: the panel's window, at the top right of the screen.
                traffic.refresh(link)
                fitPanel(to: NSScreen.main)
                panelWindow.showInCorner()
            } else {
                // The panel takes the keyboard as it opens, and closes when another app is clicked.
                togglePanel(nil)
            }
        case .monitor:
            AppDestination.open(.monitor)
        }
    }

    /// The link to the filter, for HealthyPaws' questions and debug runs.
    var currentLink: FilterLink? { link }

    /// Opens GuardDog's app somewhere, from the panel.
    func open(_ destination: AppDestination) {
        closePanel()
        AppDestination.open(destination)
    }

    /// Opens GuardDog's app at a link (a time, an app, a host, a blocklist entry), from the panel.
    func open(_ link: AppLink) {
        closePanel()
        opensLink(link)
    }

    /// How links open: in GuardDog's app (the self-checks catch them instead).
    var opensLink: (AppLink) -> Void = { $0.open() }

    /// Update…, in the panel or the question a day's update check asks: GuardDog's app opens and installs the new version
    /// (`guarddog://update`).
    func installUpdate() {
        closePanel()
        #if DEBUG
        // A sample run's GuardDog would open on the real filter rather than the sample: the link is only shown.
        if HelperDebug.usesSampleData, !HelperDebug.defaults.bool(forKey: "GDSelfCheck") {
            print("GuardDog Helper: a sample run, so \(AppLink(.update).url) isn’t opened")
            fflush(stdout)
            return
        }
        #endif
        opensLink(AppLink(.update))
    }

    /// The panel's chart, clicked: the Monitor shows the time framed, on the same five minutes.
    func showInMonitor(_ range: DateInterval) {
        open(AppLink(destination: AppDestination.monitor.rawValue, range: range, pageEnd: traffic.chartInterval.end))
    }

    /// An app the panel lists as blocked, in the Monitor: the host it tried, chosen under the app, or the app itself when
    /// it tried several.
    func showInMonitor(_ blocked: [HelperModel.Blocked]) {
        guard let app = blocked.first?.facts.app.key else { return }
        let hosts = Set(blocked.map { HostKey($0.facts).id })
        open(AppLink(destination: AppDestination.monitor.rawValue, app: app, host: hosts.count == 1 ? hosts.first : nil))
    }

    /// An app's rules, in GuardDog.
    func showRules(for identity: ProcessIdentity) {
        open(AppLink(destination: AppDestination.rules.rawValue, app: identity.key))
    }

    /// The blocklist that has an entry, in GuardDog, showing the entry.
    func showInBlocklist(_ entry: String) {
        open(AppLink(destination: AppDestination.blocklists.rawValue, entry: entry))
    }

    func copy(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    /// Shows the panel, for debug runs.
    func showPanel() {
        if !panelWindow.isOpen { togglePanel(nil) }
    }

    /// The Next Step's Show Alert: the alert that's waiting comes forward, opened out again if it was minimized; or,
    /// while GuardDog's app shows the alerts, the Monitor, which lists the connections waiting.
    func showAlert() {
        guard let panel = alerts.panel else { return open(.monitor) }
        closePanel()
        alerts.model.isMinimized = false
        panel.orderFrontRegardless()
        panel.makeKey()
    }

    /// Runs a change, and says what went wrong if it did.
    func run(_ failure: String, _ body: @escaping () async throws -> Void) {
        Task {
            do {
                try await body()
            } catch is AdminAuthorization.Canceled {
                // The administrator dialog was closed: nothing changed, and nothing to say.
            } catch {
                let alert = NSAlert()
                alert.alertStyle = .warning
                alert.messageText = failure
                alert.informativeText = error.localizedDescription
                NSApp.activate()
                alert.runModal()
            }
        }
    }

    /// Allow for 5 Minutes, on an app the panel lists as recently blocked: everything it does, for five minutes, ahead
    /// of the rules that denied it.
    func allowForAWhile(_ identity: ProcessIdentity) {
        let rule = Rule(process: .program(ProgramMatch(identity: identity)), direction: .both, action: .allow, priority: .high,
                        lifetime: .until(Date().addingTimeInterval(300)), origin: .user)
        run("The rule couldn’t be made.") { try await self.state.add([rule]) }
        model.forget(identity)
    }

    /// Deny for 5 Minutes, on one of the busiest apps the panel lists: everything it does, for five minutes, ahead of the
    /// rules that allow it.
    func denyForAWhile(_ identity: ProcessIdentity) {
        let rule = Rule(process: .program(ProgramMatch(identity: identity)), direction: .both, action: .deny, priority: .high,
                        lifetime: .until(Date().addingTimeInterval(300)), origin: .user)
        run("The rule couldn’t be made.") { try await self.state.add([rule]) }
    }

    func cancel(_ rule: Rule) {
        run("The rule couldn’t be deleted.") { try await self.state.delete([rule.id]) }
    }
}

/// What GuardDog Helper keeps besides the filter's state: whether the filter is reachable, and the connections denied
/// in the last five minutes.
@Observable
@MainActor
final class HelperModel {
    enum Connection: Equatable {
        case connecting
        case connected
        case unavailable(String)
    }

    struct Blocked: Identifiable {
        let id: UUID
        let facts: FlowFacts
        let at: Date
        /// Why it was denied: a rule, or a blocklist's entry.
        let verdict: FlowVerdict
    }

    var connection: Connection = .connecting
    /// The person's preferences, as GuardDog Helper last read them: the panel follows them.
    var preferences = HelperPreferences()
    private(set) var blocked: [Blocked] = []
    /// How GuardDog's DNS proxy is doing, as the filter last said.
    var dnsState: DNSState?
    /// Connections held for an answer, until they're decided.
    @ObservationIgnored private(set) var waiting: [UUID: FlowFacts] = [:]
    static let window: TimeInterval = 5 * 60

    /// What the filter remembers, as GuardDog Helper starts: the connections it denied in the last five minutes, and the
    /// ones still waiting.
    func load(_ records: [FlowRecord]) {
        let cutoff = Date().addingTimeInterval(-Self.window)
        blocked = records.filter { $0.verdict.action == .denied && $0.facts.started >= cutoff }
            .map { Blocked(id: $0.facts.id, facts: $0.facts, at: $0.facts.started, verdict: $0.verdict) }
            .sorted { $0.at < $1.at }
        waiting = Dictionary(records.filter { $0.verdict.action == .waiting }.map { ($0.facts.id, $0.facts) }, uniquingKeysWith: { a, _ in a })
        forgetOld()
    }

    func apply(_ events: [FilterEvent]) {
        let now = Date()
        for event in events {
            switch event {
            case let .opened(facts, verdict):
                if verdict.action == .denied {
                    blocked.append(Blocked(id: facts.id, facts: facts, at: now, verdict: verdict))
                } else if verdict.action == .waiting {
                    waiting[facts.id] = facts
                }
            case let .status(status):
                if status.dns != dnsState { dnsState = status.dns }
            case let .verdict(id, verdict):
                guard let facts = waiting.removeValue(forKey: id) else { continue }
                if verdict.action == .denied { blocked.append(Blocked(id: id, facts: facts, at: now, verdict: verdict)) }
            case let .closed(traffic):
                waiting[traffic.id] = nil
            default:
                break
            }
        }
        forgetOld()
    }

    /// Only the last five minutes are kept, and at most a few hundred.
    func forgetOld() {
        let cutoff = Date().addingTimeInterval(-Self.window)
        if blocked.contains(where: { $0.at < cutoff }) { blocked.removeAll { $0.at < cutoff } }
        if blocked.count > 500 { blocked.removeFirst(blocked.count - 500) }
    }

    func forget(_ identity: ProcessIdentity) {
        blocked.removeAll { $0.facts.app.key == identity.key }
    }

    /// The recently blocked connections by app, the most recent first.
    var blockedApps: [(identity: ProcessIdentity, items: [Blocked])] {
        let groups = Dictionary(grouping: blocked, by: \.facts.app.key)
        return groups.values
            .compactMap { items -> (ProcessIdentity, [Blocked])? in
                guard let first = items.first else { return nil }
                return (first.facts.app, items.sorted { $0.at > $1.at })
            }
            .sorted { ($0.1.first?.at ?? .distantPast) > ($1.1.first?.at ?? .distantPast) }
            .map { (identity: $0.0, items: $0.1) }
    }
}
