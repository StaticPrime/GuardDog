import AppKit
import GuardDogKit
import SwiftUI

struct MenuBarSettings: View {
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
                Toggle("Show traffic in color", isOn: $settings.helper.iconInColor)
                    .disabled(!app.settings.helper.showsIcon || !app.settings.helper.iconStyle.showsTraffic)
                Toggle("Flash red when a connection is denied", isOn: $settings.helper.flashesOnDeny)
                    .disabled(!app.settings.helper.showsIcon)
            } header: {
                Text("Icon")
            } footer: {
                Text("With the icon hidden, GuardDog Helper still shows connection alerts. The chart shows the last five minutes, the meter and the rates how fast data is coming and going now: sent above, received below. In color, sent is orange and received blue; otherwise the icon takes the menu bar’s own color.")
                    .font(.gd(11.5))
                    .foregroundStyle(.secondary)
            }
            Section {
                Picker("Show traffic rates above the chart", selection: $settings.helper.panelRates) {
                    ForEach(HelperPreferences.PanelRates.allCases, id: \.self) { Text($0.title).tag($0) }
                }
            } header: {
                Text("Panel")
            } footer: {
                Text("Automatic shows the rates while data is coming or going. Pointing at the panel’s chart frames 10 seconds, or 30 with ⌘, 50 with ⌥ and all five minutes with ⌥⌘; click to see that time in the Monitor. The pin in the panel’s header keeps it open in a window of its own; so does dragging it away from the icon. Edit Widgets…, under the panel’s widgets, adds, removes, resizes and arranges them.")
                    .font(.gd(11.5))
                    .foregroundStyle(.secondary)
            }
            Section {
                shortcutRow("Open or close the panel", $settings.helper.panelHotKey)
                shortcutRow("Show the Monitor", $settings.helper.monitorHotKey)
            } header: {
                Text("Keyboard Shortcuts")
            } footer: {
                Text("They work in every app while GuardDog Helper runs; with the icon hidden, the panel opens in a window of its own. Click a box, then press a key with at least two of ⌘, ⌥, ⌃ and ⇧, or a function key. Delete clears a shortcut.")
                    .font(.gd(11.5))
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .frame(width: 520)
        .disabled(!app.settings.helperAtLogin)
    }

    /// A shortcut's name, and the box that records it, centered on each other.
    private func shortcutRow(_ name: String, _ shortcut: Binding<HotKey?>) -> some View {
        HStack {
            Text(name)
            Spacer()
            ShortcutRecorder(shortcut: shortcut, name: name)
                .frame(width: 170, height: 22)
        }
    }
}
