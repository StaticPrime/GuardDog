import AppKit
import GuardDogKit
@preconcurrency import UserNotifications

/// The traffic GuardDog Helper shows: how fast data is coming and going (for the icon's meter), and, while the panel is
/// open, the last five minutes as a chart, the busiest apps in them, and today's totals, asked of the filter's history.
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
    /// Since midnight: sent, received, and connections denied.
    private(set) var today = HistoryCounts()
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

    /// Asks the filter for the panel's chart, busiest apps and today's totals.
    func refresh(_ link: FilterLink?, now: Date = Date()) {
        guard let link, !asking else { return }
        asking = true
        let step = Self.chartStep
        let end = Date(timeIntervalSince1970: (now.timeIntervalSince1970 / step).rounded(.up) * step)
        let interval = DateInterval(start: end.addingTimeInterval(-300), end: end)
        let midnight = Calendar.current.startOfDay(for: now)
        let day = DateInterval(start: midnight, end: max(now, midnight.addingTimeInterval(1)))
        Task {
            defer { asking = false }
            if case let .chart(buckets)? = try? await link.send(.chart(ChartQuery(interval: interval, step: step))) {
                chart = buckets
                chartInterval = interval
            }
            if case let .history(hosts)? = try? await link.send(.history(HistoryQuery(interval: interval))) {
                topApps = Self.busiest(hosts)
            }
            if case let .chart(buckets)? = try? await link.send(.chart(ChartQuery(interval: day, step: day.duration))) {
                today = buckets.reduce(HistoryCounts()) { $0 + $1.counts }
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

/// GuardDog Helper's notifications: a connection denied, or one a silent mode decided without asking. At most one a
/// minute for each app, so a busy app can't flood the screen. Clicking one opens GuardDog's Monitor.
final class HelperNotifier: NSObject, UNUserNotificationCenterDelegate {
    private var last: [String: Date] = [:]
    private var asked = false
    /// Sample runs record instead of showing.
    private let records: Bool
    private(set) var recorded: [(title: String, body: String)] = []

    init(records: Bool = false) {
        self.records = records
        super.init()
        if !records { UNUserNotificationCenter.current().delegate = self }
    }

    /// The filter's events, told about as the preferences ask.
    func notice(_ events: [FilterEvent], waiting: [UUID: FlowFacts], preferences: HelperPreferences) {
        guard preferences.notifiesDenied || preferences.notifiesSilent else { return }
        for event in events {
            switch event {
            case let .opened(facts, verdict):
                consider(facts, verdict: verdict, preferences: preferences)
            case let .verdict(id, verdict):
                if let facts = waiting[id] { consider(facts, verdict: verdict, preferences: preferences) }
            default:
                break
            }
        }
    }

    private func consider(_ facts: FlowFacts, verdict: FlowVerdict, preferences: HelperPreferences) {
        let app = facts.app.displayName
        if verdict.reason == .silentMode, preferences.notifiesSilent {
            let what = verdict.action == .denied ? "denied" : "allowed"
            post(key: "silent|" + facts.app.key, title: "GuardDog \(what) \(app) without asking",
                 body: "\(app) \(facts.direction == .incoming ? "was reached from" : "connected to") \(facts.remoteName). It’s listed under To Review.")
        } else if verdict.action == .denied, preferences.notifiesDenied {
            post(key: "denied|" + facts.app.key, title: "GuardDog denied \(app)",
                 body: facts.direction == .incoming ? "A connection from \(facts.remoteName) was turned away." : "\(app) tried to connect to \(facts.remoteName).")
        }
    }

    /// A profile switched, or a subscription updated or failed, told about as the preferences ask. Clicking one opens
    /// the page it's about.
    func notice(_ notice: FilterNotice, preferences: HelperPreferences) {
        switch notice {
        case let .profileSwitched(profile, network):
            guard preferences.notifiesProfileSwitch else { return }
            let joined = network.map { "The Mac joined \($0). " } ?? ""
            post(key: "profile", title: profile.map { "Profile “\($0)” is on" } ?? "Profiles are off",
                 body: joined + (profile == nil ? "The rules for every profile apply." : "Its rules apply now, with the rules for every profile."),
                 destination: .profiles)
        case let .subscriptionFailed(name, reason):
            guard preferences.notifiesUpdateFailures else { return }
            post(key: "update|" + name, title: "“\(name)” couldn’t be updated", body: reason + " GuardDog keeps using the copy it has.",
                 destination: .blocklists)
        case let .subscriptionUpdated(name, entries, rules):
            guard preferences.notifiesUpdates else { return }
            let what = rules > 0 ? "\(rules) \(rules == 1 ? "rule" : "rules")" : "\(entries.formatted()) entries"
            post(key: "update|" + name, title: "“\(name)” was updated", body: "It has \(what) now.", destination: .blocklists)
        case .newNetwork:
            break
        }
    }

    private func post(key: String, title: String, body: String, destination: AppDestination = .monitor) {
        let now = Date()
        if let previous = last[key], now.timeIntervalSince(previous) < 60 { return }
        last[key] = now
        if last.count > 2_000 { last = last.filter { now.timeIntervalSince($0.value) < 60 } }
        if records {
            recorded.append((title, body))
            return
        }
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.threadIdentifier = key
        content.userInfo = ["destination": destination.rawValue]
        let request = UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil)
        let center = UNUserNotificationCenter.current()
        let ask = !asked
        asked = true
        Task {
            // macOS asks the person the first time; after that this answers at once.
            if ask { _ = try? await center.requestAuthorization(options: [.alert, .sound]) }
            try? await center.add(request)
        }
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                                            withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        completionHandler([.banner, .list])
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
                                            withCompletionHandler completionHandler: @escaping () -> Void) {
        let destination = (response.notification.request.content.userInfo["destination"] as? String).flatMap(AppDestination.init) ?? .monitor
        completionHandler()
        Task { @MainActor in AppDestination.open(destination) }
    }
}

/// The menu bar icon with a traffic meter: the shield, then how fast data is going out (↑) and coming in (↓).
enum MeterIcon {
    private static let font = NSFont.monospacedDigitSystemFont(ofSize: 9, weight: .medium)
    /// Wide enough for the longest rate, so the icon doesn't change width as the numbers do.
    private static let textWidth: CGFloat = {
        ceil(("↑ 888.8 MB/s" as NSString).size(withAttributes: [.font: font]).width)
    }()

    static func image(symbol: String, description: String, sent: Double, received: Double) -> NSImage {
        let attributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: NSColor.black]
        let glyph = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?
            .withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: 13, weight: .regular))
        let height: CGFloat = 18
        let size = NSSize(width: 18 + 3 + textWidth, height: height)
        let up = "↑ " + HelperTraffic.rateText(sent)
        let down = "↓ " + HelperTraffic.rateText(received)
        let image = NSImage(size: size, flipped: false) { _ in
            if let glyph {
                let glyphSize = glyph.size
                glyph.draw(in: NSRect(x: (18 - glyphSize.width) / 2, y: (height - glyphSize.height) / 2, width: glyphSize.width, height: glyphSize.height))
            }
            (up as NSString).draw(at: NSPoint(x: 21, y: 8.5), withAttributes: attributes)
            (down as NSString).draw(at: NSPoint(x: 21, y: -0.5), withAttributes: attributes)
            return true
        }
        image.isTemplate = true
        image.accessibilityDescription = "\(description). Sending \(HelperTraffic.rateText(sent)), receiving \(HelperTraffic.rateText(received))."
        return image
    }
}
