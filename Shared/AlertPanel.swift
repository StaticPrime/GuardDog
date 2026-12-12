import AppKit
import GuardDogKit
import SwiftUI

/// Where in GuardDog's app something is shown, for the helper to open it there (`guarddog://<destination>`). `update`
/// installs the newer version GuardDog Helper found (see `UpdateController.installRequested`).
enum AppDestination: String, CaseIterable {
    case monitor, rules, review, settings, groups, blocklists, profiles, networks, dns, update

    var url: URL { URL(string: "guarddog://\(rawValue)")! }

    /// Opens GuardDog's app at the destination: the copy GuardDog Helper is inside, when it's inside one.
    @MainActor static func open(_ destination: AppDestination) {
        let app = FilterConnection.appBundleURL
        if Bundle.main.bundleIdentifier == GuardDogBundles.helperIdentifier, app.pathExtension == "app" {
            let configuration = NSWorkspace.OpenConfiguration()
            configuration.activates = true
            NSWorkspace.shared.open([destination.url], withApplicationAt: app, configuration: configuration)
        } else {
            NSWorkspace.shared.open(destination.url)
        }
    }
}

/// Shows the connection alerts this client is asked to show (GuardDog Helper's, or the app's while the helper isn't
/// running), one at a time, the oldest first, in a panel that floats over every app and Space.
@MainActor
final class AlertPresenter {
    let state: FilterState
    let role: ClientRole
    let model: AlertModel
    /// Whether alerts are shown: off in a snapshot that's about something else.
    var isEnabled = true {
        didSet { update() }
    }
    private var controller: AlertPanelController?
    /// Called as a new alert appears (the alert sound, Settings ▸ Notifications).
    var onNewAlert: (() -> Void)?
    /// Whether new alerts are passed to the fallback rather than shown (a full-screen app is in front, and the person
    /// asked not to be interrupted then).
    var passesAlerts: (() -> Bool)?
    private var passed: Set<UUID> = []

    init(state: FilterState, role: ClientRole, show: @escaping (AppDestination) -> Void) {
        self.state = state
        self.role = role
        model = AlertModel(state: state, show: show)
        follow(self, read: { _ = $0.state.alerts; _ = $0.state.settings }, changed: { $0.update() })
    }

    /// The panel, while there's an alert to show.
    var panel: NSPanel? { controller?.isShowing == true ? controller?.panel : nil }

    func update() {
        var mine = isEnabled ? state.alerts(for: role) : []
        #if DEBUG
        mine = AlertSnapshots.alerts(mine)
        #endif
        // Alerts not shown yet, passed while the person can't be interrupted.
        let shown = model.alert.map { current in mine.contains { $0.id == current.id } } ?? false
        if !shown, let passes = passesAlerts, mine.contains(where: { !passed.contains($0.id) }), passes() {
            for alert in mine where passed.insert(alert.id).inserted {
                let state = state
                Task { try? await state.passAlert(alert.id) }
            }
            mine = []
        }
        passed.formIntersection(state.alerts.map(\.id))
        model.queue = mine
        guard let first = mine.first else {
            model.alert = nil
            controller?.hide()
            return
        }
        var isNew = false
        if let current = model.alert, let updated = mine.first(where: { $0.id == current.id }) {
            model.alert = updated
        } else {
            model.begin(first, settings: state.settings)
            #if DEBUG
            AlertSnapshots.setUp(model)
            #endif
            isNew = true
        }
        let controller = controller ?? AlertPanelController(model: model)
        self.controller = controller
        controller.show()
        if isNew {
            controller.announce(first)
            onNewAlert?()
        }
    }
}

/// The alert on show, and the answer being made to it.
@Observable
@MainActor
final class AlertModel {
    enum Section: String, CaseIterable {
        case details = "Details", warnings = "Warnings", developer = "Developer", notes = "Notes"
    }

    let state: FilterState
    let show: (AppDestination) -> Void
    var alert: PendingAlert?
    /// Every alert this client shows, the one on show first.
    var queue: [PendingAlert] = []
    var remote: AlertRemoteScope = .any
    var onlyPort = false
    var lifetime: AlertLifetime = .forever
    /// Whether the rule goes in the profile that's on (rather than every profile), when one is.
    var inActiveProfile = true
    var notes = ""
    var section: Section?
    /// Keys and clicks are ignored for the first second, so typing ahead can't answer an alert that just appeared.
    var isArmed = false
    var isMinimized = false
    var isBusy = false
    var problem: String?
    /// What the app's developer says about its connections, read from the app; and the entry about this connection.
    var policy: InternetAccessPolicy?
    var policyEntry: InternetAccessPolicy.Connection?
    /// Deny was chosen for a connection the developer says the app needs: the alert asks again, saying what stops
    /// working.
    var confirmingDenial = false
    /// Don't warn about this app's connections again (Settings ▸ Alerts can reset it).
    var silencesWarning = false
    /// A click or key another program made up was ignored (Settings ▸ Security allows GUI scripting).
    var ignoredInput = false
    /// Shift answers Once and ⌥ answers Forever, while held.
    var modifiers: NSEvent.ModifierFlags = []
    /// The person's preferences, as the alert appeared.
    @ObservationIgnored var preferences = HelperPreferences()
    @ObservationIgnored private var armTask: Task<Void, Never>?

