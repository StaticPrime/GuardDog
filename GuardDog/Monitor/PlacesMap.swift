import AppKit
import GuardDogKit
import MapKit
import SwiftUI

/// Apple Maps, through AppKit's map view (on macOS 14 it clusters markers and draws many lines better than SwiftUI's
/// map): a marker for each place, the busiest with their names, a line to each from this Mac, and the clicks that choose
/// places. The model refreshes about twice a second; markers are kept by their place and changed in place, and lines are
/// drawn again only when they come, go or change color, so nothing flickers. The map fits itself to the places at
/// first, and when there were none, until the person moves or zooms it.
@MainActor
final class PlacesMapController: NSObject, MKMapViewDelegate {
    /// What the SwiftUI view hands over on each update.
    struct Content {
        var places: [MapPlace] = []
        var home: CLLocationCoordinate2D?
        var chosen: Set<String> = []
        var style = MonitorMapStyle.standard
        /// What VoiceOver says about the map as a whole.
        var summary = ""
    }

    /// What a click, a right-click or a key does: the SwiftUI view says, with the model and settings of the moment.
    struct Actions {
        /// A place clicked (nil: the empty map), and whether ⌘ or ⇧ was held.
        var choose: (String?, Bool) -> Void = { _, _ in }
        /// Set My Location Here.
        var setLocation: (CLLocationCoordinate2D) -> Void = { _ in }
        /// Find My Location Automatically (by this Mac's public address), when there's something else to go back from.
        var useRegion: (() -> Void)?
        /// A map style chosen.
        var setStyle: (MonitorMapStyle) -> Void = { _ in }
    }

    /// Made when it's first shown: SwiftUI makes a controller each time it makes the view that holds one, and keeps the
    /// first.
    private(set) lazy var mapView = makeMapView()
    /// The views SwiftUI made to hold the map (it can make more than one): the map is in the one in a window.
    private let containers = NSHashTable<MapContainerView>.weakObjects()
    /// What the pointer is over, for the label that follows it.
    let hover = MapHoverModel()
    var actions = Actions()
    private(set) var content = Content()
    private var annotations: [String: PlaceAnnotation] = [:]
    private var homeAnnotation: HomeAnnotation?
    private var lines: [String: MKGeodesicPolyline] = [:]
    private var lineLooks: [ObjectIdentifier: LineLook] = [:]
    private var style: MonitorMapStyle?
    /// Whether the person has moved or zoomed the map: then it isn't fitted to the places again by itself.
    private(set) var userMoved = false
    private var hasFitted = false
    private var lastSize = CGSize.zero
    /// The most of the world MapKit shows at once, for the size it was measured at.
    private var widest: (size: CGSize, span: MKMapSize)?
    /// Set while that's measured: the changes of region aren't the person's, and nothing's drawn.
    private var isMeasuring = false
    /// When the person last clicked, dragged, scrolled, pinched or typed over the map: a change of region soon after is
    /// theirs.
    private var lastInteraction = Date.distantPast
    private var eventMonitor: Any?
    private var namesScheduled = false
    /// For VoiceOver: what the map shows, then each place as a button.
    private lazy var summaryElement = MapSummaryElement()
    private var placeElements: [String: MapPlaceElement] = [:]
    #if DEBUG
    /// `-GDMapPlace "Frankfurt am Main"` (several with commas): chosen once they're on the map, for snapshots. Once only,
    /// whichever controller SwiftUI keeps: the places chosen are the Monitor's, and choosing one again would let it go.
    private static var debugPlaces = UserDefaults.standard.string(forKey: "GDMapPlace").map {
        $0.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
    }
    #endif

    /// Where the legend and notes, the place card, and Show All, the compass and the zoom buttons lie over the map, in
    /// the map view's points: no name goes under them. (They're SwiftUI's; WorldMapView says where they are.)
    var notesFrame = CGRect.zero {
        didSet { if notesFrame != oldValue { layoutNamesSoon() } }
    }
    var cardFrame = CGRect.zero {
        didSet { if cardFrame != oldValue { layoutNamesSoon() } }
    }
    var controlsFrame = CGRect.zero {
        didSet { if controlsFrame != oldValue { layoutNamesSoon() } }
    }

    /// Whether the map moves smoothly when GuardDog moves it (fitting, zooming, a bubble's places): not with Reduce
    /// Motion on, nor while the self-test checks where it ends up (MapKit moves it only as it draws).
    var animates: Bool { !stillForTesting && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }
    var stillForTesting = false

    /// How many of the busiest places in view carry their names (the places chosen always do).
    private let namedCount = 14

