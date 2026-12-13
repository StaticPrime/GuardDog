import AppKit
import GuardDogKit
import SwiftUI

/// Beside the map in the Monitor's Map view, on the page's panel: the apps the Monitor lists, each opening to its hosts,
/// with their traffic and a control that allows or denies each. Over them, the search field with its direction, verdict
/// and time menus (`MapSearchBar`) and the order, and what else narrows the list (the app focused on, the places chosen
/// on the map); under them, the rows chosen (if any), what was sent and received, big and rounded on their tiles, and the
/// chart, where the time chosen shows and can be paged and zoomed. Drawn in `Theme`'s colours, following the Mac's light
/// or dark.
struct MapConnectionsPanel: View {
    let app: AppModel
    @State private var options = MapPanelOptions()

    private var monitor: MonitorModel { app.monitor }

    var body: some View {
        VStack(spacing: 0) {
            header
            MapPanelList(app: app, options: options)
                .overlay { if monitor.apps.isEmpty { emptyState } }
            Rectangle().fill(Theme.divider).frame(height: 1).padding(.horizontal, 12)
            footer
        }
    }

    // MARK: The header

    private var header: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                MapSearchField(monitor: monitor)
                    .frame(height: MapSearchBar.height)
                orderMenu
            }
            if focusedApp != nil || places != nil {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 6) { capsules }
                    VStack(alignment: .leading, spacing: 4) { capsules }
                }
            }
        }
        .padding(.horizontal, 12)
        .padding(.top, 12)
        .padding(.bottom, 8)
    }

    /// How the list is ordered, as a menu: a button the search field's size and shape, beside it.
    private var orderMenu: some View {
        Menu {
            Picker("Order", selection: $options.order) {
                ForEach(MapPanelOrder.allCases, id: \.self) { Text($0.title).tag($0) }
            }
            .pickerStyle(.inline)
            .labelsHidden()
        } label: {
            Image(systemName: "arrow.up.arrow.down")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(Theme.textSecondary)
                .frame(width: MapSearchBar.height, height: MapSearchBar.height)
                .background(RoundedRectangle(cornerRadius: MapSearchBar.radius, style: .continuous).fill(MapSearchBar.fill))
                .contentShape(RoundedRectangle(cornerRadius: MapSearchBar.radius, style: .continuous))
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .help("Order: \(options.order.title)")
        .accessibilityLabel("Order")
        .accessibilityValue(options.order.title)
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
        return VStack(spacing: 10) {
            // What the figures and the chart count, when rows are chosen. (Here, under the list, rather than over it, so
            // choosing a row doesn't move the rows.)
            if let chosen {
                NarrowingCapsule(icon: nil, symbol: "checkmark.circle", text: chosen,
                                 help: "Only the rows chosen are counted here and shown on the map", clearLabel: "Choose None",
                                 spoken: "Chosen: \(chosen)", clear: chooseNone)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            HStack(spacing: 10) {
                TotalFigure(symbol: "arrow.up", title: "Sent", bytes: totals.sent, palette: .orange,
                            help: "Data sent in the time shown (\(time.lowercased()))")
                TotalFigure(symbol: "arrow.down", title: "Received", bytes: totals.received, palette: .blue,
                            help: "Data received in the time shown (\(time.lowercased()))")
            }
            MonitorChartPanel(monitor: monitor, compact: true)
        }
        .padding(.horizontal, 12)
        .padding(.top, 10)
        .padding(.bottom, 8)
    }
}

/// The search field over the list, with its menus: AppKit's, for the keyboard (⌘F, Esc) and the menus' checkmarks.
private struct MapSearchField: NSViewRepresentable {
    let monitor: MonitorModel

    func makeNSView(context: Context) -> MapSearchBar {
        MapSearchBar(monitor: monitor)
    }

    func updateNSView(_ bar: MapSearchBar, context: Context) {}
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
        .badgeBackground(Theme.accent, in: Capsule())
        .help(help)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(spoken ?? text)
    }
}

/// What was sent or received in the time shown: its arrow on an orange or blue tile, and the amount, big and rounded.
private struct TotalFigure: View {
    let symbol: String
    let title: String
    let bytes: UInt64
    let palette: TilePalette
    let help: String

    var body: some View {
        HStack(spacing: 8) {
            IconTile(symbol: symbol, palette: palette, size: 28)
            VStack(alignment: .leading, spacing: 0) {
                Text(ByteText.string(bytes))
                    .font(.system(size: 17, weight: .semibold, design: .rounded)).monospacedDigit()
                    .foregroundStyle(Theme.textPrimary)
                    .lineLimit(1).minimumScaleFactor(0.7)
                Text(title).font(.gd(11)).foregroundStyle(Theme.textSecondary).lineLimit(1)
            }
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity)
        .help(help)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(title) \(bytes == 0 ? "nothing" : ByteText.string(bytes))")
    }
}
