import Foundation

/// What the filter needs to know about the Mac to tell whether a temporary rule still lasts.
public protocol FilterEnvironment: Sendable {
    /// This boot of the Mac: changes when it restarts.
    var bootSession: String { get }
    /// Whether a program instance is still running.
    func isRunning(_ instance: ProcessInstance) -> Bool
    /// The login session a user has now, if they're logged in.
    func loginSession(of userID: UInt32) -> LoginSession?
    /// The identifiers of every login session there is now; nil when they can't be told.
    func loginSessions() -> Set<String>?
}

/// An environment whose answers are set by hand: for the sample traffic and the tests.
public final class FixedEnvironment: FilterEnvironment, @unchecked Sendable {
    private let lock = NSLock()
    private var boot: String
    private var running: Set<ProcessInstance>?
    private var sessions: [UInt32: LoginSession]

    /// `running` nil: every instance runs.
    public init(bootSession: String = "boot-1", running: Set<ProcessInstance>? = nil, sessions: [UInt32: LoginSession] = [:]) {
        boot = bootSession
        self.running = running
        self.sessions = sessions
    }

    public var bootSession: String {
        get { lock.withLock { boot } }
        set { lock.withLock { boot = newValue } }
    }

    public func setRunning(_ instances: Set<ProcessInstance>?) { lock.withLock { running = instances } }
    public func setSessions(_ sessions: [UInt32: LoginSession]) { lock.withLock { self.sessions = sessions } }

    public func isRunning(_ instance: ProcessInstance) -> Bool { lock.withLock { running?.contains(instance) ?? true } }
    public func loginSession(of userID: UInt32) -> LoginSession? { lock.withLock { sessions[userID] } }
    public func loginSessions() -> Set<String>? { lock.withLock { Set(sessions.values.map(\.sessionID)) } }
}

/// What the filter does with a new connection.
public enum CoreDecision: Sendable, Equatable {
    case allow(FlowVerdict)
    case deny(FlowVerdict)
    /// Hold it until someone answers the alert (`isNew` when the alert is new, rather than one it joined).
    case pause(alertID: UUID, isNew: Bool)
}

/// A held connection that was decided: resume it (`resume`) with the verdict, or, when macOS already gave up on it,
/// just record what happened.
public struct FlowResolution: Sendable, Equatable {
    public var flowID: UUID
    public var verdict: FlowVerdict
    public var resume: Bool

    public init(flowID: UUID, verdict: FlowVerdict, resume: Bool) {
        self.flowID = flowID
        self.verdict = verdict
        self.resume = resume
    }
}

public enum FilterCoreError: Error, Equatable, LocalizedError {
    case noSuchAlert
    case invalidRule(String)
    case subscribedRule
    case invalid(String)

    public var errorDescription: String? {
        switch self {
        case .noSuchAlert: "That connection was already decided."
        case let .invalidRule(reason): reason
        case .subscribedRule: "Rules from a subscribed group can’t be changed or deleted here: turn them off instead, or unsubscribe from the group."
        case let .invalid(reason): reason
        }
    }
}

/// The filter's decisions: the rules, the mode, the connections waiting for an answer, and the rules' lifetimes. Kept
/// apart from the network filter itself so the same code decides the sample traffic and is tested on its own.
///
/// Everything here is behind one lock, held briefly: the filter's queue decides connections while XPC's answer alerts
/// and a timer ticks. What happens is collected (`drain`) for the filter to act on and tell its clients.
public final class FilterCore: @unchecked Sendable {
    /// macOS waits this long for a held UDP connection to be decided, then drops it.
    public static let udpWait: TimeInterval = 10
    /// The most rules made silently while nothing has been reviewed, so a flood of connections can't grow the rules
    /// forever: beyond it, connections are decided without a rule.
    public static let reviewRuleLimit = 5_000
    /// The most alerts waiting at once, so a flood of connections can't grow them forever: beyond it, a connection
    /// that would be asked about is decided as when no one can answer.
    public static let alertLimit = 1_000

    let lock = NSLock()
    let environment: FilterEnvironment
    let clock: @Sendable () -> Date

    /// Every rule: this Mac's, and those of subscribed groups (which aren't kept with them, but come again with each
    /// download).
    var rules: [Rule]
    var indexByID: [UUID: Int] = [:]
    /// The programs enabled rules are about, by path, for telling when a program's code changed.
    private var identitiesByPath: [String: [ProcessIdentity]] = [:]
    /// The rules that apply now: those in no profile or the one that's on, in no group or one that's on.
    var compiled: CompiledRules
    var settings: FilterSettings
    private var sessions: Set<String>?

    /// Profiles, networks, groups and blocklists.
    var library: RuleLibrary
    /// The entries of the blocklists (and remote groups) that are on, filed for lookups.
    var blocklist = BlocklistIndex()
    var ownProcessID: Int32?
    /// What each blocklist and remote group lists, by its identifier.
    var listContents: [UUID: BlocklistContent] = [:]
    /// The files the blocklists kept on this Mac were read from, as they were chosen, by list: kept for backups and
    /// exports, and on disk by the filter.
    var listFiles: [UUID: Data] = [:]
    /// The lists kept on this Mac whose file changed since the filter last saved them.
    var listFilesChanged: Set<UUID> = []
    /// Changes when what the blocklists list does, so the index is filed again (`rebuildBlocklistIndex`).
    var listGeneration = 0
    var indexedGeneration = 0
    /// How often each blocklist entry denied a connection.
    var entryUse: [String: BlocklistEntryUse] = [:]
    /// How often each list denied one (`BlocklistUse`).
    var listUse: [UUID: BlocklistUse] = [:]
    /// No list's use was kept yet (a GuardDog from before it was): it's worked out once from the entries' use, against
    /// the lists as they are, once their entries are filed (`rebuildBlocklistIndex`).
    var seedsListUse = false
    /// Temporary rules that ended lately, newest first.
    var ended: [EndedRule] = []
    /// Subscriptions to download at once (Update Now).
    var forcedUpdates: Set<UUID> = []
    /// The most ended rules kept.
    public static let endedKept = 100
    /// The second cues were last counted in, and how many were sent in it (`ConnectionCue.perSecond`).
    var cueSecond = Date.distantPast
    var cuesThisSecond = 0
    /// See `rulingGeneration`.
    var generation = 0