    private func makeMapView() -> PlacesMKMapView {
        let mapView = PlacesMKMapView()
        // WorldMapView draws its own compass and zoom buttons, in the look of what else is laid over the map.
        mapView.showsCompass = false
        mapView.showsZoomControls = false
        // The scale only zoomed in to a region (updateScale).
        mapView.showsScale = false
        mapView.isPitchEnabled = false
        mapView.showsPitchControl = false
        mapView.showsUserLocation = false
        mapView.delegate = self
        mapView.controller = self
        mapView.register(PlaceMarkerView.self, forAnnotationViewWithReuseIdentifier: PlaceMarkerView.reuseIdentifier)
        mapView.register(PlaceClusterView.self, forAnnotationViewWithReuseIdentifier: MKMapViewDefaultClusterAnnotationViewReuseIdentifier)
        mapView.register(HomeMarkerView.self, forAnnotationViewWithReuseIdentifier: HomeMarkerView.reuseIdentifier)
        let click = NSClickGestureRecognizer(target: self, action: #selector(clicked(_:)))
        click.delaysPrimaryMouseButtonEvents = false
        mapView.addGestureRecognizer(click)
        mapView.autoresizingMask = [.width, .height]
        return mapView
    }

    /// A view to hold the map, for SwiftUI.
    func makeContainer() -> MapContainerView {
        let container = MapContainerView()
        container.controller = self
        containers.add(container)
        placeMap()
        return container
    }

    /// Puts the map in the container that's in a window (or, while none is, in the first one made), and listens for
    /// what's done over it while it's in a window.
    func placeMap() {
        let all = containers.allObjects
        if let target = all.first(where: { $0.window != nil }) ?? (mapView.superview == nil ? all.first : nil), mapView.superview !== target {
            mapView.frame = target.bounds
            target.addSubview(mapView)
        }
        listen(mapView.window != nil)
    }

    /// The container the map is in.
    var container: MapContainerView? { mapView.superview as? MapContainerView }

    /// Apple Maps' configuration for a style: the land's relief, and no shops, restaurants or other points of interest.
    static func configuration(_ style: MonitorMapStyle) -> MKMapConfiguration {
        switch style {
        case .standard, .muted:
            let configuration = MKStandardMapConfiguration(elevationStyle: .realistic, emphasisStyle: style == .muted ? .muted : .default)
            configuration.pointOfInterestFilter = .excludingAll
            configuration.showsTraffic = false
            return configuration
        case .satellite:
            // Flat: with realistic elevation, MapKit's satellite map leaves the markers out.
            let configuration = MKHybridMapConfiguration(elevationStyle: .flat)
            configuration.pointOfInterestFilter = .excludingAll
            configuration.showsTraffic = false
            return configuration
        }
    }

    // MARK: Updating

    /// Takes in what's shown now: markers added, changed in place or removed by their place, and lines likewise.
    func update(_ new: Content) {
        let old = content
        content = new
        if style != new.style {
            style = new.style
            mapView.preferredConfiguration = Self.configuration(new.style)
        }
        let busiest = new.places.first?.bytes ?? 0
        let anyChosen = !new.chosen.isEmpty
        var added: [PlaceAnnotation] = []
        var keep = Set<String>()
        for place in new.places {
            keep.insert(place.id)
            let chosen = new.chosen.contains(place.id)
            let look = MarkerLook(diameter: MapPlace.diameter(bytes: place.bytes, busiest: busiest), state: place.state,
                                  isCountryOnly: place.isCountryOnly, isChosen: chosen, isDimmed: anyChosen && !chosen,
                                  share: busiest > 0 ? Double(place.bytes) / Double(busiest) : 0,
                                  name: place.shortTitle)
            if let annotation = annotations[place.id] {
                annotation.place = place
                if annotation.look != look {
                    annotation.look = look
                    (mapView.view(for: annotation) as? PlaceMarkerView)?.refresh()
                }
            } else {
                let annotation = PlaceAnnotation(place: place, look: look)
                annotations[place.id] = annotation
                added.append(annotation)
            }
        }
        let gone = annotations.filter { !keep.contains($0.key) }
        for key in gone.keys { annotations[key] = nil }
        if !gone.isEmpty { mapView.removeAnnotations(Array(gone.values)) }
        if !added.isEmpty { mapView.addAnnotations(added) }
        // Bubbles of several places show what's in them: their colors and whether one is chosen.
        for case let cluster as MKClusterAnnotation in mapView.annotations {
            (mapView.view(for: cluster) as? PlaceClusterView)?.refresh()
        }
        updateHome(new.home)
        updateLines(old: old)
        // Fitted at first (once the view has a size), and when places come where there were none.
        if !userMoved, hasFitted, old.places.isEmpty, !new.places.isEmpty { fit(animated: true) }
        layoutNamesSoon()
        #if DEBUG
        chooseDebugPlaces()
        #endif
    }

    private func updateHome(_ home: CLLocationCoordinate2D?) {
        if let home {
            if let homeAnnotation, homeAnnotation.coordinate.latitude == home.latitude, homeAnnotation.coordinate.longitude == home.longitude { return }
            if let homeAnnotation { mapView.removeAnnotation(homeAnnotation) }
            let annotation = HomeAnnotation(coordinate: home)
            homeAnnotation = annotation
            mapView.addAnnotation(annotation)
        } else if let homeAnnotation {
            mapView.removeAnnotation(homeAnnotation)
            self.homeAnnotation = nil
        }
    }

    /// A line to each of the busiest places, from this Mac: added and removed as places come and go, drawn again when its
    /// color changes, and made thicker or thinner in place.
    private func updateLines(old: Content) {
        guard let home = content.home else {
            removeLines(Array(lines.keys))
            return
        }
        if let before = old.home, before.latitude != home.latitude || before.longitude != home.longitude {
            removeLines(Array(lines.keys))
        }
        let shown = content.places.prefix(MapPlace.lineLimit)
        let wanted = Set(shown.map(\.id))
        removeLines(lines.keys.filter { !wanted.contains($0) })
        let busiest = content.places.first?.bytes ?? 0
        let anyChosen = !content.chosen.isEmpty
        var added: [MKOverlay] = []
        var replaced: [MKOverlay] = []
        // The quietest first, so the busiest lines are drawn over them.
        for place in shown.reversed() {
            let look = LineLook(state: place.state, emphasis: content.chosen.contains(place.id) ? .chosen : (anyChosen ? .dimmed : .normal),
                                width: MapPlace.lineWidth(bytes: place.bytes, busiest: busiest))
            if let line = lines[place.id], let before = lineLooks[ObjectIdentifier(line)] {
                if before == look { continue }
                if before.state == look.state, before.emphasis == look.emphasis, let renderer = mapView.renderer(for: line) as? MKPolylineRenderer {
                    // Only thicker or thinner: changed where it is.
                    lineLooks[ObjectIdentifier(line)] = look
                    renderer.lineWidth = look.lineWidth
                    renderer.setNeedsDisplay()
                    continue
                }
                replaced.append(line)
                lineLooks[ObjectIdentifier(line)] = nil
            }
            var coordinates = [home, place.coordinate]
            let line = MKGeodesicPolyline(coordinates: &coordinates, count: 2)
            lines[place.id] = line
            lineLooks[ObjectIdentifier(line)] = look
            added.append(line)
        }
        // The new lines go in before the old ones come out, so there's never a moment without one.
        if !added.isEmpty { mapView.addOverlays(added, level: .aboveRoads) }
        if !replaced.isEmpty { mapView.removeOverlays(replaced) }
    }

    private func removeLines(_ keys: [String]) {
        let overlays = keys.compactMap { lines.removeValue(forKey: $0) }
        for overlay in overlays { lineLooks[ObjectIdentifier(overlay)] = nil }
        if !overlays.isEmpty { mapView.removeOverlays(overlays) }
    }

    /// The lines' colors are worked out for light or dark: they're drawn again when the appearance changes.
    func appearanceChanged() {
        let overlays = mapView.overlays
        guard !overlays.isEmpty else { return }
        mapView.removeOverlays(overlays)
        mapView.addOverlays(overlays, level: .aboveRoads)
    }

    /// The lines and markers on the map now, for the self-test.
    var lineCount: Int { mapView.overlays.count }
    func annotation(_ key: String) -> PlaceAnnotation? { annotations[key] }
    func lineLook(_ key: String) -> LineLook? { lines[key].flatMap { lineLooks[ObjectIdentifier($0)] } }
    func lineRenderer(_ key: String) -> MKPolylineRenderer? { lines[key].flatMap { mapView.renderer(for: $0) as? MKPolylineRenderer } }
    var homeCoordinate: CLLocationCoordinate2D? { homeAnnotation?.coordinate }

    // MARK: Names

    /// Works out which names show once MapKit has placed its markers.
    private func layoutNamesSoon() {
        guard !namesScheduled else { return }
        namesScheduled = true
        DispatchQueue.main.async { [weak self] in
            MainActor.assumeIsolated {
                self?.namesScheduled = false
                self?.layoutNames()
            }
        }
    }

    /// The names of the busier places in view, the busiest first and the chosen ones before them: each beside its marker
    /// (on the right, else the left) where it covers no other marker or bubble and no name already shown; the rest are
    /// left out until there's room.
    func layoutNames() {
        var taken: [CGRect] = []
        var named: [PlaceMarkerView] = []
        for annotation in mapView.annotations {
            guard let view = mapView.view(for: annotation), Self.isShowing(view) else { continue }
            switch view {
            case let marker as PlaceMarkerView:
                guard marker.cluster == nil else { continue }
                taken.append(placed(marker.dotFrame, in: marker))
                if marker.look.name != nil { named.append(marker) } else { marker.showName(nil) }
            default:
                taken.append(placed(view.bounds.insetBy(dx: 2, dy: 2), in: view))
            }
        }
        named.sort { a, b in
            if a.look.isChosen != b.look.isChosen { return a.look.isChosen }
            return a.look.share > b.look.share
        }
        // Nor under what's laid over the map: the legend and notes, the place card, Show All, the compass and the zoom
        // buttons, MapKit's scale, and its logo and Legal link.
        let bounds = mapView.bounds
        let controls = controlsFrame.isEmpty ? CGRect(x: bounds.width - 140, y: bounds.height - 160, width: 140, height: 160) : controlsFrame
        taken += [notesFrame, cardFrame, controls].filter { !$0.isEmpty }.map { $0.insetBy(dx: -4, dy: -4) }
        if mapView.showsScale { taken.append(CGRect(x: 0, y: 0, width: 300, height: 46)) }
        taken.append(CGRect(x: 0, y: bounds.height - 40, width: 170, height: 40))
        var left = namedCount
        for marker in named {
            guard marker.look.isChosen || left > 0 else {
                marker.showName(nil)
                continue
            }
            var shown = false
            for side in [PlaceMarkerView.NameSide.right, .left] {
                let frame = placed(marker.nameFrame(on: side), in: marker)
                guard bounds.contains(frame), !taken.contains(where: { $0.intersects(frame) }) else { continue }
                marker.showName(side)
                taken.append(frame)
                shown = true
                break
            }
            if !shown {
                marker.showName(nil)
            } else if !marker.look.isChosen {
                left -= 1
            }
        }
    }

    /// Shown on the map now: not hidden, not in a bubble, not fading out.
    static func isShowing(_ view: NSView) -> Bool {
        !view.isHidden && view.alphaValue > 0.01 && view.superview != nil && view.window != nil
    }

    // MARK: Fitting

    /// Shows every place and this Mac's place, and forgets that the person moved the map ("Show All").
    func showAll(animated: Bool = true) {
        userMoved = false
        fit(animated: animated)
    }

    private func fit(animated: Bool) {
        guard mapView.bounds.width > 20, mapView.bounds.height > 20 else { return }
        hasFitted = true
        guard !content.places.isEmpty else {
            // No places yet: this Mac's part of the world, else the world.
            let region = content.home.map { MKCoordinateRegion(center: $0, span: MKCoordinateSpan(latitudeDelta: 40, longitudeDelta: 60)) }
                ?? MKCoordinateRegion(center: CLLocationCoordinate2D(latitude: 25, longitude: 0), span: MKCoordinateSpan(latitudeDelta: 140, longitudeDelta: 360))
            mapView.setRegion(region, animated: animated && animates)
            return
        }
        var points = content.places.map { FitPoint(coordinate: $0.coordinate, weight: Double($0.bytes) + 1) }
        // Where not everything fits, this Mac counts for half as much as the busiest place.
        if let home = content.home { points.append(FitPoint(coordinate: home, weight: Double(content.places[0].bytes) / 2 + 1)) }
        let bounds = mapView.bounds, padding = padding, widest = widestSpan()
        let room = MKMapSize(width: widest.width * max(0.3, (bounds.width - padding.left - padding.right) / bounds.width),
                             height: widest.height * max(0.3, (bounds.height - padding.top - padding.bottom) / bounds.height))
        mapView.setVisibleMapRect(Self.mapRect(covering: points, within: room), edgePadding: padding, animated: animated && animates)
    }

    /// The most of the world the map shows at once at its size: MapKit zooms out no further (in a narrow view, about a
    /// third of the world's width). Measured once for each size, by zooming all the way out and back before anything's
    /// drawn.
    private func widestSpan() -> MKMapSize {
        let size = mapView.bounds.size
        if let widest, widest.size == size { return widest.span }
        let camera = mapView.camera.copy() as? MKMapCamera
        isMeasuring = true
        mapView.setVisibleMapRect(.world, animated: false)
        let span = mapView.visibleMapRect.size
        if let camera { mapView.setCamera(camera, animated: false) }
        isMeasuring = false
        widest = (size, span)
        return span
    }

    /// Room for what's laid over the map: MapKit's scale, then the legend and notes, at the top left; Show All, the
    /// compass and the zoom buttons at the bottom right; MapKit's logo and Legal link at the bottom left, clear of a
    /// bubble.
    private let padding = NSEdgeInsets(top: 84, left: 44, bottom: 56, right: 60)

    /// A point the map is fitted to, and how much it counts when not everything fits: its traffic.
    struct FitPoint {
        var coordinate: CLLocationCoordinate2D
        var weight: Double = 1
    }

    /// The rectangle of the map to show: every point when they fit in `room` (in map points; nil: any size), else the
    /// stretch of the world, west to east, that holds the most weight, and in a short map the band, north to south, of
    /// that stretch that holds the most. It crosses the 180th meridian when that's narrower, and it's at least a few
    /// hundred kilometres across, so one place doesn't fill the view street by street.
    static func mapRect(covering points: [FitPoint], within room: MKMapSize? = nil) -> MKMapRect {
        let world = MKMapSize.world.width
        let sorted = points.map { (point: MKMapPoint($0.coordinate), weight: $0.weight) }.sorted { $0.point.x < $1.point.x }
        let count = sorted.count
        guard count > 0 else { return .world }
        // Round the world twice, so a stretch can run on past the 180th meridian.
        let xs = sorted.map(\.point.x) + sorted.map { $0.point.x + world }
        // The narrowest stretch that holds every point: the rest of the world is the widest gap between two of them.
        var first = 0, width = xs[count - 1] - xs[0]
        for index in 1..<count where xs[index + count - 1] - xs[index] < width {
            first = index
            width = xs[index + count - 1] - xs[index]
        }
        var last = first + count - 1
        if let room, width > room.width {
            // Too wide to show at once: the stretch as wide as the room that holds the most.
            var best = -1.0, sum = 0.0, end = 0
            for start in 0..<count {
                if end <= start { end = start; sum = 0 }
                while end < start + count, xs[end] - xs[start] <= room.width {
                    sum += sorted[end % count].weight
                    end += 1
                }
                if sum > best {
                    best = sum
                    first = start
                    last = end - 1
                }
                sum -= sorted[start].weight
            }
        }
        // The stretch's points: x round the world twice, as above.
        var chosen = (first...last).map { (x: xs[$0], y: sorted[$0 % count].point.y, weight: sorted[$0 % count].weight) }
        if let room, let top = chosen.map(\.y).min(), let bottom = chosen.map(\.y).max(), bottom - top > room.height {
            // Too tall to show at once: the band as tall as the room that holds the most.
            chosen.sort { $0.y < $1.y }
            var best = -1.0, sum = 0.0, end = 0, band = 0..<1
            for start in chosen.indices {
                if end <= start { end = start; sum = 0 }
                while end < chosen.count, chosen[end].y - chosen[start].y <= room.height {
                    sum += chosen[end].weight
                    end += 1
                }
                if sum > best {
                    best = sum
                    band = start..<end
                }
                sum -= chosen[start].weight
            }
            chosen = Array(chosen[band])
        }
        let left = chosen.map(\.x).min() ?? 0, right = chosen.map(\.x).max() ?? 0
        let top = chosen.map(\.y).min() ?? 0, bottom = chosen.map(\.y).max() ?? 0
        var rect = MKMapRect(x: left, y: top, width: right - left, height: bottom - top)
        let least = world / 120
        if rect.width < least { rect = rect.insetBy(dx: -(least - rect.width) / 2, dy: 0) }
        if rect.height < least { rect = rect.insetBy(dx: 0, dy: -(least - rect.height) / 2) }
        return rect
    }

    /// Called as the view is laid out: the first fit waits for a size, and a map the person hasn't moved is fitted
    /// again when its size changes.
    func didLayout() {
        let size = mapView.bounds.size
        guard size.width > 20, size.height > 20, size != lastSize else { return }
        lastSize = size
        if !hasFitted {
            #if DEBUG
            // `-GDMapRegion 50.1,8.7,6`: the map starts there (latitude, longitude and how many degrees across), as if
            // the person had moved it.
            if let parts = UserDefaults.standard.string(forKey: "GDMapRegion")?.split(separator: ",")
                .compactMap({ Double($0.trimmingCharacters(in: .whitespaces)) }), parts.count == 3 {
                hasFitted = true
                userMoved = true
                mapView.setRegion(MKCoordinateRegion(center: CLLocationCoordinate2D(latitude: parts[0], longitude: parts[1]),
                                                     span: MKCoordinateSpan(latitudeDelta: parts[2], longitudeDelta: parts[2])), animated: false)
                return
            }
            #endif
            fit(animated: false)
        } else if !userMoved {
            fit(animated: false)
        }
    }

    // MARK: Zooming

    /// Zooms in (a factor over 1) or out, about a point of the map view (its middle when nil), keeping the place under
    /// that point where it is.
    func zoom(by factor: Double, about point: CGPoint? = nil, animated: Bool = true) {
        guard factor > 0, mapView.bounds.width > 0 else { return }
        userMoved = true
        // By the map's rectangle rather than the camera's height: far out, MapKit's camera looks at a curved world, and
        // half the height isn't half the map.
        let rect = mapView.visibleMapRect, world = MKMapSize.world.width
        var anchor = point.map { MKMapPoint(mapView.convert($0, toCoordinateFrom: mapView)) } ?? MKMapPoint(x: rect.midX, y: rect.midY)
        // Where the map shows the 180th meridian, the point may be a world away from the rectangle's numbers.
        if anchor.x < rect.minX - world / 2 { anchor.x += world } else if anchor.x > rect.maxX + world / 2 { anchor.x -= world }
        mapView.setVisibleMapRect(MKMapRect(x: anchor.x - (anchor.x - rect.minX) / factor, y: anchor.y - (anchor.y - rect.minY) / factor,
                                            width: rect.width / factor, height: rect.height / factor), animated: animated && animates)
    }

    // MARK: Turning

    /// Turns the map to face north again (the compass, clicked).
    func turnNorth() {
        turn(to: 0, animated: animates)
    }

    /// Turns the map so `heading` (degrees clockwise from north) is at the top, keeping its middle where it is.
    func turn(to heading: Double, animated: Bool) {
        let heading = (heading.truncatingRemainder(dividingBy: 360) + 360).truncatingRemainder(dividingBy: 360)
        guard let camera = mapView.camera.copy() as? MKMapCamera, abs(camera.heading - heading) > 0.01 else { return }
        // The person turned it, as with MapKit's own compass: the map isn't fitted to the places again by itself.
        userMoved = true
        camera.heading = heading
        mapView.setCamera(camera, animated: animated)
    }

    // MARK: Pointing and clicking

    /// What's under a point of the map view: the place (its marker or its name), bubble or home nearest it. A place or a
    /// bubble wins over home, which lies under the lines' ends.
    func hit(at point: CGPoint) -> MapHit? {
        var best: (hit: MapHit, distance: CGFloat)?
        var homeHit = false
        var seen = Set<ObjectIdentifier>()
        func consider(_ view: MKAnnotationView, _ hit: MapHit, radius: CGFloat, name: CGRect? = nil) {
            guard seen.insert(ObjectIdentifier(view)).inserted, Self.isShowing(view) else { return }
            if let name, name.contains(point) {
                best = (hit, 0)
                return
            }
            let frame = placed(view.bounds, in: view)
            let distance = hypot(point.x - frame.midX, point.y - frame.midY)
            guard distance <= radius, distance < (best?.distance ?? .infinity) else { return }
            best = (hit, distance)
        }
        func members(_ cluster: MKClusterAnnotation) -> [String] {
            cluster.memberAnnotations.compactMap { ($0 as? PlaceAnnotation)?.key }
        }
        for annotation in mapView.annotations {
            switch annotation {
            case let cluster as MKClusterAnnotation:
                guard let view = mapView.view(for: cluster) else { continue }
                consider(view, .cluster(members(cluster)), radius: max(view.bounds.width / 2, 14))
            case let place as PlaceAnnotation:
                guard let view = mapView.view(for: place) as? PlaceMarkerView else { continue }
                if let cluster = view.cluster, let clustered = cluster.annotation as? MKClusterAnnotation {
                    consider(cluster, .cluster(members(clustered)), radius: max(cluster.bounds.width / 2, 14))
                } else {
                    consider(view, .place(place.key), radius: max(place.look.diameter / 2 + 5, 11),
                             name: view.shownNameFrame.map { placed($0, in: view) })
                }
            case is HomeAnnotation:
                guard let view = mapView.view(for: annotation), Self.isShowing(view) else { continue }
                let frame = placed(view.bounds, in: view)
                homeHit = homeHit || hypot(point.x - frame.midX, point.y - frame.midY) <= frame.width / 2
            default:
                continue
            }
        }
        return best?.hit ?? (homeHit ? .home : nil)
    }

    /// The same, for a point of the SwiftUI view the map fills (which counts from its top left).
    func hit(atViewPoint point: CGPoint) -> MapHit? {
        guard let container else { return nil }
        return hit(at: mapView.convert(point, from: container))
    }

    @objc private func clicked(_ recognizer: NSClickGestureRecognizer) {
        // The second click of a double click zooms (MapKit does that): the first one has done the choosing.
        if let event = NSApp.currentEvent, event.clickCount > 1 { return }
        let point = recognizer.location(in: mapView)
        // MapKit's own controls and its Legal link take their clicks themselves.
        if let superview = mapView.superview, let target = mapView.hitTest(mapView.convert(point, to: superview)),
           target is NSControl || !target.isDescendant(of: mapView) {
            return
        }
        let flags = NSApp.currentEvent?.modifierFlags ?? []
        click(at: point, extending: flags.contains(.command) || flags.contains(.shift))
    }

    /// A click at a point of the map view: a place is chosen (or added, or taken out), a bubble opens out into its places,
    /// and the empty map chooses none.
    func click(at point: CGPoint, extending: Bool) {
        switch hit(at: point) {
        case let .place(key)?:
            actions.choose(key, extending)
        case let .cluster(keys)?:
            let members = keys.compactMap { annotations[$0] }
            guard !members.isEmpty else { return }
            userMoved = true
            mapView.showAnnotations(members, animated: animates)
        case .home?:
            break
        case nil:
            actions.choose(nil, extending)
        }
    }

    /// The right-click menu at a point of the map view: Set My Location Here (rounded to a hundredth of a degree, about
    /// a kilometre), Find My Location Automatically, and the map's style.
    func menu(at point: CGPoint) -> NSMenu {
        let coordinate = mapView.convert(point, toCoordinateFrom: mapView)
        let menu = NSMenu()
        menu.autoenablesItems = false
        menu.addItem(closureMenuItem("Set My Location Here") { [weak self] in
            guard CLLocationCoordinate2DIsValid(coordinate) else { return }
            self?.actions.setLocation(coordinate)
        })
        let region = closureMenuItem("Find My Location Automatically") { [weak self] in self?.actions.useRegion?() }
        region.isEnabled = actions.useRegion != nil
        menu.addItem(region)
        menu.addItem(.separator())
        let styles = NSMenuItem(title: "Map Style", action: nil, keyEquivalent: "")
        let submenu = NSMenu(title: "Map Style")
        for style in MonitorMapStyle.allCases {
            let item = closureMenuItem(style.title) { [weak self] in self?.actions.setStyle(style) }
            item.state = content.style == style ? .on : .off
            submenu.addItem(item)
        }
        styles.submenu = submenu
        menu.addItem(styles)
        return menu
    }

    // MARK: VoiceOver

    /// The map for VoiceOver: what it shows, each place as a button, the busiest first (even those in a bubble), then
    /// the map view itself, with MapKit's own parts (WorldMapView's compass and zoom buttons follow).
    func accessibilityElements(in container: MapContainerView) -> [Any] {
        summaryElement.setAccessibilityParent(container)
        summaryElement.setAccessibilityValue(content.summary)
        var elements: [Any] = [summaryElement]
        var kept: [String: MapPlaceElement] = [:]
        for place in content.places {
            let element = placeElements[place.id] ?? MapPlaceElement(key: place.id, controller: self)
            element.setAccessibilityParent(container)
            element.setAccessibilityLabel(place.spokenTitle)
            element.setAccessibilitySelected(content.chosen.contains(place.id))
            kept[place.id] = element
            elements.append(element)
        }
        placeElements = kept
        elements.append(mapView)
        return elements
    }

    /// Where a place is on screen, for VoiceOver's cursor: its marker, or the bubble it's in; the map, when it's off the
    /// part shown.
    func screenFrame(ofPlace key: String) -> NSRect {
        guard let window = mapView.window else { return .zero }
        var rect = mapView.bounds
        if let annotation = annotations[key], let marker = mapView.view(for: annotation) as? PlaceMarkerView {
            if let cluster = marker.cluster, Self.isShowing(cluster) {
                rect = placed(cluster.bounds, in: cluster)
            } else if Self.isShowing(marker) {
                rect = placed(marker.dotFrame.insetBy(dx: -4, dy: -4), in: marker)
            }
        }
        return window.convertToScreen(mapView.convert(rect, to: nil))
    }

    /// A rectangle of a marker or bubble, in the map view's points, at its place as the map is laid out now: MapKit
    /// moves its views there only as it draws, so they can lag behind (while the map changes, or isn't on screen).
    func placed(_ rect: CGRect, in view: MKAnnotationView) -> CGRect {
        let drawn = view.convert(rect, to: mapView)
        guard let annotation = view.annotation else { return drawn }
        let frame = view.convert(view.bounds, to: mapView), center = mapView.convert(annotation.coordinate, toPointTo: mapView)
        return drawn.offsetBy(dx: center.x + view.centerOffset.x - frame.midX, dy: center.y + view.centerOffset.y - frame.midY)
    }

    // MARK: Listening

    /// Listens, while the map is in a window, for what the person does over it: ⌘-scrolling zooms about the pointer
    /// (scrolling alone is MapKit's), and anything that moves the map keeps it from being fitted again by itself.
    func listen(_ on: Bool) {
        if on, eventMonitor == nil {
            eventMonitor = NSEvent.addLocalMonitorForEvents(matching: [.scrollWheel, .magnify, .rotate, .smartMagnify, .leftMouseDown,
                                                                       .leftMouseDragged, .rightMouseDragged, .otherMouseDragged, .keyDown]) { [weak self] event in
                let handled = MainActor.assumeIsolated { self?.handle(event) == true }
                return handled ? nil : event
            }
        } else if !on, let eventMonitor {
            NSEvent.removeMonitor(eventMonitor)
            self.eventMonitor = nil
        }
    }

    private func handle(_ event: NSEvent) -> Bool {
        guard let window = mapView.window, event.window === window, !mapView.isHiddenOrHasHiddenAncestor else { return false }
        if event.type == .keyDown {
            if window.firstResponder === mapView { lastInteraction = Date() }
            return false
        }
        let point = mapView.convert(event.locationInWindow, from: nil)
        guard mapView.bounds.contains(point), let content = window.contentView,
              content.hitTest(content.convert(event.locationInWindow, from: nil))?.isDescendant(of: mapView) == true else { return false }
        lastInteraction = Date()
        // Clicked, the map takes the keyboard, for + and −.
        if event.type == .leftMouseDown, window.firstResponder !== mapView { window.makeFirstResponder(mapView) }
        if event.type == .scrollWheel, event.modifierFlags.contains(.command) {
            // Fingers or wheel away from you zoom in, whichever way scrolling is set to go.
            let away = event.isDirectionInvertedFromDevice ? -event.scrollingDeltaY : event.scrollingDeltaY
            let delta = away * (event.hasPreciseScrollingDeltas ? 0.01 : 0.1)
            zoom(by: exp(min(max(delta, -0.7), 0.7)), about: point, animated: false)
            return true
        }
        return false
    }

    // MARK: MKMapViewDelegate

    func mapView(_ mapView: MKMapView, viewFor annotation: MKAnnotation) -> MKAnnotationView? {
        switch annotation {
        case let place as PlaceAnnotation:
            let view = mapView.dequeueReusableAnnotationView(withIdentifier: PlaceMarkerView.reuseIdentifier, for: place)
            // MapKit forgets a reused marker's bubble: without it, a marker it meets is hidden instead of gathered with it.
            view.clusteringIdentifier = PlaceMarkerView.clusteringIdentifier
            (view as? PlaceMarkerView)?.refresh()
            return view
        case let cluster as MKClusterAnnotation:
            let view = mapView.dequeueReusableAnnotationView(withIdentifier: MKMapViewDefaultClusterAnnotationViewReuseIdentifier, for: cluster)
            (view as? PlaceClusterView)?.refresh()
            return view
        case let home as HomeAnnotation:
            return mapView.dequeueReusableAnnotationView(withIdentifier: HomeMarkerView.reuseIdentifier, for: home)
        default:
            return nil
        }
    }

    func mapView(_ mapView: MKMapView, rendererFor overlay: MKOverlay) -> MKOverlayRenderer {
        guard let line = overlay as? MKPolyline, let look = lineLooks[ObjectIdentifier(line)] else { return MKOverlayRenderer(overlay: overlay) }
        let renderer = MKPolylineRenderer(polyline: line)
        var color = look.state.colorNS
        mapView.effectiveAppearance.performAsCurrentDrawingAppearance {
            color = look.state.colorNS.usingColorSpace(.sRGB) ?? look.state.colorNS
        }
        renderer.strokeColor = color.withAlphaComponent(look.alpha)
        renderer.lineWidth = look.lineWidth
        renderer.lineCap = .round
        return renderer
    }

    func mapView(_ mapView: MKMapView, didAdd views: [MKAnnotationView]) {
        layoutNamesSoon()
    }

    func mapViewDidChangeVisibleRegion(_ mapView: MKMapView) {
        guard !isMeasuring else { return }
        layoutNames()
        let heading = mapView.camera.heading
        if abs(hover.heading - heading) > 0.1 { hover.heading = heading }
    }

    func mapView(_ mapView: MKMapView, regionDidChangeAnimated animated: Bool) {
        guard !isMeasuring else { return }
        // A change of region soon after the person did something over the map is theirs.
        if Date().timeIntervalSince(lastInteraction) < 2 { userMoved = true }
        hover.hit = nil
        updateScale()
        layoutNames()
        // MapKit gathers markers into bubbles a moment after the map stops: the names follow.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { [weak self] in
            MainActor.assumeIsolated { self?.layoutNames() }
        }
    }

