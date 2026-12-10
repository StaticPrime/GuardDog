import AppKit
import GuardDogKit
import SwiftUI

struct GeneralSettings: View {
    let app: AppModel
    private var setup: FilterSetup { app.setup }
    private var settings: FilterSettingsBindings { FilterSettingsBindings(app: app) }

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
                // Read only: GuardDog Helper always runs, and only uninstalling GuardDog removes it.
                LabeledContent("Status", value: app.helper.status.title)
                if let warning = app.helper.status.warning {
                    Text(warning)
                        .font(.gd(11.5)).foregroundStyle(Theme.warning)
                }
                if app.helper.status.offersLoginItems {
                    HStack {
                        Spacer()
                        Button("Open Login Items Settings") { app.helper.openLoginItemsSettings() }
                    }
                }
            } header: {
                Text("GuardDog Helper")
            } footer: {
                Text(HelperRegistration.explanation)
                    .font(.gd(11.5))
                    .foregroundStyle(.secondary)
            }
            .onAppear { app.helper.refresh() }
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
        // Kept where the update check reads it, and `guarddog settings` too.
        Toggle("Automatic Updates", isOn: Binding(get: { app.settings.automaticUpdates }, set: { app.settings.automaticUpdates = $0 }))
        Text("GuardDog checks for a new version when you log in, once a day, and as GuardDog opens. GuardDog Helper’s panel says when one is available, and once a day GuardDog Helper asks whether to install it. With Automatic Updates on, GuardDog also installs a new version as it opens, then opens again. With it off, a banner at the top of the window says when one is available.")
            .font(.gd(11.5)).foregroundStyle(.secondary)
    }
}
