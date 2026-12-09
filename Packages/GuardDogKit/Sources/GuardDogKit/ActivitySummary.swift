import Foundation

/// GuardDog's figures at a glance, for its widgets: on the desktop, in Notification Center and in GuardDog Helper's
/// panel. The filter makes it from what it keeps anyway (the history, the last seconds of traffic and the DNS proxy's
/// counts) and keeps it a few seconds, so widgets may ask often.
public struct ActivitySummary: Codable, Sendable, Equatable {
    /// How far back the day's figures go.
    public static let window: TimeInterval = 86_400
    /// The most denied connections listed.
    public static let recentLimit = 8
    /// The last hour's chart, a minute a step.
    public static let hourSteps = 60

    /// A connection the filter denied lately.
    public struct Denial: Codable, Sendable, Equatable, Identifiable {
        public var id: UUID
        /// The app's name, as GuardDog shows it ("Safari", "curl").
        public var app: String
        /// The app's bundle, for its icon; nil for a program that isn't inside an app.
        public var appPath: String?
        /// The app's key (`ProcessIdentity.key`) and the host's id (`HostKey.id`), for a link to it in the Monitor.
        public var appKey: String
        public var hostID: String
        /// The name (or address) of the other computer.
        public var remote: String
        public var isIncoming: Bool
        public var at: Date
        /// Whether a blocklist denied it, rather than a rule or the mode.
        public var byBlocklist: Bool

        public init(id: UUID, app: String, appPath: String?, appKey: String, hostID: String, remote: String, isIncoming: Bool, at: Date,
                    byBlocklist: Bool) {
            self.id = id
            self.app = app
            self.appPath = appPath
            self.appKey = appKey
            self.hostID = hostID
            self.remote = remote
            self.isIncoming = isIncoming
            self.at = at
            self.byBlocklist = byBlocklist
        }

        /// A denied connection of `app` to the host `key`.
        public init(id: UUID, app: ProcessIdentity, key: HostKey, at: Date, byBlocklist: Bool) {
            self.init(id: id, app: app.isUnknown ? "Unknown program" : app.displayName, appPath: app.appPath, appKey: key.app,
                      hostID: key.id, remote: key.name, isIncoming: key.direction == .incoming, at: at, byBlocklist: byBlocklist)
        }
    }

    /// When the filter made it.
    public var madeAt: Date
    /// The filter's switch: on, off, or off until a time.
    public var filterSwitch: FilterSwitch
    /// The mode in effect: the profile's, when the profile that's on has one.
    public var mode: FilterMode
    /// The profile that's on; nil when none is.
    public var profileName: String?
    /// Whether the profile that's on sets the mode, so the mode can't be changed while it's on.
    public var profileSetsMode: Bool
    /// Whether Settings ▸ Security locks the switch and the mode. A widget can't ask an administrator, so it opens
    /// GuardDog instead of changing them.
    public var switchingLocked: Bool

    /// The last day: connections made, connections denied, and of those, the ones a blocklist denied.
    public var connections: Int
    public var denied: Int
    public var blockedByBlocklists: Int
    /// Bytes sent and received in the last day.
    public var sent: UInt64
    public var received: UInt64
    /// Lookups GuardDog's DNS proxy answered in the last day (or since the filter started, when that's later), and how
    /// many of them it blocked; nil while the proxy is off.
    public var dnsLookups: Int?
    public var dnsBlocked: Int?
    /// Bytes a second, over the last few seconds.
    public var sendRate: Double
    public var receiveRate: Double
    /// The latest denied connections, newest first.
    public var recentDenials: [Denial]
    /// The last hour, a minute a step, oldest first; the last step is the minute going on now.
    public var lastHour: [ChartBucket]

