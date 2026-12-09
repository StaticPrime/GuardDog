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
                // A country can be chosen here as well as on the map, which needs a pointer.
                Picker(selection: Binding(get: { Self.choice(for: app.settings.myLocation) }, set: { choose($0) })) {
                    Text("Automatic").tag(Self.automaticChoice)
                    if Self.choice(for: app.settings.myLocation) == Self.placeChoice { Text(locationText).tag(Self.placeChoice) }
                    Divider()
                    ForEach(Self.countries, id: \.self) { Text(Countries.name($0)).tag($0) }
                } label: {
                    Text("My location")
                    if let automaticText { Text(automaticText) }
                }
                .disabled(app.settings.helper.usesLocationServices)
                Picker("Map style", selection: $appSettings.mapStyle) {
                    ForEach(MonitorMapStyle.allCases, id: \.self) { Text($0.title).tag($0) }
                }
            } header: {
                Text("Map")
            } footer: {
                Text("The map’s lines start where you are. Automatic finds this Mac’s public address on the Mac itself, or asks its router for it (with UPnP, NAT-PMP or PCP, on your local network), and never asks a server on the internet. GuardDog’s own databases give the address’s town or city, and only that place is kept. When the address isn’t known, the lines start in the country set in System Settings ▸ General ▸ Language & Region. You can choose a country here instead, or a place by Control-clicking the map. Where servers are comes from the same databases, so no address is looked up online. The map itself comes from Apple Maps, which learns only the part of the world it shows. With Location Services, GuardDog Helper asks macOS where this Mac is, rounds it to a tenth of a degree (about a town) and keeps it on this Mac.")
                    .font(.gd(11.5))
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .frame(width: 520)
        // Where this Mac is is checked again, if it wasn't lately.
        .onAppear { app.myPlace.refresh() }
    }

    /// My location ▸ Automatic: this Mac's public address places it.
    static let automaticChoice = ""
    static let placeChoice = "place"

    /// Every country the map knows the middle of, by name.
    static let countries: [String] = CountryCenters.all.keys.sorted {
        Countries.name($0).localizedStandardCompare(Countries.name($1)) == .orderedAscending
    }

    /// The picker's choice for a location: Automatic, a country chosen here (its middle), or a place chosen on the map.
    static func choice(for place: [Double]?) -> String {
        guard let place, place.count == 2 else { return automaticChoice }
        return countries.first { middle(of: $0) == place } ?? placeChoice
    }

    private func choose(_ choice: String) {
        switch choice {
        case Self.automaticChoice: app.settings.myLocation = nil
        case Self.placeChoice: break
        default: app.settings.myLocation = Self.middle(of: choice)
        }
    }

    /// Where a country's lines start, as [longitude, latitude], rounded the way a place chosen on the map is.
    static func middle(of country: String) -> [Double]? {
        CountryCenters.center(country).map { [($0.longitude * 100).rounded() / 100, ($0.latitude * 100).rounded() / 100] }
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

    /// Where Automatic puts this Mac, or why it can't, while Automatic is what places it.
    private var automaticText: String? {
        switch app.settings.mapHome?.source {
        case .publicAddress?, .region?, nil: Self.automaticText(app.settings.publicPlace)
        case .locationServices?, .chosen?: nil
        }
    }

    /// "Zurich, Switzerland, from this Mac’s public address.", or why the address doesn't place this Mac, and where the
    /// lines start instead.
    static func automaticText(_ standing: MyPlace.Standing, region: String? = Locale.current.region?.identifier) -> String {
        let country = region.flatMap { CountryCenters.center($0) == nil ? nil : Countries.name($0) }
        let instead = country.map { "The lines start from your region’s country, \($0)." }
            ?? "Choose a country here, or a place on the map, for the lines to start from."
        switch standing {
        case let .found(place):
            return place.title + ", from this Mac’s public address" + (place.isCountryOnly ? " (the town isn’t known)." : ".")
        case .notLooked:
            return instead
        case .looking:
            return "Looking for this Mac’s public address. "
                + (country.map { "Until it’s found, the lines start from your region’s country, \($0)." } ?? instead)
        case .unknown(.offline):
            return "Not known while this Mac is offline. " + instead
        case .unknown(.noAnswer):
            return "Not known: this Mac has no public address of its own, and its router doesn’t give its address (routers can, with UPnP or NAT-PMP turned on). " + instead
        case .unknown(.behindAnother):
            return "Not known: this Mac’s router is behind another router, or shares its provider’s address. " + instead
        case .unknown(.notInDatabase):
            return "Not known: GuardDog’s location database doesn’t place this Mac’s public address. " + instead
        }
    }

    private var locationText: String {
        if let place = app.settings.myLocation, place.count == 2 {
            return Self.coordinates(longitude: place[0], latitude: place[1]) + " (chosen on the map)"
        }
        if let region = Locale.current.region?.identifier { return Countries.name(region) + " (your region)" }
        return "Not set"
    }

    /// "47.37°N, 8.54°E".
    static func coordinates(longitude: Double, latitude: Double) -> String {
        String(format: "%.2f°%@, %.2f°%@", abs(latitude), latitude >= 0 ? "N" : "S", abs(longitude), longitude >= 0 ? "E" : "W")
    }
}