    private struct Waiting {
        var flowID: UUID
        var transport: TransportProtocol
        var since: Date
    }

    private struct AlertState {
        var alert: PendingAlert
        var key: String
        var waiting: [Waiting]
    }

    private var alerts: [UUID: AlertState] = [:]
    private var alertKeys: [String: UUID] = [:]

    var events: [FilterEvent] = []
    private var resolutions: [FlowResolution] = []
    /// Changes worth keeping on disk: the rules (which includes their use), the settings, the library, the ended rules
    /// and the blocklist entries' use.
    var rulesChanged = false
    var settingsChanged = false
    /// The extra local networks last handed to `LocalNetworks` (Settings ▸ Advanced).
    private var appliedLocalNetworks: [String] = []
    var libraryChanged = false
    var endedChanged = false
    var entryUseChanged = false
    var listUseChanged = false

    /// `listUse` nil: none was kept, so it's worked out from `entryUse` (see `seedsListUse`).
    public init(rules: [Rule], settings: FilterSettings, library: RuleLibrary = RuleLibrary(), ended: [EndedRule] = [],
                entryUse: [String: BlocklistEntryUse] = [:], listUse: [BlocklistUse]? = nil, environment: FilterEnvironment,
                clock: @escaping @Sendable () -> Date = { Date() }) {
        self.environment = environment
        self.clock = clock
        var library = library
        let hadFactoryGroups = library.groups.contains { $0.kind == .factory }
        let addedGroups = library.addFactoryGroups(now: clock())
        // A factory group that came with a newer GuardDog brings its rules, and so does a factory rule that did.
        let joiningGroups = FactoryGroups.rulesJoining(rules, added: addedGroups, hadFactoryGroups: hadFactoryGroups, now: clock())
        let joining = joiningGroups + FactoryRules.rulesJoining(rules + joiningGroups, now: clock())
        // Rules that come with GuardDog, kept before their group existed, are filed in it.
        self.rules = (rules + joining).map { rule in
            var rule = rule
            if rule.groupID == nil, rule.origin == .factory { rule.groupID = FactoryGroups.group(ofFactoryRule: rule.id) }
            return rule
        }
        var settings = settings
        if library.profile(settings.activeProfileID) == nil { settings.activeProfileID = nil }
        self.settings = settings
        if !settings.advanced.extraLocalNetworks.isEmpty {
            appliedLocalNetworks = settings.advanced.extraLocalNetworks
            LocalNetworks.set(appliedLocalNetworks)
        }
        self.library = library
        self.ended = ended
        self.entryUse = entryUse
        if let listUse {
            self.listUse = Dictionary(listUse.map { ($0.list, $0) }) { first, _ in first }
        } else {
            // With no list now, there's none to credit: a list added later starts from nothing.
            seedsListUse = !entryUse.isEmpty && (!library.blocklists.isEmpty || library.groups.contains(where: \.isRemote))
            listUseChanged = !seedsListUse
        }
        compiled = CompiledRules([])
        sessions = environment.loginSessions()
        if hadFactoryGroups, !addedGroups.isEmpty { libraryChanged = true }
        rulesChanged = !joining.isEmpty
        reindex()
        lock.withLock {
            compiled = CompiledRules(self.rules.filter { self.applies($0) })
            // Rules from before the Mac last restarted, or for a session or app instance that has gone, are let go now.
            expireLocked(clock())
        }
        events = []
    }

    // MARK: Reading

    public var currentRules: [Rule] { lock.withLock { rules } }
    public var currentSettings: FilterSettings { lock.withLock { settings } }
    public var currentAlerts: [PendingAlert] { lock.withLock { sortedAlerts() } }
    public var currentLibrary: RuleLibrary { lock.withLock { library } }
    public var currentEnded: [EndedRule] { lock.withLock { ended } }

    /// The mode in effect: the profile's that's on, when it has one; else the mode set.
    public var mode: FilterMode { lock.withLock { effectiveMode } }

    var effectiveMode: FilterMode { library.profile(settings.activeProfileID)?.mode ?? settings.mode }

    /// Whether a rule applies with the profile that's on and the groups as they are.
    func applies(_ rule: Rule) -> Bool { library.applies(rule, activeProfile: settings.activeProfileID) }

    /// Whether a rule comes from a subscribed group, and so can be turned off but not changed or deleted.
    func isSubscribed(_ rule: Rule) -> Bool { library.group(rule.groupID)?.isRemote == true }

    /// The rules that apply to a connection, the one that decides first.
    /// Whether a Hide rule covers a connection: it's then left out of the history and the Monitor.
    public func hides(_ facts: FlowFacts) -> Bool {
        lock.withLock {
            let now = clock()
            return compiled.hides(facts) { self.lasts($0, for: facts, at: now) }
        }
    }

    public func matchingRules(_ facts: FlowFacts) -> [RuleMatch] {
        lock.withLock {
            let now = clock()
            return compiled.matching(facts) { self.lasts($0, for: facts, at: now) }
        }
    }

    /// What happened since the last call: events for the clients, and held connections to resume. Of the events that
    /// carry a whole list (rules, settings, alerts), only the latest of each kind is kept.
    public func drain() -> (events: [FilterEvent], resolutions: [FlowResolution]) {
        lock.withLock {
            defer {
                events = []
                resolutions = []
            }
            var latestRules: Int?, latestSettings: Int?, latestAlerts: Int?, latestLibrary: Int?
            for (index, event) in events.enumerated() {
                switch event {
                case .rules: latestRules = index
                case .settings: latestSettings = index
                case .alerts: latestAlerts = index
                case .library: latestLibrary = index
                default: break
                }
            }
            let kept = events.enumerated().filter { index, event in
                switch event {
                case .rules: index == latestRules
                case .settings: index == latestSettings
                case .alerts: index == latestAlerts
                case .library: index == latestLibrary
                default: true
                }
            }.map(\.element)
            return (kept, resolutions)
        }
    }

