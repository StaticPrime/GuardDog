import AppKit
import GuardDogKit
import Observation

/// What a row's rule control in the Map view's panel shows: what the rules do with its connections now, worked out as
/// the filter would decide the next one. Allowed or denied by a rule (or by a rule to review), denied by a blocklist or
/// because the program's code changed, some of each, waiting for an answer, or no rule yet.
enum RuleToggleState: Equatable {
    /// No rule decides: the next connection is asked about, or decided by the mode. `asks`: an Ask rule decides.
    case unset(asks: Bool)
    case allowed(review: Bool)
    case denied(review: Bool)
    /// Denied by a blocklist entry, which comes before the rules that would decide otherwise.
    case blocklisted
    /// Denied by the rule GuardDog made when the program's code changed.
    case codeChanged
    /// An app whose hosts aren't all decided alike: how many are allowed, denied and not decided.
    case mixed(allowed: Int, denied: Int, unset: Int)
    /// A connection is waiting for an answer.
    case waiting
    /// macOS's DNS lookups, which the filter never holds or blocks.
    case exempt

    /// The side of the control that's filled.
    enum Side { case allow, deny, neither }

    var side: Side {
        switch self {
        case .allowed, .exempt: .allow
        case .denied, .blocklisted, .codeChanged: .deny
        case .unset, .mixed, .waiting: .neither
        }
    }

    var isReview: Bool {
        switch self {
        case let .allowed(review), let .denied(review): review
        default: false
        }
    }

    /// What it is, in words: the control's value for VoiceOver, and its tooltip's first sentence.
    var title: String {
        switch self {
        case let .unset(asks): asks ? "Asks each time" : "No rule"
        case let .allowed(review): review ? "Allowed, to review" : "Allowed"
        case let .denied(review): review ? "Denied, to review" : "Denied"
        case .blocklisted: "Denied by a blocklist"
        case .codeChanged: "Denied: its code changed"
        case let .mixed(allowed, denied, _):
            allowed > 0 && denied > 0 ? "Some allowed, some denied" : allowed > 0 ? "Partly allowed" : "Partly denied"
        case .waiting: "Waiting for an answer"
        case .exempt: "Always allowed"
        }
    }

    /// The tooltip: what it is, and why.
    var explanation: String {
        switch self {
        case let .unset(asks):
            asks ? "Asks each time: an Ask rule decides these connections." : "No rule: GuardDog asks about the next connection, or decides it by the mode."
        case let .allowed(review):
            review ? "Allowed, to review: decided without asking you. Rules ▸ To Review lists it." : "Allowed by a rule."
        case let .denied(review):
            review ? "Denied, to review: decided without asking you. Rules ▸ To Review lists it." : "Denied by a rule."
        case .blocklisted: "Denied by a blocklist. A rule for this app and host comes before the list."
        case .codeChanged: "Denied: its code changed since its rules were made. Clean Up can accept the change."
        case let .mixed(allowed, denied, unset):
            "\(Self.count(allowed, "allowed"))\(denied > 0 ? ", \(Self.count(denied, "denied", lead: false))" : "")"
                + "\(unset > 0 ? ", \(Self.count(unset, "with no rule", lead: false))" : ""). Rules for some of its hosts come before the app’s."
        case .waiting: "Waiting for an answer: an alert asks about its connections."
        case .exempt: "Always allowed: macOS’s DNS lookups are never held or blocked, so every app can look up names."
        }
    }

    private static func count(_ number: Int, _ word: String, lead: Bool = true) -> String {
        guard lead else { return "\(number) \(word)" }
        return number == 1 ? "1 host \(word)" : "\(number) hosts \(word)"
    }

    /// What pressing a row's control, or Space, does: allows what's denied or undecided, denies what's allowed. (An app
    /// that's partly allowed by its own rule already is denied instead: see `MapPanelController.flipAction(for:)`.)
    var flipAction: RuleAction { side == .allow ? .deny : .allow }

