import AppKit
import GuardDogKit
import MapKit
import SwiftUI

/// Where the connections go, on Apple Maps: a marker for each town or part of a town the listed connections reached
/// (or each country, for addresses known only by their country), sized by its traffic, and a line to it from this Mac —
/// green while active, blue-grey when idle, red when everything there was denied. With something chosen in the list or
/// the panel, only its places. Clicking a place lists only its connections; ⌘- or ⇧-clicking adds places; clicking it
/// again, or the empty map, lists them all. Where addresses are is worked out on this Mac; Apple Maps is asked only for
/// the map of the area shown.
///
/// The Map layout's: with a legend, notes for the history and the search, and a card for the place chosen.
struct WorldMapView: View {
    let monitor: MonitorModel
    let settings: AppSettings

    @State private var map = PlacesMapController()
    /// The map's size and the legend's and notes', so the place card goes beside them where there's room, else under them.
    @State private var size = CGSize.zero
    @State private var notesSize = CGSize.zero

    /// The map's own points, for where the notes and the card lie over it.
    private nonisolated static let space = "GuardDog map"

    var body: some View {
        // Every place the list would show, for the card and the legend; the map itself shows what's chosen in the list.
        let all = MapPlace.places(of: monitor.mapHosts, rates: monitor.rates)
        let places = monitor.selections.isEmpty ? all : MapPlace.places(of: monitor.mapHosts(inAny: monitor.selections), rates: monitor.rates)
        let home = GeoLookup.home(chosen: settings.mapLocation).map { CLLocationCoordinate2D(latitude: $0.latitude, longitude: $0.longitude) }
        let chosen = chosenPlace(all)
        let beside = size.width - notesSize.width - 30 >= MapPlaceCard.width
        PlacesMapView(controller: map,
                      content: PlacesMapController.Content(places: places, home: home, chosen: monitor.mapPlaces,
                                                           style: settings.mapStyle, summary: summary(places)),
                      actions: actions)
            .onGeometryChange(for: CGSize.self) { $0.size } action: { size = $0 }
            .onContinuousHover { phase in
                switch phase {
                case let .active(point):
                    map.hover.point = point
                    let hit = map.hit(atViewPoint: point)
                    if hit != map.hover.hit { map.hover.hit = hit }
                case .ended:
                    map.hover.hit = nil
                }
            }
            .overlay(alignment: .topLeading) {
                MapHoverLabel(hover: map.hover, places: Dictionary(places.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first }),
                              home: homeText)
            }
            // Clear of MapKit's own: its scale at the top left, its zoom control and compass at the bottom right, and its
            // logo and Legal link at the bottom left.
            .overlay(alignment: .topLeading) {
                notes(places, card: beside ? nil : chosen)
                    .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(Self.space)) } action: { map.notesFrame = $0 }
            }
            .overlay(alignment: .topTrailing) {
                // Above Show All and MapKit's zoom control.
                if beside, let chosen {
                    card(chosen, maxHeight: size.height - 150)
                        .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(Self.space)) } action: { map.cardFrame = $0 }
                        .onDisappear { map.cardFrame = .zero }
                        .padding(10)
                }
            }
            .overlay(alignment: .bottomTrailing) {
                ShowAllButton { map.showAll() }.padding(.trailing, 10).padding(.bottom, 90)
            }
            .background(Theme.canvas)
            .coordinateSpace(.named(Self.space))
    }

    private var actions: PlacesMapController.Actions {
        let monitor = monitor, settings = settings
        return PlacesMapController.Actions(
            choose: { key, extending in monitor.clickMapPlace(key, extending: extending) },
            setLocation: { coordinate in WorldMapView.setLocation(coordinate, in: settings) },
            useRegion: settings.myLocation != nil || settings.helper.usesLocationServices ? { settings.myLocation = nil } : nil,
            setStyle: { settings.mapStyle = $0 })
    }

    /// Set My Location Here: kept to a hundredth of a degree (about a kilometre), as longitude and latitude.
    static func setLocation(_ coordinate: CLLocationCoordinate2D, in settings: AppSettings) {
        settings.myLocation = [(coordinate.longitude * 100).rounded() / 100, (coordinate.latitude * 100).rounded() / 100]
    }

    /// Where this Mac's place comes from, for the pointer's label.
    private var homeText: String {
        if settings.helper.usesLocationServices, case .located = settings.servicesLocation { return "Where Location Services says this Mac is" }
        if settings.myLocation != nil { return "The place you chose" }
        if let place = settings.publicPlace.place { return "In \(place.title) (from its public address)" }
        return Locale.current.region.map { "Your region’s country, \(Countries.name($0.identifier))" } ?? "Your region’s country"
    }

    // MARK: What's laid over the map

    /// The legend, then what narrows the map: the history, From Now, the search and the filter bar; and under them the
    /// place card, where the map's too narrow for it beside them.
    private func notes(_ places: [MapPlace], card place: MapPlace?) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            VStack(alignment: .leading, spacing: 6) {
                MapLegend(monitor: monitor, places: places)
                narrowing
            }
            .onGeometryChange(for: CGSize.self) { $0.size } action: { notesSize = $0 }
            if let place {
                // Above MapKit's logo and Legal link.
                card(place, maxHeight: size.height - notesSize.height - (map.hover.showsScale ? 46 : 10) - 52)
            }
        }
        .padding(.horizontal, 10)
        .modifier(UnderScale(hover: map.hover))
    }

    /// What narrows the map: the history, From Now, the search and the filter bar.
    @ViewBuilder private var narrowing: some View {
        if monitor.showsHistory {
            MapNote(symbol: "clock.arrow.circlepath", text: "Showing \(MonitorChartPanel.describe(monitor.timeRange))",
                    help: "The map shows the history of that time", button: "Jump to Now",
                    buttonHelp: "Show what’s happening now") { monitor.showNow() }
        }
        if let since = monitor.fromNow {
            MapNote(symbol: "stopwatch", text: "Since \(since.formatted(date: .omitted, time: .standard))",
                    help: "From Now: only what happened since then is shown", clearHelp: "Show All") { monitor.showAll() }
        }
        if monitor.narrowsMap {
            MapNote(symbol: "line.3.horizontal.decrease.circle", text: narrowingText,
                    help: "The search and the filters narrow what the map shows", clearHelp: "Clear the Search and Filters") {
                monitor.clearMapNarrowing()
            }
        }
    }

    /// "Matching “example” · Incoming · Denied".
    private var narrowingText: String {
        var parts: [String] = []
        if !monitor.search.isEmpty { parts.append("Matching “\(monitor.search)”") }
        switch monitor.direction {
        case .incoming?: parts.append("Incoming")
        case .outgoing?: parts.append("Outgoing")
        default: break
        }
        if monitor.verdict != .all { parts.append(monitor.verdict.title) }
        if !monitor.showsOtherUsers { parts.append("Only mine") }
        if !monitor.showsNetworkExtensions { parts.append("No extensions") }
        return parts.joined(separator: " · ")
    }

    /// The one place chosen, for its card.
    private func chosenPlace(_ all: [MapPlace]) -> MapPlace? {
        guard monitor.mapPlaces.count == 1, let key = monitor.mapPlaces.first else { return nil }
        return all.first { $0.id == key }
    }

    private func card(_ place: MapPlace, maxHeight: CGFloat) -> some View {
        MapPlaceCard(place: place, hosts: MapPlaceCard.hosts(at: place.id, in: monitor), monitor: monitor, maxHeight: max(maxHeight, 120))
    }

    // MARK: VoiceOver

    /// How many places, how many are active, idle and denied (as the colors show), which were denied, and the busiest.
    /// (Each place is a button of the map's: PlacesMapController.accessibilityElements.)
    private func summary(_ places: [MapPlace]) -> String {
        guard !places.isEmpty else { return "No places" }
        let denied = places.filter { $0.state == .denied }.map(\.title)
        let active = places.count { $0.state == .active }
        let idle = places.count - active - denied.count
        var parts = [places.count == 1 ? "1 place" : "\(places.count) places", "\(active) active", "\(idle) idle"]
        parts.append(denied.isEmpty ? "none denied" : "\(denied.count) denied: " + denied.prefix(5).joined(separator: "; "))
        var summary = parts.joined(separator: ", ") + ". The most traffic with " + places.prefix(5).map(\.title).joined(separator: "; ")
        if !monitor.mapPlaces.isEmpty {
            let chosen = places.filter { monitor.mapPlaces.contains($0.id) }.map(\.title)
            summary += ". Only the connections to " + (chosen.isEmpty ? "the places chosen" : chosen.joined(separator: "; ")) + " are listed"
        }
        return summary
    }
}