    /// What changed since the last call and is kept on disk: nil for what didn't.
    public struct Changes: Sendable {
        /// This Mac's rules (not those of subscribed groups).
        public var rules: [Rule]?
        public var settings: FilterSettings?
        public var library: RuleLibrary?
        public var ended: [EndedRule]?
        public var entryUse: [String: BlocklistEntryUse]?
        public var listUse: [BlocklistUse]?
        /// The files of the blocklists kept on this Mac that changed, by list.
        public var listFiles: [UUID: Data]?
    }

    public func takeChanges() -> Changes {
        lock.withLock {
            defer {
                rulesChanged = false
                settingsChanged = false
                libraryChanged = false
                endedChanged = false
                entryUseChanged = false
                listUseChanged = false
                listFilesChanged = []
            }
            let files = listFiles.filter { listFilesChanged.contains($0.key) }
            return Changes(rules: rulesChanged ? rules.filter { !isSubscribed($0) } : nil, settings: settingsChanged ? settings : nil,
                           library: libraryChanged ? library : nil, ended: endedChanged ? ended : nil, entryUse: entryUseChanged ? entryUse : nil,
                           listUse: listUseChanged ? listUseRecords : nil, listFiles: files.isEmpty ? nil : files)
        }
    }

    // MARK: Deciding

    /// Decides a new connection. `presenter` is who could show an alert for it (nil when no one can).
    public func decide(_ facts: FlowFacts, presenter: ClientRole?) -> CoreDecision {
        lock.withLock {
            let decision = decideLocked(facts, presenter: presenter)
            switch decision {
            case let .allow(verdict), let .deny(verdict): cue(facts, verdict)
            case .pause: break
            }
            return decision
        }
    }

    /// The notification and sound rules that cover a decided connection, told to the clients. A connection GuardDog
    /// doesn't decide (its own, the resolver's, or any while the filter is off) tells nothing.
    func cue(_ facts: FlowFacts, _ verdict: FlowVerdict) {
        guard compiled.tells, verdict.action != .waiting else { return }
        switch verdict.reason {
        case .filterOff, .exempt, .expired, .watching, .waiting: return
        case .rule, .blocklist, .silentMode, .fallback, .answered, .autoAnswered: break
        }
        let now = clock()
        let allowed = verdict.action == .allowed
        for kind in [RuleAction.notify, .playSound] {
            guard let rule = compiled.telling(kind, facts, allowed: allowed, isActive: { self.lasts($0, for: facts, at: now) }) else { continue }
            if now.timeIntervalSince(cueSecond) >= 1 {
                cueSecond = now
                cuesThisSecond = 0
            }
            guard cuesThisSecond < ConnectionCue.perSecond else { return }
            cuesThisSecond += 1
            noteUse(rule.id, at: now)
            let what: ConnectionCue.Kind = kind == .notify ? .notification : .sound(rule.sound)
            events.append(.cue(ConnectionCue(ruleID: rule.id, kind: what, facts: facts, allowed: allowed)))
        }
    }

    private func decideLocked(_ facts: FlowFacts, presenter: ClientRole?) -> CoreDecision {
        let now = clock()
        if Self.isResolverLookup(facts) { return .allow(.exempt) }
        // The filter's own connections, to the DNS servers and lists chosen in Settings: never held (a held lookup
        // would hold every app's), never denied.
        if let own = ownProcessID, facts.pid == own { return .allow(.exempt) }
        if !settings.filterSwitch.isOn(at: now) { return .allow(.filterOff) }
        var askRule: UUID?
        let ruling = ruling(facts, at: now)
        if let listed = ruling.listed {
            noteEntryUse(listed, facts, at: now)
            return .deny(FlowVerdict(.denied, .blocklist, entry: listed.entry))
        }
        if let match = ruling.match {
            noteUse(match.rule.id, at: now)
            switch match.rule.action {
            case .allow: return .allow(FlowVerdict(.allowed, .rule, rule: match.rule.id))
            case .deny: return .deny(FlowVerdict(.denied, .rule, rule: match.rule.id))
            case .ask: askRule = match.rule.id
            case .hide, .notify, .playSound: break
            }
        }
        let changed = askRule == nil ? changedIdentity(of: facts.app) : nil
        let mode = effectiveMode
        if askRule == nil, changed == nil, mode != .ask {
            return silently(facts, action: mode == .allowSilently ? .allow : .deny, reason: .silentMode, at: now)
        }
        // No one to ask, or too many alerts waiting already (a connection joins one that's waiting, though).
        guard let presenter, alerts.count < Self.alertLimit || alertKeys[Self.alertKey(facts)] != nil else {
            if askRule != nil {
                // An Ask rule with no one to ask: the fallback, without a rule (the Ask rule stays in charge).
                let verdict = FlowVerdict(settings.fallback == .allow ? .allowed : .denied, .fallback, rule: nil)
                return settings.fallback == .allow ? .allow(verdict) : .deny(verdict)
            }
            return silently(facts, action: settings.fallback.action, reason: .fallback, at: now)
        }
        return hold(facts, presenter: presenter, askRule: askRule, changed: changed, at: now)
    }

    /// What the rules and the blocklists say of a connection: the blocklist entry that denies it, else the rule that
    /// decides it first, if any.
    private func ruling(_ facts: FlowFacts, at now: Date) -> (listed: BlocklistMatch?, match: RuleMatch?) {
        var match = compiled.decide(facts, isActive: { self.lasts($0, for: facts, at: now) })
        // A name read from the connection's own first bytes, which the app writes itself, and that no DNS answer
        // gave the address: with Settings ▸ Security's "Verify server names", it can deny but not allow. Any other
        // rule decides as if there were no name.
        if settings.security.verifiesServerNames, Self.isUnverifiedName(facts), match?.rule.action != .deny {
            var unnamed = facts
            unnamed.remoteHostname = nil
            match = compiled.decide(unnamed, isActive: { self.lasts($0, for: unnamed, at: now) })
        }
        if let listed = blocklist.match(facts, disabled: library.disabledEntries), match.map({ $0.rank < listed.rank }) ?? true {
            return (listed, nil)
        }
        return (nil, match)
    }