    /// An app's state, from its hosts': alike, they're the app's; otherwise mixed. macOS's DNS lookups don't count
    /// unless they're all there is.
    static func combined(_ states: [RuleToggleState]) -> RuleToggleState {
        let relevant = states.filter { $0 != .exempt }
        guard !relevant.isEmpty else { return states.isEmpty ? .unset(asks: false) : .exempt }
        if relevant.contains(.waiting) { return .waiting }
        var allowed = 0, denied = 0, unset = 0
        for state in relevant {
            switch state.side {
            case .allow: allowed += 1
            case .deny: denied += 1
            case .neither: unset += 1
            }
        }
        let review = relevant.contains { $0.isReview }
        if denied == 0, unset == 0 { return .allowed(review: review) }
        if allowed == 0, unset == 0 {
            if relevant.allSatisfy({ $0 == .blocklisted }) { return .blocklisted }
            if relevant.contains(.codeChanged) { return .codeChanged }
            return .denied(review: review)
        }
        if allowed == 0, denied == 0 { return .unset(asks: relevant.allSatisfy { $0 == .unset(asks: true) }) }
        return .mixed(allowed: allowed, denied: denied, unset: unset)
    }
}

/// How the panel orders apps (and each app's hosts).
enum MapPanelOrder: String, CaseIterable {
    case traffic, name

    var title: String {
        switch self {
        case .traffic: "By Traffic"
        case .name: "By Name"
        }
    }
}

/// The panel's own choices, shared by its header and its list.
@Observable
final class MapPanelOptions {
    var order: MapPanelOrder = .traffic
}

/// Data sent and received a second, at one moment: one bar of a row's meter.
struct RateSample: Equatable {
    var sent: Double
    var received: Double

    static let zero = RateSample(sent: 0, received: 0)
}

/// What macOS's row in the panel sums up: its programs, and their traffic and verdicts together.
struct MacOSSummary {
    var programs: Int
    var sent: UInt64
    var received: UInt64
    var verdicts: VerdictTally

    init(_ apps: [AppSummary]) {
        programs = apps.count
        sent = apps.reduce(0) { $0 + $1.sent }
        received = apps.reduce(0) { $0 + $1.received }
        var verdicts = VerdictTally()
        for app in apps {
            verdicts.allowed += app.verdicts.allowed
            verdicts.denied += app.verdicts.denied
            verdicts.waiting += app.verdicts.waiting
            verdicts.ruleIDs += app.verdicts.ruleIDs.filter { !verdicts.ruleIDs.contains($0) }
            verdicts.entries += app.verdicts.entries.filter { !verdicts.entries.contains($0) }
        }
        self.verdicts = verdicts
    }
}

/// A row of the panel: an app, one of its hosts, or the row macOS's background programs are listed under (whose
/// children are their apps' rows). Rows are kept by id and reused, so what's open and chosen stays as the panel reloads.
final class MapPanelRow: NSObject {
    enum Kind {
        case app(AppSummary)
        /// macOS's own background programs, together.
        case macOS(MacOSSummary)
        case host(HostSummary)
    }

    /// macOS's row's id.
    static let macOSID = "m:macOS"

    let id: String
    var kind: Kind
    var children: [MapPanelRow] = []
    weak var parent: MapPanelRow?
    var toggle: RuleToggleState = .unset(asks: false)
    /// What clicking its control does, or Space (see `MapPanelController.flipAction(for:)`).
    var flipAction: RuleAction = .allow
    /// Whether a rule can be made for it (not for a program that couldn't be identified).
    var canDecide = true
    /// Bytes a second now, and the last few seconds' (oldest first).
    var rate = RateSample.zero
    var history: [RateSample] = []

    init(id: String, kind: Kind) {
        self.id = id
        self.kind = kind
    }

    /// What choosing the row chooses in the Monitor: the app's or the host's scope; for macOS's row, each of its
    /// programs'.
    var scopes: [MonitorSelection] { isMacOS ? children.map(\.scope) : [scope] }

