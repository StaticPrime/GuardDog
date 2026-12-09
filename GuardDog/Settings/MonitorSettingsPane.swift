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
                    .disabled(app.settings.helper.usesLocationServices)
                }
            } header: {
                Text("Map")
            } footer: {
                Text("The map’s lines start where you are: the country set in System Settings ▸ General ▸ Language & Region, a country you choose here, or a place you choose by Control-clicking the map. Where servers are comes from a database inside GuardDog, so nothing is looked up online. With Location Services, GuardDog Helper asks macOS where this Mac is, rounds it to a tenth of a degree (about a town) and keeps it on this Mac.")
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

    /// What Location Services said, while it's used for the map.
    private var servicesLocationText: String {
        guard app.settings.helper.usesLocationServices else { return "The lines start where macOS says this Mac is, to about a town." }
        switch app.settings.servicesLocation {
        case .waiting:
            return "Waiting for Location Services. GuardDog Helper asks while it’s running."
        case .notAllowed:
            return "GuardDog Helper isn’t allowed to use Location Services. You can allow it in System Settings ▸ Privacy & Security ▸ Location Services."
        case let .located(place):
            let unit = EqualEarth.unit(longitude: place.longitude, latitude: place.latitude)
            let country = app.monitor.geo.map?.country(atUnitX: unit.x, y: unit.y).map { Countries.name($0.code) }
            let latitude = place.latitude, longitude = place.longitude
            let coordinates = String(format: "%.1f°%@, %.1f°%@", abs(latitude), latitude >= 0 ? "N" : "S", abs(longitude), longitude >= 0 ? "E" : "W")
            return "Now: " + (country.map { "\($0) (\(coordinates))" } ?? coordinates)
        }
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
