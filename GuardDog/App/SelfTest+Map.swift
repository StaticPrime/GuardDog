#if DEBUG
import AppKit
import CoreLocation
import GuardDogKit
import MapKit

/// The map, on Apple Maps: the sample's places with their states and lines, a place known only by its country, choosing
/// places and what that lists, the chosen place's card, this Mac's place (Set My Location Here, the region's country,
/// Settings' picker), the map's style, zooming and what VoiceOver finds. A map of made-up places checks what the sample
/// can't: the line limit, updates that keep markers and lines, and the first fit. Everything changed is put back.
extension SelfTest {
    static func checkMap(_ app: AppModel, _ controller: MainWindowController) async {
        let monitor = app.monitor, settings = app.settings
        let layout = settings.monitorLayout, sidebar = monitor.sidebar
        monitor.sidebar = .allConnections
        monitor.selection = nil
        monitor.search = ""
        monitor.mapPlaces = []
        // MapKit draws, and so moves its markers and animates its zooming, only while the map is on screen: in front of
        // other apps' windows, without making GuardDog the active app.
        controller.window?.orderFrontRegardless()
        await showLayout(.map, app, controller)
        if let map = await shownMap(controller) {
            map.stillForTesting = true
            defer { map.stillForTesting = false }
            await checkMapPlaces(monitor, map)
            checkCountryOnlyPlace()
            await checkChoosingPlaces(monitor, map)
            await checkPlaceCard(monitor, map)
            await checkHomePlace(settings, map)
            checkLocationPicker()
            await checkMapStyle(settings, map)
            await checkMapZoom(monitor, map)
            await checkMapVoiceOver(monitor, map)
        } else {
            check("the Map layout shows Apple’s map, with the sample’s places", false)
        }
        await checkMapUpdates()
        monitor.mapPlaces = []
        monitor.selection = nil
        monitor.sidebar = sidebar
        await showLayout(layout, app, controller)
    }

    /// The map on screen in the main window, once it has its places and a size.
    private static func shownMap(_ controller: MainWindowController) async -> PlacesMapController? {
        var found: PlacesMapController?
        _ = await waitFor(8) {
            found = mapContainers(in: controller.window?.contentView).first {
                !$0.isHiddenOrHasHiddenAncestor && $0.controller?.container === $0
            }?.controller
            return found.map { !$0.content.places.isEmpty && $0.mapView.bounds.width > 100 && $0.mapView.bounds.height > 100 } ?? false
        }
        return found
    }

    private static func mapContainers(in view: NSView?) -> [MapContainerView] {
        guard let view else { return [] }
        if let container = view as? MapContainerView { return [container] }
        return view.subviews.flatMap { mapContainers(in: $0) }
    }

    /// A marker that MapKit shows by itself, not in a bubble.
    private static func showsAlone(_ map: PlacesMapController, _ key: String) -> Bool {
        guard let annotation = map.annotation(key), let view = map.mapView.view(for: annotation) as? PlaceMarkerView else { return false }
        return PlacesMapController.isShowing(view) && view.cluster == nil
    }

    /// Centers the map on a place, close enough for its marker to stand alone.
    private static func zoomIn(_ map: PlacesMapController, on place: MapPlace) async -> Bool {
        map.mapView.setRegion(MKCoordinateRegion(center: place.coordinate, latitudinalMeters: 20_000, longitudinalMeters: 20_000), animated: false)
        return await waitFor { showsAlone(map, place.id) }
    }

    // MARK: Places, states and lines