    /// MapKit's scale, at the top left, only zoomed in to a country or closer, however big the map: further out one scale
    /// can't hold for the whole map. The notes go under it while it shows.
    private func updateScale() {
        // Map points for each point of the view: zoomed in so far that the world would be over 10,000 points across.
        let across = mapView.visibleMapRect.width / max(mapView.bounds.width, 1)
        let shows = hasFitted && mapView.bounds.width > 20 && across > 0 && across < MKMapSize.world.width / 10_000
        if mapView.showsScale != shows { mapView.showsScale = shows }
        if hover.showsScale != shows { hover.showsScale = shows }
    }

    #if DEBUG
    private func chooseDebugPlaces() {
        guard let names = Self.debugPlaces, !content.places.isEmpty else { return }
        let keys = names.compactMap { name in content.places.first { $0.title == name || $0.location.place?.city == name }?.id }
        // The sample's places come in over its first seconds.
        guard keys.count == names.count else { return }
        Self.debugPlaces = nil
        DispatchQueue.main.async { [weak self] in
            MainActor.assumeIsolated {
                for (index, key) in keys.enumerated() { self?.actions.choose(key, index > 0) }
            }
        }
    }
    #endif
}

/// What the pointer is over, and what the overlays follow as the map moves, apart from the map's controller so following
/// them doesn't work out the map again.
@MainActor @Observable
final class MapHoverModel {
    var hit: MapHit?
    /// Where the pointer is, in the SwiftUI view's points.
    var point = CGPoint.zero
    /// Whether MapKit's scale shows at the top left, where the notes go under it.
    var showsScale = false
    /// Which way the map is turned, in degrees clockwise from north: the compass's needle turns the other way.
    var heading: Double = 0
}