    public init(madeAt: Date, filterSwitch: FilterSwitch = .on, mode: FilterMode = .ask, profileName: String? = nil,
                profileSetsMode: Bool = false, switchingLocked: Bool = false, connections: Int = 0, denied: Int = 0,
                blockedByBlocklists: Int = 0, sent: UInt64 = 0, received: UInt64 = 0, dnsLookups: Int? = nil, dnsBlocked: Int? = nil,
                sendRate: Double = 0, receiveRate: Double = 0, recentDenials: [Denial] = [], lastHour: [ChartBucket] = []) {
        self.madeAt = madeAt
        self.filterSwitch = filterSwitch
        self.mode = mode
        self.profileName = profileName
        self.profileSetsMode = profileSetsMode
        self.switchingLocked = switchingLocked
        self.connections = connections
        self.denied = denied
        self.blockedByBlocklists = blockedByBlocklists
        self.sent = sent
        self.received = received
        self.dnsLookups = dnsLookups
        self.dnsBlocked = dnsBlocked
        self.sendRate = sendRate
        self.receiveRate = receiveRate
        self.recentDenials = recentDenials
        self.lastHour = lastHour
    }

    /// A summary from what the history says (`HistoryStore.glance`), the rate now, the DNS proxy's counts (nil while
    /// it's off), and the filter's settings.
    public init(glance: HistoryGlance, sendRate: Double, receiveRate: Double, dns: (lookups: Int, blocked: Int)?, settings: FilterSettings,
                library: RuleLibrary) {
        self.init(madeAt: glance.madeAt, connections: glance.day.connections, denied: glance.day.denied,
                  blockedByBlocklists: min(glance.blockedByBlocklists, glance.day.denied), sent: glance.day.sent, received: glance.day.received,
                  dnsLookups: dns?.lookups, dnsBlocked: dns?.blocked, sendRate: max(0, sendRate), receiveRate: max(0, receiveRate),
                  recentDenials: glance.recentDenials, lastHour: glance.lastHour)
        describe(settings, library: library)
    }

    /// Takes the filter's state from its settings as they are now: the switch, the mode in effect and the profile that's
    /// on. The filter keeps its figures a few seconds, but never the state, which a widget's button has just changed.
    public mutating func describe(_ settings: FilterSettings, library: RuleLibrary) {
        let profile = library.profile(settings.activeProfileID)
        filterSwitch = settings.filterSwitch
        mode = profile?.mode ?? settings.mode
        profileName = profile?.name
        profileSetsMode = profile?.mode != nil
        switchingLocked = settings.security.locksSwitching
    }

    /// Whether the rules apply at `date`.
    public func isOn(at date: Date) -> Bool { filterSwitch.isOn(at: date) }

    /// Everything sent and received in the last day.
    public var total: UInt64 { sent &+ received }

    /// The part of the day's traffic that was sent, from 0 to 1; nil when nothing was sent or received.
    public var sentShare: Double? {
        total == 0 ? nil : Double(sent) / Double(total)
    }

    /// The busiest minute of the last hour, one way: the height the hour's chart is drawn to.
    public var lastHourPeak: UInt64 {
        lastHour.reduce(0) { max($0, $1.counts.sent, $1.counts.received) }
    }

    /// Made-up figures, for a widget's placeholder while the real ones come and for the widget gallery.
    public static func example(at now: Date) -> ActivitySummary {
        let minute = (now.timeIntervalSince1970 / 60).rounded(.down) * 60
        let hour = (0..<hourSteps).map { step -> ChartBucket in
            let wave = 1 + sin(Double(step) / 6) * 0.5 + (step % 7 == 3 ? 1.4 : 0)
            return ChartBucket(start: Date(timeIntervalSince1970: minute - Double(hourSteps - 1 - step) * 60),
                               counts: HistoryCounts(sent: UInt64(380_000 * wave), received: UInt64(2_600_000 * wave), connections: 40,
                                                     denied: step % 9 == 0 ? 2 : 0))
        }
        let denials: [(String, String?, String, TimeInterval, Bool)] = [
            ("Safari", "/Applications/Safari.app", "ads.example.net", 40, true),
            ("Terminal", "/System/Applications/Utilities/Terminal.app", "example.com", 260, false),
            ("Mail", "/System/Applications/Mail.app", "tracker.example.org", 900, true),
            ("curl", nil, "203.0.113.7", 2_400, false),
        ]
        return ActivitySummary(madeAt: now, connections: 18_420, denied: 312, blockedByBlocklists: 241, sent: 412_000_000,
                               received: 3_140_000_000, dnsLookups: 9_870, dnsBlocked: 640, sendRate: 48_000, receiveRate: 1_250_000,
                               recentDenials: denials.map { app, path, remote, ago, blocklist in
                                   Denial(id: UUID(), app: app, appPath: path, appKey: app, hostID: "\(app)|outgoing|\(remote)", remote: remote,
                                          isIncoming: false, at: now.addingTimeInterval(-ago), byBlocklist: blocklist)
                               },
                               lastHour: hour)
    }
}