    private static func checkMapPlaces(_ monitor: MonitorModel, _ map: PlacesMapController) async {
        let locations = Set(monitor.mapHosts.compactMap(\.mapLocation?.key))
        check("the map has a marker for each place the sample’s connections reach, and one for this Mac",
              await waitFor { Set(map.content.places.map(\.id)) == locations && locations.allSatisfy { map.annotation($0) != nil } && map.homeCoordinate != nil },
              "\(map.content.places.count) places for \(locations.count) locations")
        // Worked out again from the hosts, at one moment.
        let hosts = monitor.mapHosts, rates = monitor.rates
        let places = MapPlace.places(of: hosts, rates: rates)
        check("…the busiest first", zip(places, places.dropFirst()).allSatisfy { $0.bytes >= $1.bytes })
        let city = { (name: String) in places.first { $0.location.place?.city == name } }
        check("…London and New York, where every connection was denied, red",
              city("London")?.state == .denied && city("New York")?.state == .denied,
              "London \(String(describing: city("London")?.state)), New York \(String(describing: city("New York")?.state))")
        let wrong = places.filter { place in
            let there = hosts.filter { $0.mapLocation?.key == place.id }
            let denied = there.reduce(0) { $0 + $1.verdicts.denied }, allowed = there.reduce(0) { $0 + $1.verdicts.allowed }
            let active = there.contains { $0.openConnections > 0 || (rates[$0.id].map { $0.sent + $0.received > 0 } ?? false) }
            return place.state != (denied > 0 && allowed == 0 ? .denied : (active ? .active : .idle))
        }
        check("…the others active (open connections or traffic now) or idle", wrong.isEmpty && places.contains { $0.state == .active },
              wrong.map(\.title).joined(separator: ", "))
        check("…a line from this Mac to each place, colored as its marker",
              await waitFor { map.lineCount == min(map.content.places.count, MapPlace.lineLimit)
                  && map.content.places.allSatisfy { map.lineLook($0.id)?.state == $0.state && map.annotation($0.id)?.look.state == $0.state } },
              "\(map.lineCount) lines for \(map.content.places.count) places")
        if let busiest = map.content.places.first, let quietest = map.content.places.last {
            check("…the busiest place’s marker the biggest and its line the thickest",
                  (map.annotation(busiest.id)?.look.diameter ?? 0) > (map.annotation(quietest.id)?.look.diameter ?? 0)
                      && (map.lineLook(busiest.id)?.width ?? 0) > (map.lineLook(quietest.id)?.width ?? 0))
        }
        if let denied = map.content.places.first(where: { $0.state == .denied }) {
            let look = map.lineLook(denied.id)
            let color = map.lineRenderer(denied.id)?.strokeColor?.usingColorSpace(.sRGB)
            check("…denied lines red and never thin",
                  (look?.lineWidth ?? 0) >= 2.4 && (color.map { $0.redComponent > 0.5 && $0.greenComponent < 0.4 } ?? true),
                  "\(look?.lineWidth ?? 0), \(String(describing: color))")
        }
        _ = await waitFor { !shownNames(map).isEmpty }
        let named = shownNames(map)
        check("…the busier places in view carry their names, no more than 14",
              !named.isEmpty && named.count <= 14 && map.content.places.allSatisfy { map.annotation($0.id)?.look.name == $0.shortTitle },
              "\(named.count) named")
        if let busiest = map.content.places.first, await zoomIn(map, on: busiest) {
            let marker = map.annotation(busiest.id).flatMap { map.mapView.view(for: $0) as? PlaceMarkerView }
            check("…beside the marker, where there’s room", await waitFor { marker?.shownNameFrame != nil })
        } else {
            check("…the busiest place’s marker stands alone, zoomed in", false)
        }
    }

    private static func checkCountryOnlyPlace() {
        var host = HostSummary(id: "map-test-fr", app: "map-test", name: "fr.example", direction: .outgoing, addresses: ["198.51.100.200"], ports: [443],
                               transports: [.tcp], scope: .internet, viaNames: [], verdicts: VerdictTally(), openConnections: 0, totalConnections: 1,
                               sent: 10, received: 20, firstSeen: Date(), lastActivity: Date())
        host.geo = GeoInfo(country: "FR")
        let place = MapPlace.places(of: [host], rates: [:]).first
        let center = CountryCenters.center("FR")
        check("an address known only by its country is put at the country’s middle",
              place?.isCountryOnly == true && place?.id == "country:FR" && place?.location.latitude == center?.latitude
                  && place?.location.longitude == center?.longitude, place?.id ?? "no place")
        check("…titled with the country, and saying so to VoiceOver",
              place?.fullTitle == Countries.name("FR") && place?.spokenTitle.hasSuffix("only the country is known") == true, place?.spokenTitle ?? "")
    }

    // MARK: Choosing places

