import AppKit
import GuardDogKit
import UserNotifications

/// GuardDog's notifications, shown by GuardDog Helper (or by the app, while the helper isn't running): a connection
/// denied, one a silent mode decided without asking, one a "Show Notification" rule covers, a profile switched, a
/// subscription updated. At most one a minute for each app and kind, so a busy app can't flood the screen. Clicking
/// one opens GuardDog where it's about.
@MainActor
final class Notifier: NSObject, UNUserNotificationCenterDelegate {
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
        // Always said, whatever the preferences, at most once an hour: a macOS update can't finish otherwise.
        if verdict.action == .denied, ProcessNotes.isMacOSUpdater(facts.app) || facts.via.map(ProcessNotes.isMacOSUpdater) == true {
            post(key: "macos-update", title: "GuardDog denied part of a macOS update",
                 body: "\(app) couldn’t connect to \(facts.remoteName). macOS uses it to download and install updates, so an update may not finish until a rule allows it.",
                 destination: .rules, every: 60 * 60)
        }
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

    /// A "Show Notification" rule covered a connection: what happened to it, at most once a minute for each app and rule.
    func cue(_ cue: ConnectionCue, preferences: HelperPreferences) {
        guard preferences.showsRuleNotifications, cue.kind == .notification else { return }
        let facts = cue.facts
        let app = facts.app.displayName
        let what = cue.allowed ? "allowed" : "denied"
        let body: String = switch facts.direction {
        case .incoming: "A connection from \(facts.remoteName) to \(app) was \(what)."
        case .outgoing: "\(app) connected to \(facts.remoteName) (\(what))."
        }
        post(key: "rule|\(cue.ruleID.uuidString)|\(facts.app.key)", title: cue.allowed ? "\(app) connected" : "\(app) was denied",
             body: body, destination: .monitor)
    }

    /// Something GuardDog did that wasn't asked for here, said once: a program cut off because HealthyPaws asked.
    func say(key: String, title: String, body: String, destination: AppDestination) {
        post(key: key, title: title, body: body, destination: destination)
    }

    private func post(key: String, title: String, body: String, destination: AppDestination = .monitor, every interval: TimeInterval = 60) {
        let now = Date()
        if let previous = last[key], now.timeIntervalSince(previous) < interval { return }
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
