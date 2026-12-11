import AppKit
import GuardDogKit
import SwiftUI

/// The middle of the window: the update banner, then the connections in the layout chosen (`MonitorLayout`), or the
/// rules, or the setup until the network filter runs. Map: the apps and their connections beside the map, filling the
/// column. Details: what's shown and how much is going on, the chart and the filter bar, the list, and the log under
/// it. Statistics: what's shown, then the statistics, with their own time and figures. A layout's views
/// are made the first time it shows, then kept and hidden while another shows, so switching is instant and keeps
/// what's chosen, searched, paged and open.
final class MonitorContentController: NSViewController, NSSplitViewDelegate {
    let app: AppModel
    let list: ConnectionListController
    private let stack = NSStackView()
    /// The update banner, and how much is going on.
    private(set) var header: NSHostingView<MonitorHeader>?
    /// The chart and the filter bar, over the list.
    private(set) var monitorTop: NSHostingView<MonitorTop>?
    /// The list, with the drawer under it.
    let listSplit = NSSplitView()
    private(set) var drawerHost: NSHostingView<MonitorDrawer>?
    /// The Map layout: the apps and their connections, beside the map.
    private(set) var mapSplit: NSSplitView?
    private(set) var statisticsHost: NSHostingView<StatisticsView>?
    private var setupHost: NSHostingView<SetupView>?
    private(set) var rulesHost: NSHostingView<RulesArea>?
    static let drawerAutosaveName = "GuardDogDrawerSplit"
    static let mapAutosaveName = "GuardDogMapSplit"
    /// How narrow and how wide the Map layout's panel may be, and how wide it starts: in the window GuardDog opens with,
    /// beside the sidebar and the inspector, the map keeps most of the column.
    static let panelWidths: ClosedRange<CGFloat> = 240...440
    static let initialPanelWidth: CGFloat = 270
    /// The narrowest the map gets beside the panel.
    static let minimumMapWidth: CGFloat = 320