    private static func checkChoosingPlaces(_ monitor: MonitorModel, _ map: PlacesMapController) async {
        let all = monitor.mapHosts.count
        guard let first = map.content.places.first, let second = map.content.places.dropFirst().first, await zoomIn(map, on: first) else {
            check("the map’s busiest places stand alone, zoomed in, to be clicked", false)
            return
        }
        let point = map.mapView.convert(first.coordinate, toPointTo: map.mapView)
        check("pointing at a place finds it", map.hit(at: point) == .place(first.id), String(describing: map.hit(at: point)))
        map.click(at: point, extending: false)
        check("clicking a place lists only its connections",
              await waitFor { monitor.mapPlaces == [first.id] && !monitor.hosts.isEmpty && monitor.hosts.allSatisfy { $0.mapLocation?.key == first.id } },
              "\(monitor.mapPlaces), \(monitor.hosts.count) hosts")
        check("…while the map still shows every place", monitor.mapHosts.count == all && map.content.places.count > 1, "\(monitor.mapHosts.count) of \(all)")
        check("…ringed, and the other places faint",
              await waitFor { map.annotation(first.id)?.look.isChosen == true && map.annotation(second.id)?.look.isDimmed == true
                  && map.lineLook(first.id)?.emphasis == .chosen && map.lineLook(second.id)?.emphasis == .dimmed })
        monitor.clickMapPlace(second.id, extending: true)
        check("⌘- or ⇧-clicking another place adds it",
              await waitFor { monitor.mapPlaces == [first.id, second.id] && Set(monitor.hosts.compactMap(\.mapLocation?.key)) == [first.id, second.id] })
        monitor.clickMapPlace(second.id, extending: true)
        check("…and again takes it out", monitor.mapPlaces == [first.id])
        map.click(at: point, extending: false)
        check("clicking the only place chosen again lists every place", await waitFor { monitor.mapPlaces.isEmpty && monitor.hosts.count == all })
        monitor.clickMapPlace(first.id, extending: false)
        // Somewhere with no marker near it.
        let bounds = map.mapView.bounds
        let empty = stride(from: 0.1, through: 0.9, by: 0.1).flatMap { x in stride(from: 0.2, through: 0.8, by: 0.1).map { CGPoint(x: bounds.width * x, y: bounds.height * $0) } }
            .first { map.hit(at: $0) == nil }
        if let empty { map.click(at: empty, extending: false) }
        check("clicking the empty map lists every place again", await waitFor { monitor.mapPlaces.isEmpty })

        // Zoomed out, nearby places are a bubble; clicking it zooms in to them, choosing nothing.
        map.mapView.setVisibleMapRect(.world, animated: false)
        var bubble: (point: CGPoint, keys: [String])?
        _ = await waitFor {
            bubble = map.mapView.annotations.lazy.compactMap { $0 as? MKClusterAnnotation }.compactMap { cluster -> (CGPoint, [String])? in
                guard let view = map.mapView.view(for: cluster), PlacesMapController.isShowing(view) else { return nil }
                let frame = map.placed(view.bounds, in: view), point = CGPoint(x: frame.midX, y: frame.midY)
                return map.mapView.bounds.contains(point) ? (point, cluster.memberAnnotations.compactMap { ($0 as? PlaceAnnotation)?.key }) : nil
            }.first
            return bubble != nil
        }
        if let bubble {
            check("zoomed out, nearby places are gathered into a bubble", bubble.keys.count > 1 && map.hit(at: bubble.point) == .cluster(bubble.keys),
                  String(describing: map.hit(at: bubble.point)))
            let before = map.mapView.visibleMapRect.width
            map.click(at: bubble.point, extending: false)
            check("…clicking it zooms in to its places, choosing none",
                  await waitFor { map.mapView.visibleMapRect.width < before * 0.7 } && monitor.mapPlaces.isEmpty && map.userMoved)
        } else {
            check("zoomed out, nearby places are gathered into a bubble", false)
        }
        map.showAll(animated: false)
    }

    private static func checkPlaceCard(_ monitor: MonitorModel, _ map: PlacesMapController) async {
        guard let place = map.content.places.max(by: { ($0.hosts, $1.id) < ($1.hosts, $0.id) }) else { return }
        monitor.mapPlaces = [place.id]
        let hosts = MapPlaceCard.hosts(at: place.id, in: monitor)
        check("the card of the place chosen lists its hosts, the busiest first",
              Set(hosts.map(\.name)).count == place.hosts && zip(hosts, hosts.dropFirst()).allSatisfy { $0.sent + $0.received >= $1.sent + $1.received },
              "\(hosts.map(\.name)) for \(place.hosts) hosts")
        if let host = hosts.first {
            MapPlaceCard.choose(host, in: monitor)
            check("choosing a host in the card shows it in the list and the inspector", monitor.selection == .host(app: host.app, host: host.id))
            check("…and the map only its place", await waitFor { map.content.places.map(\.id) == [place.id] }, map.content.places.map(\.title).joined(separator: ", "))
            // ⌘- or ⇧-clicking another of its hosts: added to the rows chosen, or taken out.
            if let other = hosts.dropFirst().first {
                let first = TrafficScope.host(app: host.app, host: host.id), second = TrafficScope.host(app: other.app, host: other.id)
                MapPlaceCard.choose(other, in: monitor, adding: true)
                check("⌘-choosing another host in the card adds it to the rows chosen", await waitFor { Set(monitor.selections) == [first, second] },
                      "\(monitor.selections)")
                MapPlaceCard.choose(other, in: monitor, adding: true)
                check("…and ⌘-choosing it again takes it out", await waitFor { monitor.selections == [first] }, "\(monitor.selections)")
            } else {
                check("the sample has a place with two hosts", false)
            }
        }
        monitor.selection = nil
        monitor.mapPlaces = []
        _ = await waitFor { map.content.places.count > 1 }
        await checkMapSelections(monitor, map)
    }

