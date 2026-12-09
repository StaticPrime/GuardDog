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
}

public enum FilterCoreError: Error, Equatable, LocalizedError {
    case noSuchAlert
    case invalidRule(String)

    public var errorDescription: String? {
        switch self {
        case .noSuchAlert: "That connection was already decided."
        case let .invalidRule(reason): reason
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

    private let lock = NSLock()
    private let environment: FilterEnvironment
    private let clock: @Sendable () -> Date

    private var rules: [Rule]
    private var indexByID: [UUID: Int] = [:]
    /// The programs enabled rules are about, by path, for telling when a program's code changed.
    private var identitiesByPath: [String: [ProcessIdentity]] = [:]
    private var compiled: CompiledRules
    private var settings: FilterSettings
    private var sessions: Set<String>?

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

    private var events: [FilterEvent] = []
    private var resolutions: [FlowResolution] = []
    /// Changes worth keeping on disk: the rules (which includes their use) and the settings.
    private var rulesChanged = false
    private var settingsChanged = false

    public init(rules: [Rule], settings: FilterSettings, environment: FilterEnvironment, clock: @escaping @Sendable () -> Date = { Date() }) {
        self.environment = environment
        self.clock = clock
        self.rules = rules
        self.settings = settings
        compiled = CompiledRules(rules)
        sessions = environment.loginSessions()
        reindex()
        // Rules from before the Mac last restarted, or for a session or app instance that has gone, are let go now.
        lock.withLock { expireLocked(clock()) }
        events = []
    }

    // MARK: Reading

    public var currentRules: [Rule] { lock.withLock { rules } }
    public var currentSettings: FilterSettings { lock.withLock { settings } }
    public var currentAlerts: [PendingAlert] { lock.withLock { sortedAlerts() } }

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
            var latestRules: Int?, latestSettings: Int?, latestAlerts: Int?
            for (index, event) in events.enumerated() {
                switch event {
                case .rules: latestRules = index
                case .settings: latestSettings = index
                case .alerts: latestAlerts = index
                default: break
                }
            }
            let kept = events.enumerated().filter { index, event in
                switch event {
                case .rules: index == latestRules
                case .settings: index == latestSettings
                case .alerts: index == latestAlerts
                default: true
                }
            }.map(\.element)
            return (kept, resolutions)
        }
    }

    /// Whether the rules or the settings changed since the last call, so they're saved.
    public func takeChanges() -> (rules: [Rule]?, settings: FilterSettings?) {
        lock.withLock {
            defer {
                rulesChanged = false
                settingsChanged = false
            }
            return (rulesChanged ? rules : nil, settingsChanged ? settings : nil)
        }
    }

    // MARK: Deciding

    /// Decides a new connection. `presenter` is who could show an alert for it (nil when no one can).
    public func decide(_ facts: FlowFacts, presenter: ClientRole?) -> CoreDecision {
        lock.withLock {
            let now = clock()
            if Self.isResolverLookup(facts) { return .allow(.exempt) }
            if !settings.filterSwitch.isOn(at: now) { return .allow(.filterOff) }
            var askRule: UUID?
            if let match = compiled.decide(facts, isActive: { self.lasts($0, for: facts, at: now) }) {
                noteUse(match.rule.id, at: now)
                switch match.rule.action {
                case .allow: return .allow(FlowVerdict(.allowed, .rule, rule: match.rule.id))
                case .deny: return .deny(FlowVerdict(.denied, .rule, rule: match.rule.id))
                case .ask: askRule = match.rule.id
                case .hide: break
                }
            }
            let changed = askRule == nil ? changedIdentity(of: facts.app) : nil
            if askRule == nil, changed == nil, settings.mode != .ask {
                return silently(facts, action: settings.mode == .allowSilently ? .allow : .deny, reason: .silentMode, at: now)
            }
            guard let presenter else {
                if askRule != nil {
                    // An Ask rule with no one to ask: the fallback, without a rule (the Ask rule stays in charge).
                    let verdict = FlowVerdict(settings.fallback == .allow ? .allowed : .denied, .fallback, rule: nil)
                    return settings.fallback == .allow ? .allow(verdict) : .deny(verdict)
                }
                return silently(facts, action: settings.fallback.action, reason: .fallback, at: now)
            }
            return hold(facts, presenter: presenter, askRule: askRule, changed: changed, at: now)
        }
    }

    /// A DNS lookup by macOS's resolver, made for every app: never held or dropped, or every app's names would fail.
    public static func isResolverLookup(_ facts: FlowFacts) -> Bool {
        let resolver = facts.via ?? facts.app
        guard resolver.path == "/usr/sbin/mDNSResponder", resolver.signer == .apple, facts.direction == .outgoing else { return false }
        return facts.servicePort == 53 || facts.servicePort == 853
    }