    init(app: AppModel) {
        self.app = app
        list = ConnectionListController(monitor: app.monitor, settings: app.settings, state: app.state, actions: app.actions)
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override func loadView() {
        stack.orientation = .vertical
        stack.spacing = 0
        stack.alignment = .leading
        stack.distribution = .fill
        let header = NSHostingView(rootView: MonitorHeader(monitor: app.monitor, setup: app.setup, settings: app.settings))
        header.sizingOptions = [.intrinsicContentSize]
        // The header is as tall as what it shows (nothing during setup, nor over the map without a banner); the
        // layout, the rules or the setup takes the rest.
        header.setContentHuggingPriority(.required, for: .vertical)
        header.setContentCompressionResistancePriority(.required, for: .vertical)
        stack.addArrangedSubview(header)
        header.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        self.header = header

        let top = NSHostingView(rootView: MonitorTop(monitor: app.monitor, settings: app.settings))
        top.sizingOptions = [.intrinsicContentSize]
        top.setContentHuggingPriority(.required, for: .vertical)
        top.setContentCompressionResistancePriority(.required, for: .vertical)
        stack.addArrangedSubview(top)
        top.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        monitorTop = top

        listSplit.isVertical = false
        listSplit.dividerStyle = .thin
        listSplit.delegate = self
        addChild(list)
        listSplit.addArrangedSubview(list.view)
        let drawer = NSHostingView(rootView: MonitorDrawer(monitor: app.monitor, settings: app.settings, actions: app.actions))
        drawer.sizingOptions = []
        listSplit.addArrangedSubview(drawer)
        drawerHost = drawer
        listSplit.setHoldingPriority(.defaultLow, forSubviewAt: 0)
        listSplit.setHoldingPriority(.defaultHigh, forSubviewAt: 1)
        stack.addArrangedSubview(listSplit)
        listSplit.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        listSplit.setContentHuggingPriority(.defaultLow, for: .vertical)
        view = GlassBackdropView(holding: stack)
        showWhatFits()
        follow(self, read: { controller in
            _ = controller.app.setup.state.isRunning
            _ = controller.app.monitor.sidebar.isRules
            _ = controller.app.settings.drawer
            _ = controller.app.settings.monitorLayout
        }, changed: { $0.showWhatFits() })
    }

    /// The layout the connections are shown in; none while the rules or the setup show.
    var layoutShown: MonitorLayout? {
        app.setup.state.isRunning && !app.monitor.sidebar.isRules ? app.settings.monitorLayout : nil
    }

    /// The connections in their layout, or the rules, while the filter runs; the setup otherwise.
    private func showWhatFits() {
        let running = app.setup.state.isRunning
        let rules = running && app.monitor.sidebar.isRules
        let layout = layoutShown
        if running {
            setupHost?.removeFromSuperview()
            setupHost = nil
        } else if setupHost == nil {
            setupHost = add(NSHostingView(rootView: SetupView(setup: app.setup)))
        }
        if rules, rulesHost == nil {
            let host = NSHostingView(rootView: RulesArea(app: app))
            // The pages fill what the window leaves them: a long page never makes the window grow.
            host.sizingOptions = []
            rulesHost = add(host)
        } else if !rules {
            rulesHost?.removeFromSuperview()
            rulesHost = nil
        }
        // What another layout showed is hidden, not taken apart, so it comes back as it was.
        monitorTop?.isHidden = layout != .details
        listSplit.isHidden = layout != .details
        mapSplit?.isHidden = layout != .map
        statisticsHost?.isHidden = layout != .statistics
        if layout == .map, mapSplit == nil { mapSplit = makeMapSplit() }
        // The Map view's list and map cover just the time its menu (or chart) shows; Details lists every live connection.
        app.monitor.narrowsLiveToTime = layout == .map
        if layout == .statistics, statisticsHost == nil {
            let host = NSHostingView(rootView: StatisticsView(app: app))
            host.sizingOptions = []
            statisticsHost = add(host)
        }
        showDrawer(app.settings.drawer)
    }

    /// The Map layout: the panel of apps and connections, then the map, which takes what the window gains or loses. The
    /// divider stays where it was left, from one run to the next.
    private func makeMapSplit() -> NSSplitView {
        let split = NSSplitView()
        split.isVertical = true
        split.dividerStyle = .thin
        // Both fill what the split gives them: what they hold never makes the window grow.
        let panel = NSHostingView(rootView: MapConnectionsPanel(app: app))
        panel.sizingOptions = []
        let map = NSHostingView(rootView: WorldMapView(monitor: app.monitor, settings: app.settings))
        map.sizingOptions = []
        split.addArrangedSubview(panel)
        split.addArrangedSubview(map)
        split.setHoldingPriority(NSLayoutConstraint.Priority(rawValue: 260), forSubviewAt: 0)
        split.setHoldingPriority(.defaultLow, forSubviewAt: 1)
        NSLayoutConstraint.activate([
            panel.widthAnchor.constraint(greaterThanOrEqualToConstant: Self.panelWidths.lowerBound),
            panel.widthAnchor.constraint(lessThanOrEqualToConstant: Self.panelWidths.upperBound),
            map.widthAnchor.constraint(greaterThanOrEqualToConstant: Self.minimumMapWidth),
        ])
        _ = add(split)
        view.layoutSubtreeIfNeeded()
        let remembers = MainWindowController.remembersLayout
        if remembers { split.autosaveName = Self.mapAutosaveName }
        if !remembers || UserDefaults.standard.object(forKey: "NSSplitView Subview Frames " + Self.mapAutosaveName) == nil {
            split.setPosition(Self.initialPanelWidth, ofDividerAt: 0)
        }
        return split
    }

    private var drawerHeight: CGFloat = 260
    /// Set while the open drawer waits for its height: the list has none until it's first laid out on screen.
    private var placesDrawer = true

    /// Opens the log under the list, or closes it. The log is kept up to date only while it's on screen.
    private func showDrawer(_ tab: DrawerTab?) {
        guard let drawerHost else { return }
        app.monitor.logVisible = tab == .log && !listSplit.isHidden
        let open = tab != nil
        guard open == drawerHost.isHidden || placesDrawer else { return }
        if !open, !drawerHost.isHidden, drawerHost.frame.height > 0 { drawerHeight = max(140, drawerHost.frame.height) }
        drawerHost.isHidden = !open
        listSplit.adjustSubviews()
        placesDrawer = open
        placeDrawer(layingOut: true)
    }

    /// Gives the open drawer its height, once the list has one.
    private func placeDrawer(layingOut: Bool) {
        guard placesDrawer, !listSplit.isHidden else { return }
        if layingOut { view.layoutSubtreeIfNeeded() }
        let height = listSplit.bounds.height
        guard height > 0 else { return }
        placesDrawer = false
        listSplit.setPosition(max(120, height - drawerHeight), ofDividerAt: 0)
    }

    override func viewDidLayout() {
        super.viewDidLayout()
        // The list laid out for the first time with the drawer open: the drawer gets its height right after.
        if placesDrawer, !listSplit.isHidden, listSplit.bounds.height > 0 {
            DispatchQueue.main.async { [weak self] in self?.placeDrawer(layingOut: false) }
        }
    }

    func splitView(_ splitView: NSSplitView, constrainMinCoordinate proposedMinimumPosition: CGFloat, ofSubviewAt dividerIndex: Int) -> CGFloat {
        max(proposedMinimumPosition, 120)
    }

    func splitView(_ splitView: NSSplitView, constrainMaxCoordinate proposedMaximumPosition: CGFloat, ofSubviewAt dividerIndex: Int) -> CGFloat {
        min(proposedMaximumPosition, splitView.bounds.height - 120)
    }

    func splitView(_ splitView: NSSplitView, shouldHideDividerAt dividerIndex: Int) -> Bool {
        drawerHost?.isHidden ?? true
    }

    private func add<V: NSView>(_ added: V) -> V {
        stack.addArrangedSubview(added)
        added.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        added.setContentHuggingPriority(.defaultLow, for: .vertical)
        return added
    }
}

/// The chart and the filter bar.
struct MonitorTop: View {
    let monitor: MonitorModel
    let settings: AppSettings