/// Active, Idle and Denied, and how many places there are, or which are chosen, with a way to show every place again.
private struct MapLegend: View {
    let monitor: MonitorModel
    let places: [MapPlace]

    var body: some View {
        HStack(spacing: 10) {
            LegendDot(color: Theme.allowed, title: "Active")
            LegendDot(color: Theme.mapIdle, title: "Idle")
            LegendDot(color: Theme.denied, title: "Denied")
            if places.contains(where: \.isCountryOnly) {
                LegendDot(color: Theme.mapIdle, title: "Country only", hollow: true)
            }
            Rectangle().fill(Theme.divider).frame(width: 1, height: 12)
            if monitor.mapPlaces.isEmpty {
                Text(places.isEmpty ? "No places" : (places.count == 1 ? "1 place" : "\(places.count) places"))
                    .font(.gd(11)).foregroundStyle(Theme.textSecondary).monospacedDigit()
            } else {
                Text(chosenText).font(.gd(11, .medium)).foregroundStyle(Theme.accentText).lineLimit(1)
                Button { monitor.mapPlaces = [] } label: {
                    Image(systemName: "xmark.circle.fill").font(.system(size: 11)).foregroundStyle(Theme.textSecondary)
                }
                .buttonStyle(.plain)
                .help("Show every place’s connections")
                .accessibilityLabel("Show Every Place")
            }
        }
        .padding(.horizontal, 10)
        .frame(height: 26)
        .background(Capsule().fill(Theme.surface.opacity(0.95)))
        .overlay(Capsule().strokeBorder(Theme.divider))
        .shadow(color: .black.opacity(0.12), radius: 3, y: 1)
        .fixedSize()
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Legend")
    }