// MARK: - The views

/// Holds the map view, with WorldMapView's rounded corners; flipped, so its points are the SwiftUI view's. For VoiceOver
/// it's the map: what it shows, each place as a button, then the map view itself.
final class MapContainerView: NSView {
    weak var controller: PlacesMapController?

    override init(frame: NSRect) {
        super.init(frame: frame)
        // MapKit draws in layers of its own, so the map's corners are cut here, in AppKit, rather than left to SwiftUI.
        wantsLayer = true
        layer?.cornerRadius = WorldMapView.cornerRadius
        layer?.cornerCurve = .continuous
        layer?.masksToBounds = true
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var isFlipped: Bool { true }

    override func layout() {
        super.layout()
        if controller?.container === self { controller?.didLayout() }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        controller?.placeMap()
    }

    override func isAccessibilityElement() -> Bool { true }
    override func accessibilityRole() -> NSAccessibility.Role? { .group }
    override func accessibilityLabel() -> String? { "Map" }

    override func accessibilityChildren() -> [Any]? {
        guard let controller, controller.container === self else { return [] }
        return controller.accessibilityElements(in: self)
    }

    override func accessibilityCustomActions() -> [NSAccessibilityCustomAction]? {
        guard let controller else { return nil }
        return [
            NSAccessibilityCustomAction(name: "Zoom In") { [weak controller] in controller?.zoom(by: 2); return true },
            NSAccessibilityCustomAction(name: "Zoom Out") { [weak controller] in controller?.zoom(by: 0.5); return true },
            NSAccessibilityCustomAction(name: "Show All") { [weak controller] in controller?.showAll(); return true },
        ]
    }
}

/// What the map shows, for VoiceOver: said before its places. (AppKit's accessibility elements aren't tied to the main
/// actor, but VoiceOver asks on the main thread.)
nonisolated final class MapSummaryElement: NSAccessibilityElement {
    override init() {
        super.init()
        setAccessibilityRole(.staticText)
    }

    override func accessibilityFrame() -> NSRect {
        guard let view = accessibilityParent() as? NSView else { return .zero }
        return MainActor.assumeIsolated {
            guard let window = view.window else { return .zero }
            return window.convertToScreen(view.convert(view.bounds, to: nil))
        }
    }
}

/// A place, for VoiceOver: a button that does what clicking its marker does, with an action that adds it to the places
/// chosen or takes it out.
nonisolated final class MapPlaceElement: NSAccessibilityElement {
    let key: String
    private weak var controller: PlacesMapController?

    init(key: String, controller: PlacesMapController) {
        self.key = key
        self.controller = controller
        super.init()
        setAccessibilityRole(.button)
    }

    override func accessibilityPerformPress() -> Bool {
        guard let controller else { return false }
        let key = key
        MainActor.assumeIsolated { controller.actions.choose(key, false) }
        return true
    }

    override func accessibilityCustomActions() -> [NSAccessibilityCustomAction]? {
        let name = isAccessibilitySelected() ? "Remove from the Places Chosen" : "Add to the Places Chosen"
        let key = key, controller = controller
        return [NSAccessibilityCustomAction(name: name) { [weak controller] in
            guard let controller else { return false }
            MainActor.assumeIsolated { controller.actions.choose(key, true) }
            return true
        }]
    }

    override func accessibilityFrame() -> NSRect {
        guard let controller else { return .zero }
        let key = key
        return MainActor.assumeIsolated { controller.screenFrame(ofPlace: key) }
    }
}

/// The map view: + and − zoom while it has the keyboard, and right-clicking offers to set this Mac's place there and
/// the map's style.
final class PlacesMKMapView: MKMapView {
    weak var controller: PlacesMapController?

