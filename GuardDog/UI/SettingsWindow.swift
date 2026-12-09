import AppKit
import GuardDogKit
import SwiftUI

/// GuardDog ▸ Settings: General (the network filter, the mode, GuardDog Helper and updates), Alerts, Monitor (the list,
/// the history and the map), Profiles & Networks, DNS, Menu Bar (GuardDog Helper's icon and notifications), and
/// Security (the administrator lock, server names, other users and the command line).
final class SettingsWindowController: NSWindowController {
    private static var shared: SettingsWindowController?

    enum Pane: Int, CaseIterable {
        case general
        case alerts
        case monitor
        case profiles
        case dns
        case menuBar
        case security

        var title: String {
            switch self {
            case .general: "General"
            case .alerts: "Alerts"
            case .monitor: "Monitor"
            case .profiles: "Profiles & Networks"
            case .dns: "DNS"
            case .menuBar: "Menu Bar"
            case .security: "Security"
            }
        }

        var symbol: String {
            switch self {
            case .general: "gearshape"
            case .alerts: "exclamationmark.bubble"
            case .monitor: "chart.xyaxis.line"
            case .profiles: SidebarSymbols.profiles
            case .dns: SidebarSymbols.dns
            case .menuBar: "menubar.rectangle"
            case .security: "lock.shield"
            }
        }