    /// "Only Frankfurt am Main", or "3 places chosen".
    private var chosenText: String {
        if monitor.mapPlaces.count == 1, let key = monitor.mapPlaces.first {
            let title = places.first { $0.id == key }?.shortTitle
                ?? monitor.mapHosts.lazy.compactMap(\.mapLocation).first { $0.key == key }.map { $0.place?.city ?? $0.title }
            return "Only " + (title ?? "1 place")
        }
        return "\(monitor.mapPlaces.count) places chosen"
    }
}

private struct LegendDot: View {
    let color: Color
    let title: String
    var hollow = false

    var body: some View {
        HStack(spacing: 4) {
            if hollow {
                Circle().strokeBorder(color, lineWidth: 2).frame(width: 9, height: 9)
            } else {
                Circle().fill(color).frame(width: 8, height: 8)
            }
            Text(title).font(.gd(11)).foregroundStyle(Theme.textSecondary)
        }
    }
}

/// A note over the map about what it shows: the history, From Now, or the search and filters, with the way back.
private struct MapNote: View {
    let symbol: String
    let text: String
    let help: String
    /// A button's title, or nil for a ✕ that clears.
    var button: String?
    var buttonHelp: String?
    var clearHelp: String?
    let action: () -> Void

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: symbol).font(.system(size: 11, weight: .semibold)).foregroundStyle(Theme.accentText).accessibilityHidden(true)
            Text(text).font(.gd(11.5, .medium)).foregroundStyle(Theme.textPrimary).lineLimit(1).truncationMode(.middle)
            if let button {
                BarButton(title: button, help: buttonHelp ?? button, action: action).fixedSize()
            } else {
                Button(action: action) {
                    Image(systemName: "xmark.circle.fill").font(.system(size: 11)).foregroundStyle(Theme.textSecondary)
                }
                .buttonStyle(.plain)
                .help(clearHelp ?? "Clear")
                .accessibilityLabel(clearHelp ?? "Clear")
            }
        }
        .padding(.leading, 10)
        .padding(.trailing, button == nil ? 8 : 3)
        .frame(height: 28)
        .frame(maxWidth: 420, alignment: .leading)
        .background(Capsule().fill(Theme.surface.opacity(0.95)))
        .overlay(Capsule().strokeBorder(Theme.divider))
        .shadow(color: .black.opacity(0.12), radius: 3, y: 1)
        .fixedSize(horizontal: false, vertical: true)
        .help(help)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(text)
    }
}

/// Room at the top for MapKit's scale, while it shows.
private struct UnderScale: ViewModifier {
    let hover: MapHoverModel

    func body(content: Content) -> some View {
        content.padding(.top, hover.showsScale ? 46 : 10).animation(.easeOut(duration: 0.2), value: hover.showsScale)
    }
}

/// Fits every place and this Mac in the map again.
private struct ShowAllButton: View {
    let action: () -> Void

