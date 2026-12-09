import AppKit
import GuardDogKit
import SwiftUI

/// GuardDog ▸ Settings: General (the network filter, the mode, GuardDog Helper and updates) and Alerts.
final class SettingsWindowController: NSWindowController {
    private static var shared: SettingsWindowController?

    enum Pane: Int, CaseIterable {
        case general
        case alerts

        var title: String {
            switch self {
            case .general: "General"
            case .alerts: "Alerts"
            }
        }

        var symbol: String {
            switch self {
            case .general: "gearshape"
            case .alerts: "exclamationmark.bubble"
            }
        }

        @MainActor func view(_ app: AppModel) -> AnyView {
            switch self {
            case .general: AnyView(GeneralSettings(app: app).settingsPane())
            case .alerts: AnyView(AlertSettings(app: app).settingsPane())
            }
        }
    }

    private let tabs = NSTabViewController()

    static func show(_ app: AppModel, pane: Pane? = nil) {
        let controller = shared ?? SettingsWindowController(app: app)
        shared = controller
        if let pane { controller.tabs.selectedTabViewItemIndex = pane.rawValue }
        if controller.window?.isVisible != true { controller.window?.center() }
        controller.showWindow(nil)
        controller.window?.makeKeyAndOrderFront(nil)
    }

    private init(app: AppModel) {
        tabs.tabStyle = .toolbar
        for pane in Pane.allCases {
            let host = NSHostingController(rootView: pane.view(app))
            host.sizingOptions = .preferredContentSize
            host.title = pane.title
            let item = NSTabViewItem(viewController: host)
            item.label = pane.title
            item.image = NSImage(systemSymbolName: pane.symbol, accessibilityDescription: pane.title)
            tabs.addTabViewItem(item)
        }
        let window = NSWindow(contentViewController: tabs)
        window.styleMask = [.titled, .closable]
        window.toolbarStyle = .preference
        window.identifier = NSUserInterfaceItemIdentifier("GuardDogSettings")
        window.isReleasedWhenClosed = false
        window.isRestorable = false
        super.init(window: window)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }
}

extension View {
    /// A settings pane: as tall as its content, up to what fits on the screen, scrolling beyond that.
    func settingsPane() -> some View {
        let screen = NSScreen.main?.visibleFrame.height ?? 800
        return self.frame(maxHeight: max(360, screen - 160))
    }
}

/// Bindings to the filter's settings: reading the settings as GuardDog last heard them, and asking the filter to change
/// them (an alert says so if it couldn't).
@MainActor
private struct FilterSettingsBindings {
    let app: AppModel

    subscript<Value>(_ keyPath: WritableKeyPath<FilterSettings, Value>) -> Binding<Value> {
        Binding(get: { app.state.settings[keyPath: keyPath] }, set: { value in
            let app = app
            app.actions.run("The setting couldn’t be changed.") {
                try await app.state.change { $0[keyPath: keyPath] = value }
            }
        })
    }
}

private struct GeneralSettings: View {
    let app: AppModel
    private var setup: FilterSetup { app.setup }
    private var settings: FilterSettingsBindings { FilterSettingsBindings(app: app) }
    /// Kept where the update check reads it: GuardDog's own settings, or the sample data's in sample runs.
    @AppStorage(UpdateController.automaticUpdatesKey, store: UpdateController.shared.defaults) private var automaticUpdates = true