    /// Several rows chosen in the lists: the map shows every place any of them reaches; none chosen, every place.
    private static func checkMapSelections(_ monitor: MonitorModel, _ map: PlacesMapController) async {
        // Two apps that each reach a place the other doesn't, so neither's places alone would do.
        var apps: [String] = [], reached: [String: Set<String>] = [:]
        for host in monitor.mapHosts {
            guard let key = host.mapLocation?.key else { continue }
            if reached[host.app] == nil { apps.append(host.app) }
            reached[host.app, default: []].insert(key)
        }
        let differ = { (a: String, b: String) in !reached[a, default: []].isSubset(of: reached[b, default: []]) }
        guard let pair = apps.lazy.flatMap({ a in apps.lazy.map { (a, $0) } }).first(where: { differ($0.0, $0.1) && differ($0.1, $0.0) }) else {
            check("the sample has two apps with places on the map that differ", false)
            return
        }
        let chosen = [TrafficScope.app(pair.0), .app(pair.1)]
        let expected = Set(monitor.mapHosts.filter { chosen[0].contains($0) || chosen[1].contains($0) }.compactMap { $0.mapLocation?.key })
        monitor.selections = chosen
        let both = await waitFor { Set(map.content.places.map(\.id)) == expected }
        check("with two apps chosen in the list, the map shows exactly the places of both", both && expected.count > 1,
              "\(map.content.places.map(\.title)) for \(expected.count) places")
        monitor.selections = []
        let every = MapPlace.places(of: monitor.mapHosts, rates: monitor.rates).count
        check("…and with none chosen, every place", await waitFor { map.content.places.count == every }, "\(map.content.places.count) of \(every)")
    }

    // MARK: This Mac's place

    private static func checkHomePlace(_ settings: AppSettings, _ map: PlacesMapController) async {
        let saved = settings.myLocation, services = settings.helper.usesLocationServices
        let region = Locale.current.region?.identifier
        let fromRegion = GeoLookup.home(chosen: nil)
        let center = region.flatMap(CountryCenters.center)
        check("with no place chosen, this Mac is at the middle of the country in macOS’s region setting",
              fromRegion?.latitude == center?.latitude && fromRegion?.longitude == center?.longitude, region ?? "no region")
        let swiss = GeoLookup.home(chosen: nil, region: "CH")
        check("…Switzerland’s middle for Switzerland, nothing for a region with no country, and a place chosen first",
              swiss?.latitude == 46.72 && swiss?.longitude == 7.46 && GeoLookup.home(chosen: nil, region: "ZZ") == nil
                  && GeoLookup.home(chosen: [8.54, 47.38], region: "CH").map { $0.longitude == 8.54 && $0.latitude == 47.38 } == true)

        let zurich = CLLocationCoordinate2D(latitude: 47.37691, longitude: 8.54169)
        map.mapView.setRegion(MKCoordinateRegion(center: zurich, latitudinalMeters: 50_000, longitudinalMeters: 50_000), animated: false)
        let point = map.mapView.convert(zurich, toPointTo: map.mapView)
        let menu = map.menu(at: point)
        check("right-clicking the map offers Set My Location Here, Find My Location Automatically and Map Style",
              menu.items.map(\.title) == ["Set My Location Here", "Find My Location Automatically", "", "Map Style"], menu.items.map(\.title).joined(separator: " | "))
        menu.performActionForItem(at: 0)
        check("Set My Location Here keeps the place to a hundredth of a degree", settings.myLocation == [8.54, 47.38], String(describing: settings.myLocation))
        check("…and the lines start there",
              await waitFor { map.homeCoordinate.map { abs($0.latitude - 47.38) < 1e-9 && abs($0.longitude - 8.54) < 1e-9 } ?? false })
        check("…then Find My Location Automatically can be chosen", await waitFor { map.menu(at: point).items.dropFirst().first?.isEnabled == true })
        map.menu(at: point).performActionForItem(at: 1)
        // The sample looks for no public address, so Automatic falls back to the region's country.
        check("…and puts this Mac back at the region’s country",
              await waitFor { settings.myLocation == nil && map.homeCoordinate?.latitude == fromRegion?.latitude && map.homeCoordinate?.longitude == fromRegion?.longitude })
        check("…which then can’t be chosen again", await waitFor { map.menu(at: point).items.dropFirst().first?.isEnabled == false })
        WorldMapView.setLocation(CLLocationCoordinate2D(latitude: -33.86882, longitude: 151.20929), in: settings)
        check("a place chosen is kept as longitude and latitude", settings.myLocation == [151.21, -33.87], String(describing: settings.myLocation))
        settings.myLocation = saved
        if services { settings.helper.usesLocationServices = true }
        map.showAll(animated: false)
    }