    init(state: FilterState, show: @escaping (AppDestination) -> Void) {
        self.state = state
        self.show = show
    }

    /// Shows a new alert, with the choices Settings starts from.
    func begin(_ alert: PendingAlert, settings: FilterSettings) {
        self.alert = alert
        remote = alert.defaultRemote(settings.defaultRemote)
        onlyPort = settings.alertPreselectsPort && alert.facts.servicePort != nil && alert.facts.transport != .other
        lifetime = settings.defaultLifetime
        inActiveProfile = settings.alertPreselectsActiveProfile
        notes = ""
        preferences = HelperPreferences.load()
        policy = alert.facts.app.appPath.flatMap { InternetAccessPolicy.load(appAt: URL(fileURLWithPath: $0)) }
        policyEntry = policy?.connection(for: alert.facts)
        section = alert.warnings.isEmpty ? nil : .warnings
        confirmingDenial = false
        silencesWarning = false
        ignoredInput = false
        problem = nil
        isArmed = false
        armTask?.cancel()
        armTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(1))
            guard !Task.isCancelled else { return }
            self?.isArmed = true
        }
    }

    var waitingElsewhere: Int { max(0, queue.count - 1) }

    /// The lifetime an answer has now: Once while Shift is held, Forever while ⌥ is, else as chosen.
    var effectiveLifetime: AlertLifetime {
        if modifiers.contains(.shift) { return .once }
        if modifiers.contains(.option) { return .forever }
        return lifetime
    }

    /// The warning the developer gave for denying this connection, unless the person turned this app's off.
    var denyWarning: String? {
        guard let warning = policyEntry?.denyConsequences, let alert, !preferences.silencedDenyWarnings.contains(alert.facts.app.key) else {
            return nil
        }
        return warning
    }

    /// Allow or Deny, as chosen. Denying a connection its developer says the app needs asks once more.
    func answer(_ action: RuleAction) {
        guard let alert, isArmed, !isBusy else { return }
        if action == .deny, !confirmingDenial, denyWarning != nil {
            confirmingDenial = true
            return
        }
        if action == .deny, confirmingDenial, silencesWarning {
            var preferences = HelperPreferences.load()
            if !preferences.silencedDenyWarnings.contains(alert.facts.app.key) { preferences.silencedDenyWarnings.append(alert.facts.app.key) }
            preferences.save()
            self.preferences = preferences
        }
        let profile = inActiveProfile ? state.activeProfile?.id : nil
        submit(AlertAnswer(alertID: alert.id, action: action, remote: remote, onlyPort: onlyPort, lifetime: effectiveLifetime, notes: notes,
                           profileID: profile))
    }

    /// A click or key another program made up reached the alert: it's ignored, and the alert says so.
    func ignoreSimulatedInput() {
        ignoredInput = true
    }

    /// Whether made-up input may answer: Settings ▸ Security allows GUI scripting, or VoiceOver or Switch Control,
    /// which answer through the same accessibility actions scripts use, is on.
    var takesScriptedInput: Bool {
        state.settings.security.allowsGUIScripting || NSWorkspace.shared.isVoiceOverEnabled || NSWorkspace.shared.isSwitchControlEnabled
    }

    /// An accessibility action pressed Allow or Deny: VoiceOver's, or a script's.
    func accessibilityAnswer(_ action: RuleAction) {
        guard takesScriptedInput else {
            ignoreSimulatedInput()
            return
        }
        answer(action)
    }

    /// What to do about a program whose code changed.
    func answerIdentity(_ choice: IdentityChoice) {
        guard let alert, isArmed, !isBusy else { return }
        submit(AlertAnswer(alertID: alert.id, action: .deny, remote: .any, identity: choice))
    }

    private func submit(_ answer: AlertAnswer) {
        isBusy = true
        problem = nil
        Task {
            do {
                try await state.answer(answer)
            } catch {
                problem = error.localizedDescription
            }
            isBusy = false
        }
    }

    // MARK: Keys

    /// Moves through what the answer covers (↑ ↓).
    func moveRemote(by step: Int) {
        guard let choices = alert?.remoteChoices, let index = choices.firstIndex(of: remote) else { return }
        remote = choices[max(0, min(choices.count - 1, index + step))]
    }

    /// Moves through how long the answer lasts (← →), in the menu's order.
    func moveLifetime(by step: Int) {
        let choices = AlertLifetime.allCases
        guard let index = choices.firstIndex(of: lifetime) else { return }
        lifetime = choices[max(0, min(choices.count - 1, index + step))]
    }

    /// A key chose a lifetime, a scope, a section or the profile: whether it meant anything.
    func handleKey(_ key: String) -> Bool {
        guard isArmed, let alert else { return false }
        switch key {
        case "1", "f": lifetime = .forever
        case "o": lifetime = .once
        case "0": lifetime = .oneMinute
        case "5": lifetime = .fiveMinutes
        case "h": lifetime = .oneHour
        case "t": lifetime = .oneDay
        case "q": lifetime = .untilQuit
        case "l": lifetime = .untilLogout
        case "r": lifetime = .untilRestart
        case "a": remote = .any
        case "n":
            if let domain = alert.remoteChoices.first(where: { if case .domain = $0 { true } else { false } }) { remote = domain }
        case "s":
            if let last = alert.remoteChoices.last { remote = last }
        case "p":
            guard state.activeProfile != nil else { return false }
            inActiveProfile.toggle()
        case "d": toggle(.details)
        case "w":
            guard !alert.warnings.isEmpty else { return false }
            toggle(.warnings)
        case "i":
            guard policy != nil else { return false }
            toggle(.developer)
        case "c": toggle(.notes)
        default: return false
        }
        return true
    }

    private func toggle(_ shown: Section) {
        section = section == shown ? nil : shown
    }
}

