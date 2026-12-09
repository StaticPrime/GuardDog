import AppKit
import GuardDogKit
import SwiftUI

/// The world, offline: every country outlined (Natural Earth's map, in the Equal Earth projection), and a line from
/// this Mac's place to each country the listed connections reached — green while active, blue-grey when idle, red when
/// everything to it was denied. With something chosen in the list, only its countries. Clicking a country shows only
/// its connections; clicking the sea shows them all again. Pinching, ⌘-scrolling or the + and − buttons zoom in; once
/// zoomed, dragging or scrolling moves the map.
struct WorldMapView: View {
    let monitor: MonitorModel
    let settings: AppSettings
    @State private var hovered: String?
    @State private var pointer: CGPoint?
    @State private var camera = MapCamera()

    var body: some View {
        if let map = monitor.geo.map {
            GeometryReader { geometry in
                // Drawing, hovering, clicking and "Set My Location Here" all go through the same zoomed frame.
                let frame = camera.frame(in: geometry.size)
                let stats = countryStats
                let home = monitor.geo.home(chosen: settings.mapLocation)
                Canvas { context, _ in
                    draw(map, in: frame, stats: stats, home: home, context: &context)
                }
                .clipped()
                .onAppear { camera.resize(geometry.size) }
                .onChange(of: geometry.size) { _, size in camera.resize(size) }
                .onContinuousHover { phase in
                    switch phase {
                    case let .active(point):
                        pointer = point
                        camera.pointer = point
                        hovered = country(at: point, in: frame, map: map)?.code
                    case .ended:
                        hovered = nil
                        camera.pointer = nil
                    }
                }
                .onTapGesture { point in
                    monitor.toggleCountryFilter(country(at: point, in: frame, map: map)?.code)
                }
                .simultaneousGesture(
                    DragGesture(minimumDistance: 4)
                        .onChanged { camera.drag(by: $0.translation) }
                        .onEnded { _ in camera.endDrag() }
                )
                .contextMenu {
                    Button("Set My Location Here") {
                        guard let pointer, let place = unitPlace(pointer, in: frame) else { return }
                        settings.myLocation = [(place.longitude * 100).rounded() / 100, (place.latitude * 100).rounded() / 100]
                    }
                    Button("Use My Region’s Country") { settings.myLocation = nil }
                        .disabled(settings.myLocation == nil && !settings.helper.usesLocationServices)
                }
                .overlay(alignment: .topLeading) { legend(stats) }
                .overlay(alignment: .topTrailing) { zoomButtons }
                .overlay(alignment: .bottomLeading) {
                    if let hovered { HoverCountry(code: hovered, stats: stats[hovered]) }
                }
            }
            .background(Theme.canvas)
            .onAppear { camera.listen() }
            .onDisappear { camera.stopListening() }
            .accessibilityZoomAction { action in
                camera.zoom(by: action.direction == .zoomIn ? MapCamera.step : 1 / MapCamera.step)
            }
            // For VoiceOver, the map is its countries: each a button that does what clicking it does.
            .accessibilityChildren { countryButtons }
            .accessibilityLabel("World map")
            .accessibilityValue(accessibilitySummary)
        } else {
            EmptyStateView(symbol: "globe.europe.africa", title: "No Map in This Copy",
                           message: "This copy of GuardDog was built without its map and location data (Tools/fetch-data.sh downloads them).")
        }
    }

    /// The traffic of the listed (or chosen) hosts, country by country.
    private var countryStats: [String: CountryStats] {
        let hosts = monitor.selection.map { monitor.hosts(in: $0) } ?? monitor.hosts
        var stats: [String: CountryStats] = [:]
        for host in hosts {
            guard let code = host.geo?.country else { continue }
            var entry = stats[code] ?? CountryStats()
            entry.bytes += host.sent + host.received
            entry.allowed += host.verdicts.allowed
            entry.denied += host.verdicts.denied
            entry.hosts += 1
            entry.connections += host.totalConnections
            let rate = monitor.rates[host.id]
            if host.openConnections > 0 || (rate.map { $0.sent + $0.received > 0 } ?? false) { entry.isActive = true }
            stats[code] = entry
        }
        return stats
    }