    private static func checkLocationPicker() {
        let countries = MonitorSettings.countries
        let sorted = zip(countries, countries.dropFirst()).allSatisfy { Countries.name($0).localizedStandardCompare(Countries.name($1)) != .orderedDescending }
        check("Settings ▸ Monitor lists every country the map knows the middle of, by name",
              countries.count == CountryCenters.all.count && Set(countries) == Set(CountryCenters.all.keys) && sorted, "\(countries.count) countries")
        check("…choosing one puts this Mac at its middle, and shows it chosen",
              MonitorSettings.middle(of: "CH") == [7.46, 46.72] && MonitorSettings.choice(for: [7.46, 46.72]) == "CH")
        check("…a place chosen on the map shows as that, and nothing chosen as Automatic",
              MonitorSettings.choice(for: [8.54, 47.38]) == MonitorSettings.placeChoice && MonitorSettings.choice(for: nil) == MonitorSettings.automaticChoice)
    }

    // MARK: Style and zoom

    private static func checkMapStyle(_ settings: AppSettings, _ map: PlacesMapController) async {
        let saved = settings.mapStyle
        let standard = map.mapView.preferredConfiguration as? MKStandardMapConfiguration
        check("the map is Apple Maps’ standard look at first, with the land’s relief",
              saved == .standard && standard?.emphasisStyle == .default && standard?.elevationStyle == .realistic)
        let styles = map.menu(at: CGPoint(x: 60, y: 60)).items.last?.submenu
        check("Map Style offers Standard, Muted and Satellite, the one shown ticked",
              styles?.items.map(\.title) == ["Standard", "Muted", "Satellite"] && styles?.items.map(\.state) == [.on, .off, .off])
        styles?.performActionForItem(at: 2)
        check("choosing Satellite shows the world from above, with names",
              await waitFor { map.mapView.preferredConfiguration is MKHybridMapConfiguration } && settings.mapStyle == .satellite)
        settings.mapStyle = .muted
        check("…Muted, the standard map quieter",
              await waitFor { (map.mapView.preferredConfiguration as? MKStandardMapConfiguration)?.emphasisStyle == .muted })
        let name = "GuardDog Map Style \(UUID().uuidString)"
        if let defaults = UserDefaults(suiteName: name) {
            AppSettings(defaults: defaults, sharedDefaults: defaults).mapStyle = .satellite
            check("…the style chosen is remembered", AppSettings(defaults: defaults, sharedDefaults: defaults).mapStyle == .satellite)
            defaults.removePersistentDomain(forName: name)
        }
        settings.mapStyle = saved
        _ = await waitFor { (map.mapView.preferredConfiguration as? MKStandardMapConfiguration)?.emphasisStyle == .default }
    }

    /// The places whose names show beside their markers now.
    private static func shownNames(_ map: PlacesMapController) -> [String] {
        map.content.places.compactMap { place in
            let marker = map.annotation(place.id).flatMap { map.mapView.view(for: $0) as? PlaceMarkerView }
            return marker?.shownNameFrame != nil ? place.id : nil
        }
    }