    /// An app's or a host's scope. macOS's row has none of its own, and one that covers nothing a rule could be made
    /// for: what it stands for is `scopes`.
    var scope: MonitorSelection {
        switch kind {
        case let .app(summary): .app(summary.id)
        case .macOS: MonitorSelection()
        case let .host(host): .host(app: host.app, host: host.id)
        }
    }

    /// The apps the row is about: its own, or macOS's programs.
    var appKeys: [String] {
        switch kind {
        case let .app(summary): [summary.id]
        case .macOS: children.map(\.appKey)
        case let .host(host): [host.app]
        }
    }

    /// The app the row is about ("" for macOS's row, which is about several).
    var appKey: String {
        switch kind {
        case let .app(summary): summary.id
        case .macOS: ""
        case let .host(host): host.app
        }
    }

    var host: HostSummary? { if case let .host(host) = kind { host } else { nil } }
    var isApp: Bool { if case .app = kind { true } else { false } }
    var isMacOS: Bool { if case .macOS = kind { true } else { false } }
    /// A row at an app's level: an app, or macOS's row among them.
    var isAppLevel: Bool { host == nil }

    var sent: UInt64 {
        switch kind {
        case let .app(summary): summary.sent
        case let .macOS(summary): summary.sent
        case let .host(host): host.sent
        }
    }

    var received: UInt64 {
        switch kind {
        case let .app(summary): summary.received
        case let .macOS(summary): summary.received
        case let .host(host): host.received
        }
    }

    var verdicts: VerdictTally {
        switch kind {
        case let .app(summary): summary.verdicts
        case let .macOS(summary): summary.verdicts
        case let .host(host): host.verdicts
        }
    }
}

/// The row macOS's own background programs (timed, apsd, Control Center) are listed under, in the Map view's panel and
/// the Details list: what it's called, its icon, and the question denying it asks first.
@MainActor
enum MacOSRow {
    static var title: String { TrafficTree.macOSTitle }

    /// A Mac, not Apple's logo.
    static let icon = NSImage(named: NSImage.computerName)

    /// "1 program", "12 programs".
    static func programs(_ count: Int) -> String { count == 1 ? "1 program" : "\(count) programs" }

    /// What it is, as VoiceOver reads it first: "macOS, 12 programs".
    static func spoken(_ count: Int) -> String { "\(title), \(programs(count))" }

    /// What its control shows, in words, where the state's own words are about one app.
    static func explanation(_ state: RuleToggleState, programs states: [RuleToggleState]) -> String {
        switch state {
        case let .allowed(review):
            return review ? "Allowed: macOS’s programs are all allowed, some by rules to review." : "Allowed: macOS’s programs are all allowed."
        case let .denied(review):
            return review ? "Denied: macOS’s programs are all denied, some by rules to review." : "Denied: macOS’s programs are all denied."
        case let .unset(asks):
            return asks ? "Asks each time: Ask rules decide macOS’s programs’ connections."
                : "No rule: GuardDog asks about macOS’s programs’ next connections, or decides them by the mode."
        case .mixed:
            let relevant = states.filter { $0 != .exempt }
            let allowed = relevant.filter { $0.side == .allow }.count, denied = relevant.filter { $0.side == .deny }.count
            let others = relevant.count - allowed - denied
            let parts = [allowed > 0 ? "\(allowed) allowed" : nil, denied > 0 ? "\(denied) denied" : nil,
                         others > 0 ? "\(others) undecided or partly" : nil].compactMap { $0 }
            return "macOS’s programs aren’t all decided alike: \(parts.joined(separator: ", ")). Open the row to see each one."
        case .waiting:
            return "Waiting for an answer: an alert asks about a connection of one of macOS’s programs."
        default:
            return state.explanation
        }
    }