    private func draw(_ map: WorldMap, in frame: CGRect, stats: [String: CountryStats], home: (longitude: Double, latitude: Double)?,
                      context: inout GraphicsContext) {
        let transform = CGAffineTransform(translationX: frame.minX, y: frame.minY).scaledBy(x: frame.width, y: frame.height)
        let busiest = Double(stats.values.map(\.bytes).max() ?? 1)
        for (code, path) in MapShapes.shared.paths(for: map) {
            let shape = path.applying(transform)
            var fill = Theme.mapLand
            if let entry = stats[code] {
                let share = busiest > 0 ? Double(entry.bytes) / busiest : 0
                fill = entry.isDeniedOnly ? Theme.denied.opacity(0.22) : Theme.accent.opacity(0.14 + 0.3 * share)
            }
            if code == hovered { fill = Theme.accent.opacity(0.5) }
            context.fill(shape, with: .color(fill))
            context.stroke(shape, with: .color(Theme.mapBorder), lineWidth: 0.5)
        }
        guard let home else { return }
        let start = Self.point(EqualEarth.unit(longitude: home.longitude, latitude: home.latitude), in: frame)
        for (code, entry) in stats.sorted(by: { $0.value.bytes < $1.value.bytes }) {
            guard let country = map.country(code) else { continue }
            let end = Self.point(country.unitLabel, in: frame)
            let share = busiest > 0 ? Double(entry.bytes) / busiest : 0
            var line = Path()
            line.move(to: start)
            let middle = CGPoint(x: (start.x + end.x) / 2, y: (start.y + end.y) / 2)
            let distance = hypot(end.x - start.x, end.y - start.y)
            line.addQuadCurve(to: end, control: CGPoint(x: middle.x, y: middle.y - distance * 0.25))
            let color: Color = entry.isDeniedOnly ? Theme.denied : (entry.isActive ? Theme.allowed : Theme.mapIdle)
            context.stroke(line, with: .color(color.opacity(0.85)), lineWidth: 1 + 2 * share)
            context.fill(Path(ellipseIn: CGRect(x: end.x - 2.5, y: end.y - 2.5, width: 5, height: 5)), with: .color(color))
        }
        context.fill(Path(ellipseIn: CGRect(x: start.x - 4.5, y: start.y - 4.5, width: 9, height: 9)), with: .color(Theme.accent))
        context.stroke(Path(ellipseIn: CGRect(x: start.x - 4.5, y: start.y - 4.5, width: 9, height: 9)), with: .color(Theme.surface), lineWidth: 1.5)
    }

    /// Zoom In, Zoom Out and (once zoomed) the whole world again.
    private var zoomButtons: some View {
        HStack(spacing: 0) {
            if camera.isZoomed {
                IconButton(symbol: "globe", help: "Show the Whole World", size: 24, iconSize: 12) { camera.reset() }
            }
            IconButton(symbol: "minus.magnifyingglass", help: "Zoom Out of the Map", size: 24, iconSize: 12, isDisabled: !camera.isZoomed) {
                camera.zoom(by: 1 / MapCamera.step)
            }
            IconButton(symbol: "plus.magnifyingglass", help: "Zoom In on the Map", size: 24, iconSize: 12,
                       isDisabled: camera.zoom >= MapCamera.range.upperBound) {
                camera.zoom(by: MapCamera.step)
            }
        }
        .padding(2)
        .background(Capsule().fill(Theme.surface.opacity(0.94)))
        .overlay(Capsule().strokeBorder(Theme.divider))
        .padding(8)
    }

