import Foundation

// The network filter runs as root, in a process of its own. GuardDog's app (and in time its helper and its command-line
// tool) talk to it over XPC: the app sends requests and gets answers, and the filter sends what happens (connections
// opening, their traffic, their closing) in batches. Every message is a Codable value carried as Data, so the XPC
// interface itself stays tiny and new messages need no change to it.

/// What the filter offers its clients.
@objc public protocol FilterServiceXPC {
    /// The first message on a connection: who the client is (`ClientHello`). The answer is the filter's status
    /// (`FilterStatus`), or a `FilterResponse.failure`.
    func hello(_ request: Data, reply: @escaping @Sendable (Data) -> Void)
    /// Any other request (`FilterRequest`), answered with a `FilterResponse`.
    func call(_ request: Data, reply: @escaping @Sendable (Data) -> Void)
}

/// What a client offers the filter: somewhere to send what happens.
@objc public protocol FilterClientXPC {
    /// A batch of `FilterEvent`s, oldest first.
    func deliver(_ events: Data)
}

/// The XPC interfaces, for both ends.
public enum FilterXPC {
    public static var serviceInterface: NSXPCInterface { NSXPCInterface(with: FilterServiceXPC.self) }
    public static var clientInterface: NSXPCInterface { NSXPCInterface(with: FilterClientXPC.self) }

    /// How long a client waits for the filter to answer its hello before it gives up.
    public static let helloTimeout: TimeInterval = 20
}

/// What kind of client is connecting.
public enum ClientRole: String, Codable, Sendable {
    case app, helper, commandLine
    /// GuardDog's widgets (on the desktop, in Notification Center and Control Center): they only read, and switch the
    /// filter and its mode (`WidgetAccess`).
    case widget
}

public struct ClientHello: Codable, Sendable, Equatable {
    public var role: ClientRole
    /// The client's version ("1.0.0 (3)"), for the filter's log.
    public var version: String
    /// The user the client runs as.
    public var userID: UInt32

    public init(role: ClientRole, version: String, userID: UInt32) {
        self.role = role
        self.version = version
        self.userID = userID
    }
}

/// How often the filter reports each connection's traffic. Set when a connection starts, so a change applies to new
/// connections.
public enum ReportRate: String, Codable, Sendable {
    /// About every 5 seconds: when nothing shows traffic live.
    case low
    /// About every second: while the Monitor shows.
    case medium
}

/// Whether the filter can tell which program made a connection.
public enum IdentityHealth: Codable, Sendable, Equatable {
    /// No connection has been looked at yet.
    case untested
    /// Code signatures are read.
    case working
    /// Reading them failed: the reason, for the log and the status.
    case failing(String)
}

/// The filter's state, as it tells a client that says hello (and again when it changes).
public struct FilterStatus: Codable, Sendable, Equatable {
    public var version: String
    public var build: String
    public var startedAt: Date
    /// Connections seen since the filter started.
    public var connectionsSeen: Int
    /// Connections open now.
    public var connectionsOpen: Int
    /// Connections denied since the filter started.
    public var connectionsDenied: Int
    public var identity: IdentityHealth
    /// Whether the filter runs in a sandbox.
    public var isSandboxed: Bool
    /// GuardDog's DNS proxy, as a light; nil from a filter that doesn't say.
    public var dns: DNSState?

    public init(version: String, build: String, startedAt: Date, connectionsSeen: Int, connectionsOpen: Int, connectionsDenied: Int = 0,
                identity: IdentityHealth, isSandboxed: Bool, dns: DNSState? = nil) {
        self.version = version
        self.build = build
        self.startedAt = startedAt
        self.connectionsSeen = connectionsSeen
        self.connectionsOpen = connectionsOpen
        self.connectionsDenied = connectionsDenied
        self.identity = identity
        self.isSandboxed = isSandboxed
        self.dns = dns
    }
}

/// A connection's traffic so far.
public struct FlowTraffic: Codable, Sendable, Equatable {
    public var id: UUID
    /// Bytes received from the other computer.
    public var received: UInt64
    /// Bytes sent to it.
    public var sent: UInt64
    public var at: Date

    public init(id: UUID, received: UInt64, sent: UInt64, at: Date) {
        self.id = id
        self.received = received
        self.sent = sent
        self.at = at
    }
}