    var body: some View {
        VStack(spacing: 0) {
            MonitorChartPanel(monitor: monitor)
            MonitorFilterBar(monitor: monitor, settings: settings)
            if let problem = monitor.historyProblem, monitor.showsHistory {
                HStack(spacing: 6) {
                    Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Theme.warning)
                    Text("The history couldn’t be read: \(problem)").font(.gd(11.5)).foregroundStyle(Theme.textSecondary)
                    Spacer()
                }
                .padding(.horizontal, 14)
                .frame(height: 26)
                .background(Theme.barWash)
            }
        }
    }
}

/// Above the connections: the update banner when there's a new version, then what's shown (All Connections, the
/// search, or the app the Monitor is focused on, with a button to show them all) and, in Details, how much is going on.
/// Over the map, the panel says it all; over the statistics, only what's shown, as they count for a time of their own.
struct MonitorHeader: View {
    let monitor: MonitorModel
    let setup: FilterSetup
    let settings: AppSettings

    /// What the header says over the connections.
    enum Title: Equatable {
        /// All Connections, or what's searched for.
        case shown(String)
        /// The app the Monitor is focused on (its key), with ✕ to show them all.
        case app(String)
    }

    /// Its title: none during the setup, over the rules, or over the map, whose panel says it all.
    var title: Title? {
        guard setup.state.isRunning, !monitor.sidebar.isRules, settings.monitorLayout != .map else { return nil }
        if case let .app(key) = monitor.sidebar { return .app(key) }
        return .shown(monitor.search.isEmpty ? "All Connections" : "Matching “\(monitor.search)”")
    }

    /// Whether it says how much was sent and received and how many connections are open: in Details only, as the
    /// statistics count for a time of their own.
    var showsFigures: Bool { settings.monitorLayout == .details }

    /// The ✕ beside the app focused on.
    func showAllApps() {
        monitor.sidebar = .allConnections
    }

