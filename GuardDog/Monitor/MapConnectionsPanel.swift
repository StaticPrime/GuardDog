import AppKit
import GuardDogKit
import SwiftUI

/// Beside the map in the Monitor's Map view: the apps the Monitor lists, each opening to its hosts, with their traffic
/// and a control that allows or denies each. Over them, how many there are, Incoming Only, Denied Only, From Now and the
/// order, and what narrows the list (the app focused on, the places chosen on the map); under them, the rows chosen (if
/// any), what was sent and received and the chart, where the Map view's time is chosen.
struct MapConnectionsPanel: View {
    let app: AppModel
    @State private var options = MapPanelOptions()

    private var monitor: MonitorModel { app.monitor }

    var body: some View {
        VStack(spacing: 0) {
            header
            Rectangle().fill(Theme.divider).frame(height: 1)
            MapPanelList(app: app, options: options)
                .overlay { if monitor.apps.isEmpty { emptyState } }
            Rectangle().fill(Theme.divider).frame(height: 1)
            footer
        }
        .background(Theme.surface)
    }

    // MARK: The header

    private var header: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 2) {
                Text(counts)
                    .font(.gd(11.5, .medium)).foregroundStyle(Theme.textSecondary).monospacedDigit()
                    .lineLimit(1).minimumScaleFactor(0.8)
                    .help("The apps and hosts listed: what the search, the filters and the places chosen on the map leave")
                Spacer(minLength: 6)
                BarButton(symbol: "arrow.down.left", help: "Incoming Only: connections other computers make to this Mac",
                          isOn: monitor.direction == .incoming, action: toggleIncomingOnly)
                BarButton(symbol: "hand.raised", help: "Denied Only: connections a rule or a blocklist denied", isOn: monitor.verdict == .denied,
                          action: toggleDeniedOnly)
                BarButton(symbol: "stopwatch", help: "From Now: only what happens from now on (⌘K)", isOn: monitor.fromNow != nil,
                          action: monitor.toggleFromNow)
                BarDivider().padding(.horizontal, 3)
                Menu {
                    Picker("Order", selection: $options.order) {
                        ForEach(MapPanelOrder.allCases, id: \.self) { Text($0.title).tag($0) }
                    }
                    .pickerStyle(.inline)
                    .labelsHidden()
                } label: {
                    Image(systemName: "arrow.up.arrow.down").font(.system(size: 12))
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
                .frame(width: 24, height: 24)
                .help("Order: \(options.order.title)")
                .accessibilityLabel("Order")
                .accessibilityValue(options.order.title)
            }
            .frame(height: 24)
            if focusedApp != nil || places != nil {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 6) { capsules }
                    VStack(alignment: .leading, spacing: 4) { capsules }
                }
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(Theme.bar)
    }

    @ViewBuilder private var capsules: some View {
        if let key = focusedApp {
            let name = MapPanelText.appName(key, monitor: monitor)
            NarrowingCapsule(icon: monitor.identity(key).map { Image(nsImage: AppIcons.icon(for: $0)) }, symbol: "app", text: name,
                             help: "Focused on \(name): only its connections are listed", clearLabel: "Show All Apps", clear: showAllApps)
        }
        if let places {
            NarrowingCapsule(icon: nil, symbol: "mappin.and.ellipse", text: places,
                             help: "Only the connections to the places chosen on the map are listed", clearLabel: "Show Every Place",
                             clear: showEveryPlace)
        }
    }

    // What the header says and does (the self-test asks and does the same: SwiftUI's elements aren't there for it).

    /// The app focused on (from the inspector, Statistics or a link), if any.
    var focusedApp: String? {
        if case let .app(key) = monitor.sidebar { key } else { nil }
    }

    /// "Only Frankfurt am Main": the places chosen on the map.
    var places: String? {
        MapPanelText.places(monitor.mapPlaces, hosts: monitor.mapHosts)
    }

    /// "10 apps · 15 hosts".
    var counts: String {
        let apps = monitor.apps.count, hosts = monitor.hosts.count
        return "\(apps) \(apps == 1 ? "app" : "apps") · \(hosts) \(hosts == 1 ? "host" : "hosts")"
    }

    func toggleIncomingOnly() {
        monitor.direction = monitor.direction == .incoming ? nil : .incoming
    }

    func toggleDeniedOnly() {
        monitor.verdict = monitor.verdict == .denied ? .all : .denied
    }

    func showAllApps() {
        monitor.sidebar = .allConnections
    }

    func showEveryPlace() {
        monitor.mapPlaces = []
    }

    /// "Safari and Mail": the rows chosen, which the footer counts alone.
    var chosen: String? {
        monitor.selectionsTitle
    }

    /// The ✕ beside the rows chosen: none chosen, so the footer and the map count everything again.
    func chooseNone() {
        monitor.selections = []
    }

    private var emptyState: some View {
        let narrowed = monitor.mapPlaces.isEmpty == false || monitor.isFiltered || !monitor.search.isEmpty || focusedApp != nil
            || monitor.fromNow != nil
        return EmptyStateView(symbol: monitor.isLoadingHistory ? "clock" : "network",
                              title: monitor.isLoadingHistory ? "Loading…" : "No Connections",
                              message: monitor.isLoadingHistory ? nil
                                  : narrowed ? "Nothing listed matches what’s chosen." : "No app made or took a connection in the time shown.")
    }

    // MARK: The footer

    private var footer: some View {
        let totals = MonitorChartPanel.totals(monitor)
        let time = MonitorChartPanel.shown(monitor.page, endingAt: monitor.pageEnd)
        return VStack(spacing: 8) {
            // What the tiles and the chart count, when rows are chosen. (Here, under the list, rather than over it, so
            // choosing a row doesn't move the rows.)
            if let chosen {
                NarrowingCapsule(icon: nil, symbol: "checkmark.circle", text: chosen,
                                 help: "Only the rows chosen are counted here and shown on the map", clearLabel: "Choose None",
                                 spoken: "Chosen: \(chosen)", clear: chooseNone)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            HStack(spacing: 8) {
                TotalTile(symbol: "arrow.up", title: "Sent", bytes: totals.sent, tint: Theme.sent, text: Theme.accentText,
                          help: "Data sent in the time shown (\(time.lowercased()))")
                TotalTile(symbol: "arrow.down", title: "Received", bytes: totals.received, tint: Theme.received, text: Theme.shieldText,
                          help: "Data received in the time shown (\(time.lowercased()))")
            }
            MonitorChartPanel(monitor: monitor, compact: true)
        }
        .padding(.horizontal, 10)
        .padding(.top, 8)
        .padding(.bottom, 6)
    }
}