    /// Decides a connection without asking, and makes a rule for it to be reviewed.
    private func silently(_ facts: FlowFacts, action: RuleAction, reason: FlowVerdict.Reason, at now: Date) -> CoreDecision {
        var ruleID: UUID?
        if rules.count(where: { $0.needsReview }) < Self.reviewRuleLimit {
            let origin: RuleOrigin = switch reason {
            case .fallback: .fallback
            case .autoAnswered: .autoAnswer
            default: .silentMode
            }
            let rule = reviewRule(for: facts, action: action, origin: origin, at: now)
            insert([rule])
            noteUse(rule.id, at: now)
            ruleID = rule.id
        }
        let verdict = FlowVerdict(action == .allow ? .allowed : .denied, reason, rule: ruleID)
        return action == .allow ? .allow(verdict) : .deny(verdict)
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
        return Rule(process: .program(ProgramMatch(identity: facts.app)), direction: DirectionMatch(facts.direction), remote: remote.remote,
                    ports: facts.servicePort.map(PortSet.single) ?? .any, transport: facts.transport == .other ? nil : facts.transport,
                    action: action, needsReview: true, origin: origin, created: now)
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
                                 warnings: Self.warnings(for: facts, changed: changed), presenter: presenter, askRuleID: askRule)
        alerts[alert.id] = AlertState(alert: alert, key: key, waiting: [waiting])
        alertKeys[key] = alert.id
        events.append(.alerts(sortedAlerts()))
        return .pause(alertID: alert.id, isNew: true)
    }

    /// Connections alike enough to share one alert: the same app (through the same process), direction, server, port
    /// and protocol.
    static func alertKey(_ facts: FlowFacts) -> String {
        [facts.app.key, facts.via?.key ?? "", facts.direction.rawValue, facts.remoteName, "\(facts.servicePort ?? 0)", facts.transport.rawValue]
            .joined(separator: "|")
    }

    static func warnings(for facts: FlowFacts, changed: ProcessIdentity?) -> [AlertWarning] {
        var warnings: [AlertWarning] = []
        if let changed { warnings.append(.codeChanged(previous: changed)) }
        let signer = facts.app.signer
        if !signer.isTrusted, !facts.app.isUnknown { warnings.append(.signature(signer)) }
        if facts.app.path.contains("/AppTranslocation/") { warnings.append(.translocated) }
        if let host = facts.remoteHostname, DomainName.isInternational(host) { warnings.append(.internationalName(DomainName.unicode(host))) }
        if facts.remoteHostname == nil, facts.direction == .outgoing, facts.remote != nil { warnings.append(.noHostname) }
        return warnings
    }

    /// The program as rules knew it, when a rule was made for a program at the same path that was signed another way.
    private func changedIdentity(of app: ProcessIdentity) -> ProcessIdentity? {
        guard !app.path.isEmpty, let known = identitiesByPath[app.path], !known.contains(where: { $0.key == app.key }) else { return nil }
        return known.first
    }

    // MARK: Answering

    /// Someone answered an alert (`userID`: who, for a rule that lasts until they log out).
    public func answer(_ answer: AlertAnswer, userID: UInt32? = nil) throws {
        try lock.withLock {
            guard let state = alerts[answer.alertID] else { throw FilterCoreError.noSuchAlert }
            let now = clock()
            let facts = state.alert.facts
            if let choice = answer.identity {
                try answerIdentity(choice, state: state, at: now)
                return
            }
            guard answer.action != .ask else { throw FilterCoreError.invalidRule("An alert is answered with Allow or Deny.") }
            var ruleID: UUID?
            if let lifetime = lifetime(for: answer.lifetime, facts: facts, userID: userID, at: now) {
                let rule = Rule(process: .program(ProgramMatch(identity: facts.app)), direction: DirectionMatch(facts.direction),
                                remote: answer.remote.remote,
                                ports: answer.onlyPort ? facts.servicePort.map(PortSet.single) ?? .any : .any,
                                transport: answer.onlyPort && facts.transport != .other ? facts.transport : nil,
                                action: answer.action, lifetime: lifetime, notes: answer.notes, origin: .alert, created: now)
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
        case .fiveMinutes, .oneHour, .oneDay: return .until(now.addingTimeInterval(choice.duration ?? 0))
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
    private func resolve(_ alertID: UUID, _ verdict: FlowVerdict) {
        guard let state = alerts.removeValue(forKey: alertID) else { return }
        if alertKeys[state.key] == alertID { alertKeys.removeValue(forKey: state.key) }
        for waiting in state.waiting { resolutions.append(FlowResolution(flowID: waiting.flowID, verdict: verdict, resume: true)) }
        events.append(.alerts(sortedAlerts()))
    }

    /// The alerts the rules decide now (after a rule was added or changed, say) are decided.
    private func reconsiderAlerts(at now: Date) {
        if !settings.filterSwitch.isOn(at: now) {
            for id in Array(alerts.keys) { resolve(id, .filterOff) }
            return
        }
        for (id, state) in alerts {
            let facts = state.alert.facts
            guard let match = compiled.decide(facts, isActive: { self.lasts($0, for: facts, at: now) }), match.rule.action != .ask else { continue }
            resolve(id, FlowVerdict(match.rule.action == .allow ? .allowed : .denied, .rule, rule: match.rule.id))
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

    /// Decides an alert no one answered, with a rule made for review.
    private func decideWithoutAnswer(_ id: UUID, action: RuleAction, reason: FlowVerdict.Reason, at now: Date) {
        guard let state = alerts[id] else { return }
        let origin: RuleOrigin = reason == .fallback ? .fallback : (reason == .autoAnswered ? .autoAnswer : .silentMode)
        let rule = reviewRule(for: state.alert.facts, action: action, origin: origin, at: now)
        insert([rule])
        resolve(id, FlowVerdict(action == .allow ? .allowed : .denied, reason, rule: rule.id))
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

    /// Lets go of the temporary rules that ended.
    private func expireLocked(_ now: Date) {
        let before = rules.count
        rules.removeAll { rule in
            switch rule.lifetime {
            case .forever: false
            case let .until(end): now >= end
            case let .untilQuit(instance, boot): boot != environment.bootSession || !environment.isRunning(instance)
            case let .untilLogout(session, boot): boot != environment.bootSession || !sessionLasts(session)
            case let .untilRestart(boot): boot != environment.bootSession
            }
        }
        if rules.count != before { rulesDidChange() }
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
            for rule in new { try Self.check(rule) }
            insert(new.map { rule -> Rule in
                var rule = rule
                if indexByID[rule.id] != nil { rule.id = UUID() }
                rule.lifetime = completed(rule.lifetime)
                return rule
            })
            reconsiderAlerts(at: clock())
        }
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
            for rule in changed { try Self.check(rule) }
            let now = clock()
            for var rule in changed {
                guard let index = indexByID[rule.id] else { continue }
                if !rule.sameSettings(as: rules[index]) { rule.modified = now }
                // How often it was used is the filter's to count.
                rule.useCount = rules[index].useCount
                rule.lastUsed = rules[index].lastUsed
                rules[index] = rule
            }
            rulesDidChange()
            reconsiderAlerts(at: now)
        }
    }

    public func deleteRules(_ ids: [UUID]) {
        lock.withLock {
            let gone = Set(ids)
            rules.removeAll { gone.contains($0.id) }
            rulesDidChange()
        }
    }

    public func setSettings(_ new: FilterSettings) {
        lock.withLock {
            let now = clock()
            let old = settings
            settings = new
            settingsDidChange()
            if new.mode != .ask, old.mode == .ask {
                // Alerts waiting when GuardDog stopped asking are decided as the new mode decides.
                for id in Array(alerts.keys) {
                    decideWithoutAnswer(id, action: new.mode == .allowSilently ? .allow : .deny, reason: .silentMode, at: now)
                }
            }
            reconsiderAlerts(at: now)
        }
    }

    private static func check(_ rule: Rule) throws {
        if case let .addresses(list) = rule.remote, let bad = list.first(where: { AddressPattern($0) == nil }) {
            throw FilterCoreError.invalidRule("“\(bad)” isn’t an address, a range or a network.")
        }
        if rule.remote.entries.isEmpty, case .hosts = rule.remote { throw FilterCoreError.invalidRule("The rule names no host.") }
        if rule.remote.entries.isEmpty, case .domains = rule.remote { throw FilterCoreError.invalidRule("The rule names no domain.") }
        if rule.remote.entries.isEmpty, case .addresses = rule.remote { throw FilterCoreError.invalidRule("The rule names no address.") }
    }

    /// Adds rules without filing every rule again: a silent mode adds one for each new kind of connection.
    private func insert(_ new: [Rule]) {
        guard !new.isEmpty else { return }
        let start = rules.count
        rules.append(contentsOf: new)
        compiled.append(new)
        for (offset, rule) in new.enumerated() {
            indexByID[rule.id] = start + offset
            if rule.isEnabled, case let .program(program) = rule.process, program.checksIdentity, !program.identity.path.isEmpty,
               identitiesByPath[program.identity.path]?.contains(where: { $0.key == program.identity.key }) != true {
                identitiesByPath[program.identity.path, default: []].append(program.identity)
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

    private func rulesDidChange() {
        compiled = CompiledRules(rules)
        reindex()
        rulesChanged = true
        events.append(.rules(rules))
    }

    private func settingsDidChange() {
        settingsChanged = true
        events.append(.settings(settings))
    }

    private func reindex() {
        indexByID = Dictionary(rules.enumerated().map { ($1.id, $0) }, uniquingKeysWith: { first, _ in first })
        identitiesByPath = [:]
        for rule in rules where rule.isEnabled {
            guard case let .program(program) = rule.process, program.checksIdentity, !program.identity.path.isEmpty else { continue }
            if identitiesByPath[program.identity.path]?.contains(where: { $0.key == program.identity.key }) != true {
                identitiesByPath[program.identity.path, default: []].append(program.identity)
            }
        }
    }

    private func sortedAlerts() -> [PendingAlert] {
        alerts.values.map(\.alert).sorted { $0.firstSeen == $1.firstSeen ? $0.id.uuidString < $1.id.uuidString : $0.firstSeen < $1.firstSeen }
    }
}
