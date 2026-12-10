import Foundation
// Kept inside: what GuardDogKit says about an update is plain values, so its users needn't import the update library.
internal import PuggleUpdate

/// When GuardDog Helper asks GitHub whether there's a new version of GuardDog, and what it does about one.
///
/// It checks as it starts, which is when you log in, and then a day after GitHub last answered (on waking too, when the
/// day went by while the Mac slept). A check GitHub doesn't answer (the Mac is offline, say) is tried again an hour
/// later. The check as GuardDog Helper starts only shows a new version in its panel; a day's check also asks whether to
/// install it, unless GuardDog Helper is asking already. Check for Updates…, in the panel's menu, checks at once and
/// always asks about a new version it finds.
public struct UpdateSchedule: Equatable, Sendable {
    /// What a check is, which decides what a new version it finds does.
    public enum Kind: Equatable, Sendable {
        /// The first check since GuardDog Helper started, which is when you log in.
        case startup
        /// A check a day after the last one.
        case daily
        /// Check for Updates…, asked for in the panel's menu.
        case manual
    }

    /// What GuardDog Helper does about a check's answer.
    public enum Response: Equatable, Sendable {
        /// No new version: the panel shows none.
        case nothing
        /// The panel shows the new version.
        case show
        /// The panel shows the new version, and GuardDog Helper asks whether to install it (or brings the question it's
        /// asking already to the front).
        case ask
    }

    public static let day: TimeInterval = 24 * 60 * 60
    public static let retryDelay: TimeInterval = 60 * 60

    /// Posted by GuardDog Helper when a check finds a new version, so GuardDog's app, if it's open, shows its banner.
    public static let foundNotification = Notification.Name("com.pugglesoft.GuardDog.UpdateFound")

    /// How long after GitHub last answered the next check is.
    public var interval: TimeInterval
    /// How long after a check that went unanswered it's tried again.
    public var retryDelay: TimeInterval
    /// When GitHub last answered a check.
    public private(set) var lastAnswer: Date?
    /// When a check last went unanswered, if one has since GitHub last answered.
    public private(set) var lastFailure: Date?

    public init(interval: TimeInterval = Self.day, retryDelay: TimeInterval = Self.retryDelay) {
        self.interval = interval
        self.retryDelay = min(retryDelay, interval)
    }

    /// When the next check is due; nil for at once, as GuardDog Helper starts.
    public var nextCheck: Date? {
        if let lastFailure { return lastFailure.addingTimeInterval(retryDelay) }
        return lastAnswer?.addingTimeInterval(interval)
    }

    /// Whether a check is due at `now`: on waking, say. A clock set back past the last check makes one due at once.
    public func isDue(at now: Date) -> Bool {
        guard let next = nextCheck else { return true }
        if let last = lastFailure ?? lastAnswer, now < last { return true }
        return now >= next
    }

    /// The check made now: the startup one until GitHub has answered one, then a day's.
    public var kind: Kind { lastAnswer == nil ? .startup : .daily }

    /// GitHub answered a check made at `now`: the next one is a day later.
    public mutating func answered(at now: Date) {
        lastAnswer = now
        lastFailure = nil
    }

    /// A check made at `now` went unanswered: it's tried again an hour later.
    public mutating func failed(at now: Date) {
        lastFailure = now
    }

    /// What a check of `kind` does when it found a new version (`found`) or not, while GuardDog Helper is asking about
    /// one already (`isAsking`) or not: a day's check asks, one question at a time; the startup check only shows it;
    /// Check for Updates… always asks, as it was asked for.
    public static func response(to kind: Kind, found: Bool, isAsking: Bool) -> Response {
        guard found else { return .nothing }
        switch kind {
        case .startup: return .show
        case .daily: return isAsking ? .show : .ask
        case .manual: return .ask
        }
    }
}

/// GuardDog Helper's reading of a release's `update.json`, as GuardDog's app reads it (`UpdateManifest`).
public enum UpdateCheck {
    /// The version the release offers over the one `installed`: nil when it isn't newer, or needs a newer macOS than
    /// `system`. Throws when the information is unusable: unreadable, an installer from elsewhere than `trustedHosts`,
    /// or an installed version that can't be read.
    public static func newerVersion(in data: Data, over installed: String,
                                    system: OperatingSystemVersion = ProcessInfo.processInfo.operatingSystemVersion,
                                    trustedHosts: Set<String> = ["github.com"]) throws -> String? {
        guard let current = AppVersion(installed) else { throw UpdateManifest.Problem.badVersion(installed) }
        return try UpdateManifest.decode(data).update(over: current, system: AppVersion(system), trustedHosts: trustedHosts)?.version.description
    }
}