        @MainActor func view(_ app: AppModel) -> AnyView {
            switch self {
            case .general: AnyView(GeneralSettings(app: app).settingsPane())
            case .alerts: AnyView(AlertSettings(app: app).settingsPane())
            case .monitor: AnyView(MonitorSettings(app: app).settingsPane())
            case .profiles: AnyView(ProfileSettings(app: app).settingsPane())
            case .dns: AnyView(DNSSettingsPane(app: app).settingsPane())
            case .menuBar: AnyView(MenuBarSettings(app: app).settingsPane())
            case .security: AnyView(SecuritySettingsPane(app: app).settingsPane())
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
struct FilterSettingsBindings {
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
                .disabled(app.state.activeProfile?.mode != nil)
                if let profile = app.state.activeProfile, let mode = profile.mode {
                    Text("The profile “\(profile.name)” is on, and sets the mode to \(mode.title) while it is. \(mode.explanation)")
                        .font(.gd(11.5)).foregroundStyle(Theme.accentText)
                } else {
                    Text(app.state.settings.mode.explanation)
                        .font(.gd(11.5)).foregroundStyle(.secondary)
                }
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

private struct MonitorSettings: View {
    let app: AppModel
    private var settings: FilterSettingsBindings { FilterSettingsBindings(app: app) }

    var body: some View {
        @Bindable var appSettings = app.settings
        Form {
            Section {
                Toggle("Show connections to the local network", isOn: Binding(get: { app.settings.showsLocalNetwork }, set: { on in
                    app.settings.showsLocalNetwork = on
                    app.monitor.showsLocalNetwork = on
                }))
                Picker("Traffic meters show", selection: $appSettings.meterStyle) {
                    ForEach(MeterStyle.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                Picker("Rates in", selection: $appSettings.rateUnit) {
                    ForEach(RateUnit.allCases, id: \.self) { Text($0.title).tag($0) }
                }
            } header: {
                Text("Connection List")
            } footer: {
                Text("The local network is the devices around you: printers, speakers, other computers. The filter bar can show or hide them too. While the list shows past traffic, the meters show totals.")
                    .font(.gd(11.5))
                    .foregroundStyle(.secondary)
            }
            Section {
                Picker("Keep history for", selection: settings[\.historyRetention]) {
                    ForEach(HistoryRetention.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                .disabled(!app.state.isLoaded)
                HStack {
                    Spacer()
                    Button("Delete History…") { app.actions.clearHistory() }
                        .disabled(!app.setup.state.isRunning)
                }
            } header: {
                Text("History")
            } footer: {
                Text("GuardDog’s network filter keeps its history on this Mac, where only it can read it: every connection for a week, traffic minute by minute for a month, and hour by hour for as long as you choose here. Nothing is sent anywhere.")
                    .font(.gd(11.5))
                    .foregroundStyle(.secondary)
            }
            Section {
                let countries = mapCountries
                if countries.isEmpty {
                    LabeledContent("My location", value: locationText)
                    if app.settings.myLocation != nil {
                        HStack {
                            Spacer()
                            Button("Use My Region’s Country") { app.settings.myLocation = nil }
                        }
                    }
                } else {
                    // A country can be chosen here as well as on the map, which needs a pointer.
                    Picker("My location", selection: Binding(get: { locationChoice(countries) }, set: { choose($0, countries) })) {
                        Text(regionTitle).tag(Self.regionChoice)
                        if locationChoice(countries) == Self.placeChoice { Text(locationText).tag(Self.placeChoice) }
                        Divider()
                        ForEach(countries, id: \.code) { Text(Countries.name($0.code)).tag($0.code) }
                    }
                }
            } header: {
                Text("Map")
            } footer: {
                Text("The map’s lines start where you are: the country set in System Settings ▸ General ▸ Language & Region, a country you choose here, or a place you choose by Control-clicking the map. Where servers are comes from a database inside GuardDog, so nothing is looked up online.")
                    .font(.gd(11.5))
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .frame(width: 520)
    }

    private static let regionChoice = ""
    private static let placeChoice = "place"

    /// The map's countries, by name, each once.
    private var mapCountries: [WorldMap.Country] {
        var seen = Set<String>()
        return (app.monitor.geo.map?.countries ?? [])
            .filter { $0.code.count == 2 && $0.label.count == 2 && seen.insert($0.code).inserted }
            .sorted { Countries.name($0.code).localizedStandardCompare(Countries.name($1.code)) == .orderedAscending }
    }

    private var regionTitle: String {
        Locale.current.region.map { "My region’s country (\(Countries.name($0.identifier)))" } ?? "My region’s country"
    }

    /// The region's country, a country chosen here (its middle), or a place chosen on the map.
    private func locationChoice(_ countries: [WorldMap.Country]) -> String {
        guard let place = app.settings.myLocation, place.count == 2 else { return Self.regionChoice }
        return countries.first { Self.middle(of: $0) == place }?.code ?? Self.placeChoice
    }

    private func choose(_ choice: String, _ countries: [WorldMap.Country]) {
        switch choice {
        case Self.regionChoice: app.settings.myLocation = nil
        case Self.placeChoice: break
        default: app.settings.myLocation = countries.first { $0.code == choice }.map(Self.middle)
        }
    }

    /// Where a country's lines start: where its name goes on the map, as a place chosen on the map is kept.
    private static func middle(of country: WorldMap.Country) -> [Double] {
        country.label.map { ($0 * 100).rounded() / 100 }
    }

    private var locationText: String {
        if let place = app.settings.myLocation, place.count == 2 {
            let longitude = place[0], latitude = place[1]
            let unit = EqualEarth.unit(longitude: longitude, latitude: latitude)
            let country = app.monitor.geo.map?.country(atUnitX: unit.x, y: unit.y).map { Countries.name($0.code) }
            let coordinates = String(format: "%.1f°%@, %.1f°%@", abs(latitude), latitude >= 0 ? "N" : "S", abs(longitude), longitude >= 0 ? "E" : "W")
            return country.map { "\($0) (\(coordinates))" } ?? coordinates
        }
        if let region = Locale.current.region?.identifier { return Countries.name(region) + " (your region)" }
        return "Not set"
    }
}

private struct MenuBarSettings: View {
    let app: AppModel

    var body: some View {
        @Bindable var settings = app.settings
        Form {
            if !app.settings.helperAtLogin {
                Section {
                    Text("GuardDog Helper is off, so GuardDog isn’t in the menu bar. Turn it on in General.")
                        .font(.gd(11.5)).foregroundStyle(Theme.warning)
                }
            }
            Section {
                Toggle("Show GuardDog in the menu bar", isOn: $settings.helper.showsIcon)
                Picker("Icon", selection: $settings.helper.iconStyle) {
                    ForEach(HelperPreferences.IconStyle.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                .disabled(!app.settings.helper.showsIcon)
                Toggle("Flash red when a connection is denied", isOn: $settings.helper.flashesOnDeny)
                    .disabled(!app.settings.helper.showsIcon)
            } header: {
                Text("Icon")
            } footer: {
                Text("With the icon hidden, GuardDog Helper still shows connection alerts. “Shield and Traffic” adds how fast data is coming and going.")
                    .font(.gd(11.5))
                    .foregroundStyle(.secondary)
            }
            Section {
                Toggle("Denied connections", isOn: $settings.helper.notifiesDenied)
                Toggle("Connections decided silently", isOn: $settings.helper.notifiesSilent)
                Toggle("Profile switches", isOn: $settings.helper.notifiesProfileSwitch)
                Toggle("Blocklists and groups that couldn’t be updated", isOn: $settings.helper.notifiesUpdateFailures)
                Toggle("Blocklists and groups updated", isOn: $settings.helper.notifiesUpdates)
            } header: {
                Text("Notifications")
            } footer: {
                Text("GuardDog Helper tells you at most once a minute about each app. “Decided silently” are the connections a silent mode allowed or denied without asking, which wait for you under To Review. Profile switches are the ones a network makes as the Mac joins it. The first time, macOS asks whether GuardDog Helper may send notifications.")
                    .font(.gd(11.5))
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .frame(width: 520)
        .disabled(!app.settings.helperAtLogin)
    }
}

/// Settings ▸ Profiles & Networks: the profile that's on, what happens on a network GuardDog hasn't seen, and Wi-Fi names.
private struct ProfileSettings: View {
    let app: AppModel

    private var state: FilterState { app.state }

    var body: some View {
        @Bindable var settings = app.settings
        Form {
            Section {
                Picker("Profile", selection: Binding(get: { state.settings.activeProfileID }, set: { app.actions.activate($0) })) {
                    Text("None").tag(UUID?.none)
                    if !state.library.profiles.isEmpty { Divider() }
                    ForEach(state.library.profiles) { Text($0.name).tag(UUID?.some($0.id)) }
                }
                HStack {
                    Spacer()
                    Button("Edit Profiles…") { open(.profiles) }
                }
            } header: {
                Text("Profile")
            } footer: {
                Text("A profile is a set of rules for a situation, and can set the mode too. Its rules apply only while it’s on, along with the rules that apply in every profile.")
                    .font(.gd(11.5)).foregroundStyle(.secondary)
            }
            Section {
                LabeledContent("Now on", value: state.library.currentNetwork?.name ?? "A network GuardDog can’t tell apart")
                NetworkChoicePicker(title: "On a network GuardDog hasn’t seen", choice: Binding(get: { NetworkChoice(state.settings.unknownNetwork) }, set: { choice in
                    let state = state
                    app.actions.run("The setting couldn’t be changed.") { try await state.change { $0.unknownNetwork = choice.unknownAction } }
                }), profiles: state.library.profiles, offersAsk: true)
                Toggle("Name networks by their Wi-Fi name", isOn: $settings.helper.showsWiFiNames)
                    .disabled(!app.settings.helperAtLogin)
                HStack {
                    Spacer()
                    Button("Show Networks…") { open(.networks) }
                }
            } header: {
                Text("Networks")
            } footer: {
                Text("GuardDog’s network filter tells networks apart by their router’s hardware address, which needs no permission. A network can turn a profile on, or profiles off, as the Mac joins it. “Ask” shows an alert the first time the Mac joins a network. Wi-Fi names come from GuardDog Helper, which needs Location Services for them: macOS asks the first time.")
                    .font(.gd(11.5)).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .frame(width: 520)
        .disabled(!state.isLoaded)
    }

    private func open(_ item: SidebarItem) {
        app.showMainWindow()
        app.monitor.sidebar = item
    }
}