    /// The rows chosen, in words, beside the title: in Details and the statistics, which count only them. None when
    /// nothing's chosen, as everything counts.
    var chosenText: String? {
        guard title != nil else { return nil }
        return monitor.selectionsTitle
    }

    /// The ✕ beside the rows chosen: nothing chosen, so everything shows again.
    func showEverything() {
        monitor.selections = []
    }

    var body: some View {
        VStack(spacing: 0) {
            UpdateBannerView(banner: UpdateController.shared.banner)
            if let title {
                HStack(spacing: 14) {
                    switch title {
                    case let .app(key):
                        focusedApp(key)
                    case let .shown(text):
                        Text(text)
                            .font(.gd(13, .semibold))
                            .foregroundStyle(Theme.textPrimary)
                    }
                    if let chosenText { chosen(chosenText) }
                    Spacer(minLength: 8)
                    if showsFigures {
                        TrafficFigure(symbol: "arrow.up", label: "Sent", bytes: monitor.totals.sent, color: Theme.sent)
                        TrafficFigure(symbol: "arrow.down", label: "Received", bytes: monitor.totals.received, color: Theme.received)
                        Text(openText)
                            .font(.gd(12))
                            .foregroundStyle(Theme.textSecondary)
                            .monospacedDigit()
                    }
                }
                .padding(.horizontal, 14)
                .frame(height: 34)
                .background(Theme.barWash)
                .overlay(alignment: .bottom) { Rectangle().fill(Theme.divider).frame(height: 1) }
            }
        }
    }

    /// The app the Monitor is focused on: its icon and name, and ✕ to show every app again.
    private func focusedApp(_ key: String) -> some View {
        let identity = monitor.app(key)?.identity ?? monitor.identity(key)
        return HStack(spacing: 6) {
            if let identity {
                Image(nsImage: AppIcons.icon(for: identity)).resizable().frame(width: 18, height: 18).accessibilityHidden(true)
            }
            Text(identity?.displayName ?? "One App")
                .font(.gd(13, .semibold))
                .foregroundStyle(Theme.textPrimary)
                .lineLimit(1)
            Button(action: showAllApps) {
                Image(systemName: "xmark.circle.fill").font(.system(size: 12)).foregroundStyle(Theme.textTertiary)
            }
            .buttonStyle(.plain)
            .help("Show All Apps")
            .accessibilityLabel("Show All Apps")
        }
    }

    /// The rows chosen in a capsule, with ✕ to choose none and show everything again.
    private func chosen(_ text: String) -> some View {
        HStack(spacing: 5) {
            Text(text)
                .font(.gd(12))
                .foregroundStyle(Theme.textPrimary)
                .lineLimit(1)
                .truncationMode(.middle)
            Button(action: showEverything) {
                Image(systemName: "xmark.circle.fill").font(.system(size: 11)).foregroundStyle(Theme.textTertiary)
            }
            .buttonStyle(.plain)
            .help("Choose None, to Show Everything")
            .accessibilityLabel("Choose None")
        }
        .padding(.leading, 9)
        .padding(.trailing, 6)
        .padding(.vertical, 3)
        .background(Capsule().fill(Theme.accentFill.opacity(0.14)))
        .overlay(Capsule().strokeBorder(Theme.accentText.opacity(0.35), lineWidth: 1))
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Chosen: \(text)")
    }

    private var openText: String {
        monitor.showsHistory ? "\(monitor.connectionCount) connections" : "\(monitor.totals.open) open"
    }
}

/// An amount of traffic with its arrow: sent in orange, received in blue.
struct TrafficFigure: View {
    let symbol: String
    let label: String
    let bytes: UInt64
    let color: Color

    var body: some View {
        HStack(spacing: 3) {
            Image(systemName: symbol).font(.system(size: 10, weight: .bold)).foregroundStyle(color)
            Text(ByteText.string(bytes)).font(.gd(12)).foregroundStyle(Theme.textSecondary).monospacedDigit()
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(label) \(ByteText.string(bytes))")
    }
}