/// The floating panel. It can take the keyboard without bringing its app forward, so Return and Esc answer it while
/// another app stays in front.
final class AlertPanelController: NSWindowController {
    let model: AlertModel
    let panel: KeyablePanel
    private(set) var isShowing = false
    private var keyMonitor: Any?
    private var flagsMonitor: Any?

    static let width: CGFloat = 460
    static let margin: CGFloat = 16

    init(model: AlertModel) {
        self.model = model
        panel = KeyablePanel(contentRect: NSRect(x: 0, y: 0, width: Self.width, height: 300),
                             styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isFloatingPanel = true
        panel.level = .floating
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = true
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.isMovableByWindowBackground = true
        panel.becomesKeyOnlyIfNeeded = false
        panel.identifier = NSUserInterfaceItemIdentifier("GuardDogAlert")
        // Dark whatever the Mac's look, as the window's pages and the menu bar panel are: its menus too.
        panel.appearance = NSAppearance(named: .darkAqua)
        panel.setAccessibilityLabel("Connection Alert")
        // A borderless panel is otherwise just a window to VoiceOver: a dialog is something waiting for an answer.
        panel.setAccessibilitySubrole(.dialog)
        super.init(window: panel)
        panel.acceptsSimulatedInput = { [weak model] in model?.takesScriptedInput ?? false }
        panel.onSimulatedInput = { [weak model] in model?.ignoreSimulatedInput() }
        let host = NSHostingView(rootView: AlertPanelView(model: model))
        host.sizingOptions = [.intrinsicContentSize]
        panel.contentView = host
        // The panel grows and shrinks with what it shows: a section opened, a warning, minimized.
        follow(self, read: { controller in
            _ = controller.model.section
            _ = controller.model.isMinimized
            _ = controller.model.alert
            _ = controller.model.problem
            _ = controller.model.queue.count
        }, changed: { $0.layout() })
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func show() {
        layout()
        if !isShowing {
            isShowing = true
            panel.orderFrontRegardless()
            panel.makeKey()
            startKeys()
        }
    }

    /// Tells VoiceOver about a new alert: the panel doesn't take the focus from the app in front, so VoiceOver wouldn't
    /// otherwise notice it. Only once an alert, not each time it changes.
    func announce(_ alert: PendingAlert) {
        let facts = alert.facts
        let app = facts.app.displayName
        let remote = facts.remoteHostname.map(DomainName.unicode) ?? facts.remote?.address ?? "an unknown address"
        let sentence = facts.direction == .incoming ? "\(remote) wants to connect to \(app)" : "\(app) wants to connect to \(remote)"
        NSAccessibility.post(element: panel, notification: .announcementRequested,
                             userInfo: [.announcement: sentence, .priority: NSAccessibilityPriorityLevel.high.rawValue])
    }

    func hide() {
        guard isShowing else { return }
        isShowing = false
        panel.orderOut(nil)
        if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
        keyMonitor = nil
        if let flagsMonitor { NSEvent.removeMonitor(flagsMonitor) }
        flagsMonitor = nil
        model.modifiers = []
    }

    /// The panel as tall as what it shows, in the top right corner of the screen (where notifications appear).
    func layout() {
        guard let host = panel.contentView else { return }
        let size = host.fittingSize
        let screen = (NSScreen.main ?? NSScreen.screens.first)?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let frame = NSRect(x: screen.maxX - size.width - Self.margin, y: screen.maxY - size.height - Self.margin,
                           width: size.width, height: size.height)
        if panel.frame != frame { panel.setFrame(frame, display: true) }
    }

    /// ⌘. to deny; Shift-Return and Shift-Esc for once, ⌥-Return and ⌥-Esc for ever; the keys that choose a lifetime,
    /// a scope, a section or the profile, and the arrows (with or without ⌘), never while the notes are being written.
    private func startKeys() {
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            let handled = MainActor.assumeIsolated { () -> Bool in
                guard let self, event.window === self.panel else { return false }
                let flags = event.modifierFlags.intersection([.command, .control, .option, .shift])
                // ⌘. denies, as Esc does, even while the notes are being written.
                if flags == .command, event.charactersIgnoringModifiers == ".", !self.model.isMinimized {
                    self.model.answer(.deny)
                    return true
                }
                // Return and Esc with Shift (once) or ⌥ (for ever): plain ones are the buttons' own.
                if !self.model.isMinimized, flags == .shift || flags == .option,
                   [36, 76, 53].contains(event.keyCode), self.model.preferences.confirmsWithReturnAndEscape {
                    self.model.modifiers = flags
                    self.model.answer(event.keyCode == 53 ? .deny : .allow)
                    return true
                }
                guard !(self.panel.firstResponder is NSTextView) else { return false }
                if flags == .command, event.charactersIgnoringModifiers == "m" {
                    self.model.isMinimized.toggle()
                    return true
                }
                guard flags.isEmpty || flags == .command else { return false }
                switch event.keyCode {
                case 126: self.model.moveRemote(by: -1); return true
                case 125: self.model.moveRemote(by: 1); return true
                case 123: self.model.moveLifetime(by: -1); return true
                case 124: self.model.moveLifetime(by: 1); return true
                default: break
                }
                guard flags.isEmpty else { return false }
                if let key = event.charactersIgnoringModifiers?.lowercased(), self.model.handleKey(key) { return true }
                return false
            }
            return handled ? nil : event
        }
        // The buttons say what Shift and ⌥ do while they're held.
        flagsMonitor = NSEvent.addLocalMonitorForEvents(matching: .flagsChanged) { [weak self] event in
            MainActor.assumeIsolated {
                guard let self, event.window === self.panel else { return }
                let flags = event.modifierFlags.intersection([.shift, .option])
                if self.model.modifiers != flags { self.model.modifiers = flags }
            }
            return event
        }
    }
}

/// A borderless panel that can become key, for the keyboard.
final class KeyablePanel: NSPanel {
    /// Debug self-tests and snapshots run while the person works in other apps, under the alert floating in the corner:
    /// their keys and clicks must not answer the test's alerts (the tests answer through the model).
    private static let isAutomated: Bool = {
        #if DEBUG
        UserDefaults.standard.bool(forKey: "GDSelfTest") || UserDefaults.standard.string(forKey: "GDSnapshot") != nil
        #else
        false
        #endif
    }()