/// The panel's list: an outline of AppKit rows, kept by `MapPanelController`.
private struct MapPanelList: NSViewRepresentable {
    let app: AppModel
    let options: MapPanelOptions

    func makeCoordinator() -> MapPanelController {
        MapPanelController(app: app, options: options)
    }

    func makeNSView(context: Context) -> NSScrollView {
        context.coordinator.scrollView
    }

    func updateNSView(_ view: NSScrollView, context: Context) {}
}

/// What narrows the panel's list, with ✕ to stop it: the app focused on, the places chosen on the map; or what its
/// footer counts: the rows chosen.
private struct NarrowingCapsule: View {
    let icon: Image?
    let symbol: String
    let text: String
    let help: String
    let clearLabel: String
    var spoken: String?
    let clear: () -> Void

    var body: some View {
        HStack(spacing: 4) {
            Group {
                if let icon {
                    icon.resizable().frame(width: 14, height: 14)
                } else {
                    Image(systemName: symbol).font(.system(size: 10.5, weight: .semibold))
                }
            }
            .accessibilityHidden(true)
            Text(text).font(.gd(11.5, .medium)).lineLimit(1).truncationMode(.middle)
            Button(action: clear) {
                Image(systemName: "xmark.circle.fill").font(.system(size: 11))
            }
            .buttonStyle(.plain)
            .help(clearLabel)
            .accessibilityLabel(clearLabel)
        }
        .foregroundStyle(Theme.accentText)
        .padding(.leading, 6)
        .padding(.trailing, 5)
        .frame(height: 22)
        .background(Capsule().fill(Theme.accent.opacity(Theme.badgeTint)))
        .help(help)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(spoken ?? text)
    }
}

/// What was sent or received in the time shown, on a tile tinted orange or blue.
private struct TotalTile: View {
    let symbol: String
    let title: String
    let bytes: UInt64
    let tint: Color
    let text: Color
    let help: String

    var body: some View {
        HStack(spacing: 7) {
            Image(systemName: symbol)
                .font(.system(size: 10.5, weight: .bold))
                .foregroundStyle(text)
                .frame(width: 20, height: 20)
                .background(Circle().fill(tint.opacity(0.18)))
            VStack(alignment: .leading, spacing: 0) {
                Text(ByteText.string(bytes)).font(.gd(13.5, .semibold)).monospacedDigit().foregroundStyle(text)
                    .lineLimit(1).minimumScaleFactor(0.7)
                Text(title).font(.gd(10.5)).foregroundStyle(Theme.textSecondary).lineLimit(1)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .frame(maxWidth: .infinity)
        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(tint.opacity(Theme.badgeTint)))
        .help(help)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(title) \(bytes == 0 ? "nothing" : ByteText.string(bytes))")
    }
}