    @ViewBuilder private func legend(_ stats: [String: CountryStats]) -> some View {
        HStack(spacing: 10) {
            LegendDot(color: Theme.allowed, title: "Active")
            LegendDot(color: Theme.mapIdle, title: "Idle")
            LegendDot(color: Theme.denied, title: "Denied")
            if let code = monitor.countryFilter {
                Text("Only \(Countries.flag(code)) \(Countries.name(code))").font(.gd(11, .medium)).foregroundStyle(Theme.accentText)
            } else {
                Text(stats.isEmpty ? "No countries" : (stats.count == 1 ? "1 country" : "\(stats.count) countries"))
                    .font(.gd(11)).foregroundStyle(Theme.textSecondary)
            }
        }
        // Zoomed in, the map runs under the legend: a backing keeps it readable.
        .padding(.horizontal, camera.isZoomed ? 8 : 0)
        .padding(.vertical, camera.isZoomed ? 4 : 0)
        .background(Capsule().fill(Theme.surface.opacity(camera.isZoomed ? 0.94 : 0)))
        .padding(8)
    }

    /// The largest rectangle of the projection's shape that fits, in the middle.
    static func fitted(_ size: CGSize) -> CGRect {
        let inset = size.applying(CGAffineTransform(scaleX: 1, y: 1))
        let ratio = EqualEarth.aspectRatio
        var width = inset.width - 16, height = width / ratio
        if height > inset.height - 16 {
            height = inset.height - 16
            width = height * ratio
        }
        return CGRect(x: (size.width - width) / 2, y: (size.height - height) / 2, width: max(width, 1), height: max(height, 1))
    }

    static func point(_ unit: (x: Double, y: Double), in frame: CGRect) -> CGPoint {
        CGPoint(x: frame.minX + unit.x * frame.width, y: frame.minY + unit.y * frame.height)
    }

    private func unitPlace(_ point: CGPoint, in frame: CGRect) -> (longitude: Double, latitude: Double)? {
        EqualEarth.inverse(unitX: (point.x - frame.minX) / frame.width, unitY: (point.y - frame.minY) / frame.height)
    }

    private func country(at point: CGPoint, in frame: CGRect, map: WorldMap) -> WorldMap.Country? {
        map.country(atUnitX: (point.x - frame.minX) / frame.width, y: (point.y - frame.minY) / frame.height)
    }

    /// How many countries are active, idle and denied (as the lines' colors show), which were denied, and the busiest.
    private var accessibilitySummary: String {
        let stats = countryStats
        guard !stats.isEmpty else { return "No countries" }
        let denied = stats.filter { $0.value.isDeniedOnly }.map { Countries.name($0.key) }.sorted()
        let active = stats.values.count { !$0.isDeniedOnly && $0.isActive }
        let idle = stats.count - active - denied.count
        var parts = [stats.count == 1 ? "1 country" : "\(stats.count) countries", "\(active) active", "\(idle) idle"]
        parts.append(denied.isEmpty ? "none denied" : "\(denied.count) denied: " + denied.joined(separator: ", "))
        let names = stats.sorted { $0.value.bytes > $1.value.bytes }.prefix(5).map { Countries.name($0.key) }
        var summary = parts.joined(separator: ", ") + ". The most traffic with " + names.joined(separator: ", ")
        if let code = monitor.countryFilter { summary += ". Only \(Countries.name(code))’s connections are listed" }
        return summary
    }

    /// The countries on the map, the busiest first: name, connections and state. Choosing one lists only its
    /// connections; choosing it again lists them all.
    @ViewBuilder private var countryButtons: some View {
        let stats = countryStats.sorted { $0.value.bytes > $1.value.bytes }
        ForEach(stats, id: \.key) { code, entry in
            let state = entry.isDeniedOnly ? "denied" : (entry.isActive ? "active" : "idle")
            let connections = entry.connections == 1 ? "1 connection" : "\(entry.connections) connections"
            Button("\(Countries.name(code)), \(connections), \(state)") { monitor.toggleCountryFilter(code) }
                .accessibilityAddTraits(monitor.countryFilter == code ? .isSelected : [])
        }
    }
}

