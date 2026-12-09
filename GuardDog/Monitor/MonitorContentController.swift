import AppKit
import GuardDogKit
import SwiftUI

/// The middle of the window: the update banner, then the connections (the chart, the filter bar, the list, and the
/// drawer with the map or the log) or the rules, or the setup until the network filter runs.
final class MonitorContentController: NSViewController, NSSplitViewDelegate {
    let app: AppModel
    let list: ConnectionListController
    private let stack = NSStackView()
    /// The chart and the filter bar, over the list.
    private var monitorTop: NSHostingView<MonitorTop>?
    /// The list, with the drawer under it.
    private let listSplit = NSSplitView()
    private var drawerHost: NSHostingView<MonitorDrawer>?
    private var setupHost: NSHostingView<SetupView>?
    private(set) var rulesHost: NSHostingView<RulesArea>?
    static let drawerAutosaveName = "GuardDogDrawerSplit"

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
        let header = NSHostingView(rootView: MonitorHeader(monitor: app.monitor, setup: app.setup))
        header.sizingOptions = [.intrinsicContentSize]
        // The header is as tall as what it shows (nothing, during setup); the list or the setup takes the rest.
        header.setContentHuggingPriority(.required, for: .vertical)
        header.setContentCompressionResistancePriority(.required, for: .vertical)
        stack.addArrangedSubview(header)
        header.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true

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
        view = stack
        showWhatFits()
        follow(self, read: { controller in
            _ = controller.app.setup.state.isRunning
            _ = controller.app.monitor.sidebar.isRules
            _ = controller.app.settings.drawer
        }, changed: { $0.showWhatFits() })
    }

    /// The connections or the rules while the filter runs; the setup otherwise.
    private func showWhatFits() {
        let running = app.setup.state.isRunning
        let rules = running && app.monitor.sidebar.isRules
        listSplit.isHidden = !running || rules
        monitorTop?.isHidden = !running || rules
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
        showDrawer(app.settings.drawer)
    }

    private var drawerHeight: CGFloat = 260

    /// Opens the drawer at the map or the log, or closes it.
    private func showDrawer(_ tab: DrawerTab?) {
        guard let drawerHost else { return }
        app.monitor.logVisible = tab == .log && !listSplit.isHidden
        let open = tab != nil
        guard open == drawerHost.isHidden || listSplit.bounds.height == 0 else { return }
        if !open, !drawerHost.isHidden { drawerHeight = max(140, drawerHost.frame.height) }
        drawerHost.isHidden = !open
        listSplit.adjustSubviews()
        if open {
            listSplit.layoutSubtreeIfNeeded()
            let height = listSplit.bounds.height
            if height > 0 { listSplit.setPosition(max(120, height - drawerHeight), ofDividerAt: 0) }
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

    private func add<V: View>(_ host: NSHostingView<V>) -> NSHostingView<V> {
        stack.addArrangedSubview(host)
        host.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        host.setContentHuggingPriority(.defaultLow, for: .vertical)
        return host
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
                .background(Theme.bar)
            }
        }
    }
}

/// Above the connections: the update banner when there's a new version, and how much is going on.
struct MonitorHeader: View {
    let monitor: MonitorModel
    let setup: FilterSetup

    var body: some View {
        VStack(spacing: 0) {
            UpdateBannerView(banner: UpdateController.shared.banner)
            if setup.state.isRunning, !monitor.sidebar.isRules {
                HStack(spacing: 14) {
                    Text(title)
                        .font(.gd(13, .semibold))
                        .foregroundStyle(Theme.textPrimary)
                    Spacer(minLength: 8)
                    TrafficFigure(symbol: "arrow.up", label: "Sent", bytes: monitor.totals.sent, color: Theme.sent)
                    TrafficFigure(symbol: "arrow.down", label: "Received", bytes: monitor.totals.received, color: Theme.received)
                    Text(openText)
                        .font(.gd(12))
                        .foregroundStyle(Theme.textSecondary)
                        .monospacedDigit()
                }
                .padding(.horizontal, 14)
                .frame(height: 34)
                .background(Theme.bar)
                .overlay(alignment: .bottom) { Rectangle().fill(Theme.divider).frame(height: 1) }
            }
        }
    }

    private var title: String {
        switch monitor.sidebar {
        case .allConnections: monitor.search.isEmpty ? "All Connections" : "Matching “\(monitor.search)”"
        case let .app(id): monitor.app(id)?.identity.displayName ?? monitor.identity(id)?.displayName ?? "All Connections"
        default: "Rules"
        }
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