/// What the history says for a summary (`HistoryStore.glance`).
public struct HistoryGlance: Sendable, Equatable {
    public var madeAt: Date
    /// The last day, added up.
    public var day: HistoryCounts
    /// The last day's connections a blocklist denied.
    public var blockedByBlocklists: Int
    /// The latest denied connections, newest first.
    public var recentDenials: [ActivitySummary.Denial]
    /// The last hour, a minute a step, oldest first.
    public var lastHour: [ChartBucket]

    public init(madeAt: Date, day: HistoryCounts, blockedByBlocklists: Int, recentDenials: [ActivitySummary.Denial], lastHour: [ChartBucket]) {
        self.madeAt = madeAt
        self.day = day
        self.blockedByBlocklists = blockedByBlocklists
        self.recentDenials = recentDenials
        self.lastHour = lastHour
    }
}

/// How much a running total rose in the last day, from notes of it taken now and then: for counts kept only since a
/// process started, as the DNS proxy's are. The filter notes them once a minute, and whenever a widget asks. A total
/// lower than the last one noted started over (the filter restarted), so all of it is new.
public struct RollingTally: Sendable, Equatable {
    /// How far back it counts.
    public let window: TimeInterval
    /// What the total rose by, minute by minute (minutes since 1970).
    private var rises: [Int64: Int] = [:]
    private var lastTotal: Int?

    public init(window: TimeInterval = ActivitySummary.window) {
        self.window = window
    }

    /// The total as it is at `date`.
    public mutating func note(total: Int, at date: Date) {
        let rise = lastTotal.map { total >= $0 ? total - $0 : total } ?? total
        lastTotal = total
        let minute = Self.minute(date)
        if rise > 0 { rises[minute, default: 0] += rise }
        let first = Self.minute(date.addingTimeInterval(-window))
        if rises.keys.contains(where: { $0 < first }) { rises = rises.filter { $0.key >= first } }
    }

    /// How much the total rose in the window that ends at `date`, to the minute.
    public func count(at date: Date) -> Int {
        let first = Self.minute(date.addingTimeInterval(-window)), last = Self.minute(date)
        return rises.reduce(0) { $1.key >= first && $1.key <= last ? $0 + $1.value : $0 }
    }

    private static func minute(_ date: Date) -> Int64 {
        Int64((date.timeIntervalSince1970 / 60).rounded(.down))
    }

    /// A made-up day before `now`, for the sample: `perHour` an hour by day, a quarter of it at night.
    public static func sample(perHour: Int, before now: Date) -> RollingTally {
        var tally = RollingTally()
        var total = 0
        tally.note(total: total, at: now.addingTimeInterval(-ActivitySummary.window + 60))
        for hoursAgo in stride(from: 23, through: 1, by: -1) {
            let date = now.addingTimeInterval(-Double(hoursAgo) * 3_600)
            let busy = (8...22).contains(Calendar.current.component(.hour, from: date))
            total += busy ? perHour : perHour / 4
            tally.note(total: total, at: date)
        }
        return tally
    }
}

/// What GuardDog's widgets may ask of the filter: to read (the summary, the status, the settings), and the changes their
/// buttons make (turning the filter on or off, and the mode). Anything else from a widget is turned down, and what
/// Settings ▸ Security locks still needs an administrator, which a widget can't ask for.
public enum WidgetAccess {
    /// Whether a widget may make the request, given the settings as they are now.
    public static func allows(_ request: FilterRequest, current: FilterSettings) -> Bool {
        switch request {
        case .summary, .status, .settings, .access:
            return true
        case let .setSettings(new):
            // Only the switch and the mode (and saying a mode was chosen, which goes with choosing one).
            var rest = new
            rest.filterSwitch = current.filterSwitch
            rest.mode = current.mode
            rest.hasChosenMode = current.hasChosenMode
            return rest == current
        default:
            return false
        }
    }

    /// What the filter answers a request a widget may not make.
    public static let refusal = "GuardDog’s widgets can only show its figures and switch the filter and its mode."
}