    override var canBecomeKey: Bool { !Self.isAutomated }
    override var canBecomeMain: Bool { false }

    /// Whether clicks and keys another program made up may answer (Settings ▸ Security's GUI scripting).
    var acceptsSimulatedInput: () -> Bool = { false }
    /// Told when one was ignored.
    var onSimulatedInput: () -> Void = {}

    /// Clicks and keys another program posted (GUI scripting, remote control) are dropped unless allowed: a program
    /// mustn't answer an alert for the person. Events from the keyboard, mouse or trackpad carry no posting process.
    override func sendEvent(_ event: NSEvent) {
        if Self.isAutomated, Self.answers(event) { return }
        if Self.answers(event), Self.isSimulated(event), !acceptsSimulatedInput() {
            onSimulatedInput()
            return
        }
        super.sendEvent(event)
    }

    private static func answers(_ event: NSEvent) -> Bool {
        switch event.type {
        case .keyDown, .leftMouseDown, .leftMouseUp, .rightMouseDown, .otherMouseDown: true
        default: false
        }
    }

    static func isSimulated(_ event: NSEvent) -> Bool {
        guard let cgEvent = event.cgEvent else { return false }
        let poster = cgEvent.getIntegerValueField(.eventSourceUnixProcessID)
        return poster != 0 && poster != Int64(getpid())
    }
}

// MARK: - The alert

/// The alert on GuardDog's deep blue, dark whatever the Mac's look, with rounded corners and a fine edge; or,
/// minimized, a chip.
struct AlertPanelView: View {
    @Bindable var model: AlertModel

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: model.isMinimized ? 22 : AlertLook.radius, style: .continuous)
        Group {
            if model.isMinimized {
                MinimizedAlerts(model: model)
            } else if let alert = model.alert {
                AlertContent(model: model, alert: alert)
                    .frame(width: AlertPanelController.width)
            }
        }
        .background(AlertBackdrop(glows: !model.isMinimized))
        .clipShape(shape)
        .overlay(shape.strokeBorder(AlertLook.edge))
        .contentShape(shape)
        .environment(\.colorScheme, .dark)
        .fixedSize()
    }
}

/// Minimized: a chip that says connections are waiting, and opens the alert again.
private struct MinimizedAlerts: View {
    let model: AlertModel

    var body: some View {
        Button { model.isMinimized = false } label: {
            HStack(spacing: 8) {
                PulsingDot(color: Theme.glow)
                Text(model.queue.count > 1 ? "Connections waiting" : "Connection waiting")
                    .font(AlertLook.rounded(13, .semibold))
                    .foregroundStyle(Theme.onBackdrop)
            }
            .padding(.horizontal, 14)
            .frame(height: 36)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("Show the alert (⌘M)")
        .accessibilityLabel("Show the connection alert")
    }
}

private struct AlertContent: View {
    @Bindable var model: AlertModel
    let alert: PendingAlert

