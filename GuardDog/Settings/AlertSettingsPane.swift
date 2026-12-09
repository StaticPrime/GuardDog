import AppKit
import GuardDogKit
import SwiftUI

struct AlertSettings: View {
    let app: AppModel
    private var settings: FilterSettingsBindings { FilterSettingsBindings(app: app) }
    private static let delays: [TimeInterval] = [30, 60, 120, 300, 600]

    var body: some View {
        @Bindable var appSettings = app.settings
        Form {
            Section {
                Picker("Answers last", selection: settings[\.defaultLifetime]) {
                    ForEach(AlertLifetime.allCases, id: \.self) { Text($0.title(appName: "the App")).tag($0) }
                }
                Picker("Rules cover", selection: settings[\.defaultRemote]) {
                    ForEach(AlertRemoteDefault.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                Toggle("Only the connection’s port and protocol", isOn: settings[\.alertPreselectsPort])
                Toggle("Rules go in the profile that’s on", isOn: settings[\.alertPreselectsActiveProfile])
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
            Section {
                Toggle("Return allows and Esc denies", isOn: $appSettings.helper.confirmsWithReturnAndEscape)
                Toggle("Don’t interrupt full-screen apps", isOn: $appSettings.helper.skipsAlertsInFullScreen)
                LabeledContent("Developers’ warnings") {
                    HStack(spacing: 8) {
                        let silenced = app.settings.helper.silencedDenyWarnings.count
                        Text(silenced == 0 ? "All shown" : silenced == 1 ? "Off for 1 app" : "Off for \(silenced) apps")
                            .foregroundStyle(.secondary)
                        Button("Reset") { app.settings.helper.silencedDenyWarnings = [] }
                            .disabled(silenced == 0)
                    }
                }
            } header: {
                Text("Answering")
            } footer: {
                Text("Without Return and Esc, alerts are answered by clicking (⌘. still denies), so a key pressed in another app can’t answer one. While a full-screen app is in front, alerts don’t appear: the fallback in General decides, and the connection is listed under To Review. Some apps carry their developer’s explanation of each connection; denying one they say the app needs asks once more, unless you turned that off for the app.")
                    .font(.gd(11.5))
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .frame(width: 520)
        .disabled(!app.state.isLoaded)
    }
}
