import AppKit
import GuardDogKit
import SwiftUI

/// Where in GuardDog's app something is shown, for the helper to open it there (`guarddog://<destination>`).
enum AppDestination: String, CaseIterable {
    case monitor, rules, review, settings, groups, blocklists, profiles, networks, dns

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

    init(state: FilterState, role: ClientRole, show: @escaping (AppDestination) -> Void) {
        self.state = state
        self.role = role
        model = AlertModel(state: state, show: show)
        follow(self, read: { _ = $0.state.alerts; _ = $0.state.settings }, changed: { $0.update() })
    }

    /// The panel, while there's an alert to show.
    var panel: NSPanel? { controller?.isShowing == true ? controller?.panel : nil }

    func update() {
        let mine = isEnabled ? state.alerts(for: role) : []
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
            isNew = true
        }
        let controller = controller ?? AlertPanelController(model: model)
        self.controller = controller
        controller.show()
        if isNew { controller.announce(first) }
    }
}

/// The alert on show, and the answer being made to it.
@Observable
@MainActor
final class AlertModel {
    enum Section: String, CaseIterable {
        case details = "Details", warnings = "Warnings", notes = "Notes"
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
    @ObservationIgnored private var armTask: Task<Void, Never>?

    init(state: FilterState, show: @escaping (AppDestination) -> Void) {
        self.state = state
        self.show = show
    }

    /// Shows a new alert, with the choices Settings starts from.
    func begin(_ alert: PendingAlert, settings: FilterSettings) {
        self.alert = alert
        remote = alert.defaultRemote(settings.defaultRemote)
        onlyPort = false
        lifetime = settings.defaultLifetime
        inActiveProfile = true
        notes = ""
        section = alert.warnings.isEmpty ? nil : .warnings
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

    /// Allow or Deny, as chosen.
    func answer(_ action: RuleAction) {
        guard let alert, isArmed, !isBusy else { return }
        let profile = inActiveProfile ? state.activeProfile?.id : nil
        submit(AlertAnswer(alertID: alert.id, action: action, remote: remote, onlyPort: onlyPort, lifetime: lifetime, notes: notes,
                           profileID: profile))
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

    /// A letter chose a lifetime or a scope: whether it meant anything.
    func handleKey(_ key: String) -> Bool {
        guard isArmed, let alert else { return false }
        switch key {
        case "1", "f": lifetime = .forever
        case "o": lifetime = .once
        case "q": lifetime = .untilQuit
        case "l": lifetime = .untilLogout
        case "r": lifetime = .untilRestart
        case "a": remote = .any
        case "n":
            if let domain = alert.remoteChoices.first(where: { if case .domain = $0 { true } else { false } }) { remote = domain }
        case "s":
            if let last = alert.remoteChoices.last { remote = last }
        default: return false
        }
        return true
    }
}

/// The floating panel. It can take the keyboard without bringing its app forward, so Return and Esc answer it while
/// another app stays in front.
final class AlertPanelController: NSWindowController {
    let model: AlertModel
    let panel: KeyablePanel
    private(set) var isShowing = false
    private var keyMonitor: Any?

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
        panel.setAccessibilityLabel("Connection Alert")
        // A borderless panel is otherwise just a window to VoiceOver: a dialog is something waiting for an answer.
        panel.setAccessibilitySubrole(.dialog)
        super.init(window: panel)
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

    /// ⌘. to deny; the letters that choose a lifetime or a scope, and ↑ ↓, never while the notes are being written.
    private func startKeys() {
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            let handled = MainActor.assumeIsolated { () -> Bool in
                guard let self, event.window === self.panel else { return false }
                // ⌘. denies, as Esc does, even while the notes are being written.
                if event.modifierFlags.contains(.command), event.charactersIgnoringModifiers == ".", !self.model.isMinimized {
                    self.model.answer(.deny)
                    return true
                }
                guard !(self.panel.firstResponder is NSTextView) else { return false }
                if event.modifierFlags.contains(.command), event.charactersIgnoringModifiers == "m" {
                    self.model.isMinimized.toggle()
                    return true
                }
                guard event.modifierFlags.intersection([.command, .control, .option]).isEmpty else { return false }
                switch event.keyCode {
                case 126: self.model.moveRemote(by: -1); return true
                case 125: self.model.moveRemote(by: 1); return true
                default: break
                }
                if let key = event.charactersIgnoringModifiers?.lowercased(), self.model.handleKey(key) { return true }
                return false
            }
            return handled ? nil : event
        }
    }
}

/// A borderless panel that can become key, for the keyboard.
final class KeyablePanel: NSPanel {
    /// Debug self-tests and snapshots run while the person types in other apps: their keys must not answer the test's
    /// alerts.
    private static let isAutomated: Bool = {
        #if DEBUG
        UserDefaults.standard.bool(forKey: "GDSelfTest") || UserDefaults.standard.string(forKey: "GDSnapshot") != nil
        #else
        false
        #endif
    }()