    /// Changes whenever something that decides connections may have: the rules, the settings, the profile, the groups
    /// or the blocklists. The filter then looks again at the connections open (`reconsider`).
    public var rulingGeneration: Int { lock.withLock { generation } }

    /// The connections already open that a rule or a blocklist now denies, with their verdicts: the filter cuts them
    /// off. Nothing else ends an open connection: one that no rule covers stays open, whatever the mode, and none is
    /// asked about. Those GuardDog never decides (the resolver's lookups, its own) stay open too, as does everything
    /// while the filter is off.
    public func reconsider(_ open: [FlowFacts]) -> [UUID: FlowVerdict] {
        lock.withLock {
            let now = clock()
            guard settings.filterSwitch.isOn(at: now) else { return [:] }
            var denied: [UUID: FlowVerdict] = [:]
            for facts in open where !Self.isResolverLookup(facts) && (ownProcessID == nil || facts.pid != ownProcessID) {
                let ruling = ruling(facts, at: now)
                let verdict: FlowVerdict
                if let listed = ruling.listed {
                    noteEntryUse(listed, facts, at: now)
                    verdict = FlowVerdict(.denied, .blocklist, entry: listed.entry)
                } else if let rule = ruling.match?.rule, rule.action == .deny {
                    noteUse(rule.id, at: now)
                    verdict = FlowVerdict(.denied, .rule, rule: rule.id)
                } else {
                    continue
                }
                denied[facts.id] = verdict
                cue(facts, verdict)
            }
            return denied
        }
    }

    /// The filter's own process, whose connections are always allowed.
    public var exemptProcessID: Int32? {
        get { lock.withLock { ownProcessID } }
        set { lock.withLock { ownProcessID = newValue } }
    }

    /// Whether a lookup should be answered "no such name" because a blocklist has the name: when Settings' DNS says so,
    /// the filter is on, and no rule that would decide a connection to the name before the list (the app's own exception,
    /// a high-priority rule) covers it, on the usual port for the web. Gives the entry, which counts it.
    public func dnsBlock(_ name: String, app: ProcessIdentity?) -> String? {
        lock.withLock {
            let now = clock()
            guard settings.dns.blocksListedNames, settings.filterSwitch.isOn(at: now), !blocklist.isEmpty else { return nil }
            // A connection to the name as the web makes them: TCP to port 443 (the address isn't known yet).
            let facts = FlowFacts(id: UUID(), started: now, direction: .outgoing, transport: .tcp,
                                  remote: NetworkEndpoint(address: "", port: 443), local: nil,
                                  remoteHostname: HostName.normalized(name), app: app ?? .unknown, via: nil, pid: 0)
            guard let listed = blocklist.match(facts, disabled: library.disabledEntries) else { return nil }
            // As when deciding a connection: the list decides only over a rule that ranks below its entry.
            if app != nil, let match = compiled.decide(facts, isActive: { self.lasts($0, for: facts, at: now) }), !(match.rank < listed.rank) {
                return nil
            }
            noteEntryUse(listed, facts, at: now)
            return listed.entry
        }
    }

    /// Whether a connection's name came only from its own first bytes (a TLS server name or an HTTP Host), which the
    /// app chooses, with no DNS answer behind it.
    public static func isUnverifiedName(_ facts: FlowFacts) -> Bool {
        facts.remoteHostname != nil && (facts.hostnameSource == .tls || facts.hostnameSource == .http)
    }

    /// A DNS lookup by macOS's resolver, made for every app: never held or dropped, or every app's names would fail.
    public static func isResolverLookup(_ facts: FlowFacts) -> Bool {
        let resolver = facts.via ?? facts.app
        guard resolver.path == "/usr/sbin/mDNSResponder", resolver.signer == .apple, facts.direction == .outgoing else { return false }
        return facts.servicePort == 53 || facts.servicePort == 853
    }

    /// Decides a connection without asking, and makes a rule for it to be reviewed.
    private func silently(_ facts: FlowFacts, action: RuleAction, reason: FlowVerdict.Reason, at now: Date) -> CoreDecision {
        let ruleID = makeReviewRule(for: facts, action: action, reason: reason, at: now)
        if let ruleID { noteUse(ruleID, at: now) }
        let verdict = FlowVerdict(action == .allow ? .allowed : .denied, reason, rule: ruleID)
        return action == .allow ? .allow(verdict) : .deny(verdict)
    }

    /// Makes the rule for a connection decided without asking, for review, unless `reviewRuleLimit` rules already wait
    /// for one: then it's decided without a rule.
    private func makeReviewRule(for facts: FlowFacts, action: RuleAction, reason: FlowVerdict.Reason, at now: Date) -> UUID? {
        guard rules.count(where: { $0.needsReview }) < Self.reviewRuleLimit else { return nil }
        let origin: RuleOrigin = switch reason {
        case .fallback: .fallback
        case .autoAnswered: .autoAnswer
        default: .silentMode
        }
        let rule = reviewRule(for: facts, action: action, origin: origin, at: now)
        insert([rule])
        return rule.id
    }

