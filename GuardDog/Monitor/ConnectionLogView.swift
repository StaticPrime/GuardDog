import GuardDogKit
import SwiftUI

/// The log: one line for each connection that started in the time shown, newest first, for what's chosen in the list
/// and what passes the filter. While it shows now, it keeps up.
struct ConnectionLogView: View {
    let monitor: MonitorModel

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Text(title).font(.gd(11.5, .medium)).foregroundStyle(Theme.textSecondary)
                Spacer()
                if monitor.pageEnd != nil || monitor.chosenRange != nil {
                    BarButton(title: "Jump to Now", symbol: "arrow.up.to.line", help: "Show the newest connections") { monitor.jumpToNow() }
                }
            }
            .padding(.horizontal, 12)
            .frame(height: 28)
            if monitor.log.isEmpty {
                EmptyStateView(symbol: "list.bullet.rectangle", title: "No Connections",
                               message: "Connections that start in the time shown are listed here.")
            } else {
                Table(monitor.log) {
                    TableColumn("Time") { entry in
                        Text(entry.started.formatted(date: entry.started < Calendar.current.startOfDay(for: Date()) ? .abbreviated : .omitted,
                                                     time: .standard))
                            .font(.gd(11.5)).monospacedDigit()
                    }
                    .width(min: 70, ideal: 86)
                    TableColumn("App") { entry in
                        HStack(spacing: 5) {
                            Image(nsImage: AppIcons.icon(for: entry.app)).resizable().frame(width: 14, height: 14)
                            Text(entry.app.displayName).font(.gd(11.5)).lineLimit(1)
                            if let via = entry.viaName { Text("via \(via)").font(.gd(10.5)).foregroundStyle(Theme.textTertiary).lineLimit(1) }
                        }
                    }
                    .width(min: 110, ideal: 170)
                    TableColumn("Remote") { entry in
                        HStack(spacing: 4) {
                            Text(entry.key.direction == .incoming ? "←" : "→").foregroundStyle(Theme.textTertiary)
                                .accessibilityLabel(entry.key.direction == .incoming ? "Incoming" : "Outgoing")
                            Text(DomainName.unicode(entry.key.name))
                                .font(IPAddress(entry.key.name) == nil ? .gd(11.5) : .code(11))
                                .lineLimit(1).truncationMode(.middle)
                        }
                    }
                    .width(min: 140, ideal: 240)
                    TableColumn("Port") { entry in
                        Text(entry.remote.map { "\(entry.transport.title) \($0.port)" } ?? entry.transport.title)
                            .font(.code(11)).foregroundStyle(Theme.textSecondary)
                    }
                    .width(min: 60, ideal: 80)
                    TableColumn("Data") { entry in
                        Text("↑\(ChartText.bytes(entry.sent)) ↓\(ChartText.bytes(entry.received))")
                            .font(.gd(11)).foregroundStyle(Theme.textSecondary).monospacedDigit()
                            .accessibilityLabel("Sent \(ChartText.bytes(entry.sent)), received \(ChartText.bytes(entry.received))")
                    }
                    .width(min: 90, ideal: 120)
                    TableColumn("Verdict") { entry in
                        HStack(spacing: 4) {
                            Circle().fill(Self.color(entry.verdict)).frame(width: 7, height: 7)
                            Text(Self.word(entry.verdict)).font(.gd(11.5)).foregroundStyle(Self.color(entry.verdict))
                        }
                    }
                    .width(min: 70, ideal: 90)
                }
                .tableStyle(.inset(alternatesRowBackgrounds: true))
                .environment(\.defaultMinListRowHeight, 20)
                .accessibilityLabel("Connection log")
            }
        }
        .background(Theme.surface)
    }

    private var title: String {
        let count = monitor.log.count
        let what = count == 1_000 ? "The newest 1,000 connections" : (count == 1 ? "1 connection" : "\(count) connections")
        if let range = monitor.chosenRange { return "\(what), \(MonitorChartPanel.describe(range))" }
        if monitor.showsHistory { return "\(what), \(MonitorChartPanel.describe(monitor.timeRange))" }
        return "\(what) in the last hour"
    }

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

/// The drawer under the list: the map or the log.
struct MonitorDrawer: View {
    let monitor: MonitorModel
    let settings: AppSettings

    var body: some View {
        VStack(spacing: 0) {
            switch settings.drawer {
            case .map?: WorldMapView(monitor: monitor, settings: settings)
            case .log?: ConnectionLogView(monitor: monitor)
            case nil: Color.clear
            }
        }
        .overlay(alignment: .top) { Rectangle().fill(Theme.divider).frame(height: 1) }
    }
}