    override var canBecomeKey: Bool { !Self.isAutomated }
    override var canBecomeMain: Bool { false }
}

// MARK: - The alert

struct AlertPanelView: View {
    @Bindable var model: AlertModel

    var body: some View {
        Group {
            if model.isMinimized {
                MinimizedAlerts(model: model)
            } else if let alert = model.alert {
                AlertContent(model: model, alert: alert)
                    .frame(width: AlertPanelController.width)
            }
        }
        .background(RoundedRectangle(cornerRadius: model.isMinimized ? 22 : 18, style: .continuous).fill(.regularMaterial))
        .overlay(RoundedRectangle(cornerRadius: model.isMinimized ? 22 : 18, style: .continuous).strokeBorder(Theme.divider))
        .clipShape(RoundedRectangle(cornerRadius: model.isMinimized ? 22 : 18, style: .continuous))
        .fixedSize()
    }
}

/// Minimized: a chip that counts the connections waiting, and opens the alert again.
private struct MinimizedAlerts: View {
    let model: AlertModel

    var body: some View {
        Button { model.isMinimized = false } label: {
            HStack(spacing: 8) {
                PulsingDot(color: Theme.waiting)
                Text(model.queue.count == 1 ? "1 connection waiting" : "\(model.queue.count) connections waiting")
                    .font(.gd(12.5, .semibold))
                    .foregroundStyle(Theme.textPrimary)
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
        VStack(alignment: .leading, spacing: 0) {
            header
                .padding(16)
            Divider()
            choices
                .padding(.horizontal, 16)
                .padding(.vertical, 12)
            sections
            Divider()
            footer
                .padding(.horizontal, 16)
                .padding(.vertical, 12)
        }
        .disabled(model.isBusy)
    }

    // MARK: Header

    private var header: some View {
        HStack(alignment: .top, spacing: 14) {
            Image(nsImage: AppIcons.icon(for: facts.app))
                .resizable()
                .frame(width: 64, height: 64)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                TimelineView(.periodic(from: .now, by: 30)) { context in
                    headline(now: context.date)
                }
                if let via = facts.via {
                    Text("via \(via.displayName)").font(.gd(12)).foregroundStyle(Theme.textSecondary)
                }
                Text(detailLine).font(.gd(12)).foregroundStyle(Theme.textSecondary)
            }
            Spacer(minLength: 0)
            IconButton(symbol: "minus", help: "Minimize (⌘M)", size: 24, iconSize: 11) { model.isMinimized = true }
        }
    }

    /// "Safari wants to connect to example.com"; after a few minutes, "wanted to connect … 12 minutes ago".
    private func headline(now: Date) -> some View {
        let waited = now.timeIntervalSince(alert.firstSeen)
        let verb = waited > 180 ? "wanted to connect to" : "wants to connect to"
        let remoteName = facts.remoteHostname.map(DomainName.unicode) ?? facts.remote?.address ?? "an unknown address"
        let ago = waited > 180 ? " · " + RelativeDateTimeFormatter().localizedString(for: alert.firstSeen, relativeTo: now) : ""
        // The app's name opens a menu about it; the sentence wraps as one.
        var app = AttributedString(appName)
        app.link = URL(string: "guarddog-alert:app")
        let appText = Text(app).font(.gd(15, .semibold))
        let remoteText = Text(remoteName).font(.gd(15, .semibold))
        let (who, whom) = facts.direction == .incoming ? (remoteText, appText) : (appText, remoteText)
        return (who + Text(" \(verb) ").font(.gd(15)) + whom + Text(ago).font(.gd(12)).foregroundColor(Theme.textTertiary))
            .foregroundStyle(Theme.textPrimary)
            .tint(Theme.textPrimary)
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
        menu.addItem(.separator())
        let model = model
        menu.addItem(closureMenuItem("Show in GuardDog") { model.show(.monitor) })
        menu.addItem(closureMenuItem("Show Rules") { model.show(.rules) })
        menu.popUp(positioning: nil, at: NSEvent.mouseLocation, in: nil)
    }

    private var detailLine: String {
        var parts = ["on " + ServiceNames.describe(port: facts.servicePort, transport: facts.transport)]
        if alert.connectionCount > 1 { parts.append("\(alert.connectionCount) connections") }
        return parts.joined(separator: " · ")
    }

    // MARK: Choices

    private var choices: some View {
        Grid(alignment: .leading, horizontalSpacing: 10, verticalSpacing: 8) {
            GridRow {
                Text("Connections").font(.gd(12)).foregroundStyle(Theme.textSecondary).gridColumnAlignment(.trailing)
                Picker("Connections", selection: $model.remote) {
                    ForEach(alert.remoteChoices, id: \.self) { choice in
                        Text(Self.title(choice)).tag(choice)
                    }
                }
                .labelsHidden()
                .fixedSize()
            }
            if let port = facts.servicePort, facts.transport != .other {
                GridRow {
                    Color.clear.frame(width: 1, height: 1)
                    Toggle("Only \(facts.transport.title) port \(String(port))", isOn: $model.onlyPort)
                        .font(.gd(12))
                }
            }
            GridRow {
                Text("For").font(.gd(12)).foregroundStyle(Theme.textSecondary)
                Picker("For", selection: $model.lifetime) {
                    ForEach(AlertLifetime.allCases, id: \.self) { lifetime in
                        Text(lifetime.title(appName: appName)).tag(lifetime)
                    }
                }
                .labelsHidden()
                .fixedSize()
            }
            if let profile = model.state.activeProfile, model.lifetime != .once {
                GridRow {
                    Text("Where").font(.gd(12)).foregroundStyle(Theme.textSecondary)
                    Picker("Where", selection: $model.inActiveProfile) {
                        Text("In \(profile.name)").tag(true)
                        Text("In every profile").tag(false)
                    }
                    .labelsHidden()
                    .fixedSize()
                    .help("A rule in a profile applies only while that profile is on")
                }
            }
        }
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

    private var sections: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 4) {
                ForEach(AlertModel.Section.allCases, id: \.self) { section in
                    let count = section == .warnings ? alert.warnings.count : 0
                    if section != .warnings || count > 0 {
                        BarButton(title: count > 0 ? "\(section.rawValue) (\(count))" : section.rawValue, symbol: Self.symbol(section),
                                  help: model.section == section ? "Hide \(section.rawValue)" : "Show \(section.rawValue)",
                                  isOn: model.section == section) {
                            model.section = model.section == section ? nil : section
                        }
                    }
                }
                Spacer()
            }
            .padding(.horizontal, 12)
            .padding(.bottom, model.section == nil ? 10 : 6)
            switch model.section {
            case .details?: details.padding(.horizontal, 16).padding(.bottom, 12)
            case .warnings?: warnings.padding(.horizontal, 16).padding(.bottom, 12)
            case .notes?: notesField.padding(.horizontal, 16).padding(.bottom, 12)
            case nil: EmptyView()
            }
        }
    }