    /// The rule made for a connection decided without asking: the app, to the server's domain (or the server, as the
    /// alerts would offer), on the connection's port and protocol.
    private func reviewRule(for facts: FlowFacts, action: RuleAction, origin: RuleOrigin, at now: Date) -> Rule {
        let alert = PendingAlert(facts: facts, firstSeen: now)
        let remote: AlertRemoteScope = if facts.direction == .incoming, let address = facts.remote?.address {
            .address(address)
        } else {
            alert.defaultRemote(settings.defaultRemote)
        }
        // Made in the profile that's on: a profile that denies silently shouldn't leave its denials everywhere.
        var rule = Rule(process: .program(ProgramMatch(identity: facts.app)), direction: DirectionMatch(facts.direction), remote: remote.remote,
                        ports: facts.servicePort.map(PortSet.single) ?? .any, transport: facts.transport == .other ? nil : facts.transport,
                        action: action, needsReview: true, origin: origin, created: now, profileID: settings.activeProfileID)
        rule.owner = RuleOwner(userID: facts.userID)
        return rule
    }

    /// Holds a connection for an alert: a new one, or the one already waiting for a connection like it.
    private func hold(_ facts: FlowFacts, presenter: ClientRole, askRule: UUID?, changed: ProcessIdentity?, at now: Date) -> CoreDecision {
        let key = Self.alertKey(facts)
        let waiting = Waiting(flowID: facts.id, transport: facts.transport, since: now)
        if let id = alertKeys[key], var state = alerts[id] {
            state.waiting.append(waiting)
            state.alert.connectionCount += 1
            state.alert.waitingCount = state.waiting.count
            state.alert.lastSeen = now
            if let address = facts.remote?.address, !state.alert.addresses.contains(address), state.alert.addresses.count < 20 {
                state.alert.addresses.append(address)
            }
            alerts[id] = state
            events.append(.alerts(sortedAlerts()))
            return .pause(alertID: id, isNew: false)
        }
        let alert = PendingAlert(facts: facts, firstSeen: now, addresses: facts.remote.map { [$0.address] } ?? [],
                                 warnings: Self.warnings(for: facts, changed: changed, verifying: settings.security.verifiesServerNames), presenter: presenter, askRuleID: askRule)
        alerts[alert.id] = AlertState(alert: alert, key: key, waiting: [waiting])
        alertKeys[key] = alert.id
        events.append(.alerts(sortedAlerts()))
        return .pause(alertID: alert.id, isNew: true)
    }

    /// Connections alike enough to share one alert: the same app (through the same process), direction, server, port
    /// and protocol, run by the same user. One person's connections never join another's alert, so an alert, the
    /// connections it counts and the addresses it lists can be hidden from other people whole, and answering it
    /// decides only that person's.
    static func alertKey(_ facts: FlowFacts) -> String {
        [facts.app.key, facts.via?.key ?? "", facts.direction.rawValue, facts.remoteName, "\(facts.servicePort ?? 0)", facts.transport.rawValue,
         facts.userID.map(String.init) ?? ""]
            .joined(separator: "|")
    }

    static func warnings(for facts: FlowFacts, changed: ProcessIdentity?, verifying: Bool = false) -> [AlertWarning] {
        var warnings: [AlertWarning] = []
        if let changed { warnings.append(.codeChanged(previous: changed)) }
        let signer = facts.app.signer
        if !signer.isTrusted, !facts.app.isUnknown { warnings.append(.signature(signer)) }
        if facts.app.path.contains("/AppTranslocation/") { warnings.append(.translocated) }
        if let host = facts.remoteHostname, DomainName.isInternational(host) { warnings.append(.internationalName(DomainName.unicode(host))) }
        if facts.remoteHostname == nil, facts.direction == .outgoing, facts.remote != nil { warnings.append(.noHostname) }
        if verifying, isUnverifiedName(facts), let host = facts.remoteHostname { warnings.append(.unverifiedName(host)) }
        return warnings
    }

    /// The program as rules knew it, when a rule was made for a program at the same path that was signed another way.
    /// A program whose signature couldn't be read hasn't changed as far as anyone knows: its rules just don't apply.
    private func changedIdentity(of app: ProcessIdentity) -> ProcessIdentity? {
        guard !app.path.isEmpty, app.signer != .unchecked, let known = identitiesByPath[app.location], !known.contains(where: { $0.key == app.key }) else { return nil }
        return known.first
    }

    // MARK: Answering

    /// Someone answered an alert (`userID`: who, for a rule that lasts until they log out). With `viewer` (Settings ▸
    /// Security hides other people's connections from them), an alert for someone else's connection is one they can't
    /// see, so it's as if there were no such alert.
    public func answer(_ answer: AlertAnswer, userID: UInt32? = nil, hidingOthersFrom viewer: UInt32? = nil) throws {
        try lock.withLock {
            guard let state = alerts[answer.alertID], !OtherUsers.isHidden(state.alert.facts.userID, from: viewer) else {
                throw FilterCoreError.noSuchAlert
            }
            let now = clock()
            let facts = state.alert.facts
            if let choice = answer.identity {
                try answerIdentity(choice, state: state, at: now)
                return
            }
            guard answer.action != .ask else { throw FilterCoreError.invalidRule("An alert is answered with Allow or Deny.") }
            var ruleID: UUID?
            if let lifetime = lifetime(for: answer.lifetime, facts: facts, userID: userID, at: now) {
                var rule = Rule(process: .program(ProgramMatch(identity: facts.app)), direction: DirectionMatch(facts.direction),
                                remote: answer.remote.remote,
                                ports: answer.onlyPort ? facts.servicePort.map(PortSet.single) ?? .any : .any,
                                transport: answer.onlyPort && facts.transport != .other ? facts.transport : nil,
                                action: answer.action, lifetime: lifetime, notes: answer.notes, origin: .alert, created: now,
                                profileID: library.profile(answer.profileID)?.id)
                rule.owner = RuleOwner(userID: facts.userID)
                rule.needsReview = settings.advanced.marksNewRulesForReview
                insert([rule])
                noteUse(rule.id, at: now)
                ruleID = rule.id
            }
            resolve(answer.alertID, FlowVerdict(answer.action == .allow ? .allowed : .denied, .answered, rule: ruleID))
            reconsiderAlerts(at: now)
        }
    }