    /// Denying macOS's programs asks first: they keep the time, software updates, iCloud and more working. `deny` runs
    /// once the person says so.
    static func confirmDenying(actions: RuleActions, deny: @escaping () -> Void) {
        let alert = NSAlert()
        alert.messageText = "Deny macOS’s programs?"
        alert.informativeText = "macOS’s own programs keep the Mac’s time, software updates, iCloud, notifications and more working. "
            + "Denied, those may stop working until you allow them again."
        alert.addButton(withTitle: "Deny")
        alert.addButton(withTitle: "Cancel")
        alert.buttons.first?.hasDestructiveAction = true
        alert.window.identifier = NSUserInterfaceItemIdentifier(alertIdentifier)
        actions.confirm(alert, deny)
    }

    /// The question's window's identifier, for the self-test.
    static let alertIdentifier = "GuardDogDenyMacOS"
}

/// The panel's words for its rows: their names, and what their controls do, as VoiceOver says them ("Allow Safari",
/// "Deny example.com for Safari").
enum MapPanelText {
    static func appName(_ key: String, monitor: MonitorModel) -> String {
        monitor.identity(key)?.displayName ?? monitor.app(key)?.identity.displayName ?? "Unknown"
    }

    static func name(of row: MapPanelRow, monitor: MonitorModel) -> String {
        switch row.kind {
        case let .app(summary): summary.identity.displayName
        case .macOS: MacOSRow.title
        case let .host(host): DomainName.unicode(host.name)
        }
    }

    /// What allowing or denying a row says: "Allow Safari", "Deny example.com for Safari".
    static func decision(_ action: RuleAction, row: MapPanelRow, monitor: MonitorModel) -> String {
        let verb = action == .allow ? "Allow" : "Deny"
        switch row.kind {
        case let .app(summary): return "\(verb) \(summary.identity.displayName)"
        case .macOS: return "\(verb) macOS’s programs"
        case let .host(host): return "\(verb) \(DomainName.unicode(host.name)) for \(appName(host.app, monitor: monitor))"
        }
    }

    /// What the control does when clicked, or with Space: its VoiceOver name.
    static func toggleLabel(_ row: MapPanelRow, monitor: MonitorModel) -> String {
        decision(row.flipAction, row: row, monitor: monitor)
    }

    /// A rate or an amount, short: "1.2 MB/s", "24 MB".
    static func rate(_ bytesPerSecond: Double, unit: RateUnit) -> String { unit.string(bytesPerSecond) }

    /// The row's traffic in words, for VoiceOver and the meter's tooltip.
    static func traffic(_ row: MapPanelRow, live: Bool, unit: RateUnit) -> String {
        if live {
            if row.rate.sent < 1, row.rate.received < 1 { return "Quiet now" }
            return "Sending \(unit.string(row.rate.sent)), receiving \(unit.string(row.rate.received))"
        }
        return "Sent \(ByteText.string(row.sent)), received \(ByteText.string(row.received))"
    }

    /// The places chosen on the map, for the panel's capsule: "Only Frankfurt am Main", "Only Zurich and London",
    /// "Only Zurich and 2 more".
    static func places(_ keys: Set<String>, hosts: [HostSummary]) -> String? {
        guard !keys.isEmpty else { return nil }
        var names: [String: String] = [:]
        for host in hosts {
            guard let location = host.mapLocation, keys.contains(location.key), names[location.key] == nil else { continue }
            names[location.key] = location.place?.city ?? location.title
        }
        let titles = keys.sorted().map { names[$0] ?? "a place" }
        let unique = titles.reduce(into: [String]()) { if !$0.contains($1) { $0.append($1) } }
        switch unique.count {
        case 1: return "Only \(unique[0])"
        case 2: return "Only \(unique[0]) and \(unique[1])"
        default: return "Only \(unique[0]) and \(unique.count - 1) more"
        }
    }
}

