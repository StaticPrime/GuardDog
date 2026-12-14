import Foundation

/// Settings ▸ Security: what needs an administrator, whether the `guarddog` command may make changes without one, how
/// far a name read from a connection's first bytes is trusted, and whether other people's connections are shown.
public struct SecuritySettings: Codable, Hashable, Sendable {
    /// Changing rules, groups, blocklists and profiles (and answering an alert with a rule).
    public var locksRules: Bool
    /// The mode, the filter switch and which profile is on, and what joining a network turns on.
    public var locksSwitching: Bool
    /// Every other setting.
    public var locksSettings: Bool
    /// Whether the `guarddog` command may make changes without an administrator, as GuardDog's app does; off, every change
    /// from it asks for one (`AdminLock.needsAdministrator(_:kinds:role:userID:settings:)`), and so does testing a DNS
    /// server Settings ▸ DNS doesn't use. Anyone may use it to look either way. Its key is the one it had when it said
    /// whether the command might be used at all, so a stored value keeps its meaning: on, changes go through without
    /// asking.
    public var allowsCommandLine: Bool
    /// A name read from a connection's first bytes (which the app writes itself) that no DNS answer gave the address
    /// can deny a connection, but never allow it.
    public var verifiesServerNames: Bool
    /// Each person sees only their own connections (and macOS's), not other people's logged in at the same time.
    public var hidesOtherUsers: Bool
    /// Changing rules for everyone and for macOS (rather than for one person's programs), groups, blocklists and
    /// profiles: each person may still change the rules about their own programs. Answering an alert with a rule that
    /// lasts, or bringing an ended rule back, is a change to whoever's rule it makes; answering an alert about a program
    /// whose code changed, to everyone's.
    public var locksGlobalRules: Bool

    public init(locksRules: Bool = false, locksSwitching: Bool = false, locksSettings: Bool = false, allowsCommandLine: Bool = false,
                verifiesServerNames: Bool = false, hidesOtherUsers: Bool = false, locksGlobalRules: Bool = false) {
        self.locksRules = locksRules
        self.locksSwitching = locksSwitching
        self.locksSettings = locksSettings
        self.allowsCommandLine = allowsCommandLine
        self.verifiesServerNames = verifiesServerNames
        self.hidesOtherUsers = hidesOtherUsers
        self.locksGlobalRules = locksGlobalRules
    }

    /// Whether anything needs an administrator.
    public var isLocking: Bool { locksRules || locksSwitching || locksSettings || locksGlobalRules }

    private enum CodingKeys: String, CodingKey {
        case locksRules, locksSwitching, locksSettings, allowsCommandLine, verifiesServerNames, hidesOtherUsers, locksGlobalRules
    }

    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        let flag = { (key: CodingKeys) in (try? values.decodeIfPresent(Bool.self, forKey: key)) ?? false }
        self.init(locksRules: flag(.locksRules), locksSwitching: flag(.locksSwitching), locksSettings: flag(.locksSettings),
                  allowsCommandLine: flag(.allowsCommandLine), verifiesServerNames: flag(.verifiesServerNames),
                  hidesOtherUsers: flag(.hidesOtherUsers), locksGlobalRules: flag(.locksGlobalRules))
    }
}

/// What a request to the filter changes, for the administrator lock.
public enum ChangeKind: String, Codable, Sendable, CaseIterable {
    /// Rules, groups, blocklists, profiles.
    case rules
    /// Rules for everyone or for macOS, groups, blocklists, profiles: what isn't about one person's programs.
    case globalRules
    /// The mode, the filter switch, the profile that's on, what joining a network turns on.
    case switching
    /// Other settings, networks, the history.
    case settings
    /// Settings ▸ Security itself.
    case security
    /// Deleting everything, when GuardDog is uninstalled.
    case erasing