    private func lifetime(for choice: AlertLifetime, facts: FlowFacts, userID: UInt32?, at now: Date) -> RuleLifetime? {
        let boot = environment.bootSession
        switch choice {
        case .once: return nil
        case .oneMinute, .fiveMinutes, .oneHour, .oneDay: return .until(now.addingTimeInterval(choice.duration ?? 0))
        case .untilQuit: return facts.appInstance.map { .untilQuit($0, bootSession: boot) } ?? .untilRestart(bootSession: boot)
        case .untilLogout:
            let user = userID ?? facts.userID ?? 0
            return .untilLogout(environment.loginSession(of: user) ?? LoginSession(userID: user, sessionID: ""), bootSession: boot)
        case .untilRestart: return .untilRestart(bootSession: boot)
        case .forever: return .forever
        }
    }

    private func answerIdentity(_ choice: IdentityChoice, state: AlertState, at now: Date) throws {
        let app = state.alert.facts.app
        switch choice {
        case .denyAny:
            let rule = Rule(process: .program(ProgramMatch(identity: app)), direction: .both, action: .deny, priority: .override,
                            notes: "Its code changed.", origin: .identityChange, created: now)
            insert([rule])
            resolve(state.alert.id, FlowVerdict(.denied, .answered, rule: rule.id))
        case .acceptChange, .turnOffCheck:
            var changed = false
            for index in rules.indices {
                guard case var .program(program) = rules[index].process, program.identity.path == app.path,
                      program.identity.key != app.key else { continue }
                if choice == .acceptChange { program.identity = app } else { program.checksIdentity = false }
                rules[index].process = .program(program)
                rules[index].modified = now
                changed = true
            }
            if changed { rulesDidChange() }
            // The rules apply now: the alert goes if they decide it; else it stays, without the warning.
            if var remaining = alerts[state.alert.id] {
                remaining.alert.warnings.removeAll { if case .codeChanged = $0 { true } else { false } }
                alerts[state.alert.id] = remaining
            }
        }
        reconsiderAlerts(at: now)
        events.append(.alerts(sortedAlerts()))
    }

    /// Decides the waiting connections of an alert, and lets the alert go.
    func resolve(_ alertID: UUID, _ verdict: FlowVerdict) {
        guard let state = alerts.removeValue(forKey: alertID) else { return }
        if alertKeys[state.key] == alertID { alertKeys.removeValue(forKey: state.key) }
        for waiting in state.waiting {
            resolutions.append(FlowResolution(flowID: waiting.flowID, verdict: verdict, resume: true))
            cue(state.alert.facts.withID(waiting.flowID), verdict)
        }
        events.append(.alerts(sortedAlerts()))
    }

    /// The alerts the rules (or the blocklists) decide now, after a rule was added or changed, say, are decided: as a
    /// connection is first decided (`ruling`), so with "Verify server names" a name the connection wrote itself still
    /// can't allow it.
    func reconsiderAlerts(at now: Date) {
        if !settings.filterSwitch.isOn(at: now) {
            for id in Array(alerts.keys) { resolve(id, .filterOff) }
            return
        }
        for (id, state) in alerts {
            let ruling = ruling(state.alert.facts, at: now)
            if let listed = ruling.listed {
                resolve(id, FlowVerdict(.denied, .blocklist, entry: listed.entry))
                continue
            }
            guard let match = ruling.match, match.rule.action != .ask else { continue }
            resolve(id, FlowVerdict(match.rule.action == .allow ? .allowed : .denied, .rule, rule: match.rule.id))
        }
    }

    /// Decides the alerts waiting when GuardDog stopped asking (the mode, or the profile that's on, changed) as the new
    /// mode decides.
    func decideWaiting(ifModeWas old: FilterMode, at now: Date) {
        let new = effectiveMode
        guard old == .ask, new != .ask else { return }
        for id in Array(alerts.keys) {
            decideWithoutAnswer(id, action: new == .allowSilently ? .allow : .deny, reason: .silentMode, at: now)
        }
    }

    /// Who shows the alerts changed (the helper started or quit, say): each alert goes to whoever can show it now, or,
    /// when no one can, is decided by the fallback.
    public func reroute(_ presenter: (FlowFacts) -> ClientRole?) {
        lock.withLock {
            let now = clock()
            var changed = false
            for (id, state) in alerts {
                let who = presenter(state.alert.facts)
                if who == state.alert.presenter { continue }
                changed = true
                if let who {
                    alerts[id]?.alert.presenter = who
                } else {
                    decideWithoutAnswer(id, action: settings.fallback.action, reason: .fallback, at: now)
                }
            }
            if changed { events.append(.alerts(sortedAlerts())) }
        }
    }

    /// The person can't be interrupted now: the alert is decided as when no one can answer, with a rule for review. With
    /// `viewer`, an alert for someone else's connection is left alone, as one that isn't there.
    public func passAlert(_ id: UUID, hidingOthersFrom viewer: UInt32? = nil) {
        lock.withLock {
            guard let state = alerts[id], !OtherUsers.isHidden(state.alert.facts.userID, from: viewer) else { return }
            decideWithoutAnswer(id, action: settings.fallback.action, reason: .fallback, at: clock())
            reconsiderAlerts(at: clock())
        }
    }

    /// Decides an alert no one answered, with a rule made for review (as many as `reviewRuleLimit` allows).
    func decideWithoutAnswer(_ id: UUID, action: RuleAction, reason: FlowVerdict.Reason, at now: Date) {
        guard let state = alerts[id] else { return }
        let ruleID = makeReviewRule(for: state.alert.facts, action: action, reason: reason, at: now)
        resolve(id, FlowVerdict(action == .allow ? .allowed : .denied, reason, rule: ruleID))
    }

    /// The filter is stopping: every held connection is decided by the fallback, without rules.
    public func releaseAll() {
        lock.withLock {
            let verdict = FlowVerdict(settings.fallback == .allow ? .allowed : .denied, .fallback)
            for id in Array(alerts.keys) { resolve(id, verdict) }
        }
    }

    // MARK: Time passing