    var body: some View {
        Form {
            Section {
                LabeledContent("Status") {
                    FilterStatusBadge(setup: setup, state: app.state)
                }
                if case let .running(status) = setup.state {
                    LabeledContent("Version", value: status.build.isEmpty ? status.version : "\(status.version) (\(status.build))")
                    LabeledContent("Running since", value: status.startedAt.formatted(date: .abbreviated, time: .shortened))
                    LabeledContent("Connections seen", value: status.connectionsSeen.formatted())
                    LabeledContent("Connections denied", value: status.connectionsDenied.formatted())
                    if case let .failing(reason) = status.identity {
                        Text("The filter can’t tell which apps make connections: \(reason)")
                            .font(.gd(11.5)).foregroundStyle(Theme.danger)
                    }
                }
                HStack {
                    Button("Open System Settings") { setup.openSystemSettings() }
                    Spacer()
                    Button("Reinstall Filter…") { confirmReinstall() }
                        .disabled(setup.state == .checking || setup.state == .installing || setup.state == .notInApplications)
                }
            } header: {
                Text("Network Filter")
            } footer: {
                Text("GuardDog decides about connections through a network filter that macOS runs apart from the app, even while GuardDog is closed. You can turn it off in System Settings, under General ▸ Login Items & Extensions ▸ Network Extensions.")
                    .font(.gd(11.5))
                    .foregroundStyle(.secondary)
            }
            Section {
                Picker("Mode", selection: settings[\.mode]) {
                    ForEach(FilterMode.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                Text(app.state.settings.mode.explanation)
                    .font(.gd(11.5)).foregroundStyle(.secondary)
                Toggle("Rules apply", isOn: Binding(get: { app.state.settings.filterSwitch.isOn(at: Date()) }, set: { on in
                    settings[\.filterSwitch].wrappedValue = on ? .on : .off
                }))
                if case let .offUntil(end) = app.state.settings.filterSwitch, end > Date() {
                    Text("The rules are off until \(end.formatted(date: .omitted, time: .shortened)).")
                        .font(.gd(11.5)).foregroundStyle(Theme.danger)
                }
                Picker("When no one can answer", selection: settings[\.fallback]) {
                    ForEach(FallbackAction.allCases, id: \.self) { Text($0.title).tag($0) }
                }
            } header: {
                Text("Connections No Rule Covers")
            } footer: {
                Text("“When no one can answer” decides a connection GuardDog would ask about while no one is logged in, while neither GuardDog nor GuardDog Helper is open, or when it belongs to another person’s session. Either way, the rule made for it is listed under To Review.")
                    .font(.gd(11.5))
                    .foregroundStyle(.secondary)
            }
            .disabled(!app.state.isLoaded)
            Section {
                Toggle("Open GuardDog Helper at login", isOn: Binding(get: { app.settings.helperAtLogin }, set: { app.setHelperAtLogin($0) }))
                LabeledContent("Status", value: app.helper.status.title)
                if app.helper.status == .needsApproval {
                    Button("Open Login Items Settings") { app.helper.openLoginItemsSettings() }
                }
            } header: {
                Text("GuardDog Helper")
            } footer: {
                Text("GuardDog Helper puts GuardDog’s shield in the menu bar and shows connection alerts, even while GuardDog is closed. It’s the only part of GuardDog that opens by itself at login. Without it, alerts appear only while GuardDog is open.")
                    .font(.gd(11.5))
                    .foregroundStyle(.secondary)
            }
            Section {
                updates
            } header: {
                Text("Updates")
            } footer: {
                Text(AboutView.version)
                    .font(.gd(11.5))
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .formStyle(.grouped)
        .frame(width: 520)
    }

    private func confirmReinstall() {
        let alert = NSAlert()
        alert.messageText = "Reinstall GuardDog’s network filter?"
        alert.informativeText = "GuardDog takes its network filter out and puts it back. macOS may ask you to allow it again."
        alert.addButton(withTitle: "Reinstall")
        alert.addButton(withTitle: "Cancel")
        if alert.runModal() == .alertFirstButtonReturn { setup.reinstall() }
    }

    /// Automatic Updates, or what keeps this copy up to date instead.
    @ViewBuilder private var updates: some View {
        switch UpdateController.shared.capability {
        case .appStore:
            Text("The App Store keeps GuardDog up to date. When it has a new version, a banner at the top of the window says so.")
                .font(.gd(11.5)).foregroundStyle(.secondary)
        case let .none(reason):
            automaticToggle
            Text(reason).font(.gd(11.5)).foregroundStyle(.secondary)
        case .updatesItself:
            automaticToggle
        }
    }

    @ViewBuilder private var automaticToggle: some View {
        Toggle("Automatic Updates", isOn: $automaticUpdates)
        Text("When GuardDog opens, it checks for a new version. With Automatic Updates on, it downloads the new version and installs it, then opens again. With it off, a banner at the top of the window says when a new version is available.")
            .font(.gd(11.5)).foregroundStyle(.secondary)
    }
}

private struct AlertSettings: View {
    let app: AppModel
    private var settings: FilterSettingsBindings { FilterSettingsBindings(app: app) }
    private static let delays: [TimeInterval] = [30, 60, 120, 300, 600]

    var body: some View {
        Form {
            Section {
                Picker("Answers last", selection: settings[\.defaultLifetime]) {
                    ForEach(AlertLifetime.allCases, id: \.self) { Text($0.title(appName: "the App")).tag($0) }
                }
                Picker("Rules cover", selection: settings[\.defaultRemote]) {
                    ForEach(AlertRemoteDefault.allCases, id: \.self) { Text($0.title).tag($0) }
                }
            } header: {
                Text("What an Alert Offers First")
            } footer: {
                Text(verbatim: "An alert starts with these chosen; you can change them in the alert before you answer. “The domain” covers example.com and every name under it, such as www.example.com.")
                    .font(.gd(11.5))
                    .foregroundStyle(.secondary)
            }
            Section {
                Toggle("Answer by itself", isOn: Binding(get: { app.state.settings.autoAnswer != nil }, set: { on in
                    settings[\.autoAnswer].wrappedValue = on ? AutoAnswer(after: 60, action: .deny) : nil
                }))
                if let auto = app.state.settings.autoAnswer {
                    Picker("After", selection: Binding(get: { auto.after }, set: { after in
                        settings[\.autoAnswer].wrappedValue = AutoAnswer(after: after, action: auto.action)
                    })) {
                        ForEach(Self.delays, id: \.self) { delay in
                            Text(Duration.seconds(delay).formatted(.units(allowed: [.minutes, .seconds], width: .wide))).tag(delay)
                        }
                    }
                    Picker("With", selection: Binding(get: { auto.action }, set: { action in
                        settings[\.autoAnswer].wrappedValue = AutoAnswer(after: auto.after, action: action)
                    })) {
                        Text("Allow").tag(RuleAction.allow)
                        Text("Deny").tag(RuleAction.deny)
                    }
                }
            } header: {
                Text("When No One Answers")
            } footer: {
                Text("An alert no one answers in time is answered for you, and the rule made for it is listed under To Review, for you to look over.")
                    .font(.gd(11.5))
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .frame(width: 520)
        .disabled(!app.state.isLoaded)
    }
}
