import AppKit
import GuardDogKit
import SwiftUI

/// Settings ▸ Notifications: sounds ("Play Sound" rules, the alert sound, how loud) and notifications ("Show
/// Notification" rules, denied and silently decided connections, profiles and subscriptions). Each person's own, kept
/// where GuardDog Helper reads them.
struct NotificationSettings: View {
    let app: AppModel

    var body: some View {
        @Bindable var settings = app.settings
        Form {
            Section {
                Toggle("Play sounds for “Play Sound” rules", isOn: $settings.helper.playsSoundRules)
                LabeledContent("Volume") {
                    HStack(spacing: 8) {
                        Image(systemName: "speaker.fill").foregroundStyle(Theme.textSecondary).accessibilityHidden(true)
                        Slider(value: $settings.helper.soundVolume, in: 0...1) {
                            Text("Volume")
                        } onEditingChanged: { editing in
                            // Heard once it's let go of, at the volume chosen.
                            if !editing { preview(nil) }
                        }
                        .labelsHidden()
                        .frame(width: 180)
                        Image(systemName: "speaker.wave.3.fill").foregroundStyle(Theme.textSecondary).accessibilityHidden(true)
                    }
                }
                LabeledContent("When an alert appears") {
                    HStack(spacing: 6) {
                        Picker("When an alert appears", selection: $settings.helper.alertSound) {
                            Text("No sound").tag(String?.none)
                            Section("GuardDog") {
                                ForEach(RuleSound.tones.filter { !$0.followsTraffic }) { Text($0.title).tag(String?.some($0.id)) }
                            }
                            Section("macOS") {
                                ForEach(RuleSound.system) { Text($0.title).tag(String?.some($0.id)) }
                            }
                        }
                        .labelsHidden()
                        .fixedSize()
                        .onChange(of: app.settings.helper.alertSound) { _, sound in if let sound { preview(sound) } }
                        Button {
                            preview(app.settings.helper.alertSound)
                        } label: {
                            Image(systemName: "play.circle")
                        }
                        .buttonStyle(.borderless)
                        .disabled(app.settings.helper.alertSound == nil)
                        .help("Play the sound")
                        .accessibilityLabel("Play the alert sound")
                    }
                }
            } header: {
                Text("Sounds")
            } footer: {
                Text("A “Play Sound” rule plays its sound when a connection it covers is allowed or denied: make one with New Rule, choosing Play Sound as the action. Some of GuardDog’s sounds follow the traffic, sounding again faster and higher the more data the connection moves. The panel in the menu bar can turn sounds off too.")
                    .font(.gd(11.5))
                    .foregroundStyle(.secondary)
            }
            Section {
                Toggle("“Show Notification” rules", isOn: $settings.helper.showsRuleNotifications)
                Toggle("Denied connections", isOn: $settings.helper.notifiesDenied)
                Toggle("Connections decided silently", isOn: $settings.helper.notifiesSilent)
                Toggle("Profile switches", isOn: $settings.helper.notifiesProfileSwitch)
                Toggle("Blocklists and groups that couldn’t be updated", isOn: $settings.helper.notifiesUpdateFailures)
                Toggle("Blocklists and groups updated", isOn: $settings.helper.notifiesUpdates)
            } header: {
                Text("Notifications")
            } footer: {
                Text("GuardDog tells you at most once a minute about each app. A “Show Notification” rule tells you about the connections it covers; “Decided silently” are the connections a silent mode allowed or denied without asking, which wait for you under To Review. Profile switches are the ones a network makes as the Mac joins it. The first time, macOS asks whether GuardDog may send notifications.")
                    .font(.gd(11.5))
                    .foregroundStyle(.secondary)
            }
            if !app.settings.helperAtLogin {
                Section {
                    Text("GuardDog Helper is off, so sounds and notifications come only while GuardDog’s window is open. Turn the helper on in General.")
                        .font(.gd(11.5)).foregroundStyle(Theme.warning)
                }
            }
        }
        .formStyle(.grouped)
        .frame(width: 520)
    }

    /// Plays a sound at the volume set: the alert sound chosen, or the standard sound when the volume changes.
    private func preview(_ id: String?) {
        Chimes.shared.preview(RuleSound.named(id), volume: Float(app.settings.helper.soundVolume))
    }
}