/// Works out what the rules do with each host's connections now: the rule that decides a connection like its newest
/// (or one made up from what the history keeps), against the blocklist entries that denied it. What's worked out is
/// kept until the rules change, so the panel's reloads, twice a second, only work out new hosts.
@MainActor
final class RuleStandings {
    /// What decides a host's connections now, worked out once per change of the rules.
    struct Ruling {
        var exempt: Bool
        var match: RuleMatch?
        /// A blocklist entry that denied its connections still comes first.
        var listed: Bool
        /// The entry that denied its connections, ranked as the filter ranks it against the rules.
        var entry: BlocklistMatch?
        /// The connection it was worked out for.
        var facts: FlowFacts?
    }

    private struct Kept {
        var generation: Int
        var entries: [String]
        var ruling: Ruling
    }

    private var kept: [String: Kept] = [:]
    private var generation = 0
    private var reloads = 0

    /// The rules (or what they depend on) changed: everything is worked out again.
    func invalidate() {
        generation += 1
    }

    /// Each host's state, by its id.
    func states(for hosts: [HostSummary], monitor: MonitorModel, state: FilterState) -> [String: RuleToggleState] {
        reloads += 1
        // Now and then everything again: a temporary rule may have ended, a host's newest connection changed.
        if reloads % 30 == 0 { generation += 1 }
        let stale = hosts.filter { host in
            guard let found = kept[host.id] else { return true }
            return found.generation != generation || found.entries != host.verdicts.entries
        }
        if !stale.isEmpty {
            let facts = Self.facts(for: stale, monitor: monitor)
            let disabled = state.library.disabledEntries
            for host in stale {
                kept[host.id] = Kept(generation: generation, entries: host.verdicts.entries,
                                     ruling: Self.ruling(host, facts: facts[host.id], state: state, disabled: disabled))
            }
        }
        if kept.count > hosts.count * 2 + 200 {
            let listed = Set(hosts.map(\.id))
            kept = kept.filter { listed.contains($0.key) }
        }
        var states: [String: RuleToggleState] = [:]
        for host in hosts {
            guard let ruling = kept[host.id]?.ruling else { continue }
            states[host.id] = Self.state(host, ruling: ruling)
        }
        return states
    }

    /// Whether a change to the rules would allow any of these hosts that isn't allowed now: what pressing the control of
    /// an app that's partly allowed does is worked out with it (`MapPanelController.flipAction(for:)`).
    func allows(_ change: RuleChanges, any hosts: [HostSummary], state: FilterState, now: Date = Date()) -> Bool {
        let added = CompiledRules(change.add)
        let deleted = Set(change.delete)
        for host in hosts {
            guard let ruling = kept[host.id]?.ruling, !ruling.exempt, let facts = ruling.facts, Self.state(host, ruling: ruling).side != .allow else { continue }
            let remaining = state.matchingRules(facts, now: now).first { !deleted.contains($0.rule.id) }
            guard let best = [remaining, added.matching(facts).first].compactMap({ $0 }).max(by: { $0.rank < $1.rank }), best.rule.action == .allow else { continue }
            if let entry = ruling.entry, best.rank < entry.rank { continue }
            return true
        }
        return false
    }

    /// A host's state, from what decides its connections and what's happening to them.
    static func state(_ host: HostSummary, ruling: Ruling) -> RuleToggleState {
        if ruling.exempt { return .exempt }
        if ruling.listed { return .blocklisted }
        if let rule = ruling.match?.rule {
            switch rule.action {
            case .allow: return .allowed(review: rule.needsReview)
            case .deny: return rule.priority == .override ? .codeChanged : .denied(review: rule.needsReview)
            default: return host.verdicts.waiting > 0 ? .waiting : .unset(asks: true)
            }
        }
        return host.verdicts.waiting > 0 ? .waiting : .unset(asks: false)
    }