    override var acceptsFirstResponder: Bool { true }

    override func keyDown(with event: NSEvent) {
        let plain = event.modifierFlags.intersection([.command, .control, .option]).isEmpty
        switch event.charactersIgnoringModifiers {
        case "+"? where plain, "="? where plain:
            controller?.zoom(by: 2)
        case "-"? where plain, "−"? where plain, "_"? where plain:
            controller?.zoom(by: 0.5)
        default:
            super.keyDown(with: event)
        }
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        controller?.menu(at: convert(event.locationInWindow, from: nil))
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        controller?.appearanceChanged()
    }
}

/// The SwiftUI side of the map view.
struct PlacesMapView: NSViewRepresentable {
    let controller: PlacesMapController
    let content: PlacesMapController.Content
    let actions: PlacesMapController.Actions

    func makeNSView(context: Context) -> MapContainerView {
        controller.actions = actions
        controller.update(content)
        return controller.makeContainer()
    }

    func updateNSView(_ view: MapContainerView, context: Context) {
        controller.actions = actions
        controller.update(content)
    }
}

// MARK: - Annotations

/// How a place's marker is drawn: it's drawn again only when this changes.
struct MarkerLook: Equatable {
    var diameter: CGFloat = 9
    var state: MapPlace.State = .idle
    var isCountryOnly = false
    var isChosen = false
    var isDimmed = false
    /// Its share of the busiest place's traffic: the busier, the higher it's drawn and the sooner its name shows.
    var share: Double = 0
    /// The name it carries, for one of the busier places.
    var name: String?

