import AppKit
import GuardDogKit
import SwiftUI

/// The middle of the window: the update banner, then the connections or the rules, or the setup until the network
/// filter runs.
final class MonitorContentController: NSViewController {
    let app: AppModel
    let list: ConnectionListController
    private let stack = NSStackView()
    private var setupHost: NSHostingView<SetupView>?
    private(set) var rulesHost: NSHostingView<RulesView>?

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
        addChild(list)
        stack.addArrangedSubview(list.view)
        list.view.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        list.view.setContentHuggingPriority(.defaultLow, for: .vertical)
        view = stack
        showWhatFits()
        follow(self, read: { controller in
            _ = controller.app.setup.state.isRunning
            _ = controller.app.monitor.sidebar.isRules
        }, changed: { $0.showWhatFits() })
    }

    /// The connections or the rules while the filter runs; the setup otherwise.
    private func showWhatFits() {
        let running = app.setup.state.isRunning
        let rules = running && app.monitor.sidebar.isRules
        list.view.isHidden = !running || rules
        if running {
            setupHost?.removeFromSuperview()
            setupHost = nil
        } else if setupHost == nil {
            setupHost = add(NSHostingView(rootView: SetupView(setup: app.setup)))
        }
        if rules, rulesHost == nil {
            rulesHost = add(NSHostingView(rootView: RulesView(app: app)))
        } else if !rules {
            rulesHost?.removeFromSuperview()
            rulesHost = nil
        }
    }

    private func add<V: View>(_ host: NSHostingView<V>) -> NSHostingView<V> {
        stack.addArrangedSubview(host)
        host.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        host.setContentHuggingPriority(.defaultLow, for: .vertical)
        return host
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
                    Text("\(monitor.totals.open) open")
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
        case let .app(id): monitor.app(id)?.identity.displayName ?? "All Connections"
        case let .rules(scope): scope.title
        }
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

/// Amounts of data as people read them: "1.2 MB".
enum ByteText {
    static func string(_ bytes: UInt64) -> String {
        bytes == 0 ? "–" : ByteCountFormatter.string(fromByteCount: Int64(clamping: bytes), countStyle: .file)
    }
}