    private static func ruling(_ host: HostSummary, facts: FlowFacts?, state: FilterState, disabled: Set<String>) -> Ruling {
        guard let facts else { return Ruling(exempt: false, match: nil, listed: false) }
        if FilterCore.isResolverLookup(facts) { return Ruling(exempt: true, match: nil, listed: false, facts: facts) }
        let match = state.matchingRules(facts).first
        var entry: BlocklistMatch?
        if !host.verdicts.entries.isEmpty {
            // The entries that denied it, ranked as the filter ranks them against the rules.
            let content = BlocklistContent(hosts: host.verdicts.entries.filter { $0 == host.name },
                                           domains: host.verdicts.entries.filter { $0 != host.name && AddressPattern($0) == nil },
                                           addresses: host.verdicts.entries.filter { AddressPattern($0) != nil })
            entry = BlocklistIndex([BlocklistIndex.Source(id: BlocklistMatch.rankID, content: content)]).match(facts, disabled: disabled)
        }
        let listed = entry.map { entry in match.map { $0.rank < entry.rank } ?? true } ?? false
        return Ruling(exempt: false, match: match, listed: listed, entry: entry, facts: facts)
    }

    /// A connection like each host's newest: from the live connections (one pass over them when there are many hosts to
    /// work out), else made up from what's summed up about the host.
    private static func facts(for hosts: [HostSummary], monitor: MonitorModel) -> [String: FlowFacts] {
        var found: [String: FlowFacts] = [:]
        if hosts.count > 8 {
            let wanted = Set(hosts.map(\.id))
            for flow in monitor.flows(for: TrafficScope()) {
                let id = HostKey(flow.facts).id
                if wanted.contains(id), found[id] == nil { found[id] = flow.facts }
            }
            for host in hosts where found[host.id] == nil {
                if let facts = madeUpFacts(for: host, monitor: monitor) { found[host.id] = facts }
            }
        } else {
            for host in hosts {
                if let facts = monitor.facts(for: host) { found[host.id] = facts }
            }
        }
        return found
    }

    /// A connection like the ones to a host, made up from what's summed up about them (as the Monitor makes one for a
    /// host the history keeps).
    private static func madeUpFacts(for host: HostSummary, monitor: MonitorModel) -> FlowFacts? {
        guard let identity = monitor.identity(host.app) else { return nil }
        let address = host.addresses.first ?? (IPAddress(host.name) != nil ? host.name : "0.0.0.0")
        return FlowFacts(id: UUID(), started: host.lastActivity, direction: host.direction, transport: host.transports.first ?? .tcp,
                         remote: NetworkEndpoint(address: address, port: host.ports.first ?? 0), local: nil,
                         remoteHostname: IPAddress(host.name) == nil ? host.name : nil, app: identity, via: nil, pid: 0)
    }
}

extension RuleActions {
    /// What flipping a row's control in the Map view's panel changes: the rule the list's Allow or Deny makes for the
    /// row (forever), and, in the same change, the rules it takes the place of, so the control can always be turned
    /// back and shows what was asked for:
    /// - the row's own rule the other way (as the list, the switch or an alert made it, for one direction or one person
    ///   too), which would otherwise come first or tie (a tie goes to Deny);
    /// - turning off, any rule about nothing but the row's connections that allows them (Reset's rules), so an app
    ///   turned off is off, whatever was allowed for its hosts before;
    /// - turning on, the denials made without asking (to review) within the row. Denials you made yourself for part of
    ///   it stay, and come first: the row shows as mixed.
    /// GuardDog's own rules, subscribed groups' and blocklists stay as they are. Nil when no rule can be made for the
    /// row; empty when nothing would change.
    func switchChange(_ scope: MonitorSelection, allow: Bool, now: Date = Date()) -> RuleChanges? {
        let action: RuleAction = allow ? .allow : .deny
        guard let rule = rule(for: scope, action: action, duration: nil) else { return nil }
        let library = state.library, profile = state.settings.activeProfileID
        let inEffect = { (candidate: Rule) -> Bool in
            candidate.isEnabled && candidate.action.decides && candidate.origin != .factory && !self.state.isSubscribed(candidate)
                && library.applies(candidate, activeProfile: profile) && (candidate.lifetime.endDate.map { now < $0 } ?? true)
        }
        let within = Set(resetRules(for: scope).map(\.id))
        let replaced = state.rules.filter { candidate in
            guard inEffect(candidate), candidate.action != action else { return false }
            if Self.sameRow(candidate, as: rule) { return true }
            guard within.contains(candidate.id) else { return false }
            return allow ? candidate.needsReview : true
        }
        let kept = state.rules.contains { inEffect($0) && $0.action == action && $0.lifetime == .forever && Self.sameRow($0, as: rule, exactly: true) }
        return RuleChanges(add: kept ? [] : [rule], delete: replaced.map(\.id))
    }