    /// Called every second or so: held UDP connections macOS gave up on, alerts answered by the timeout, rules that ended,
    /// and the filter coming back on after being off for a while.
    public func tick() {
        lock.withLock {
            let now = clock()
            sessions = environment.loginSessions()
            if case let .offUntil(end) = settings.filterSwitch, now >= end {
                settings.filterSwitch = .on
                settingsDidChange()
            }
            var alertsChanged = false
            for (id, state) in alerts {
                let expired = state.waiting.filter { $0.transport == .udp && now.timeIntervalSince($0.since) >= Self.udpWait }
                guard !expired.isEmpty else { continue }
                for waiting in expired { resolutions.append(FlowResolution(flowID: waiting.flowID, verdict: FlowVerdict(.denied, .expired), resume: false)) }
                let kept = state.waiting.filter { waiting in !expired.contains { $0.flowID == waiting.flowID } }
                alerts[id]?.waiting = kept
                alerts[id]?.alert.waitingCount = kept.count
                alertsChanged = true
            }
            if alertsChanged { events.append(.alerts(sortedAlerts())) }
            if let auto = settings.autoAnswer {
                for (id, state) in alerts where now.timeIntervalSince(state.alert.firstSeen) >= auto.after {
                    decideWithoutAnswer(id, action: auto.action == .deny ? .deny : .allow, reason: .autoAnswered, at: now)
                }
            }
            expireLocked(now)
        }
    }

    /// Lets go of the temporary rules that ended, keeping the latest of them for a while (they can be brought back).
    private func expireLocked(_ now: Date) {
        var gone: [Rule] = []
        rules.removeAll { rule in
            let over = switch rule.lifetime {
            case .forever: false
            case let .until(end): now >= end
            case let .untilQuit(instance, boot): boot != environment.bootSession || !environment.isRunning(instance)
            case let .untilLogout(session, boot): boot != environment.bootSession || !sessionLasts(session)
            case let .untilRestart(boot): boot != environment.bootSession
            }
            if over { gone.append(rule) }
            return over
        }
        guard !gone.isEmpty else { return }
        ended.insert(contentsOf: gone.reversed().map { EndedRule(rule: $0, ended: now) }, at: 0)
        if ended.count > Self.endedKept { ended.removeLast(ended.count - Self.endedKept) }
        endedChanged = true
        rulesDidChange()
    }

    /// Whether a rule still lasts, for a connection: a rule that lasts until an app quits is about the instance that
    /// was running when it was made.
    private func lasts(_ rule: Rule, for facts: FlowFacts, at now: Date) -> Bool {
        switch rule.lifetime {
        case .forever: return true
        case let .until(end): return now < end
        case let .untilQuit(instance, boot):
            guard boot == environment.bootSession else { return false }
            if let current = facts.appInstance { return current == instance }
            return true
        case let .untilLogout(session, boot):
            return boot == environment.bootSession && sessionLasts(session)
        case let .untilRestart(boot):
            return boot == environment.bootSession
        }
    }

    private func sessionLasts(_ session: LoginSession) -> Bool {
        guard !session.sessionID.isEmpty, let sessions else { return true }
        return sessions.contains(session.sessionID)
    }

    // MARK: Changing rules and settings

    public func addRules(_ new: [Rule]) throws {
        try lock.withLock {
            for rule in new { try check(rule) }
            insert(new.map(prepared))
            reconsiderAlerts(at: clock())
        }
    }

    /// A rule a client sent, as it's added: a new identifier if it's taken, its lifetime completed.
    func prepared(_ rule: Rule) -> Rule {
        var rule = rule
        if indexByID[rule.id] != nil { rule.id = UUID() }
        rule.lifetime = completed(rule.lifetime)
        return rule
    }

    /// A client can't tell this boot or a person's login session: a rule it makes to last until a logout or a restart
    /// comes without them (empty), and the filter fills them in.
    private func completed(_ lifetime: RuleLifetime) -> RuleLifetime {
        switch lifetime {
        case let .untilLogout(session, boot) where boot.isEmpty:
            let found = session.sessionID.isEmpty ? environment.loginSession(of: session.userID) : nil
            return .untilLogout(found ?? session, bootSession: environment.bootSession)
        case let .untilRestart(boot) where boot.isEmpty:
            return .untilRestart(bootSession: environment.bootSession)
        default:
            return lifetime
        }
    }

    public func updateRules(_ changed: [Rule]) throws {
        try lock.withLock {
            for rule in changed { try check(rule) }
            let now = clock()
            update(changed, at: now)
            rulesDidChange()
            reconsiderAlerts(at: now)
        }
    }

    /// Changes rules. A subscribed group's rule is only turned on or off: the group keeps which of its rules are off.
    func update(_ changed: [Rule], at now: Date) {
        for var rule in changed {
            guard let index = indexByID[rule.id] else { continue }
            if isSubscribed(rules[index]) {
                // Only turned on or off, or looked at (no longer to review).
                guard rules[index].isEnabled != rule.isEnabled || (rules[index].needsReview && !rule.needsReview),
                      let groupID = rules[index].groupID,
                      let group = library.groups.firstIndex(where: { $0.id == groupID }) else { continue }
                rules[index].isEnabled = rule.isEnabled
                if rule.isEnabled { library.groups[group].disabledRules.remove(rule.id) } else { library.groups[group].disabledRules.insert(rule.id) }
                if rules[index].needsReview, !rule.needsReview {
                    rules[index].needsReview = false
                    library.groups[group].rulesToReview?.remove(rule.id)
                    if library.groups[group].rulesToReview?.isEmpty == true { library.groups[group].rulesToReview = nil }
                }
                libraryDidChange()
                continue
            }
            if !rule.sameSettings(as: rules[index]) { rule.modified = now }
            // How often it was used is the filter's to count.
            rule.useCount = rules[index].useCount
            rule.lastUsed = rules[index].lastUsed
            rules[index] = rule
        }
    }