    static func == (a: MarkerLook, b: MarkerLook) -> Bool {
        a.diameter == b.diameter && a.state == b.state && a.isCountryOnly == b.isCountryOnly && a.isChosen == b.isChosen
            && a.isDimmed == b.isDimmed && a.name == b.name && (a.share * 20).rounded() == (b.share * 20).rounded()
    }
}

/// How a line is drawn.
struct LineLook: Equatable {
    enum Emphasis { case normal, dimmed, chosen }
    var state: MapPlace.State
    var emphasis: Emphasis
    var width: CGFloat

    var alpha: CGFloat {
        switch emphasis {
        case .normal: state == .denied ? 0.92 : 0.8
        case .dimmed: 0.16
        case .chosen: 1
        }
    }

    /// Denied lines never thin, so they read as red at a glance; chosen ones thicker.
    var lineWidth: CGFloat { (state == .denied ? max(width + 0.6, 2.4) : width) + (emphasis == .chosen ? 1 : 0) }
}

/// A place, as MapKit keeps it. Its coordinate is its key, so it never moves; what's drawn changes in place.
final class PlaceAnnotation: NSObject, MKAnnotation {
    let key: String
    nonisolated let coordinate: CLLocationCoordinate2D
    nonisolated let title: String?
    var place: MapPlace
    var look: MarkerLook

