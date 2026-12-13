import AppKit
import GuardDogKit
import SwiftUI

struct MonitorSettings: View {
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
                Toggle(isOn: $appSettings.helper.usesLocationServices) {
                    Text("Use Location Services")
                    Text(servicesLocationText)
                }
                Picker("Map style", selection: $appSettings.mapStyle) {
                    ForEach(MonitorMapStyle.allCases, id: \.self) { Text($0.title).tag($0) }
                }
            } header: {
                Text("Map")
            }
        }
        .formStyle(.grouped)
        .frame(width: 520)
        // Where this Mac is is checked again, if it wasn't lately.
        .onAppear { app.myPlace.refresh() }
    }

    /// What Location Services said, while it's used for the map.
    private var servicesLocationText: String {
        guard app.settings.helper.usesLocationServices else { return "The lines start where macOS says this Mac is, to about a town." }
        switch app.settings.servicesLocation {
        case .waiting:
            return "Waiting for Location Services. GuardDog Helper asks while it’s running."
        case .notAllowed:
            return "GuardDog Helper isn’t allowed to use Location Services. You can allow it in System Settings ▸ Privacy & Security ▸ Location Services."
        case let .located(place):
            return "Now: " + Self.coordinates(longitude: place.longitude, latitude: place.latitude)
        }
    }

    /// "47.37°N, 8.54°E".
    static func coordinates(longitude: Double, latitude: Double) -> String {
        String(format: "%.2f°%@, %.2f°%@", abs(latitude), latitude >= 0 ? "N" : "S", abs(longitude), longitude >= 0 ? "E" : "W")
    }
}
