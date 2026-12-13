import AppKit
import GuardDogKit
import SwiftUI

/// The log: one line for each connection that started in the time shown, newest first, for what's chosen in the list
/// and what passes the filter, under a line saying what time that is. While it shows now, it keeps up. Choosing a line
/// shows that connection in the inspector; its menu decides about it, copies it or narrows the search to it.
struct ConnectionLogView: View {
    let monitor: MonitorModel
    let actions: RuleActions

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Text(title).font(.gd(12, .semibold)).foregroundStyle(Theme.textPrimary)
                    .lineLimit(1).truncationMode(.middle)
                    .accessibilityAddTraits(.isHeader)
                Spacer()
                if monitor.pageEnd != nil || monitor.chosenRange != nil {
                    BarButton(title: "Jump to Now", symbol: "arrow.up.to.line", help: "Show the newest connections") { monitor.jumpToNow() }
                }
            }
            .padding(.leading, 16)
            .padding(.trailing, 10)
            .frame(height: 34)
            if monitor.log.isEmpty {
                EmptyStateView(symbol: "list.bullet.rectangle", title: "No Connections")
            } else {
                Table(monitor.log, selection: chosen) {
                    TableColumn("Time") { entry in
                        Text(entry.started.formatted(date: entry.started < Calendar.current.startOfDay(for: Date()) ? .abbreviated : .omitted,
                                                     time: .standard))
                            .font(.gd(11.5)).monospacedDigit()
                    }
                    .width(min: 64, ideal: 72)
                    TableColumn("App") { entry in
                        HStack(spacing: 5) {
                            Image(nsImage: AppIcons.icon(for: entry.app)).resizable().frame(width: 14, height: 14)
                            Text(entry.app.displayName).font(.gd(11.5)).lineLimit(1)
                            if let via = entry.viaName { Text("via \(via)").font(.gd(10.5)).foregroundStyle(Theme.textTertiary).lineLimit(1) }
                        }
                    }
                    .width(min: 100, ideal: 124)
                    TableColumn("Remote") { entry in
                        HStack(spacing: 4) {
                            Text(entry.key.direction == .incoming ? "←" : "→").foregroundStyle(Theme.textTertiary)
                                .accessibilityLabel(entry.key.direction == .incoming ? "Incoming" : "Outgoing")
                            Text(DomainName.unicode(entry.key.name))
                                .font(IPAddress(entry.key.name) == nil ? .gd(11.5) : .code(11))
                                .lineLimit(1).truncationMode(.middle)
                        }
                    }
                    .width(min: 120, ideal: 150)
                    TableColumn("Port") { entry in
                        Text(entry.remote.map { "\(entry.transport.title) \($0.port)" } ?? entry.transport.title)
                            .font(.code(11)).foregroundStyle(Theme.textSecondary)
                    }
                    .width(min: 56, ideal: 64)
                    TableColumn("Data") { entry in
                        Text("↑\(ChartText.bytes(entry.sent)) ↓\(ChartText.bytes(entry.received))")
                            .font(.gd(11)).foregroundStyle(Theme.textSecondary).monospacedDigit()
                            .accessibilityLabel("Sent \(ChartText.bytes(entry.sent)), received \(ChartText.bytes(entry.received))")
                    }
                    .width(min: 80, ideal: 92)
                    TableColumn("Verdict") { entry in
                        HStack(spacing: 4) {
                            Circle().fill(Self.color(entry.verdict)).frame(width: 7, height: 7)
                            Text(Self.word(entry.verdict)).font(.gd(11.5)).foregroundStyle(Self.color(entry.verdict))
                        }
                    }
                    .width(min: 64, ideal: 72)
                }
                .tableStyle(.inset(alternatesRowBackgrounds: true))
                .environment(\.defaultMinListRowHeight, 20)
                .contextMenu(forSelectionType: LoggedConnection.ID.self) { ids in
                    let chosen = monitor.log.filter { ids.contains($0.id) }
                    menu(for: chosen)
                    HealthyPawsScanButton(programs: chosen.map(\.app))
                }
                .scrollContentBackground(.hidden)
                .alternatingRowBackgrounds(.disabled)
                .accessibilityLabel("Connection log")
            }
        }
    }

    /// The line chosen, which the inspector shows.
    private var chosen: Binding<LoggedConnection.ID?> {
        Binding(get: { monitor.logChoice?.id },
                set: { id in monitor.logChoice = id.flatMap { id in monitor.log.first { $0.id == id } } })
    }

    /// A line's menu: Allow and Deny like the list's, Copy Line, Copy Host Name, Copy IP Address, Focus on This, and Search
    /// the Web for the host and for the app. Several lines: Copy Lines.
    @ViewBuilder
    private func menu(for entries: [LoggedConnection]) -> some View {
        if entries.count == 1, let entry = entries.first {
            if actions.rule(for: entry, action: .allow, duration: nil) != nil {
                ForEach([RuleAction.allow, .deny], id: \.self) { action in
                    Menu(action.title) {
                        Button("Forever") { actions.decide(entry, action) }
                        Button("For 5 Minutes") { actions.decide(entry, action, duration: 300) }
                        Button("For 1 Hour") { actions.decide(entry, action, duration: 3_600) }
                        Button("Until Logout") { actions.decide(entry, action, untilLogout: true) }
                    }
                }
                Divider()
            }
            Button("Copy Line") { Self.copy(CommandLineTool.logLine(entry)) }
            if IPAddress(entry.key.name) == nil {
                Button("Copy Host Name") { Self.copy(entry.key.name) }
            }
            if let address = entry.remote?.address {
                Button("Copy IP Address") { Self.copy(address) }
            }
            Divider()
            Button("Focus on This") {
                let name = entry.key.name
                let token = IPAddress(name) == nil ? "host:\(name)" : "ip:\(name)"
                NSApp.sendAction(#selector(MainWindowController.searchFor(_:)), to: nil, from: token as NSString)
            }
            Divider()
            let host = DomainName.unicode(entry.key.name)
            Button("Search the Web for “\(ConnectionListController.short(host, 40))”") { WebSearch.search(host) }
            if !entry.app.isUnknown {
                Button("Search the Web for “\(ConnectionListController.short(entry.app.displayName, 40))”") { WebSearch.search(entry.app.displayName) }
            }
        } else if !entries.isEmpty {
            Button("Copy \(entries.count) Lines") { Self.copy(CommandLineTool.logText(entries)) }
        }
    }

    private static func copy(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    /// The time the log covers, without counting its lines: "Connections in the last hour", "Connections since
    /// 14:02:10", or the range shown. Once it holds as many as it keeps, it says they're the newest.
    var title: String {
        let what = monitor.log.count >= Self.most ? "The newest connections" : "Connections"
        if let range = monitor.chosenRange { return "\(what), \(MonitorChartPanel.describe(range))" }
        if monitor.showsHistory { return "\(what), \(MonitorChartPanel.describe(monitor.timeRange))" }
        if let since = monitor.fromNow { return "\(what) since \(since.formatted(date: .omitted, time: .standard))" }
        return "\(what) in the last hour"
    }

    /// The most lines the log holds.
    static let most = 1_000

    static func word(_ verdict: FlowVerdict) -> String {
        switch verdict.action {
        case .allowed: verdict.reason == .watching ? "Seen" : "Allowed"
        case .denied: "Denied"
        case .waiting: "Waiting"
        }
    }

    static func color(_ verdict: FlowVerdict) -> Color {
        switch verdict.action {
        case .allowed: verdict.reason == .watching ? Theme.textSecondary : Theme.allowed
        case .denied: Theme.denied
        case .waiting: Theme.accentText
        }
    }
}

/// The drawer under the list: the log, on a surface panel of its own on the backdrop, which follows the Mac's light or
/// dark. The divider above it is dragged in the gap between it and the list's panel (`ConnectionListController.gap`).
struct MonitorDrawer: View {
    let monitor: MonitorModel
    let settings: AppSettings
    let actions: RuleActions

    var body: some View {
        VStack(spacing: 0) {
            if settings.drawer == .log {
                ConnectionLogView(monitor: monitor, actions: actions)
                    .surfacePanel(radius: WindowChromeMetrics.panelRadius)
            } else {
                Color.clear
            }
        }
        .padding(.top, ConnectionListController.gap / 2)
    }
}