    /// What the administrator dialog says GuardDog wants to do.
    public var prompt: String {
        switch self {
        case .rules: "GuardDog wants to change its rules."
        case .globalRules: "GuardDog wants to change rules that apply to everyone."
        case .switching: "GuardDog wants to change how its network filter decides."
        case .settings: "GuardDog wants to change its settings."
        case .security: "GuardDog wants to change its security settings."
        case .erasing: "GuardDog wants to delete its rules, settings and history."
        }
    }
}

/// Which changes need an administrator, as Settings ▸ Security says.
public enum AdminLock {
    /// The authorization right a client asks an administrator for, and the filter checks.
    public static let right = "com.pugglesoft.GuardDog.change"
    /// How long an administrator's say-so lasts for one client, from its last locked change.
    public static let unlockedFor: TimeInterval = 5 * 60

    /// What a request changes, given the settings as they are now; empty for one that only reads, or only tells the
    /// filter what the client saw (a Wi-Fi name), or is checked otherwise (a restore needs an administrator always).
    /// `userID`: who asks, when known. The rest find what the filter holds now, by id: `rule` a rule, `network` a network
    /// it knows, `alert` an alert waiting, `ended` an ended rule it keeps. Together they tell whether a rule changed or
    /// made is the asker's own (about their programs) or global: everyone's, macOS's, or another person's; and whether
    /// a network's change switches the profile. What isn't found counts as global, and as switching.
    public static func kinds(of request: FilterRequest, current: FilterSettings, by userID: UInt32? = nil,
                             rule: (UUID) -> Rule? = { _ in nil }, network: (String) -> KnownNetwork? = { _ in nil },
                             alert: (UUID) -> PendingAlert? = { _ in nil }, ended: (UUID) -> EndedRule? = { _ in nil }) -> Set<ChangeKind> {
        let notOwn = { (owner: RuleOwner) -> Bool in
            guard case let .user(owner) = owner else { return true }
            return userID.map { $0 != owner } ?? false
        }
        let rulesOf = { (global: Bool) -> Set<ChangeKind> in global ? [.rules, .globalRules] : [.rules] }
        switch request {
        case let .addRules(rules), let .updateRules(rules):
            return rulesOf(rules.contains { notOwn($0.owner) || rule($0.id).map { notOwn($0.owner) } == true })
        case let .deleteRules(ids):
            return rulesOf(ids.contains { rule($0).map { notOwn($0.owner) } ?? true })
        case let .changeRules(changes):
            let changed = (changes.add + changes.update).contains { notOwn($0.owner) || rule($0.id).map { notOwn($0.owner) } == true }
            return rulesOf(!changes.groups.isEmpty || changed || changes.delete.contains { rule($0).map { notOwn($0.owner) } ?? true })
        case let .restoreEnded(ids):
            // Each comes back as the rule it was, whoever's that is.
            return rulesOf(ids.contains { ended($0).map { notOwn($0.rule.owner) } ?? true })
        case .forgetEnded:
            return [.rules]
        case .saveGroup, .deleteGroup, .saveBlocklist, .saveBlocklistFile, .deleteBlocklist, .setEntriesEnabled, .saveProfile, .deleteProfile:
            return [.rules, .globalRules]
        case let .answer(answer):
            // About a program whose code changed: a Deny rule for everyone, or every rule for it changed, whoever's.
            if answer.identity != nil { return [.rules, .globalRules] }
            // Once makes no rule; any other answer makes one for whoever's connection it is.
            guard answer.lifetime != .once else { return [] }
            return rulesOf(alert(answer.alertID).map { notOwn(RuleOwner(userID: $0.facts.userID)) } ?? true)
        case .activateProfile:
            return [.switching]
        case let .saveNetwork(saved):
            // What joining it does switches the profile, at once when the Mac is on it.
            let sameAction = network(saved.id).map { $0.action == saved.action } ?? false
            return sameAction ? [.settings] : [.settings, .switching]
        case .forgetNetworks, .forgetHistory:
            return [.settings]
        case let .setSettings(new):
            return changes(from: current, to: new)
        case .erase:
            return [.erasing]
        default:
            return []
        }
    }

