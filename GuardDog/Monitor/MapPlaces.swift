import AppKit
import CoreLocation
import GuardDogKit
import SwiftUI

/// One place on the map: the hosts at one location (a town or city, a part of one, or the middle of a country for the
/// hosts known only by their country), with their traffic added up.
struct MapPlace: Identifiable, Equatable {
    let location: MapLocation
    var bytes: UInt64 = 0
    /// How many different host names were reached there.
    var hosts = 0
    var connections = 0
    var openConnections = 0
    var allowed = 0
    var denied = 0
    /// With open connections, or traffic in the last moments.
    var isActive = false
    /// The busiest hosts' names, at most three: for the pointer's label.
    var busiest: [String] = []

    /// What the marker's and the line's color say.
    enum State: Equatable {
        case active, idle, denied

        var word: String {
            switch self {
            case .active: "active"
            case .idle: "idle"
            case .denied: "denied"
            }
        }

        var color: Color {
            switch self {
            case .active: Theme.allowed
            case .idle: Theme.mapIdle
            case .denied: Theme.denied
            }
        }

        var colorNS: NSColor {
            switch self {
            case .active: Theme.allowedNS
            case .idle: Theme.mapIdleNS
            case .denied: Theme.deniedNS
            }
        }
    }

    var id: String { location.key }
    var coordinate: CLLocationCoordinate2D { CLLocationCoordinate2D(latitude: location.latitude, longitude: location.longitude) }
    var isCountryOnly: Bool { location.isCountryOnly }
    /// Everything there was denied.
    var isDeniedOnly: Bool { denied > 0 && allowed == 0 }
    var state: State { isDeniedOnly ? .denied : (isActive ? .active : .idle) }

    /// "Frankfurt am Main, Hesse", or the country's name for a place known only as a country.
    var title: String { location.title }

    /// The name its marker carries: the town or city alone, or the country's name.
    var shortTitle: String { location.place?.city ?? title }

    /// The place with its country: "Frankfurt am Main, Hesse, Germany"; a country alone is just its name.
    var fullTitle: String {
        guard !isCountryOnly, let country = location.country else { return title }
        return "\(title), \(Countries.name(country))"
    }

    /// What VoiceOver says for it: "Frankfurt am Main, Germany, 3 connections, active".
    var spokenTitle: String {
        let count = connections == 1 ? "1 connection" : "\(connections) connections"
        return "\(fullTitle), \(count), \(state.word)" + (isCountryOnly ? ", only the country is known" : "")
    }

    /// "3 hosts · 12.4 MB".
    var figures: String {
        "\(hosts == 1 ? "1 host" : "\(hosts) hosts") · \(ByteText.string(bytes))"
    }

    /// The places of some hosts, the busiest first. A host whose address isn't on the internet, or isn't in the
    /// location database, has no place.
    static func places(of hosts: [HostSummary], rates: [String: (sent: Double, received: Double)]) -> [MapPlace] {
        var places: [String: MapPlace] = [:]
        var names: [String: [String: UInt64]] = [:]
        for host in hosts {
            guard let location = host.mapLocation else { continue }
            var place = places[location.key] ?? MapPlace(location: location)
            let bytes = host.sent + host.received
            place.bytes += bytes
            place.connections += host.totalConnections
            place.openConnections += host.openConnections
            place.allowed += host.verdicts.allowed
            place.denied += host.verdicts.denied
            if host.openConnections > 0 || (rates[host.id].map { $0.sent + $0.received > 0 } ?? false) { place.isActive = true }
            places[location.key] = place
            names[location.key, default: [:]][host.name, default: 0] += bytes
        }
        for (key, traffic) in names {
            places[key]?.hosts = traffic.count
            places[key]?.busiest = traffic.sorted { $0.value != $1.value ? $0.value > $1.value : $0.key < $1.key }.prefix(3).map(\.key)
        }
        return places.values.sorted { $0.bytes != $1.bytes ? $0.bytes > $1.bytes : $0.id < $1.id }
    }