    init(place: MapPlace, look: MarkerLook) {
        key = place.id
        coordinate = place.coordinate
        title = place.title
        self.place = place
        self.look = look
    }
}

/// This Mac's place.
final class HomeAnnotation: NSObject, MKAnnotation {
    nonisolated let coordinate: CLLocationCoordinate2D
    nonisolated let title: String? = "This Mac"

    init(coordinate: CLLocationCoordinate2D) {
        self.coordinate = coordinate
    }
}

/// A place's marker: a dot sized by its traffic, green while active, blue-grey when idle, red when everything there
/// was denied; a hollow ring for a place known only as a country; ringed in GuardDog's orange when chosen, faint while
/// other places are. One of the busier places carries its name beside it, when there's room. Nearby markers merge
/// into a bubble when the map is zoomed out.
final class PlaceMarkerView: MKAnnotationView {
    static let reuseIdentifier = "GuardDogPlace"
    static let clusteringIdentifier = "GuardDogPlaces"
    /// Room for the biggest dot: what MapKit gathers into bubbles by.
    static let side: CGFloat = 28

    enum NameSide { case right, left }

    private(set) var look = MarkerLook()
    private let nameLabel = PlaceNameLabel()
    private var nameSide: NameSide?

    override init(annotation: MKAnnotation?, reuseIdentifier: String?) {
        super.init(annotation: annotation, reuseIdentifier: reuseIdentifier)
        frame = CGRect(x: 0, y: 0, width: Self.side, height: Self.side)
        clusteringIdentifier = Self.clusteringIdentifier
        collisionMode = .circle
        canShowCallout = false
        // Clicks are the map's to handle (PlacesMapController.click): MapKit's own selection would choose one place at a
        // time and open a callout.
        isEnabled = false
        // The name and the chosen ring reach past the marker, which MapKit gathers into bubbles by its frame alone.
        clipsToBounds = false
        nameLabel.isHidden = true
        addSubview(nameLabel)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    // VoiceOver has the map's buttons for the places instead.
    override func isAccessibilityElement() -> Bool { false }

    override func prepareForDisplay() {
        super.prepareForDisplay()
        clusteringIdentifier = Self.clusteringIdentifier
        refresh()
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        showName(nil)
    }

    /// Takes the annotation's look, and is drawn again if it changed.
    func refresh() {
        guard let place = annotation as? PlaceAnnotation else { return }
        // Where markers meet, MapKit gathers them into a bubble, and otherwise shows the busiest; the chosen ones are
        // drawn over the rest.
        displayPriority = MKFeatureDisplayPriority(rawValue: Float(500 + 240 * place.look.share))
        zPriority = place.look.isChosen ? .max : MKAnnotationViewZPriority(rawValue: Float(500 + 400 * place.look.share))
        guard place.look != look else { return }
        look = place.look
        nameLabel.text = look.name ?? ""
        nameLabel.isDimmed = look.isDimmed
        if look.name == nil { showName(nil) } else if let nameSide { showName(nameSide) }
        needsDisplay = true
    }

    /// The dot, in the view's points.
    var dotFrame: CGRect {
        CGRect(x: bounds.midX - look.diameter / 2, y: bounds.midY - look.diameter / 2, width: look.diameter, height: look.diameter)
    }

    /// Where the name goes on one side of the dot, in the view's points.
    func nameFrame(on side: NameSide) -> CGRect {
        let size = nameLabel.fittingSize
        let gap = look.diameter / 2 + (look.isChosen ? 6 : 3)
        let x = side == .right ? bounds.midX + gap : bounds.midX - gap - size.width
        return CGRect(x: x, y: bounds.midY - size.height / 2, width: size.width, height: size.height)
    }

    /// Where the name shows, when it does.
    var shownNameFrame: CGRect? { nameLabel.isHidden ? nil : nameLabel.frame }

    /// Shows the name on a side of the dot, or hides it (nil).
    func showName(_ side: NameSide?) {
        nameSide = side
        guard let side, look.name != nil else {
            nameLabel.isHidden = true
            return
        }
        nameLabel.frame = nameFrame(on: side)
        nameLabel.isHidden = false
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        context.saveGState()
        if look.isDimmed { context.setAlpha(0.34) }
        let dot = dotFrame
        let color = look.state.colorNS
        let shadow = NSShadow()
        shadow.shadowBlurRadius = 2.5
        shadow.shadowOffset = NSSize(width: 0, height: -0.5)
        shadow.shadowColor = NSColor.black.withAlphaComponent(0.3)
        NSGraphicsContext.saveGraphicsState()
        shadow.set()
        (look.isCountryOnly ? NSColor.white.withAlphaComponent(0.94) : color).setFill()
        NSBezierPath(ovalIn: dot).fill()
        NSGraphicsContext.restoreGraphicsState()
        if look.isCountryOnly {
            // Hollow: the country, not a place in it.
            let ring = NSBezierPath(ovalIn: dot.insetBy(dx: 1.6, dy: 1.6))
            ring.lineWidth = 3.2
            color.setStroke()
            ring.stroke()
        } else {
            let edge = NSBezierPath(ovalIn: dot.insetBy(dx: 0.75, dy: 0.75))
            edge.lineWidth = 1.5
            NSColor.white.setStroke()
            edge.stroke()
        }
        if look.isChosen {
            let ring = NSBezierPath(ovalIn: dot.insetBy(dx: -3.6, dy: -3.6))
            ring.lineWidth = 2.4
            Theme.accentNS.setStroke()
            ring.stroke()
        }
        context.restoreGState()
    }
}

/// A busier place's name, in a small capsule beside its marker.
final class PlaceNameLabel: NSView {
    private static let font = NSFont.systemFont(ofSize: 10.5, weight: .semibold)