/// A connection the filter knows, with its traffic: what a snapshot lists.
public struct FlowRecord: Codable, Sendable, Equatable {
    public var facts: FlowFacts
    public var traffic: FlowTraffic
    /// When it closed; nil while it's open. A denied connection closes as it's denied.
    public var closed: Date?
    public var verdict: FlowVerdict

    public init(facts: FlowFacts, traffic: FlowTraffic, closed: Date?, verdict: FlowVerdict = .watching) {
        self.facts = facts
        self.traffic = traffic
        self.closed = closed
        self.verdict = verdict
    }
}

/// Something a client asks the filter.
public enum FilterRequest: Codable, Sendable, Equatable {
    /// The filter's status now.
    case status
    /// The connections open now and those closed lately, so a client that has just connected can show them.
    case snapshot
    /// How often to report traffic, from now on.
    case setReportRate(ReportRate)
    /// Whether to send this client what happens.
    case subscribe(Bool)
    /// Every rule, with how often each was used.
    case rules
    case addRules([Rule])
    /// Replaces the rules with these identifiers.
    case updateRules([Rule])
    case deleteRules([UUID])
    case settings
    case setSettings(FilterSettings)
    /// The connections waiting for an answer.
    case alerts
    case answer(AlertAnswer)
    /// The person can't be interrupted now (a full-screen app is in front): the alert is decided as the fallback
    /// decides when no one can answer, and listed for review.
    case passAlert(UUID)
    /// The hosts that had connections or traffic in a time, for the Monitor's list and map.
    case history(HistoryQuery)
    /// Traffic step by step across a time, for the chart.
    case chart(ChartQuery)
    /// The connections that started in a time, newest first, for the log.
    case log(LogQuery)
    /// GuardDog's figures at a glance, for its widgets (`ActivitySummary`).
    case summary
    /// Deletes the history of some apps and hosts ("Remove from List").
    case forgetHistory(HistoryScope)

    /// Profiles, networks, groups and blocklists.
    case library
    case saveProfile(Profile)
    /// Deletes a profile and the rules in it.
    case deleteProfile(UUID)
    /// Turns a profile on (nil: every profile off).
    case activateProfile(UUID?)
    case saveGroup(RuleGroup)
    /// Deletes a group and its rules.
    case deleteGroup(UUID)
    case saveBlocklist(Blocklist)
    /// Adds a blocklist kept on this Mac, its entries read from a file's content, or puts a file's entries in place of
    /// such a list's.
    case saveBlocklistFile(Blocklist, Data)
    case deleteBlocklist(UUID)
    /// What a blocklist lists, and for one kept on this Mac its file, for exporting it.
    case blocklistFile(UUID)
    /// Downloads these subscriptions (blocklists and remote groups) now; empty for every one.
    case updateSubscriptions([UUID])
    /// Blocklist entries, a page at a time.
    case blocklistEntries(BlocklistEntryQuery)
    /// How many connections each list denied, and all of them together.
    case blocklistTotals
    /// The entry of the lists that are on that would deny a connection to this host name or address, if one would.
    case blocklistMatch(host: String?, address: String?)
    /// Turns blocklist entries off (false) or on again, in every list that has them.
    case setEntriesEnabled([String], Bool)
    /// Which of the blocklists that are on list each of these: host names, addresses, or entries as they're listed.
    case listsNaming([String])
    /// Renames a network, or changes what joining it does.
    case saveNetwork(KnownNetwork)
    case forgetNetworks([String])
    /// The Wi-Fi network's name, read by GuardDog Helper.
    case noteWiFiName(String?)
    /// Several changes at once, or none.
    case changeRules(RuleChanges)
    /// Temporary rules that ended lately.
    case endedRules
    /// Brings ended rules back, to last forever.
    case restoreEnded([UUID])
    case forgetEnded([UUID])
    /// Everything to back up.
    case backup
    /// The backups the filter made by itself.
    case backups
    /// Puts a backup in place, with an administrator's authorization (`AuthorizationExternalForm`).
    case restore(FilterBackup, authorization: Data)
    /// Puts one of the filter's own backups (by name) in place, with an administrator's authorization.
    case restoreBackup(String, authorization: Data)
    /// How the DNS proxy is doing.
    case dnsStatus
    /// The DNS proxy's latest lookups.
    case dnsLog(DNSLogQuery)
    /// Looks a name up through a server, as the DNS proxy would.
    case testDNS(DNSServer)
    /// Looks a given name up through a server: a made-up one (so no cache can answer it) or one the person typed.
    case testDNSName(DNSServer, name: String)
    /// An administrator's authorization (`AuthorizationExternalForm` for `AdminLock.right`): this client may make
    /// locked changes for a while.
    case unlock(Data)
    /// This client is done with locked changes.
    case lock
    /// What this client may do now: whether it's unlocked, and until when.
    case access
    /// Uninstalling, with "delete rules and history": the filter deletes everything it keeps and writes nothing more.
    /// Always needs an administrator.
    case erase
    /// Starts recording a program's traffic for this client (`guarddog capture`, the Monitor's Capture Traffic…): the
    /// bytes of the connections the rules let through that open from now on, sent to this client alone as `capture`
    /// events. Reaching beyond the asker's own programs needs an administrator (`CapturePolicy`).
    case startCapture(CaptureRequest)
    /// Stops one of this client's captures: its connections are let go, and a last batch says it ended.
    case stopCapture(UUID)
}