    private static func checkMapZoom(_ monitor: MonitorModel, _ map: PlacesMapController) async {
        let mapView = map.mapView
        map.showAll(animated: false)
        let fitted = mapView.visibleMapRect
        check("Show All fits the map to the places, the busiest in view",
              !map.userMoved && map.content.places.prefix(2).allSatisfy { fitted.contains(MKMapPoint($0.coordinate)) })
        mapView.window?.makeFirstResponder(mapView)
        func key(_ character: String, _ code: UInt16) {
            guard let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                               windowNumber: mapView.window?.windowNumber ?? 0, context: nil, characters: character,
                                               charactersIgnoringModifiers: character, isARepeat: false, keyCode: code) else { return }
            mapView.keyDown(with: event)
        }
        let distance = mapView.camera.centerCoordinateDistance
        key("+", 24)
        check("+ zooms in while the map has the keyboard", await waitFor { mapView.camera.centerCoordinateDistance < distance * 0.7 } && map.userMoved,
              "\(Int(distance)) → \(Int(mapView.camera.centerCoordinateDistance)) m")
        let closer = mapView.camera.centerCoordinateDistance
        key("-", 27)
        check("…and − zooms out", await waitFor { mapView.camera.centerCoordinateDistance > closer * 1.4 })
        _ = await waitFor { abs(mapView.camera.centerCoordinateDistance - closer * 2) < closer * 0.1 }
        // Pinching or ⌘-scrolling: about the pointer.
        let point = CGPoint(x: mapView.bounds.width * 0.3, y: mapView.bounds.height * 0.6)
        let before = MKMapPoint(mapView.convert(point, toCoordinateFrom: mapView))
        map.zoom(by: 2, about: point, animated: false)
        let after = MKMapPoint(mapView.convert(point, toCoordinateFrom: mapView))
        check("pinching or ⌘-scrolling keeps the place under the pointer under it",
              before.distance(to: after) < mapView.visibleMapRect.width * 0.02 * MKMetersPerMapPointAtLatitude(after.coordinate.latitude),
              "\(Int(before.distance(to: after))) m apart")
        // Moved by the person, the map isn't fitted again as the traffic changes.
        let moved = mapView.visibleMapRect
        let revision = monitor.revision
        _ = await waitFor(3) { monitor.revision >= revision + 3 }
        check("…and once moved, the map stays where it was put as the traffic changes",
              map.userMoved && abs(mapView.visibleMapRect.origin.x - moved.origin.x) < 1 && abs(mapView.visibleMapRect.width - moved.width) < 1)
        map.zoom(by: 1e-6, animated: false)
        check("zooming out stops where MapKit does", mapView.visibleMapRect.width <= MKMapSize.world.width + 1)
        check("…and that far out there’s no scale, as one can’t hold across a continent",
              await waitFor(2) { !mapView.showsScale && !map.hover.showsScale })
        // Zoomed in to a country, MapKit's scale shows at the top left, and the legend moves down out of its way.
        mapView.setRegion(MKCoordinateRegion(center: CLLocationCoordinate2D(latitude: 50.11, longitude: 8.68),
                                             span: MKCoordinateSpan(latitudeDelta: 4, longitudeDelta: 4)), animated: false)
        check("zoomed in to a country, MapKit’s scale shows, with the legend under it",
              await waitFor(2) { mapView.showsScale && map.hover.showsScale })
        // The map's own compass and zoom buttons, in place of MapKit's: dragged round, the compass turns the map, its needle
        // following; clicked, it turns the map back to north.
        check("the map has its own compass and zoom buttons, at the bottom right, in place of MapKit’s",
              !mapView.showsCompass && !mapView.showsZoomControls && map.controlsFrame.maxX > mapView.bounds.width * 0.8
                  && map.controlsFrame.maxY > mapView.bounds.height * 0.8, "\(map.controlsFrame)")
        map.turn(to: 40, animated: false)
        check("turning the compass turns the map, and its needle", await waitFor(2) {
            abs(mapView.camera.heading - 40) < 1 && abs(map.hover.heading - 40) < 1
        } && map.userMoved, "\(Int(mapView.camera.heading))°, the needle \(Int(map.hover.heading))°")
        map.turnNorth()
        check("…and clicking it turns the map back to north", await waitFor(2) {
            min(mapView.camera.heading, 360 - mapView.camera.heading) < 0.5 && min(map.hover.heading, 360 - map.hover.heading) < 0.5
        }, "\(Int(mapView.camera.heading))°")
        map.showAll(animated: false)
        check("Show All fits it to the places again", !map.userMoved && abs(mapView.visibleMapRect.width - fitted.width) < fitted.width * 0.01)
        check("…and the scale goes", await waitFor(2) { !mapView.showsScale && !map.hover.showsScale })
    }

    // MARK: VoiceOver

    private static func checkMapVoiceOver(_ monitor: MonitorModel, _ map: PlacesMapController) async {
        guard let container = map.container else {
            check("for VoiceOver the map is a group named Map", false)
            return
        }
        let places = map.content.places
        let children = container.accessibilityChildren() ?? []
        let summary = (children.first as? MapSummaryElement)?.accessibilityValue() as? String
        let buttons = children.compactMap { $0 as? MapPlaceElement }
        check("for VoiceOver the map is a group named Map",
              container.isAccessibilityElement() && container.accessibilityRole() == .group && container.accessibilityLabel() == "Map")
        check("…saying first how many places there are, and how many are active, idle and denied",
              summary.map { $0.hasPrefix("\(places.count) places, ") && $0.contains(" active, ") && $0.contains(" idle, ") && $0.contains("denied") } ?? false,
              summary ?? "no summary")
        check("…then each place as a button, the busiest first, named with its place, connections and state",
              buttons.map(\.key) == places.map(\.id) && buttons.first?.accessibilityRole() == .button
                  && buttons.first?.accessibilityLabel() == places.first?.spokenTitle, buttons.first?.accessibilityLabel() ?? "no buttons")
        check("…then the map view, with MapKit’s own parts", (children.last as? NSView) === map.mapView)
        let markers = map.mapView.annotations.compactMap { map.mapView.view(for: $0) }
        check("…and not the markers themselves, which a bubble can hide", !markers.isEmpty && markers.allSatisfy { !$0.isAccessibilityElement() })
        // Once MapKit has put the markers where the map now shows them.
        let onScreen = await waitFor(3) {
            let frame = buttons.first?.accessibilityFrame() ?? .zero
            return frame.width > 0 && (map.mapView.window?.frame.intersects(frame) ?? false)
        }
        check("…each button where its marker is on screen", onScreen,
              "\(buttons.first?.accessibilityFrame() ?? .zero) in \(map.mapView.window?.frame ?? .zero)")
        guard let first = buttons.first, let second = buttons.dropFirst().first else { return }
        check("pressing a place’s button chooses it", first.accessibilityPerformPress() && monitor.mapPlaces == [first.key])
        _ = await waitFor { map.content.chosen == [first.key] }
        let after = container.accessibilityChildren()?.compactMap { $0 as? MapPlaceElement } ?? []
        check("…and it reads as selected", after.first { $0.key == first.key }?.isAccessibilitySelected() == true)
        let add = second.accessibilityCustomActions()?.first
        check("another place’s action adds it to the places chosen",
              add?.name == "Add to the Places Chosen" && add?.handler?() == true && monitor.mapPlaces == [first.key, second.key])
        monitor.mapPlaces = []
        let actions = container.accessibilityCustomActions() ?? []
        check("the map’s own actions zoom in and out and show all", actions.map(\.name) == ["Zoom In", "Zoom Out", "Show All"])
        let distance = map.mapView.camera.centerCoordinateDistance
        _ = actions.first?.handler?()
        check("…Zoom In zooms in", await waitFor { map.mapView.camera.centerCoordinateDistance < distance * 0.7 })
        _ = actions.last?.handler?()
        check("…Show All fits the map again", await waitFor { !map.userMoved && abs(map.mapView.camera.centerCoordinateDistance - distance) < distance * 0.05 })
    }

    // MARK: Updates, on a map of made-up places

    /// Behind the main window, where a test window of its own is out of the way.
    private static func controllerWindowOrigin() -> NSPoint {
        NSApp.windows.first { $0.isVisible && $0.title == "GuardDog" }?.frame.origin ?? NSPoint(x: 80, y: 80)
    }

    private static func checkMapUpdates() async {
        let controller = PlacesMapController()
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 560), styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let container = controller.makeContainer()
        container.frame = NSRect(x: 0, y: 0, width: 900, height: 560)
        container.autoresizingMask = [.width, .height]
        window.contentView = container
        window.setFrameOrigin(controllerWindowOrigin())
        window.orderBack(nil)
        container.layoutSubtreeIfNeeded()
        defer {
            window.contentView = nil
            window.close()
        }
        let home = CLLocationCoordinate2D(latitude: 47.38, longitude: 8.54)

        // Nothing yet, then places: fitted to them when they come.
        controller.update(.init(places: [], home: home))
        container.layoutSubtreeIfNeeded()
        var places = (0..<200).map { index -> MapPlace in
            let latitude = Double(index % 50) - 20, longitude = Double(index) * 1.6 - 160
            let location = MapLocation(key: "test:\(index)", latitude: latitude, longitude: longitude, country: "US",
                                       place: GeoPlace(city: "Town \(index)", region: "", latitude: latitude, longitude: longitude))
            return MapPlace(location: location, bytes: UInt64(200 - index) * 10_000, hosts: 1, connections: 1, allowed: 1, isActive: index % 3 == 0)
        }
        controller.update(.init(places: places, home: home))
        check("a map with no places is fitted to them when they come",
              await waitFor { controller.mapView.visibleMapRect.contains(MKMapPoint(places[0].coordinate)) }, "\(controller.mapView.visibleMapRect)")
        check("…with a marker for each of 200 places, and lines to the busiest 150 only",
              places.allSatisfy { controller.annotation($0.id) != nil } && controller.lineCount == MapPlace.lineLimit
                  && controller.lineLook(places[149].id) != nil && controller.lineLook(places[150].id) == nil, "\(controller.lineCount) lines")

        // Twice a second the traffic changes a little: the markers and lines stay as they are.
        let annotations = places.compactMap { controller.annotation($0.id) }.map(ObjectIdentifier.init)
        let lines = Set(controller.mapView.overlays.map { ObjectIdentifier($0) })
        places[10].bytes += 7
        controller.update(.init(places: places, home: home))
        check("an update that changes nothing visible keeps every marker and line",
              places.compactMap { controller.annotation($0.id) }.map(ObjectIdentifier.init) == annotations
                  && Set(controller.mapView.overlays.map { ObjectIdentifier($0) }) == lines)
        // A place turns active: its line is drawn again in green, the rest stay.
        places[1].isActive.toggle()
        controller.update(.init(places: places, home: home))
        let changed = Set(controller.mapView.overlays.map { ObjectIdentifier($0) })
        check("…and one that changes a place’s color draws only its line again",
              changed.count == lines.count && lines.subtracting(changed).count == 1 && controller.lineLook(places[1].id)?.state == places[1].state)
        // A country only.
        let france = CountryCenters.center("FR")!
        places.append(MapPlace(location: MapLocation(key: "country:FR", latitude: france.latitude, longitude: france.longitude, country: "FR", place: nil),
                               bytes: 5, hosts: 1, connections: 1, allowed: 1))
        controller.update(.init(places: places, home: home))
        check("a place known only by its country gets a hollow marker", controller.annotation("country:FR")?.look.isCountryOnly == true)
        // Places that go are taken off.
        controller.update(.init(places: Array(places.prefix(3)), home: home))
        check("places that go are taken off the map, with their lines",
              controller.annotation(places[3].id) == nil && controller.annotation(places[0].id) != nil && controller.lineCount == 3)
        controller.update(.init(places: Array(places.prefix(3)), home: nil))
        check("with nowhere for this Mac, there are no lines", controller.lineCount == 0 && controller.homeCoordinate == nil)

        // What fits: everything, else the stretch of the world with the most traffic.
        let fitPoints = [(1.29, 103.85, 1.0), (52.37, 4.89, 50), (50.11, 8.68, 40), (37.77, -122.42, 5)].map {
            PlacesMapController.FitPoint(coordinate: CLLocationCoordinate2D(latitude: $0.0, longitude: $0.1), weight: $0.2)
        }
        let all = PlacesMapController.mapRect(covering: fitPoints)
        check("the map fits every place when there’s room", fitPoints.allSatisfy { all.contains(MKMapPoint($0.coordinate)) })
        let narrow = PlacesMapController.mapRect(covering: fitPoints, within: MKMapSize(width: MKMapSize.world.width / 4, height: MKMapSize.world.height))
        check("…and where there isn’t, the part of the world with the most traffic",
              narrow.contains(MKMapPoint(fitPoints[1].coordinate)) && narrow.contains(MKMapPoint(fitPoints[2].coordinate))
                  && !narrow.contains(MKMapPoint(fitPoints[3].coordinate)), "\(narrow)")
        let pacific = PlacesMapController.mapRect(covering: [(35.68, 139.69), (37.77, -122.42)].map {
            PlacesMapController.FitPoint(coordinate: CLLocationCoordinate2D(latitude: $0.0, longitude: $0.1))
        })
        check("…across the Pacific rather than round the other way", pacific.width < MKMapSize.world.width / 2, "\(pacific.width / MKMapSize.world.width) of the world")
        // A short, wide map: MapKit zooms out only so far, so the band north to south with the most.
        let tall = [(59.33, 18.07, 30.0), (52.37, 4.89, 20), (34.05, -118.24, 5), (38.5, -98, 10)].map {
            PlacesMapController.FitPoint(coordinate: CLLocationCoordinate2D(latitude: $0.0, longitude: $0.1), weight: $0.2)
        }
        let band = MKMapPoint(CLLocationCoordinate2D(latitude: 44, longitude: 0)).y - MKMapPoint(CLLocationCoordinate2D(latitude: 61, longitude: 0)).y
        let short = PlacesMapController.mapRect(covering: tall, within: MKMapSize(width: MKMapSize.world.width, height: band))
        check("…and in a short map, the band from north to south with the most traffic, as tall as there’s room for",
              short.insetBy(dx: -1, dy: -1).contains(MKMapPoint(tall[0].coordinate)) && short.insetBy(dx: -1, dy: -1).contains(MKMapPoint(tall[1].coordinate))
                  && !short.contains(MKMapPoint(tall[2].coordinate)) && short.height <= band, "\(short)")
    }
}
#endif