    var text = "" {
        didSet { if text != oldValue { needsDisplay = true } }
    }

    var isDimmed = false {
        didSet { if isDimmed != oldValue { alphaValue = isDimmed ? 0.45 : 1 } }
    }

    override var fittingSize: NSSize {
        let width = (text as NSString).size(withAttributes: [.font: Self.font]).width
        return NSSize(width: ceil(width) + 16, height: 21)
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        // Inset, so the shadow fits.
        let capsule = bounds.insetBy(dx: 2, dy: 2.5)
        let shadow = NSShadow()
        shadow.shadowBlurRadius = 2
        shadow.shadowOffset = NSSize(width: 0, height: -0.5)
        shadow.shadowColor = NSColor.black.withAlphaComponent(0.25)
        NSGraphicsContext.saveGraphicsState()
        shadow.set()
        Theme.surfaceNS.setFill()
        NSBezierPath(roundedRect: capsule, xRadius: capsule.height / 2, yRadius: capsule.height / 2).fill()
        NSGraphicsContext.restoreGraphicsState()
        let string = NSAttributedString(string: text, attributes: [.font: Self.font, .foregroundColor: Theme.textPrimaryNS])
        let size = string.size()
        string.draw(at: CGPoint(x: capsule.midX - size.width / 2, y: capsule.midY - size.height / 2))
    }
}

/// Places drawn as one when the map is zoomed out: how many, in a bubble whose ring shows how many of them are active,
/// idle and denied. Clicking it zooms to them.
final class PlaceClusterView: MKAnnotationView {
    private struct Look: Equatable {
        var count = 0
        var active = 0
        var idle = 0
        var denied = 0
        var isChosen = false
        var isDimmed = false
    }

    private var look = Look()

    override init(annotation: MKAnnotation?, reuseIdentifier: String?) {
        super.init(annotation: annotation, reuseIdentifier: reuseIdentifier)
        collisionMode = .circle
        displayPriority = .required
        canShowCallout = false
        isEnabled = false
        clipsToBounds = false
        frame = CGRect(x: 0, y: 0, width: 30, height: 30)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override func isAccessibilityElement() -> Bool { false }

    override func prepareForDisplay() {
        super.prepareForDisplay()
        refresh()
    }

    /// Counts its places again, and is drawn again if anything changed.
    func refresh() {
        guard let cluster = annotation as? MKClusterAnnotation else { return }
        let members = cluster.memberAnnotations.compactMap { $0 as? PlaceAnnotation }
        var next = Look(count: members.count)
        for member in members {
            switch member.look.state {
            case .active: next.active += 1
            case .idle: next.idle += 1
            case .denied: next.denied += 1
            }
            if member.look.isChosen { next.isChosen = true }
        }
        next.isDimmed = !next.isChosen && members.contains { $0.look.isDimmed }
        zPriority = next.isChosen ? .max : .defaultUnselected
        guard next != look else { return }
        look = next
        let side = 28 + min(14, 3.5 * log2(CGFloat(max(look.count, 1))))
        frame.size = CGSize(width: side, height: side)
        needsDisplay = true
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let context = NSGraphicsContext.current?.cgContext, look.count > 0 else { return }
        context.saveGState()
        if look.isDimmed { context.setAlpha(0.4) }
        let side = min(bounds.width, bounds.height) - 3
        let circle = CGRect(x: bounds.midX - side / 2, y: bounds.midY - side / 2, width: side, height: side)
        let shadow = NSShadow()
        shadow.shadowBlurRadius = 3
        shadow.shadowOffset = NSSize(width: 0, height: -0.5)
        shadow.shadowColor = NSColor.black.withAlphaComponent(0.3)
        NSGraphicsContext.saveGraphicsState()
        shadow.set()
        Theme.surfaceNS.setFill()
        NSBezierPath(ovalIn: circle).fill()
        NSGraphicsContext.restoreGraphicsState()
        // The ring: a share for each state, from the top, clockwise.
        let center = CGPoint(x: circle.midX, y: circle.midY)
        let radius = side / 2 - 2.2
        var start: CGFloat = 90
        for (count, color) in [(look.active, Theme.allowedNS), (look.idle, Theme.mapIdleNS), (look.denied, Theme.deniedNS)] where count > 0 {
            let sweep = 360 * CGFloat(count) / CGFloat(look.count)
            let arc = NSBezierPath()
            arc.appendArc(withCenter: center, radius: radius, startAngle: start, endAngle: start - sweep, clockwise: true)
            arc.lineWidth = 4
            color.setStroke()
            arc.stroke()
            start -= sweep
        }
        if look.isChosen {
            let ring = NSBezierPath(ovalIn: circle.insetBy(dx: -3, dy: -3))
            ring.lineWidth = 2.4
            Theme.accentNS.setStroke()
            ring.stroke()
        }
        let text = NSAttributedString(string: "\(look.count)", attributes: [
            .font: NSFont.systemFont(ofSize: look.count > 99 ? 10 : 11.5, weight: .bold),
            .foregroundColor: Theme.textPrimaryNS,
        ])
        let size = text.size()
        text.draw(at: CGPoint(x: center.x - size.width / 2, y: center.y - size.height / 2))
        context.restoreGState()
    }
}

/// This Mac: a laptop in GuardDog's orange, in a white circle, where the lines start.
final class HomeMarkerView: MKAnnotationView {
    static let reuseIdentifier = "GuardDogHome"

    override init(annotation: MKAnnotation?, reuseIdentifier: String?) {
        super.init(annotation: annotation, reuseIdentifier: reuseIdentifier)
        frame = CGRect(x: 0, y: 0, width: 34, height: 34)
        collisionMode = .none
        displayPriority = .required
        zPriority = .max
        canShowCallout = false
        isEnabled = false
        clipsToBounds = false
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override func isAccessibilityElement() -> Bool { false }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        let circle = bounds.insetBy(dx: 3, dy: 3)
        let shadow = NSShadow()
        shadow.shadowBlurRadius = 4
        shadow.shadowOffset = NSSize(width: 0, height: -1)
        shadow.shadowColor = NSColor.black.withAlphaComponent(0.32)
        NSGraphicsContext.saveGraphicsState()
        shadow.set()
        NSColor.white.setFill()
        NSBezierPath(ovalIn: circle).fill()
        NSGraphicsContext.restoreGraphicsState()
        let orange = Theme.accentNS.usingColorSpace(.sRGB) ?? Theme.accentNS
        let configuration = NSImage.SymbolConfiguration(pointSize: 13.5, weight: .semibold).applying(.init(paletteColors: [orange]))
        guard let symbol = NSImage(systemSymbolName: "laptopcomputer", accessibilityDescription: nil)?.withSymbolConfiguration(configuration) else { return }
        let size = symbol.size
        symbol.draw(in: CGRect(x: circle.midX - size.width / 2, y: circle.midY - size.height / 2, width: size.width, height: size.height))
    }
}