/// The filter's answer.
public enum FilterResponse: Codable, Sendable, Equatable {
    case status(FilterStatus)
    case snapshot([FlowRecord])
    case rules([Rule])
    case settings(FilterSettings)
    case alerts([PendingAlert])
    case history([HistoryHost])
    case chart([ChartBucket])
    case log([LoggedConnection])
    case summary(ActivitySummary)
    case library(RuleLibrary)
    case blocklistEntries(BlocklistEntryPage)
    case blocklistTotals(BlocklistTotals)
    case blocklistMatch(BlocklistMatch?)
    /// nil: there's no such list, or it isn't downloaded yet.
    case blocklistFile(BlocklistFile?)
    /// The lists that name each of those asked about; one that no list names is left out.
    case listsNaming([String: [UUID]])
    case endedRules([EndedRule])
    case backup(FilterBackup)
    case backups([BackupInfo])
    case dnsStatus(DNSStatusReport)
    case dnsLog([DNSLogEntry])
    case dnsTest(DNSTestResult)
    /// The change needs an administrator (Settings ▸ Security): ask one, send `unlock`, and send the change again. Says
    /// what the change is, for the dialog.
    case locked(String)
    /// What this client may do: unlocked until a time, or not (nil).
    case access(unlockedUntil: Date?)
    case ok
    case failure(String)
}

/// Something that happened, sent to subscribed clients.
public enum FilterEvent: Codable, Sendable, Equatable {
    /// A connection started, and what the filter did with it.
    case opened(FlowFacts, FlowVerdict)
    /// A connection that waited for an answer was decided (or given up on by macOS).
    case verdict(UUID, FlowVerdict)
    case traffic(FlowTraffic)
    /// The connection closed, with its traffic in the end.
    case closed(FlowTraffic)
    case status(FilterStatus)
    /// The rules changed: all of them, as they are now.
    case rules([Rule])
    case settings(FilterSettings)
    /// The connections waiting for an answer changed: all of them, as they are now.
    case alerts([PendingAlert])
    /// Profiles, networks, groups or blocklists changed: all of them, as they are now.
    case library(RuleLibrary)
    /// Something to tell the person about.
    case notice(FilterNotice)
    /// A notification or sound rule covered a connection.
    case cue(ConnectionCue)
    /// What one of this client's captures recorded: sent to the client that asked for it, and to no one else.
    case capture(CaptureBatch)
}

/// Turns messages into Data and back: binary property lists, which are compact and quick to read.
public enum XPCCodec {
    public static func encode<Value: Codable>(_ value: Value) -> Data {
        let encoder = PropertyListEncoder()
        encoder.outputFormat = .binary
        // Values are wrapped so a top-level enum or array encodes the same way as any other value.
        return (try? encoder.encode(Envelope(value: value))) ?? Data()
    }

    public static func decode<Value: Codable>(_ type: Value.Type, from data: Data) throws -> Value {
        try PropertyListDecoder().decode(Envelope<Value>.self, from: data).value
    }

    private struct Envelope<Value>: Codable where Value: Codable {
        var value: Value
    }
}