    /// Several rows' `switchChange`s as one: the rules the list's Allow or Deny makes for them together (none for a row
    /// another of them covers, such as a host whose app is chosen too), and every rule any of them takes the place of, so
    /// a host's own rule the other way goes even when its app's rule is the one made. Nil when no rule can be made for
    /// any of them.
    func switchChange(_ scopes: [MonitorSelection], allow: Bool, now: Date = Date()) -> RuleChanges? {
        let made = rules(for: scopes, action: allow ? .allow : .deny, duration: nil)
        var combined: RuleChanges?
        for scope in scopes {
            guard let change = switchChange(scope, allow: allow, now: now) else { continue }
            var sum = combined ?? RuleChanges()
            sum.add += change.add.filter { rule in
                made.contains { Self.sameRow($0, as: rule, exactly: true) } && !sum.add.contains { Self.sameRow($0, as: rule, exactly: true) }
            }
            sum.delete += change.delete.filter { !sum.delete.contains($0) }
            combined = sum
        }
        return combined
    }

    /// Flips a row's control: makes `switchChange`, through the filter (which asks an administrator when Settings ▸
    /// Security locks rules), and says what went wrong if it fails. `done` runs once the filter has answered.
    func setSwitch(_ scope: MonitorSelection, allow: Bool, done: @escaping () -> Void = {}) {
        setSwitches([scope], allow: allow, done: done)
    }

    /// Several rows' controls turned on or off together: one change, so the filter (and an administrator, when rules are
    /// locked) is asked once.
    func setSwitches(_ scopes: [MonitorSelection], allow: Bool, done: @escaping () -> Void = {}) {
        guard let change = switchChange(scopes, allow: allow), !change.isEmpty else {
            done()
            return
        }
        run(change.add.count > 1 ? "The rules couldn’t be made." : "The rule couldn’t be made.") {
            defer { done() }
            if change.delete.isEmpty {
                try await self.state.add(change.add)
            } else {
                try await self.state.change(change)
            }
        }
    }

    /// Whether `candidate` is the same rule as `rule` but perhaps the other way: about the same program (not a process
    /// connecting for it), servers, ports, protocol and priority, and within its direction and whose programs (an alert
    /// makes its rules for one direction and one person). `exactly`: the same direction and person too.
    static func sameRow(_ candidate: Rule, as rule: Rule, exactly: Bool = false) -> Bool {
        guard case let .program(theirs) = candidate.process, case let .program(ours) = rule.process, theirs.via == nil, ours.via == nil,
              theirs.checksIdentity == ours.checksIdentity else { return false }
        let sameProgram = ours.checksIdentity ? theirs.identity.key == ours.identity.key : theirs.identity.location == ours.identity.location
        guard sameProgram, candidate.remote == rule.remote, candidate.ports == rule.ports, candidate.transport == rule.transport,
              candidate.priority == rule.priority else { return false }
        if exactly { return candidate.direction == rule.direction && candidate.owner == rule.owner }
        return (rule.direction == .both || candidate.direction == rule.direction) && (rule.owner == .anyone || candidate.owner == rule.owner)
    }
}