    public func deleteRules(_ ids: [UUID]) throws {
        try lock.withLock {
            let gone = Set(ids)
            guard !rules.contains(where: { gone.contains($0.id) && isSubscribed($0) }) else { throw FilterCoreError.subscribedRule }
            rules.removeAll { gone.contains($0.id) }
            rulesDidChange()
        }
    }

    /// Changes the settings. The profile that's on is changed by `activateProfile`, not here.
    public func setSettings(_ new: FilterSettings) {
        lock.withLock {
            let now = clock()
            let mode = effectiveMode
            var new = new
            new.activeProfileID = settings.activeProfileID
            if case let .activate(profile?) = new.unknownNetwork, library.profile(profile) == nil { new.unknownNetwork = .nothing }
            settings = new
            settingsDidChange()
            decideWaiting(ifModeWas: mode, at: now)
            reconsiderAlerts(at: now)
        }
    }

    func check(_ rule: Rule) throws {
        if let profile = rule.profileID, library.profile(profile) == nil { throw FilterCoreError.invalidRule("The rule’s profile isn’t there any more.") }
        if let group = rule.groupID, library.group(group) == nil { throw FilterCoreError.invalidRule("The rule’s group isn’t there any more.") }
        try Self.check(rule)
    }

    static func check(_ rule: Rule) throws {
        if case let .addresses(list) = rule.remote, let bad = list.first(where: { AddressPattern($0) == nil }) {
            throw FilterCoreError.invalidRule("“\(bad)” isn’t an address, a range or a network.")
        }
        if rule.remote.entries.isEmpty, case .hosts = rule.remote { throw FilterCoreError.invalidRule("The rule names no host.") }
        if rule.remote.entries.isEmpty, case .domains = rule.remote { throw FilterCoreError.invalidRule("The rule names no domain.") }
        if rule.remote.entries.isEmpty, case .addresses = rule.remote { throw FilterCoreError.invalidRule("The rule names no address.") }
    }

    /// Adds rules without filing every rule again: a silent mode adds one for each new kind of connection.
    func insert(_ new: [Rule]) {
        guard !new.isEmpty else { return }
        let start = rules.count
        rules.append(contentsOf: new)
        compiled.append(new.filter(applies))
        // Only a rule that denies can end a connection that's open (a silent mode that allows adds one per new kind).
        if new.contains(where: { $0.action == .deny && $0.isEnabled }) { generation += 1 }
        for (offset, rule) in new.enumerated() {
            indexByID[rule.id] = start + offset
            if rule.isEnabled, case let .program(program) = rule.process, program.checksIdentity, !program.identity.path.isEmpty,
               program.identity.signer != .unchecked, identitiesByPath[program.identity.location]?.contains(where: { $0.key == program.identity.key }) != true {
                identitiesByPath[program.identity.location, default: []].append(program.identity)
            }
        }
        rulesChanged = true
        events.append(.rules(rules))
    }

    private func noteUse(_ id: UUID, at now: Date) {
        guard let index = indexByID[id] else { return }
        rules[index].useCount += 1
        rules[index].lastUsed = now
        rulesChanged = true
    }

    /// Counts a connection a blocklist denied: for its entry, and for every list that names it.
    private func noteEntryUse(_ listed: BlocklistMatch, _ facts: FlowFacts, at now: Date) {
        entryUse[listed.entry, default: BlocklistEntryUse(count: 0, last: now)].count += 1
        entryUse[listed.entry]?.last = now
        entryUseChanged = true
        // Not only the lists with the entry that decided: one with the domain counts for a name another lists exactly.
        let disabled = library.disabledEntries
        var lists = Set(listed.sources)
        for text in [facts.remoteHostname, facts.remote?.address] {
            guard let text, !text.isEmpty else { continue }
            lists.formUnion(blocklist.sources(naming: text, disabled: disabled))
        }
        noteListUse(lists, count: 1, at: now)
    }

    /// Counts denials for these lists: alone when they're the only one.
    func noteListUse(_ lists: Set<UUID>, count: Int, at now: Date) {
        guard !lists.isEmpty, count > 0 else { return }
        for list in lists {
            var use = listUse[list] ?? BlocklistUse(list: list, count: 0, alone: 0, last: now)
            use.count += count
            if lists.count == 1 { use.alone += count }
            use.last = max(use.last, now)
            listUse[list] = use
        }
        listUseChanged = true
    }

    /// The lists' use as it's kept and sent: the busiest first.
    var listUseRecords: [BlocklistUse] {
        listUse.values.sorted { ($0.count, $1.list.uuidString) > ($1.count, $0.list.uuidString) }
    }

    func rulesDidChange() {
        generation += 1
        compiled = CompiledRules(rules.filter(applies))
        reindex()
        rulesChanged = true
        events.append(.rules(rules))
    }

    func settingsDidChange() {
        generation += 1
        settingsChanged = true
        events.append(.settings(settings))
        if settings.advanced.extraLocalNetworks != appliedLocalNetworks {
            appliedLocalNetworks = settings.advanced.extraLocalNetworks
            LocalNetworks.set(appliedLocalNetworks)
        }
    }

    func libraryDidChange() {
        generation += 1
        libraryChanged = true
        events.append(.library(library))
    }

    func reindex() {
        indexByID = Dictionary(rules.enumerated().map { ($1.id, $0) }, uniquingKeysWith: { first, _ in first })
        identitiesByPath = [:]
        for rule in rules where rule.isEnabled {
            guard case let .program(program) = rule.process, program.checksIdentity, !program.identity.path.isEmpty,
                  program.identity.signer != .unchecked else { continue }
            if identitiesByPath[program.identity.location]?.contains(where: { $0.key == program.identity.key }) != true {
                identitiesByPath[program.identity.location, default: []].append(program.identity)
            }
        }
    }

    func sortedAlerts() -> [PendingAlert] {
        alerts.values.map(\.alert).sorted { $0.firstSeen == $1.firstSeen ? $0.id.uuidString < $1.id.uuidString : $0.firstSeen < $1.firstSeen }
    }
}