/// How far the map is zoomed and which part it shows: at 1× the whole world, fitted in the view; up to 12× a part of
/// it. Zooming keeps the place under the pointer (or the middle, for the buttons) where it is, and the map never slides
/// out of the view.
@MainActor @Observable
final class MapCamera {
    static let range: ClosedRange<CGFloat> = 1...12
    /// What one press of + or − zooms by.
    static let step: CGFloat = 1.6

    /// How many times bigger than the whole world fitted in the view.
    private(set) var zoom: CGFloat = 1
    /// The place in the middle of the view, on the projection's unit square.
    private(set) var center = CGPoint(x: 0.5, y: 0.5)
    /// Where the pointer is over the map: what pinching and ⌘-scrolling zoom about. Nil when it's elsewhere.
    @ObservationIgnored var pointer: CGPoint?
    @ObservationIgnored private var size = CGSize.zero
    @ObservationIgnored private var dragStart: CGPoint?
    @ObservationIgnored private var monitor: Any?

    var isZoomed: Bool { zoom > 1.001 }

    /// Where the world is drawn in a view of a size: fitted, made `zoom` times bigger, with `center` in the middle.
    func frame(in size: CGSize) -> CGRect {
        let base = WorldMapView.fitted(size)
        let width = base.width * zoom, height = base.height * zoom
        return CGRect(x: size.width / 2 - center.x * width, y: size.height / 2 - center.y * height, width: width, height: height)
    }

    func resize(_ size: CGSize) {
        self.size = size
        #if DEBUG
        // `-GDMapZoom 3`: the map starts zoomed in on the North Atlantic, for snapshots.
        let start = UserDefaults.standard.double(forKey: "GDMapZoom")
        if start > 1, !isZoomed, size.width > 0 {
            zoom = min(start, Self.range.upperBound)
            center = CGPoint(x: 0.45, y: 0.3)
        }
        #endif
        clamp()
    }

    /// Zooms by a factor about a point of the view (the middle when nil).
    func zoom(by factor: CGFloat, at point: CGPoint? = nil) {
        guard size.width > 0, size.height > 0 else { return }
        let anchor = point ?? CGPoint(x: size.width / 2, y: size.height / 2)
        let old = frame(in: size)
        let unit = CGPoint(x: (anchor.x - old.minX) / old.width, y: (anchor.y - old.minY) / old.height)
        let new = min(max(zoom * factor, Self.range.lowerBound), Self.range.upperBound)
        guard new != zoom else { return }
        zoom = new
        let base = WorldMapView.fitted(size)
        center = CGPoint(x: unit.x - (anchor.x - size.width / 2) / (base.width * new), y: unit.y - (anchor.y - size.height / 2) / (base.height * new))
        clamp()
    }

    /// Moves the zoomed map by a distance in points, the way the pointer or the fingers went.
    func pan(by delta: CGSize) {
        guard isZoomed else { return }
        let base = WorldMapView.fitted(size)
        center.x -= delta.width / (base.width * zoom)
        center.y -= delta.height / (base.height * zoom)
        clamp()
    }

    /// Dragging: the map follows the pointer from where the drag began.
    func drag(by translation: CGSize) {
        guard isZoomed else { return }
        let start = dragStart ?? center
        dragStart = start
        let base = WorldMapView.fitted(size)
        center = CGPoint(x: start.x - translation.width / (base.width * zoom), y: start.y - translation.height / (base.height * zoom))
        clamp()
    }

    func endDrag() { dragStart = nil }

    func reset() {
        zoom = 1
        center = CGPoint(x: 0.5, y: 0.5)
    }

    /// Keeps the map covering the view where it's big enough to, and in the middle where it isn't.
    private func clamp() {
        guard size.width > 0, size.height > 0 else { return }
        let base = WorldMapView.fitted(size)
        let halfX = size.width / 2 / (base.width * zoom), halfY = size.height / 2 / (base.height * zoom)
        let x = halfX >= 0.5 ? 0.5 : min(max(center.x, halfX), 1 - halfX)
        let y = halfY >= 0.5 ? 0.5 : min(max(center.y, halfY), 1 - halfY)
        if x != center.x || y != center.y { center = CGPoint(x: x, y: y) }
    }

