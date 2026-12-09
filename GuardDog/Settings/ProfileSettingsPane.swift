import AppKit
import GuardDogKit
import SwiftUI

/// Settings ▸ Profiles & Networks: the profile that's on, what happens on a network GuardDog hasn't seen, and Wi-Fi names.
struct ProfileSettings: View {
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