    // MARK: How it's drawn

    /// At most this many lines, to the busiest places: more would only blur into each other.
    static let lineLimit = 150

    /// A marker's dot: 8 points across for the quietest place, up to 22 for the busiest, on a log scale so a place with
    /// a thousandth of the busiest one's traffic still shows. Rounded to half a point, so a marker is drawn again only
    /// when it has visibly changed.
    static func diameter(bytes: UInt64, busiest: UInt64) -> CGFloat {
        let share = busiest > 0 ? log1p(Double(bytes)) / log1p(Double(busiest)) : 0
        return ((8 + 14 * min(max(share, 0), 1)) * 2).rounded() / 2
    }

    /// A line's width: thicker for a bigger share of the traffic, rounded to a quarter of a point.
    static func lineWidth(bytes: UInt64, busiest: UInt64) -> CGFloat {
        let share = busiest > 0 ? Double(bytes) / Double(busiest) : 0
        return ((1.2 + 2.3 * sqrt(min(max(share, 0), 1))) * 4).rounded() / 4
    }
}

/// How the map is drawn (the map's right-click menu and Settings ▸ Monitor choose it).
enum MapStyle: String, CaseIterable {
    /// Apple Maps' standard, colorful look, with the land's relief.
    case standard
    /// The same, quieter, so the lines stand out more.
    case muted
    /// Pictures from above, with the names of places on them.
    case satellite

    var title: String {
        switch self {
        case .standard: "Standard"
        case .muted: "Muted"
        case .satellite: "Satellite"
        }
    }
}

/// What the person points at on the map.
enum MapHit: Equatable {
    case place(String)
    /// Places drawn as one bubble, zoomed out: their keys.
    case cluster([String])
    /// This Mac's place.
    case home
}

extension MonitorModel {
    /// The hosts the map shows that are in a scope (what's chosen in the list or the panel).
    func mapHosts(in scope: TrafficScope) -> [HostSummary] {
        mapHosts.filter(scope.contains)
    }

    /// The hosts the map shows that are in any of the scopes (the rows chosen in the lists); with none, every one.
    func mapHosts(inAny scopes: [TrafficScope]) -> [HostSummary] {
        scopes.isEmpty ? mapHosts : mapHosts.filter { host in scopes.contains { $0.contains(host) } }
    }

    /// The map's click. On a place: only that place's connections are listed, or every place's again when it was the
    /// only one chosen. With ⌘ or ⇧ held, it's added to the places chosen, or taken out. On the empty map (nil), every
    /// place's again.
    func clickMapPlace(_ key: String?, extending: Bool) {
        guard let key else {
            if !extending { mapPlaces = [] }
            return
        }
        if extending {
            if mapPlaces.contains(key) { mapPlaces.remove(key) } else { mapPlaces.insert(key) }
        } else {
            mapPlaces = mapPlaces == [key] ? [] : [key]
        }
    }

    /// Back to now, as the chart's Now does: the live list, on a page short enough for it.
    func showNow() {
        jumpToNow()
        if !page.isLive { page = .fiveMinutes }
    }

    /// Whether the search or the filter bar narrows what the map shows. (Hiding the local network doesn't: it's never
    /// on the map.)
    var narrowsMap: Bool {
        !search.isEmpty || direction != nil || verdict != .all || !showsOtherUsers || !showsNetworkExtensions
    }

    /// Clears the search and what the filter bar narrows (all but the local network, which Settings chooses).
    func clearMapNarrowing() {
        search = ""
        direction = nil
        verdict = .all
        showsOtherUsers = true
        showsNetworkExtensions = true
    }
}

extension Theme {
    /// The map's places that are quiet now: a blue-grey that reads on Apple Maps' muted colors, light and dark.
    static let mapIdle = dynamic(light: 0x6F86A3, dark: 0x9AABC2)
    static let mapIdleNS = dynamicNS(light: 0x6F86A3, dark: 0x9AABC2)
}