    var body: some View {
        BarButton(title: "Show All", symbol: "arrow.up.left.and.arrow.down.right",
                  help: "Show All: every place and this Mac", action: action)
            .fixedSize()
            .padding(2)
            .background(Capsule().fill(Theme.surface.opacity(0.95)))
            .overlay(Capsule().strokeBorder(Theme.divider))
            .shadow(color: .black.opacity(0.12), radius: 3, y: 1)
    }
}

/// The one place chosen: where it is, and the hosts there with their apps, traffic and what was decided. Choosing a host
/// shows it in the inspector.
struct MapPlaceCard: View {
    let place: MapPlace
    let hosts: [HostSummary]
    let monitor: MonitorModel
    /// As tall as it may be: its hosts scroll.
    var maxHeight: CGFloat = 420

    static let width: CGFloat = 288

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top, spacing: 8) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(place.shortTitle).font(.gd(14, .semibold)).foregroundStyle(Theme.textPrimary).lineLimit(2)
                    if let region = place.location.place?.region, !region.isEmpty, region != place.shortTitle {
                        Text(region).font(.gd(11.5)).foregroundStyle(Theme.textSecondary)
                    }
                    if let country = place.location.country, !place.isCountryOnly {
                        Text("\(Countries.flag(country)) \(Countries.name(country))").font(.gd(11.5)).foregroundStyle(Theme.textSecondary)
                    }
                    if place.isCountryOnly {
                        Text("Only the country is known for these addresses.").font(.gd(11)).foregroundStyle(Theme.textTertiary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                Spacer(minLength: 4)
                if place.isCountryOnly, let country = place.location.country {
                    Text(Countries.flag(country)).font(.system(size: 20)).accessibilityHidden(true)
                }
                IconButton(symbol: "xmark", help: "Show Every Place", size: 22, iconSize: 10) { monitor.mapPlaces = [] }
            }
            HStack(spacing: 8) {
                StatusCapsule(title: place.state.word.capitalized, color: place.state.color)
                Text(place.figures).font(.gd(11.5)).foregroundStyle(Theme.textSecondary).monospacedDigit()
                Spacer(minLength: 0)
            }
            Rectangle().fill(Theme.divider).frame(height: 1)
            ScrollView {
                VStack(spacing: 1) {
                    ForEach(hosts) { host in hostRow(host) }
                }
            }
            .frame(maxHeight: max(maxHeight - 150, 60))
            .fixedSize(horizontal: false, vertical: true)
        }
        .padding(12)
        .frame(width: Self.width)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Theme.surface))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Theme.divider))
        .shadow(color: .black.opacity(0.16), radius: 8, y: 2)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("\(place.fullTitle), \(place.figures)")
    }

    /// The hosts at a place, the busiest first.
    static func hosts(at key: String, in monitor: MonitorModel) -> [HostSummary] {
        monitor.mapHosts.filter { $0.mapLocation?.key == key }.sorted { ($0.sent + $0.received, $1.name) > ($1.sent + $1.received, $0.name) }
    }

    /// Choosing a host: the list and the inspector show it alone, and the map its place. Adding (⌘- or ⇧-click), it joins
    /// the rows chosen, or leaves them if it was one.
    static func choose(_ host: HostSummary, in monitor: MonitorModel, adding: Bool = false) {
        let scope = TrafficScope.host(app: host.app, host: host.id)
        if !adding {
            monitor.selection = scope
        } else if let index = monitor.selections.firstIndex(of: scope) {
            monitor.selections.remove(at: index)
        } else {
            monitor.selections.append(scope)
        }
    }

    private func hostRow(_ host: HostSummary) -> some View {
        let scope = TrafficScope.host(app: host.app, host: host.id)
        let chosen = monitor.selections.contains(scope)
        let identity = monitor.identity(host.app)
        let state = RuleState(host.verdicts, needsReview: monitor.needsReview)
        let app = identity?.displayName ?? "Unknown app"
        return Button {
            Self.choose(host, in: monitor, adding: !NSEvent.modifierFlags.isDisjoint(with: [.command, .shift]))
        } label: {
            HStack(spacing: 8) {
                Group {
                    if let identity {
                        Image(nsImage: AppIcons.icon(for: identity)).resizable().interpolation(.high)
                    } else {
                        Image(systemName: "questionmark.app.dashed").resizable()
                    }
                }
                .frame(width: 18, height: 18)
                .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 1) {
                    Text(host.name).font(.gd(12, .medium)).foregroundStyle(chosen ? Theme.onSelection : Theme.textPrimary)
                        .lineLimit(1).truncationMode(.middle)
                    Text(host.direction == .incoming ? "\(app), incoming" : app).font(.gd(10.5))
                        .foregroundStyle(chosen ? Theme.onSelection : Theme.textSecondary).lineLimit(1)
                }
                Spacer(minLength: 4)
                Text(ByteText.string(host.sent + host.received)).font(.gd(11)).foregroundStyle(chosen ? Theme.onSelection : Theme.textSecondary)
                    .monospacedDigit()
                Image(systemName: state.symbol).font(.system(size: 12)).foregroundStyle(Color(nsColor: state.color))
                    .help(state.title)
            }
            .padding(.horizontal, 6)
            .padding(.vertical, 4)
            .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(chosen ? Theme.selection : .clear))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("Show \(host.name) in the inspector. ⌘-click to add it to what’s chosen, or take it out.")
        .accessibilityLabel("\(host.name), \(app), \(ByteText.string(host.sent + host.received)), \(state.title)")
        .accessibilityAddTraits(chosen ? .isSelected : [])
    }
}