    private var facts: FlowFacts { alert.facts }
    private var appName: String { facts.app.displayName }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            header
            choices
                .padding(14)
                .frame(maxWidth: .infinity, alignment: .leading)
                .backdropCard(radius: 16)
            sections
            footer
        }
        .padding(AlertLook.inset)
        .foregroundStyle(Theme.onBackdrop)
        .disabled(model.isBusy)
    }

    // MARK: Header

    /// The app's icon on a glass disc, what it wants in big rounded words, and the port under them.
    private var header: some View {
        HStack(alignment: .top, spacing: 14) {
            PugDisc(size: AlertLook.disc) {
                Image(nsImage: AppIcons.icon(for: facts.app))
                    .resizable()
                    .interpolation(.high)
                    .frame(width: 44, height: 44)
            }
            VStack(alignment: .leading, spacing: 4) {
                TimelineView(.periodic(from: .now, by: 30)) { context in
                    headline(now: context.date)
                }
                Group {
                    Text(detailLine)
                    if let via = facts.via { Text("via \(via.displayName)") }
                }
                .font(.system(size: 13))
                .foregroundStyle(Theme.onBackdropSecondary)
                .fixedSize(horizontal: false, vertical: true)
            }
            // Beside the disc's middle while it's short.
            .frame(minHeight: AlertLook.disc)
            Spacer(minLength: 0)
            Button { model.isMinimized = true } label: { Image(systemName: "minus") }
                .buttonStyle(AlertSquareButtonStyle())
                .help("Minimize (⌘M)")
                .accessibilityLabel("Minimize (⌘M)")
        }
    }

    /// "Safari wants to connect to example.com"; after a few minutes, "wanted to connect … 12 minutes ago".
    private func headline(now: Date) -> some View {
        let waited = now.timeIntervalSince(alert.firstSeen)
        let verb = waited > 180 ? "wanted to connect to" : "wants to connect to"
        // An IPv6 address may wrap after any colon rather than inside a group ("…:5b00:93" over "a1").
        let remoteName = facts.remoteHostname.map(DomainName.unicode)
            ?? facts.remote.map { $0.address.replacingOccurrences(of: ":", with: ":\u{200B}") } ?? "an unknown address"
        let ago = waited > 180 ? " · " + RelativeDateTimeFormatter().localizedString(for: alert.firstSeen, relativeTo: now) : ""
        // The app's name opens a menu about it; the sentence wraps as one.
        var app = AttributedString(appName)
        app.link = URL(string: "guarddog-alert:app")
        let appText = Text(app).font(AlertLook.rounded(18))
        let remoteText = Text(remoteName).font(AlertLook.rounded(18))
        let (who, whom) = facts.direction == .incoming ? (remoteText, appText) : (appText, remoteText)
        return (who + Text(" \(verb) ").font(AlertLook.rounded(18, .medium)) + whom
            + Text(ago).font(AlertLook.rounded(13, .medium)).foregroundColor(Theme.onBackdropSecondary))
            .foregroundStyle(Theme.onBackdrop)
            .tint(Theme.onBackdrop)
            .multilineTextAlignment(.leading)
            .frame(maxWidth: .infinity, alignment: .leading)
            .fixedSize(horizontal: false, vertical: true)
            .environment(\.openURL, OpenURLAction { _ in
                showAppMenu()
                return .handled
            })
            .help("Click \(appName) for more")
    }

    /// The menu about the app, where the pointer is.
    private func showAppMenu() {
        let menu = NSMenu()
        if let path = facts.app.appPath ?? (facts.app.path.isEmpty ? nil : facts.app.path) {
            menu.addItem(closureMenuItem("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)]) })
            menu.addItem(closureMenuItem("Copy Path") { copy(path) })
        }
        let name = appName
        menu.addItem(closureMenuItem("Copy Name") { copy(name) })
        menu.addItem(closureMenuItem("Search the Web for “\(name)”") { WebSearch.search(name) })
        if let item = HealthyPaws.menuItem(for: [facts.app, facts.via].compactMap { $0 }) { menu.addItem(item) }
        menu.addItem(.separator())
        let model = model
        menu.addItem(closureMenuItem("Show in GuardDog") { model.show(.monitor) })
        menu.addItem(closureMenuItem("Show Rules") { model.show(.rules) })
        let running = runningApp
        if running != nil || facts.app.appPath != nil {
            menu.addItem(.separator())
            if let running {
                menu.addItem(closureMenuItem("Bring \(name) to the Front") { running.activate() })
                menu.addItem(closureMenuItem("Quit \(name)…") { Self.quit(running, name: name, force: false) })
                menu.addItem(closureMenuItem("Force Quit \(name)…") { Self.quit(running, name: name, force: true) })
            } else if let path = facts.app.appPath {
                menu.addItem(closureMenuItem("Open \(name)") { NSWorkspace.shared.openApplication(at: URL(fileURLWithPath: path), configuration: .init()) })
            }
        }
        menu.popUp(positioning: nil, at: NSEvent.mouseLocation, in: nil)
    }

    /// The app, if it's running: the one at the app's path, else the process that connected.
    private var runningApp: NSRunningApplication? {
        if let path = facts.app.appPath {
            return NSWorkspace.shared.runningApplications.first { $0.bundleURL?.standardizedFileURL.path == path }
        }
        return NSRunningApplication(processIdentifier: pid_t(facts.pid))
    }

    /// Asks first: quitting loses what the app hasn't saved, force quitting even more so.
    private static func quit(_ app: NSRunningApplication, name: String, force: Bool) {
        let alert = NSAlert()
        alert.messageText = force ? "Force quit \(name)?" : "Quit \(name)?"
        alert.informativeText = force
            ? "\(name) stops at once, without saving what it hasn’t saved."
            : "\(name) is asked to quit, as if you chose Quit in it. It may ask to save first."
        alert.addButton(withTitle: force ? "Force Quit" : "Quit")
        alert.addButton(withTitle: "Cancel")
        if force { alert.buttons.first?.hasDestructiveAction = true }
        NSApp.activate()
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        let done = force ? app.forceTerminate() : app.terminate()
        if !done {
            let failed = NSAlert()
            failed.messageText = "\(name) couldn’t be quit."
            failed.informativeText = "macOS didn’t let GuardDog quit it. Quit it in the app itself, or with Activity Monitor."
            failed.runModal()
        }
    }

    /// The port and protocol.
    private var detailLine: String {
        "on " + ServiceNames.describe(port: facts.servicePort, transport: facts.transport)
    }

    // MARK: Choices

    /// What the answer covers and how long it lasts, as frosted pill menus on a card.
    private var choices: some View {
        Grid(alignment: .leading, horizontalSpacing: 10, verticalSpacing: 10) {
            GridRow {
                choiceLabel("Connections").gridColumnAlignment(.trailing)
                // As wide as the choice, but no wider than the card: a whole IPv6 address is cut short instead.
                AlertPillMenu(title: "Connections", value: Self.title(model.remote)) {
                    Picker("Connections", selection: $model.remote) {
                        ForEach(alert.remoteChoices, id: \.self) { choice in
                            Text(Self.title(choice)).tag(choice)
                        }
                    }
                    .pickerStyle(.inline)
                    .labelsHidden()
                }
            }
            if let port = facts.servicePort, facts.transport != .other {
                GridRow {
                    Color.clear.frame(width: 1, height: 1)
                    AlertTick("Only \(facts.transport.title) port \(String(port))", isOn: $model.onlyPort)
                }
            }
            GridRow {
                choiceLabel("For")
                AlertPillMenu(title: "For", value: model.lifetime.title(appName: appName)) {
                    Picker("For", selection: $model.lifetime) {
                        ForEach(AlertLifetime.allCases, id: \.self) { lifetime in
                            Text(lifetime.title(appName: appName)).tag(lifetime)
                        }
                    }
                    .pickerStyle(.inline)
                    .labelsHidden()
                }
            }
            if let profile = model.state.activeProfile, model.lifetime != .once {
                GridRow {
                    choiceLabel("Where")
                    AlertPillMenu(title: "Where", value: model.inActiveProfile ? "In \(profile.name)" : "In every profile") {
                        Picker("Where", selection: $model.inActiveProfile) {
                            Text("In \(profile.name)").tag(true)
                            Text("In every profile").tag(false)
                        }
                        .pickerStyle(.inline)
                        .labelsHidden()
                    }
                    .help("A rule in a profile applies only while that profile is on")
                }
            }
        }
    }

    private func choiceLabel(_ text: String) -> some View {
        Text(text).font(.callout).foregroundStyle(Theme.onBackdropSecondary)
    }

    static func title(_ choice: AlertRemoteScope) -> String {
        switch choice {
        case .any: "Any Connection"
        case let .domain(domain): "The domain \(DomainName.unicode(domain))"
        case let .host(host): "The host \(DomainName.unicode(host))"
        case let .address(address): "The address \(address)"
        }
    }

    // MARK: Sections

    /// The sections there's something in: Warnings only when there are some, the developer's only when they wrote one.
    private var shownSections: [AlertModel.Section] {
        AlertModel.Section.allCases.filter { section in
            (section != .warnings || !alert.warnings.isEmpty) && (section != .developer || model.policy != nil)
        }
    }

    private var sections: some View {
        VStack(alignment: .leading, spacing: 10) {
            AlertSectionBar(sections: shownSections, selection: $model.section)
            switch model.section {
            case .details?: card { details }
            case .warnings?: card { warnings }
            case .developer?: card { developer }
            case .notes?: notesField
            case nil: EmptyView()
            }
        }
    }

    /// A section's card, under the row.
    private func card(@ViewBuilder _ content: () -> some View) -> some View {
        content()
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .backdropCard(radius: 14)
    }

    private var details: some View {
        VStack(alignment: .leading, spacing: 5) {
            // What a well-known server is, from the notes inside GuardDog (nothing is looked up online).
            if let host = facts.remoteHostname, let note = ServerNotes.note(for: host) {
                AlertFact("The server", note.about)
                if let denied = note.ifDenied { AlertFact("If denied", denied) }
            }
            AlertFact(alert.addresses.count > 1 ? "Addresses" : "Address", alert.addresses.joined(separator: "\n"), monospaced: true)
            if let host = facts.remoteHostname, DomainName.isInternational(host) { AlertFact("Written as", host, monospaced: true) }
            identityRows(facts.app)
            AlertFact("Process ID", "\(facts.pid)", monospaced: true)
            if let user = facts.userID { AlertFact("User", Self.userName(user)) }
            if let via = facts.via {
                Rectangle().fill(AlertLook.line).frame(height: 1).padding(.vertical, 3)
                AlertFact("Via", via.displayName)
                identityRows(via)
            }
            if let words = searchWords {
                Button("Search the Web for “\(words)”") { WebSearch.search(words) }
                    .buttonStyle(PillButtonStyle(compact: true))
                    .help("Searches with the search engine chosen in Safari’s settings")
                    .padding(.top, 6)
            }
        }
    }

    /// What Search the Web looks for: the server's name, else its address.
    private var searchWords: String? {
        facts.remoteHostname ?? alert.addresses.first
    }

    @ViewBuilder private func identityRows(_ identity: ProcessIdentity) -> some View {
        // What one of macOS's own programs is for, from the notes inside GuardDog (nothing is looked up online).
        if let note = ProcessNotes.note(for: identity) { AlertFact("What it is", note) }
        AlertFact("Path", identity.path.isEmpty ? "Not known" : identity.path, monospaced: true)
        AlertFact("Signed by", identity.signer.verifiedTitle, tint: identity.signer.isTrusted ? Theme.onBackdrop : Theme.onBackdropCaution)
        if let team = identity.teamID { AlertFact("Team", team, monospaced: true) }
        if let signingID = identity.signingID { AlertFact("Identifier", signingID, monospaced: true) }
    }

    static func userName(_ uid: UInt32) -> String {
        guard let entry = getpwuid(uid), let name = entry.pointee.pw_name else { return "\(uid)" }
        return "\(String(cString: name)) (\(uid))"
    }

    private var warnings: some View {
        VStack(alignment: .leading, spacing: 12) {
            ForEach(alert.warnings, id: \.self) { warning in
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    // The coral says a warning is serious; VoiceOver says it in words.
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(warning.isSerious ? Theme.onBackdropAlarm : Theme.onBackdropCaution)
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(warning.title).font(.system(size: 13, weight: .semibold))
                            .accessibilityLabel(warning.isSerious ? "Serious: \(warning.title)" : warning.title)
                        Text(warning.message)
                            .font(.system(size: 12.5))
                            .foregroundStyle(Theme.onBackdropSecondary)
                            .fixedSize(horizontal: false, vertical: true)
                        if case .codeChanged = warning {
                            WrappingRow(spacing: 6) {
                                Button("Deny Any Connection") { model.answerIdentity(.denyAny) }
                                Button("Accept Change") { model.answerIdentity(.acceptChange) }
                                Button("Turn Off Identity Check") { model.answerIdentity(.turnOffCheck) }
                            }
                            .buttonStyle(PillButtonStyle(compact: true))
                            .disabled(!model.isArmed)
                            .padding(.top, 5)
                        }
                    }
                }
                .accessibilityElement(children: .contain)
            }
        }
    }

    /// What the app's developer says about its connections (its Internet Access Policy), as plain text.
    @ViewBuilder private var developer: some View {
        if let policy = model.policy {
            VStack(alignment: .leading, spacing: 5) {
                if let entry = model.policyEntry {
                    AlertFact("Why", entry.purpose.isEmpty ? "The developer doesn’t say." : entry.purpose)
                    if let consequences = entry.denyConsequences {
                        AlertFact("If denied", consequences, tint: Theme.onBackdropCaution)
                    }
                } else {
                    Text("The developer’s policy doesn’t mention this connection.")
                        .font(.system(size: 12))
                        .foregroundStyle(Theme.onBackdropCaution)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if let about = policy.applicationDescription { AlertFact("About the app", about) }
                if let name = policy.developerName { AlertFact("Developer", name) }
                if let website = policy.website {
                    HStack(alignment: .firstTextBaseline, spacing: 10) {
                        Text("Website")
                            .font(.system(size: 12))
                            .foregroundStyle(Theme.onBackdropSecondary)
                            .frame(width: 84, alignment: .trailing)
                        Link(website.host() ?? website.absoluteString, destination: website)
                            .font(.system(size: 12))
                            .foregroundStyle(Theme.onBackdropAccent)
                            .tint(Theme.onBackdropAccent)
                    }
                }
                Text("Written by the app’s developer.")
                    .font(.system(size: 11.5))
                    .foregroundStyle(Theme.onBackdropSecondary)
                    .padding(.top, 2)
            }
        }
    }

    private var notesField: some View {
        let shape = RoundedRectangle(cornerRadius: 10, style: .continuous)
        return TextField("Notes, kept with the rule", text: $model.notes,
                         prompt: Text("Notes, kept with the rule").foregroundColor(AlertLook.prompt), axis: .vertical)
            .lineLimit(2...4)
            .textFieldStyle(.plain)
            .font(.system(size: 13))
            .foregroundStyle(Theme.onBackdrop)
            .padding(.horizontal, 11)
            .padding(.vertical, 8)
            .background {
                shape.fill(AlertLook.well)
                shape.strokeBorder(.white.opacity(0.22))
            }
    }

    // MARK: Footer

    @ViewBuilder private var footer: some View {
        if model.confirmingDenial, let warning = model.denyWarning {
            denialWarning(warning)
        } else {
            answerButtons
        }
    }

    /// Deny and Allow, the same size, saying "Once" while Shift is held and "Forever" while ⌥ is.
    private var answerButtons: some View {
        let keys = model.preferences.confirmsWithReturnAndEscape
        let suffix = model.modifiers.contains(.shift) ? " Once" : (model.modifiers.contains(.option) ? " Forever" : "")
        return VStack(alignment: .leading, spacing: 10) {
            if model.ignoredInput {
                AlertNote(symbol: "hand.raised.fill", tint: Theme.onBackdropCaution,
                          text: "GuardDog ignored a click or key another program made. Settings ▸ Security can allow GUI scripting.")
            }
            if let problem = model.problem {
                AlertNote(symbol: "exclamationmark.triangle.fill", tint: Theme.onBackdropAlarm, text: problem)
            } else if model.waitingElsewhere > 0 {
                AlertNote(symbol: "tray.full.fill", text: "More waiting")
            }
            HStack(spacing: 10) {
                Button("Deny" + suffix) { model.answer(.deny) }
                    .buttonStyle(PawButtonStyle(look: .red, compact: true, wide: true))
                    .keyboardShortcut(keys ? .cancelAction : nil)
                    .help(keys ? "Deny (Esc or ⌘.; with Shift, once; with ⌥, forever)" : "Deny (⌘.)")
                    .accessibilityAction { model.accessibilityAnswer(.deny) }
                Button("Allow" + suffix) { model.answer(.allow) }
                    .buttonStyle(PawButtonStyle(look: .green, compact: true, wide: true))
                    .keyboardShortcut(keys ? .defaultAction : nil)
                    .help(keys ? "Allow (Return; with Shift, once; with ⌥, forever)" : "Allow")
                    .accessibilityAction { model.accessibilityAnswer(.allow) }
            }
        }
        .disabled(!model.isArmed)
    }

    /// Deny was chosen for a connection the developer says the app needs: what stops working, and Deny Anyway.
    private func denialWarning(_ warning: String) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            card {
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(Theme.onBackdropCaution)
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 3) {
                        Text("\(appName)’s developer says denying this connection means:")
                            .font(.system(size: 13, weight: .semibold))
                            .fixedSize(horizontal: false, vertical: true)
                        Text(warning)
                            .font(.system(size: 12.5))
                            .foregroundStyle(Theme.onBackdropSecondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            AlertTick("Don’t warn about \(appName) again", isOn: $model.silencesWarning)
            HStack(spacing: 10) {
                Button("Cancel") { model.confirmingDenial = false }
                    .buttonStyle(PawButtonStyle(look: .frosted, compact: true, wide: true))
                    .keyboardShortcut(.cancelAction)
                Button("Deny Anyway") { model.answer(.deny) }
                    .buttonStyle(PawButtonStyle(look: .red, compact: true, wide: true))
                    .keyboardShortcut(.defaultAction)
                    .accessibilityAction { model.accessibilityAnswer(.deny) }
            }
        }
        .disabled(!model.isArmed)
    }

    private func copy(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }
}

/// A menu item that runs a closure (which the item keeps, as its represented object).
@MainActor
func closureMenuItem(_ title: String, _ handler: @escaping () -> Void) -> NSMenuItem {
    let action = MenuAction(handler)
    let item = NSMenuItem(title: title, action: #selector(MenuAction.run), keyEquivalent: "")
    item.target = action
    item.representedObject = action
    return item
}

@MainActor
final class MenuAction: NSObject {
    private let handler: () -> Void

    init(_ handler: @escaping () -> Void) { self.handler = handler }

    @objc func run() { handler() }
}

/// A dot that slowly pulses: something is waiting. It holds still while Reduce Motion is on.
struct PulsingDot: View {
    let color: Color
    @State private var dim = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Circle()
            .fill(color)
            .frame(width: 9, height: 9)
            .opacity(dim && !reduceMotion ? 0.35 : 1)
            .animation(reduceMotion ? nil : .easeInOut(duration: 0.9).repeatForever(autoreverses: true), value: dim)
            .onAppear { dim = true }
            .accessibilityHidden(true)
    }
}