    static func symbol(_ section: AlertModel.Section) -> String {
        switch section {
        case .details: "info.circle"
        case .warnings: "exclamationmark.triangle"
        case .notes: "note.text"
        }
    }

    private var details: some View {
        VStack(alignment: .leading, spacing: 4) {
            PropertyRow(label: alert.addresses.count > 1 ? "Addresses" : "Address", value: alert.addresses.joined(separator: "\n"), monospaced: true)
            if let host = facts.remoteHostname, DomainName.isInternational(host) { PropertyRow(label: "Written as", value: host, monospaced: true) }
            identityRows(facts.app)
            PropertyRow(label: "Process ID", value: "\(facts.pid)", monospaced: true)
            if let user = facts.userID { PropertyRow(label: "User", value: Self.userName(user)) }
            if let via = facts.via {
                Divider().padding(.vertical, 2)
                PropertyRow(label: "Via", value: via.displayName)
                identityRows(via)
            }
        }
    }

    @ViewBuilder private func identityRows(_ identity: ProcessIdentity) -> some View {
        // What one of macOS's own programs is for, from the notes inside GuardDog (nothing is looked up online).
        if let note = ProcessNotes.note(for: identity) { PropertyRow(label: "What it is", value: note) }
        PropertyRow(label: "Path", value: identity.path.isEmpty ? "Not known" : identity.path, monospaced: true)
        PropertyRow(label: "Signed by", value: identity.signer.verifiedTitle, tint: identity.signer.isTrusted ? Theme.textPrimary : Theme.warning)
        if let team = identity.teamID { PropertyRow(label: "Team", value: team, monospaced: true) }
        if let signingID = identity.signingID { PropertyRow(label: "Identifier", value: signingID, monospaced: true) }
    }