    /// What changing the settings from `old` to `new` changes.
    public static func changes(from old: FilterSettings, to new: FilterSettings) -> Set<ChangeKind> {
        var kinds = Set<ChangeKind>()
        if old.security != new.security { kinds.insert(.security) }
        // What joining a network GuardDog hasn't seen does switches the profile too; it stays a setting as well.
        if old.mode != new.mode || old.filterSwitch != new.filterSwitch || old.activeProfileID != new.activeProfileID
            || old.unknownNetwork != new.unknownNetwork {
            kinds.insert(.switching)
        }
        var oldRest = old
        let newRest = new
        oldRest.security = new.security
        oldRest.mode = new.mode
        oldRest.filterSwitch = new.filterSwitch
        oldRest.activeProfileID = new.activeProfileID
        // Saying the mode was chosen goes with choosing it.
        oldRest.hasChosenMode = new.hasChosenMode
        if oldRest != newRest { kinds.insert(.settings) }
        return kinds
    }

    /// Whether these changes need an administrator. Changing Settings ▸ Security always does, so no one can lock
    /// others out, turn the lock off, or let the `guarddog` command make changes without asking, without one; so does
    /// deleting everything.
    public static func needsAdministrator(_ kinds: Set<ChangeKind>, security: SecuritySettings) -> Bool {
        kinds.contains { kind in
            switch kind {
            case .rules: security.locksRules
            case .globalRules: security.locksGlobalRules
            case .switching: security.locksSwitching
            case .settings: security.locksSettings
            case .security, .erasing: true
            }
        }
    }

    /// Whether a request changes something: what `kinds(of:)` found it changes (`kinds`), and what the lock leaves
    /// alone: answering an alert (once, too) or passing it to the fallback, downloading subscriptions now, and a Wi-Fi
    /// name noted, which can switch the profile. A restore brings an administrator's authorization of its own, and a
    /// capture has its own rules (`CapturePolicy`), so neither counts here.
    public static func changesSomething(_ request: FilterRequest, kinds: Set<ChangeKind>) -> Bool {
        guard kinds.isEmpty else { return true }
        switch request {
        case .answer, .passAlert, .updateSubscriptions, .noteWiFiName: return true
        default: return false
        }
    }

    /// Whether a request needs an administrator's say-so, from a client in `role` run as `userID`, with the filter's
    /// `settings` as they are now. Root is an administrator, so it never does. For everyone else, what Settings ▸
    /// Security locks does; and from the `guarddog` command, so no other program the person runs can change GuardDog
    /// through it quietly, or have the filter reach a server of its choosing, every change does, and every test of a
    /// DNS server Settings ▸ DNS doesn't use, unless Settings ▸ Security lets the command make changes without asking.
    /// Reading never does.
    public static func needsAdministrator(_ request: FilterRequest, kinds: Set<ChangeKind>, role: ClientRole?, userID: UInt32?,
                                          settings: FilterSettings) -> Bool {
        guard userID != 0 else { return false }
        if needsAdministrator(kinds, security: settings.security) { return true }
        guard role == .commandLine, !settings.security.allowsCommandLine else { return false }
        return changesSomething(request, kinds: kinds) || testsUnusedServer(request, dns: settings.dns)
    }

    /// Whether a request tests a DNS server that Settings ▸ DNS doesn't use: neither a chosen server nor the one an
    /// exception sends its names to. The filter's own connections are never held or denied, so a test reaches the
    /// server it names whatever the rules say.
    public static func testsUnusedServer(_ request: FilterRequest, dns: DNSSettings) -> Bool {
        let server: DNSServer
        switch request {
        case let .testDNS(tested), let .testDNSName(tested, _): server = tested
        default: return false
        }
        if dns.servers.contains(where: { $0.isReached(like: server) }) { return false }
        let exceptionServers = Set(dns.exceptions.compactMap { $0.server.flatMap { IPAddress($0) }?.description })
        let plain = server.transport == .plain && server.effectivePort == 53 && server.pins.isEmpty && server.username == nil
            && server.password == nil && server.addresses.count == 1
        if plain, let address = IPAddress(server.addresses[0])?.description, exceptionServers.contains(address) { return false }
        return true
    }

