import Foundation

/// Settings ▸ Security: what needs an administrator, whether the `guarddog` command may make changes without one, how
/// far a name read from a connection's first bytes is trusted, and whether other people's connections are shown.
public struct SecuritySettings: Codable, Hashable, Sendable {
    /// Changing rules, groups, blocklists and profiles (and answering an alert with a rule).
    public var locksRules: Bool
    /// The mode, the filter switch and which profile is on.
    public var locksSwitching: Bool
    /// Every other setting.
    public var locksSettings: Bool
    /// Whether the `guarddog` command may make changes without an administrator, as GuardDog's app does; off, every change
    /// from it asks for one (`AdminLock.needsAdministrator(_:kinds:role:userID:security:)`). Anyone may use it to look
    /// either way. Its key is the one it had when it said whether the command might be used at all, so a stored value
    /// keeps its meaning: on, changes go through without asking.
    public var allowsCommandLine: Bool
    /// A name read from a connection's first bytes (which the app writes itself) that no DNS answer gave the address
    /// can deny a connection, but never allow it.
    public var verifiesServerNames: Bool
    /// Each person sees only their own connections (and macOS's), not other people's logged in at the same time.
    public var hidesOtherUsers: Bool
    /// Changing rules for everyone and for macOS (rather than for one person's programs), groups, blocklists and
    /// profiles: each person may still change the rules about their own programs.
    public var locksGlobalRules: Bool
    /// Connection alerts take clicks and keys another program makes up (GUI scripting, remote control); otherwise only
    /// the person's own keyboard, mouse or trackpad (and VoiceOver) can answer them.
    public var allowsGUIScripting: Bool

    public init(locksRules: Bool = false, locksSwitching: Bool = false, locksSettings: Bool = false, allowsCommandLine: Bool = false,
                verifiesServerNames: Bool = false, hidesOtherUsers: Bool = false, locksGlobalRules: Bool = false,
                allowsGUIScripting: Bool = false) {
        self.locksRules = locksRules
        self.locksSwitching = locksSwitching
        self.locksSettings = locksSettings
        self.allowsCommandLine = allowsCommandLine
        self.verifiesServerNames = verifiesServerNames
        self.hidesOtherUsers = hidesOtherUsers
        self.locksGlobalRules = locksGlobalRules
        self.allowsGUIScripting = allowsGUIScripting
    }

    /// Whether anything needs an administrator.
    public var isLocking: Bool { locksRules || locksSwitching || locksSettings || locksGlobalRules }

    private enum CodingKeys: String, CodingKey {
        case locksRules, locksSwitching, locksSettings, allowsCommandLine, verifiesServerNames, hidesOtherUsers, locksGlobalRules,
             allowsGUIScripting
    }

    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        let flag = { (key: CodingKeys) in (try? values.decodeIfPresent(Bool.self, forKey: key)) ?? false }
        self.init(locksRules: flag(.locksRules), locksSwitching: flag(.locksSwitching), locksSettings: flag(.locksSettings),
                  allowsCommandLine: flag(.allowsCommandLine), verifiesServerNames: flag(.verifiesServerNames),
                  hidesOtherUsers: flag(.hidesOtherUsers), locksGlobalRules: flag(.locksGlobalRules),
                  allowsGUIScripting: flag(.allowsGUIScripting))
    }
}

/// What a request to the filter changes, for the administrator lock.
public enum ChangeKind: String, Codable, Sendable, CaseIterable {
    /// Rules, groups, blocklists, profiles.
    case rules
    /// Rules for everyone or for macOS, groups, blocklists, profiles: what isn't about one person's programs.
    case globalRules
    /// The mode, the filter switch, the profile that's on.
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
    /// `userID`: who asks, when known; `rule` finds a rule as it is now, by its id. Together they tell whether a rule
    /// changed is the asker's own (about their programs) or global: everyone's, macOS's, or another person's.
    public static func kinds(of request: FilterRequest, current: FilterSettings, by userID: UInt32? = nil,
                             rule: (UUID) -> Rule? = { _ in nil }) -> Set<ChangeKind> {
        let notOwn = { (owner: RuleOwner) -> Bool in
            guard case let .user(owner) = owner else { return true }
            return userID.map { $0 != owner } ?? false
        }
        return withoutActuallyEscaping(rule) { rule in
            let global = { (rules: [Rule]) in rules.contains { notOwn($0.owner) || rule($0.id).map { notOwn($0.owner) } == true } }
            let globalIDs = { (ids: [UUID]) in ids.contains { rule($0).map { notOwn($0.owner) } ?? true } }
            return kinds(of: request, current: current, global: global, globalIDs: globalIDs)
        }
    }

    private static func kinds(of request: FilterRequest, current: FilterSettings, global: ([Rule]) -> Bool,
                              globalIDs: ([UUID]) -> Bool) -> Set<ChangeKind> {
        switch request {
        case let .addRules(rules), let .updateRules(rules):
            return global(rules) ? [.rules, .globalRules] : [.rules]
        case let .deleteRules(ids):
            return globalIDs(ids) ? [.rules, .globalRules] : [.rules]
        case let .changeRules(changes):
            let isGlobal = !changes.groups.isEmpty || global(changes.add + changes.update) || globalIDs(changes.delete)
            return isGlobal ? [.rules, .globalRules] : [.rules]
        case .restoreEnded, .forgetEnded:
            return [.rules]
        case .saveGroup, .deleteGroup, .saveBlocklist, .saveBlocklistFile, .deleteBlocklist, .setEntriesEnabled, .saveProfile, .deleteProfile:
            return [.rules, .globalRules]
        case let .answer(answer):
            // Once makes no rule; any other answer does.
            return answer.lifetime == .once ? [] : [.rules]
        case .activateProfile:
            return [.switching]
        case .saveNetwork, .forgetNetworks, .forgetHistory:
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
        if old.mode != new.mode || old.filterSwitch != new.filterSwitch || old.activeProfileID != new.activeProfileID {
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

    /// Whether a request needs an administrator's say-so, from a client in `role` run as `userID`. Root is an
    /// administrator, so it never does. For everyone else, what Settings ▸ Security locks does; and from the `guarddog`
    /// command, so no other program the person runs can change GuardDog through it quietly, every change does, unless
    /// Settings ▸ Security lets the command make changes without asking. Reading never does.
    public static func needsAdministrator(_ request: FilterRequest, kinds: Set<ChangeKind>, role: ClientRole?, userID: UInt32?,
                                          security: SecuritySettings) -> Bool {
        guard userID != 0 else { return false }
        if needsAdministrator(kinds, security: security) { return true }
        return role == .commandLine && !security.allowsCommandLine && changesSomething(request, kinds: kinds)
    }

    /// What the administrator dialog says for a request that needs one: the locked change that most needs saying, or,
    /// for a change only the `guarddog` command asks about, what it does.
    public static func prompt(for request: FilterRequest, kinds: Set<ChangeKind>, security: SecuritySettings) -> String {
        guard kinds.isEmpty else { return prompt(for: kinds, security: security) }
        switch request {
        case .answer, .passAlert: return "GuardDog wants to answer a connection alert."
        case .updateSubscriptions: return "GuardDog wants to update its blocklists and subscribed groups."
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