    static func userName(_ uid: UInt32) -> String {
        guard let entry = getpwuid(uid), let name = entry.pointee.pw_name else { return "\(uid)" }
        return "\(String(cString: name)) (\(uid))"
    }

    private var warnings: some View {
        VStack(alignment: .leading, spacing: 10) {
            ForEach(alert.warnings, id: \.self) { warning in
                HStack(alignment: .top, spacing: 8) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(warning.isSerious ? Theme.danger : Theme.warning)
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(warning.title).font(.gd(12.5, .semibold))
                            // The icon's red says a warning is serious; VoiceOver says it in words.
                            .accessibilityLabel(warning.isSerious ? "Serious: \(warning.title)" : warning.title)
                        Text(warning.message).font(.gd(12)).foregroundStyle(Theme.textSecondary).fixedSize(horizontal: false, vertical: true)
                        if case .codeChanged = warning {
                            HStack(spacing: 6) {
                                Button("Deny Any Connection") { model.answerIdentity(.denyAny) }
                                Button("Accept Change") { model.answerIdentity(.acceptChange) }
                                Button("Turn Off Identity Check") { model.answerIdentity(.turnOffCheck) }
                            }
                            .controlSize(.small)
                            .disabled(!model.isArmed)
                            .padding(.top, 3)
                        }
                    }
                }
                .accessibilityElement(children: .contain)
            }
        }
    }

    private var notesField: some View {
        TextField("Notes, kept with the rule", text: $model.notes, axis: .vertical)
            .lineLimit(2...4)
            .textFieldStyle(.roundedBorder)
            .font(.gd(12))
    }

    // MARK: Footer

    private var footer: some View {
        HStack(spacing: 8) {
            if let problem = model.problem {
                Text(problem).font(.gd(11.5)).foregroundStyle(Theme.danger).lineLimit(2)
            } else if model.waitingElsewhere > 0 {
                Label("\(model.waitingElsewhere) more waiting", systemImage: "tray.full")
                    .font(.gd(11.5))
                    .foregroundStyle(Theme.textSecondary)
            }
            Spacer()
            Button("Deny") { model.answer(.deny) }
                .keyboardShortcut(.cancelAction)
                .controlSize(.large)
                .help("Deny (Esc or ⌘.)")
            Button("Allow") { model.answer(.allow) }
                .keyboardShortcut(.defaultAction)
                .controlSize(.large)
                .help("Allow (Return)")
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

/// A dot that slowly pulses: something is waiting.
struct PulsingDot: View {
    let color: Color
    @State private var dim = false

    var body: some View {
        Circle()
            .fill(color)
            .frame(width: 9, height: 9)
            .opacity(dim ? 0.35 : 1)
            .animation(.easeInOut(duration: 0.9).repeatForever(autoreverses: true), value: dim)
            .onAppear { dim = true }
            .accessibilityHidden(true)
    }
}