    /// What the administrator dialog says for a request that needs one: the locked change that most needs saying, or,
    /// for a request only the `guarddog` command asks about, what it does.
    public static func prompt(for request: FilterRequest, kinds: Set<ChangeKind>, security: SecuritySettings) -> String {
        guard kinds.isEmpty else { return prompt(for: kinds, security: security) }
        switch request {
        case .answer, .passAlert: return "GuardDog wants to answer a connection alert."
        case .updateSubscriptions: return "GuardDog wants to update its blocklists and subscribed groups."
        case .testDNS, .testDNSName: return "GuardDog wants to test a DNS server it doesn’t use."
        default: return prompt(for: kinds, security: security)
        }
    }

    /// The change that most needs saying, for the administrator dialog: of the ones locked, when `security` is given.
    public static func prompt(for kinds: Set<ChangeKind>, security: SecuritySettings? = nil) -> String {
        let locked = security.map { security in kinds.filter { needsAdministrator([$0], security: security) } } ?? kinds
        let said = locked.isEmpty ? kinds : locked
        for kind in [ChangeKind.erasing, .security, .rules, .globalRules, .switching, .settings] where said.contains(kind) { return kind.prompt }
        return ChangeKind.settings.prompt
    }
}

/// Settings ▸ Security's "Hide other users' connections": what one person, signed in to a Mac others use too, sees of
/// the connections made there, the alerts waiting for them and the DNS lookups their programs made. Programs macOS
/// runs for itself (as root or a system account) belong to no one, and an administrator running as root sees
/// everyone's. What was recorded before GuardDog noted whose it was belongs to no one either.
public enum OtherUsers {
    /// The first user ID macOS gives a person; lower ones are root and the system's own accounts.
    public static let firstPerson: UInt32 = 500

    /// Whether a connection made by `user`'s program is hidden from `viewer`.
    public static func isHidden(_ user: UInt32?, from viewer: UInt32) -> Bool {
        guard let user, viewer != 0 else { return false }
        return user >= firstPerson && user != viewer
    }

    /// Whether what `user`'s program did is hidden from `viewer`: nil when other people's connections aren't hidden.
    public static func isHidden(_ user: UInt32?, from viewer: UInt32?) -> Bool {
        viewer.map { isHidden(user, from: $0) } ?? false
    }

    /// The events `viewer` may see: those about other people's connections left out, and the alerts waiting narrowed
    /// to theirs. `userOf` gives the user of a connection that's open (or was opened in the same batch), by its id.
    public static func visible(_ events: [FilterEvent], to viewer: UInt32, userOf: (UUID) -> UInt32?) -> [FilterEvent] {
        guard viewer != 0 else { return events }
        var opened: [UUID: UInt32] = [:]
        return events.compactMap { event in
            switch event {
            case let .opened(facts, _):
                if let user = facts.userID { opened[facts.id] = user }
                return isHidden(facts.userID, from: viewer) ? nil : event
            case let .verdict(id, _): return isHidden(opened[id] ?? userOf(id), from: viewer) ? nil : event
            case let .traffic(traffic), let .closed(traffic): return isHidden(opened[traffic.id] ?? userOf(traffic.id), from: viewer) ? nil : event
            // Every alert waiting, as it is now: the viewer's own, even when that's none, so one answered elsewhere goes.
            case let .alerts(alerts): return .alerts(visible(alerts, to: viewer))
            default: return event
            }
        }
    }

    /// The alerts `viewer` may see and answer: those for other people's connections left out (nil: every one). An
    /// alert holds only connections of one user's programs (`FilterCore.alertKey`), so the connections it counts
    /// and the addresses it lists are all that user's.
    public static func visible(_ alerts: [PendingAlert], to viewer: UInt32?) -> [PendingAlert] {
        guard let viewer else { return alerts }
        return alerts.filter { !isHidden($0.facts.userID, from: viewer) }
    }
}
