import AppKit
import GuardDogKit
@preconcurrency import UserNotifications

/// The traffic GuardDog Helper shows: how fast data is coming and going (for the icon's meter), and, while the panel is
/// open, the last five minutes as a chart and the busiest apps in them, asked of the filter's history. The panel's
/// widgets have the day's figures, from the filter's summary.
@Observable
@MainActor
final class HelperTraffic {
    /// Bytes a second, sent and received, smoothed.
    private(set) var rate: (sent: Double, received: Double) = (0, 0)
    /// The last five minutes, five seconds a bar.
    private(set) var chart: [ChartBucket] = []
    private(set) var chartInterval = DateInterval(start: Date().addingTimeInterval(-300), duration: 300)
    /// The busiest apps of the last five minutes, with their bytes.
    private(set) var topApps: [(identity: ProcessIdentity, bytes: UInt64)] = []
    static let chartStep: TimeInterval = 5

    @ObservationIgnored private var lastBytes: [UUID: (sent: UInt64, received: UInt64)] = [:]
    @ObservationIgnored private var added: (sent: UInt64, received: UInt64) = (0, 0)
    @ObservationIgnored private var lastTick = Date()
    @ObservationIgnored private var asking = false

    /// The filter's reports: what each connection added since its last one.
    func apply(_ events: [FilterEvent]) {
        for event in events {
            switch event {
            case let .opened(facts, _):
                lastBytes[facts.id] = (0, 0)
            case let .traffic(traffic), let .closed(traffic):
                let before = lastBytes[traffic.id] ?? (0, 0)
                if traffic.sent > before.sent { added.sent += traffic.sent - before.sent }
                if traffic.received > before.received { added.received += traffic.received - before.received }
                if case .closed = event {
                    lastBytes[traffic.id] = nil
                } else {
                    lastBytes[traffic.id] = (max(before.sent, traffic.sent), max(before.received, traffic.received))
                }
            default:
                break
            }
        }
        if lastBytes.count > 20_000 { lastBytes.removeAll() }
    }

    /// Once a second: the rate since the last time. The filter reports every few seconds, so the rate is smoothed.
    func tick(now: Date = Date()) {
        let elapsed = max(0.5, now.timeIntervalSince(lastTick))
        lastTick = now
        let sent = Double(added.sent) / elapsed
        let received = Double(added.received) / elapsed
        added = (0, 0)
        let next = (sent: rate.sent * 0.7 + sent * 0.3, received: rate.received * 0.7 + received * 0.3)
        rate = (next.sent < 1 ? 0 : next.sent, next.received < 1 ? 0 : next.received)
    }

    /// Asks the filter for the panel's chart and busiest apps.
    func refresh(_ link: FilterLink?, now: Date = Date()) {
        guard let link, !asking else { return }
        asking = true
        let step = Self.chartStep
        let end = Date(timeIntervalSince1970: (now.timeIntervalSince1970 / step).rounded(.up) * step)
        let interval = DateInterval(start: end.addingTimeInterval(-300), end: end)
        Task {
            defer { asking = false }
            if case let .chart(buckets)? = try? await link.send(.chart(ChartQuery(interval: interval, step: step))) {
                chart = buckets
                chartInterval = interval
            }
            if case let .history(hosts)? = try? await link.send(.history(HistoryQuery(interval: interval))) {
                topApps = Self.busiest(hosts)
            }
        }
    }

    /// The five apps that sent and received the most.
    static func busiest(_ hosts: [HistoryHost]) -> [(identity: ProcessIdentity, bytes: UInt64)] {
        var bytes: [String: UInt64] = [:]
        var identities: [String: ProcessIdentity] = [:]
        for host in hosts {
            bytes[host.key.app, default: 0] += host.counts.sent + host.counts.received
            identities[host.key.app] = host.app
        }
        return bytes.filter { $0.value > 0 }
            .sorted { $0.value > $1.value || ($0.value == $1.value && $0.key < $1.key) }
            .prefix(5)
            .compactMap { key, total in identities[key].map { (identity: $0, bytes: total) } }
    }

    /// "12 KB/s".
    static func rateText(_ bytesPerSecond: Double) -> String {
        guard bytesPerSecond >= 1 else { return "0 KB/s" }
        return ByteCountFormatter.string(fromByteCount: Int64(bytesPerSecond), countStyle: .file) + "/s"
    }
}