extension RuleState {
    /// What the rules did with a host's connections, as far as their tally says (the card on the map has no rules to
    /// look at beyond whether they're to be reviewed).
    init(_ tally: VerdictTally, needsReview: (UUID) -> Bool) {
        if tally.waiting > 0 {
            self = .waiting
        } else if tally.allowed == 0, tally.denied == 0 {
            self = .none
        } else if tally.allowed > 0, tally.denied > 0 {
            self = .partial
        } else if tally.ruleIDs.contains(where: needsReview) {
            self = .toReview(allowed: tally.allowed > 0)
        } else {
            self = tally.denied > 0 ? .denied : .allowed
        }
    }
}

/// What the pointer is over, beside it: a place with its hosts and traffic, a bubble of places, or this Mac.
private struct MapHoverLabel: View {
    let hover: MapHoverModel
    let places: [String: MapPlace]
    let home: String

    var body: some View {
        GeometryReader { geometry in
            if let hit = hover.hit, let lines = lines(hit) {
                let point = hover.point
                let left = point.x > geometry.size.width * 0.62
                let above = point.y > geometry.size.height * 0.62
                VStack(alignment: .leading, spacing: 2) {
                    Text(lines.title).font(.gd(12, .semibold)).foregroundStyle(Theme.textPrimary)
                    ForEach(Array(lines.details.enumerated()), id: \.offset) { _, line in
                        Text(line).font(.gd(11)).foregroundStyle(Theme.textSecondary).monospacedDigit()
                    }
                }
                .padding(.horizontal, 9)
                .padding(.vertical, 6)
                .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(Theme.surface.opacity(0.97)))
                .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous).strokeBorder(Theme.divider))
                .shadow(color: .black.opacity(0.14), radius: 4, y: 1)
                .fixedSize()
                .frame(width: left ? max(point.x - 12, 0) : nil, height: above ? max(point.y - 10, 0) : nil,
                       alignment: left ? (above ? .bottomTrailing : .topTrailing) : (above ? .bottomLeading : .topLeading))
                .offset(x: left ? 0 : point.x + 14, y: above ? 0 : point.y + 18)
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private func lines(_ hit: MapHit) -> (title: String, details: [String])? {
        switch hit {
        case let .place(key):
            guard let place = places[key] else { return nil }
            let flag = place.location.country.map { Countries.flag($0) + " " } ?? ""
            var details = [place.figures + " · " + place.state.word.capitalized]
            if place.isCountryOnly { details.append("Only the country is known") }
            details += place.busiest
            if place.hosts > place.busiest.count { details.append("and \(place.hosts - place.busiest.count) more") }
            return (flag + place.fullTitle, details)
        case let .cluster(keys):
            let members = keys.compactMap { places[$0] }.sorted { $0.bytes > $1.bytes }
            guard !members.isEmpty else { return nil }
            let bytes = members.reduce(UInt64(0)) { $0 + $1.bytes }
            var details = [ByteText.string(bytes)] + members.prefix(3).map(\.title)
            if members.count > 3 { details.append("and \(members.count - 3) more") }
            details.append("Click to zoom in")
            return ("\(members.count) places", details)
        case .home:
            return ("This Mac", [home, "Right-click the map to set it"])
        }
    }
}