    // MARK: Pinching and scrolling

    /// Listens for pinches and scrolls while the map is shown. SwiftUI has no scroll-wheel gesture, and a view laid over
    /// the map to catch them would take its clicks and hovering, so a local event monitor does it: only for events over
    /// the map in the Monitor's window.
    func listen() {
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.scrollWheel, .magnify]) { [weak self] event in
            let handled = MainActor.assumeIsolated { self?.handle(event) == true }
            return handled ? nil : event
        }
    }

    func stopListening() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        pointer = nil
    }

    /// Pinching zooms; ⌘-scrolling zooms too (fingers or wheel away from you: in, whichever way scrolling is set to go);
    /// scrolling moves the map once it's zoomed.
    private func handle(_ event: NSEvent) -> Bool {
        guard let pointer, event.window?.windowController is MainWindowController else { return false }
        switch event.type {
        case .magnify:
            zoom(by: max(0.5, 1 + event.magnification), at: pointer)
            return true
        case .scrollWheel where event.modifierFlags.contains(.command):
            let away = event.isDirectionInvertedFromDevice ? -event.scrollingDeltaY : event.scrollingDeltaY
            let delta = away * (event.hasPreciseScrollingDeltas ? 0.01 : 0.1)
            zoom(by: exp(min(max(delta, -0.7), 0.7)), at: pointer)
            return true
        case .scrollWheel where isZoomed:
            let scale: CGFloat = event.hasPreciseScrollingDeltas ? 1 : 10
            pan(by: CGSize(width: event.scrollingDeltaX * scale, height: event.scrollingDeltaY * scale))
            return true
        default:
            return false
        }
    }
}

/// One country's share of the listed traffic.
struct CountryStats {
    var bytes: UInt64 = 0
    var allowed = 0
    var denied = 0
    var hosts = 0
    var connections = 0
    var isActive = false

    var isDeniedOnly: Bool { denied > 0 && allowed == 0 }
}

private struct LegendDot: View {
    let color: Color
    let title: String

    var body: some View {
        HStack(spacing: 4) {
            Circle().fill(color).frame(width: 7, height: 7)
            Text(title).font(.gd(11)).foregroundStyle(Theme.textSecondary)
        }
    }
}

private struct HoverCountry: View {
    let code: String
    let stats: CountryStats?

    var body: some View {
        HStack(spacing: 6) {
            Text(Countries.flag(code))
            Text(Countries.name(code)).font(.gd(11.5, .semibold)).foregroundStyle(Theme.textPrimary)
            if let stats {
                Text("\(stats.hosts) \(stats.hosts == 1 ? "host" : "hosts") · \(ByteText.string(stats.bytes))")
                    .font(.gd(11)).foregroundStyle(Theme.textSecondary).monospacedDigit()
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(Theme.surface.opacity(0.94)))
        .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous).strokeBorder(Theme.divider))
        .padding(8)
        .allowsHitTesting(false)
    }
}

/// The countries' outlines as paths on a unit square, made once.
@MainActor
final class MapShapes {
    static let shared = MapShapes()
    private var made: [(code: String, path: Path)]?

    func paths(for map: WorldMap) -> [(code: String, path: Path)] {
        if let made { return made }
        let paths = map.countries.map { country -> (String, Path) in
            var path = Path()
            for ring in country.unitRings {
                guard let first = ring.first else { continue }
                path.move(to: CGPoint(x: first.x, y: first.y))
                for point in ring.dropFirst() { path.addLine(to: CGPoint(x: point.x, y: point.y)) }
                path.closeSubpath()
            }
            return (country.code, path)
        }
        made = paths
        return paths
    }
}

extension Theme {
    static let mapLand = dynamic(light: 0xE3E8EE, dark: 0x34363B)
    static let mapBorder = dynamic(light: 0xC9D0D8, dark: 0x4A4D53)
    static let mapIdle = dynamic(light: 0x7C93B0, dark: 0x8A9BB2)
}
