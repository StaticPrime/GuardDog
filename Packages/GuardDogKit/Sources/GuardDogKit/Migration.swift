import Foundation

// Moving to GuardDog from another firewall for the Mac: the backup another firewall writes of everything it has (an
// .lsbackup file, JSON) read into GuardDog's rules, groups, profiles, blocklists and settings, with what GuardDog can't
// take and why. What's read is merged with what GuardDog has into one of GuardDog's own backups, which is put in place
// as a restore is: an administrator is asked, and "GuardDog Before Restore" undoes it.

public enum MigrationError: Error, LocalizedError, Equatable {
    case notJSON
    case notABackup
    case guardDogBackup
    case ruleFile

    public var errorDescription: String? {
        switch self {
        case .notJSON: "The file isn’t a backup another firewall made: it isn’t JSON."
        case .notABackup: "The file isn’t a backup another firewall made: it has none of the rules, groups or settings one has."
        case .guardDogBackup: "The file is one of GuardDog’s own backups: restore it instead of importing it."
        case .ruleFile: "The file is a rule file, not a backup of everything: import its rules instead."
        }
    }
}

/// What reading a backup needs to know about this Mac: whose rules a person's become, where programs are, and which
/// blocklists GuardDog's catalog has.
public struct MigrationContext: Sendable {
    /// The person importing. A backup's rules for one person become theirs when no account on this Mac has that
    /// person's name.
    public var userID: UInt32
    /// The person's short name, to find their own settings in a backup of several people's.
    public var userName: String?
    /// The person's home folder, where the Simulator keeps its apps.
    public var home: String?
    /// The apps on this Mac, to say where a program a rule knows only by its signature is.
    public var apps: [ProcessIdentity]
    /// GuardDog's blocklist catalog: a list subscribed there is the catalog's own list here.
    public var catalog: [CatalogEntry]
    public var now: Date
    /// This Mac's user ID for an account's short name.
    public var accountID: @Sendable (String) -> UInt32?

    public init(userID: UInt32, userName: String?, home: String?, apps: [ProcessIdentity] = [], catalog: [CatalogEntry] = [], now: Date = Date(),
                accountID: @escaping @Sendable (String) -> UInt32? = MigrationContext.account(named:)) {
        self.userID = userID
        self.userName = userName
        self.home = home
        self.apps = apps
        self.catalog = catalog
        self.now = now
        self.accountID = accountID
    }

    /// For the person running GuardDog (by user ID), with this Mac's accounts.
    public static func person(_ userID: UInt32, apps: [ProcessIdentity] = [], catalog: [CatalogEntry] = [], now: Date = Date()) -> MigrationContext {
        var name: String?
        if let entry = getpwuid(userID), let text = entry.pointee.pw_name { name = String(cString: text) }
        return MigrationContext(userID: userID, userName: name, home: SharedProcessName.home(of: userID), apps: apps, catalog: catalog, now: now)
    }

    /// The user ID of this Mac's account with that short name.
    @Sendable public static func account(named name: String) -> UInt32? {
        guard !name.isEmpty, let entry = getpwnam(name) else { return nil }
        return entry.pointee.pw_uid
    }
}

/// Another firewall's backup, read: what GuardDog takes from it, and what it leaves out.
public struct Migration: Sendable, Equatable {
    /// The file extension the backups have.
    public static let fileExtension = "lsbackup"

    /// The parts of a backup that can be imported, each on its own.
    public enum Part: String, CaseIterable, Codable, Sendable {
        /// Rules, the groups they're filed in, profiles, and whether GuardDog's macOS and iCloud groups are on.
        case rules
        /// Blocklists and rule groups subscribed to at an address, and the blocklist entries turned off.
        case lists
        /// Settings: the mode, what needs an administrator, alerts, the menu bar and the Monitor.
        case settings

        public var title: String {
            switch self {
            case .rules: "Rules, groups and profiles"
            case .lists: "Blocklists and subscriptions"
            case .settings: "Settings"
            }
        }
    }

    /// Something in the backup GuardDog doesn't take, and why.
    public struct LeftOut: Codable, Hashable, Sendable {
        public var part: Part
        public var what: String
        public var why: String

        public init(part: Part, what: String, why: String) {
            self.part = part
            self.what = what
            self.why = why
        }

        public var sentence: String { "\(what): \(why)" }
    }

    /// A setting the backup has, as GuardDog has it.
    public enum Setting: Hashable, Sendable {
        case mode(FilterMode)
        case marksNewRulesForReview(Bool)
        case allowsGUIScripting(Bool)
        case locksRules(Bool)
        case locksGlobalRules(Bool)
        case locksSwitching(Bool)
        case locksSettings(Bool)
        /// Alerts wait for an answer.
        case autoAnswerOff
        case alertPreselectsActiveProfile(Bool)
        case confirmsWithReturnAndEscape(Bool)
        case showsMenuBarIcon(Bool)
        case showsLocalNetwork(Bool)

        /// Its key, as `guarddog settings` names it.
        public var key: String {
            switch self {
            case .mode: "mode"
            case .marksNewRulesForReview: "advanced.marksNewRulesForReview"
            case .allowsGUIScripting: "security.allowsGUIScripting"
            case .locksRules: "security.locksRules"
            case .locksGlobalRules: "security.locksGlobalRules"
            case .locksSwitching: "security.locksSwitching"
            case .locksSettings: "security.locksSettings"
            case .autoAnswerOff: "autoAnswer"
            case .alertPreselectsActiveProfile: "alertPreselectsActiveProfile"
            case .confirmsWithReturnAndEscape: "alerts.confirmsWithReturnAndEscape"
            case .showsMenuBarIcon: "menuBar.showsIcon"
            case .showsLocalNetwork: "monitor.showsLocalNetwork"
            }
        }

        /// Where it's kept: the filter's settings, or the person's own preferences (GuardDog Helper's or GuardDog's).
        public var storage: SettingsStorage {
            switch self {
            case .confirmsWithReturnAndEscape, .showsMenuBarIcon: .helper
            case .showsLocalNetwork: .app
            default: .filter
            }
        }

        /// What it is, as GuardDog's Settings window says it.
        public var title: String {
            switch self {
            case .mode: "Mode"
            case .marksNewRulesForReview: "List rules made by answering alerts under To Review"
            case .allowsGUIScripting: "Allow GUI scripting of alerts"
            case .locksRules: "Changing rules needs an administrator"
            case .locksGlobalRules: "Changing rules for everyone needs an administrator"
            case .locksSwitching: "Switching the mode, the filter or the profile needs an administrator"
            case .locksSettings: "Changing other settings needs an administrator"
            case .autoAnswerOff: "Answer alerts by themselves"
            case .alertPreselectsActiveProfile: "Alerts’ rules go in the profile that’s on"
            case .confirmsWithReturnAndEscape: "Return allows and Esc denies in alerts"
            case .showsMenuBarIcon: "Show GuardDog in the menu bar"
            case .showsLocalNetwork: "Show connections to the local network"
            }
        }

        /// Its value, in words.
        public var valueText: String {
            switch self {
            case let .mode(mode): mode.title
            case .autoAnswerOff: "Off"
            case let .marksNewRulesForReview(on), let .allowsGUIScripting(on), let .locksRules(on), let .locksGlobalRules(on),
                 let .locksSwitching(on), let .locksSettings(on), let .alertPreselectsActiveProfile(on), let .confirmsWithReturnAndEscape(on),
                 let .showsMenuBarIcon(on), let .showsLocalNetwork(on):
                on ? "On" : "Off"
            }
        }

        /// "Mode: Allow Silently".
        public var sentence: String { "\(title): \(valueText)" }

        /// Its value as `guarddog settings` keeps it: a mode's word, true or false, or null for alerts that wait.
        public var value: JSONValue {
            switch self {
            case let .mode(mode): .string(mode.rawValue)
            case .autoAnswerOff: .null
            case let .marksNewRulesForReview(on), let .allowsGUIScripting(on), let .locksRules(on), let .locksGlobalRules(on),
                 let .locksSwitching(on), let .locksSettings(on), let .alertPreselectsActiveProfile(on), let .confirmsWithReturnAndEscape(on),
                 let .showsMenuBarIcon(on), let .showsLocalNetwork(on):
                .bool(on)
            }
        }

        /// The person's own settings among `settings` that would change their preferences.
        public static func changing(_ settings: [Setting], helper: HelperPreferences, app: AppPreferences) -> [Setting] {
            var helper = helper
            var app = app
            return settings.filter { setting in
                var newHelper = helper
                var newApp = app
                setting.apply(to: &newHelper)
                setting.apply(to: &newApp)
                defer {
                    helper = newHelper
                    app = newApp
                }
                return newHelper != helper || newApp != app
            }
        }

        public func apply(to settings: inout FilterSettings) {
            switch self {
            case let .mode(mode): settings.mode = mode
            case let .marksNewRulesForReview(on): settings.advanced.marksNewRulesForReview = on
            case let .allowsGUIScripting(on): settings.security.allowsGUIScripting = on
            case let .locksRules(on): settings.security.locksRules = on
            case let .locksGlobalRules(on): settings.security.locksGlobalRules = on
            case let .locksSwitching(on): settings.security.locksSwitching = on
            case let .locksSettings(on): settings.security.locksSettings = on
            case .autoAnswerOff: settings.autoAnswer = nil
            case let .alertPreselectsActiveProfile(on): settings.alertPreselectsActiveProfile = on
            case .confirmsWithReturnAndEscape, .showsMenuBarIcon, .showsLocalNetwork: break
            }
        }

        public func apply(to helper: inout HelperPreferences) {
            switch self {
            case let .confirmsWithReturnAndEscape(on): helper.confirmsWithReturnAndEscape = on
            case let .showsMenuBarIcon(on): helper.showsIcon = on
            default: break
            }
        }

        public func apply(to app: inout AppPreferences) {
            if case let .showsLocalNetwork(on) = self { app.showsLocalNetwork = on }
        }

        /// Whether it would change the filter's settings.
        public func changes(_ settings: FilterSettings) -> Bool {
            var copy = settings
            apply(to: &copy)
            return copy != settings
        }
    }

    /// Rules for GuardDog's rule list, in no group or in one of `groups` (a local one).
    public var rules: [Rule]
    /// Groups made there: local groups (with rules among `rules`), and rule groups subscribed to at an address.
    public var groups: [RuleGroup]
    public var profiles: [Profile]
    public var blocklists: [Blocklist]
    /// Whether GuardDog's own groups (macOS Services, iCloud Services) are on, as the same groups were there.
    public var factoryGroups: [UUID: Bool]
    /// Blocklist entries turned off, in every list.
    public var disabledEntries: Set<String>
    public var settings: [Setting]
    public var leftOut: [LeftOut]

    public init(rules: [Rule] = [], groups: [RuleGroup] = [], profiles: [Profile] = [], blocklists: [Blocklist] = [],
                factoryGroups: [UUID: Bool] = [:], disabledEntries: Set<String> = [], settings: [Setting] = [], leftOut: [LeftOut] = []) {
        self.rules = rules
        self.groups = groups
        self.profiles = profiles
        self.blocklists = blocklists
        self.factoryGroups = factoryGroups
        self.disabledEntries = disabledEntries
        self.settings = settings
        self.leftOut = leftOut
    }

    /// The local groups among `groups`.
    public var localGroups: [RuleGroup] { groups.filter { $0.kind == .local } }
    /// The rule groups subscribed to at an address among `groups`.
    public var remoteGroups: [RuleGroup] { groups.filter(\.isRemote) }
    /// The settings kept by the filter, and those that are each person's own.
    public var filterSettings: [Setting] { settings.filter { $0.storage == .filter } }
    public var personalSettings: [Setting] { settings.filter { $0.storage.isPersonal } }

    /// Whether a part has anything in it to import.
    public func has(_ part: Part) -> Bool {
        switch part {
        case .rules: !rules.isEmpty || !localGroups.isEmpty || !profiles.isEmpty || !factoryGroups.isEmpty
        case .lists: !blocklists.isEmpty || !remoteGroups.isEmpty || !disabledEntries.isEmpty
        case .settings: !settings.isEmpty
        }
    }

    public var isEmpty: Bool { Part.allCases.allSatisfy { !has($0) } }

    // MARK: Reading

    /// Reads a backup. Fails when the file isn't one, saying what it is when it's GuardDog's own backup or a rule file.
    public static func read(_ data: Data, context: MigrationContext) throws -> Migration {
        guard let object = try? JSONSerialization.jsonObject(with: data), let top = object as? [String: Any] else { throw MigrationError.notJSON }
        let format = top["format"] as? String
        if format == FilterBackup.formatName { throw MigrationError.guardDogBackup }
        if format == RuleFile.formatName { throw MigrationError.ruleFile }
        guard isBackup(top) else {
            throw top["rules"] is [Any] ? MigrationError.ruleFile : MigrationError.notABackup
        }
        var reader = Reader(top: top, context: context)
        reader.read()
        return reader.migration
    }

    /// Whether JSON is a backup of everything another firewall has, rather than a rule file: it has the settings,
    /// groups or people a backup has.
    static func isBackup(_ top: [String: Any]) -> Bool {
        top["globalDefaults"] is [String: Any] || top["users"] is [Any] || top["groups"] is [String: Any]
            || (top["rules"] is [Any] && (top["bundleVersion"] != nil || top["factoryRuleSetVersion"] != nil))
    }

    // MARK: Merging

    /// What importing the chosen parts does to what GuardDog has (`current`, its backup): the backup to put in place,
    /// and what changes. Rules about the same connections as one GuardDog has follow `policy` (replace removes
    /// GuardDog's own rules and local groups first, not the ones that come with it); profiles and local groups with a
    /// name GuardDog has already are the same ones; a blocklist or subscription GuardDog has already (by its catalog
    /// entry or its address) isn't added again.
    public func plan(into current: FilterBackup, parts: Set<Part>, policy: MergePolicy, now: Date = Date()) -> MigrationPlan {
        var backup = current
        var plan = MigrationPlan(backup: current, parts: parts, policy: policy)
        if parts.contains(.rules) { mergeRules(into: &backup, plan: &plan, policy: policy) }
        if parts.contains(.lists) { mergeLists(into: &backup, plan: &plan, policy: policy) }
        if parts.contains(.settings) {
            plan.settingsChanged = filterSettings.filter { $0.changes(backup.settings) }
            for setting in filterSettings { setting.apply(to: &backup.settings) }
            plan.personalSettings = personalSettings
        }
        backup.created = now
        plan.backup = backup
        return plan
    }

    private func mergeRules(into backup: inout FilterBackup, plan: inout MigrationPlan, policy: MergePolicy) {
        var profileIDs: [UUID: UUID] = [:]
        for profile in profiles {
            if let there = backup.library.profiles.first(where: { Self.sameName($0.name, profile.name) }) {
                profileIDs[profile.id] = there.id
            } else {
                backup.library.profiles.append(profile)
                profileIDs[profile.id] = profile.id
                plan.profilesAdded.append(profile.name)
            }
        }
        var groupIDs: [UUID: UUID] = [:]
        if policy == .replace {
            let removed = backup.library.groups.filter { $0.kind == .local }
            plan.groupsRemoved = removed.map(\.name)
            backup.library.groups.removeAll { $0.kind == .local }
            let gone = Set(removed.map(\.id))
            for index in backup.rules.indices where backup.rules[index].groupID.map(gone.contains) == true { backup.rules[index].groupID = nil }
        }
        for group in localGroups {
            if let there = backup.library.groups.first(where: { $0.kind == .local && Self.sameName($0.name, group.name) }) {
                groupIDs[group.id] = there.id
            } else {
                backup.library.groups.append(group)
                groupIDs[group.id] = group.id
                plan.groupsAdded.append(group.name)
            }
        }
        let imported = rules.map { rule in
            var rule = rule
            rule.groupID = rule.groupID.map { groupIDs[$0] ?? $0 }
            rule.profileID = rule.profileID.map { profileIDs[$0] ?? $0 }
            return rule
        }
        // A backup has no rules of subscribed groups: they come again from their addresses.
        let subscribed = Set(backup.library.groups.filter(\.isRemote).map(\.id))
        let existing = backup.rules.filter { rule in rule.groupID.map { !subscribed.contains($0) } ?? true }
        let changes = RuleMerge.merge(existing: existing, imported: imported, policy: policy)
        let deleted = Set(changes.delete)
        let updated = Dictionary(changes.update.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        backup.rules = backup.rules.filter { !deleted.contains($0.id) }.map { updated[$0.id] ?? $0 } + changes.add
        plan.rulesAdded = changes.add.count
        plan.rulesChanged = changes.update.count
        plan.rulesRemoved = changes.delete.count
        plan.rulesAlreadyThere = max(0, imported.count - changes.add.count - changes.update.count)
        plan.rulesToReview = changes.add.filter(\.needsReview).count
        for (id, isOn) in factoryGroups.sorted(by: { $0.key.uuidString < $1.key.uuidString }) {
            guard let index = backup.library.groups.firstIndex(where: { $0.id == id }), backup.library.groups[index].isEnabled != isOn else { continue }
            backup.library.groups[index].isEnabled = isOn
            plan.groupsSwitched.append("\(backup.library.groups[index].name): \(isOn ? "on" : "off")")
        }
    }

    private func mergeLists(into backup: inout FilterBackup, plan: inout MigrationPlan, policy: MergePolicy) {
        for list in blocklists {
            if let index = backup.library.blocklists.firstIndex(where: { Self.sameList($0, list) }) {
                if policy != .preferExisting, backup.library.blocklists[index].isEnabled != list.isEnabled {
                    backup.library.blocklists[index].isEnabled = list.isEnabled
                    plan.listsSwitched.append("\(backup.library.blocklists[index].name): \(list.isEnabled ? "on" : "off")")
                } else {
                    plan.listsAlreadyThere.append(backup.library.blocklists[index].name)
                }
            } else {
                backup.library.blocklists.append(list)
                plan.blocklistsAdded.append(list.name)
            }
        }
        for group in remoteGroups {
            guard let url = group.subscription?.url else { continue }
            let address = SubscriptionAddress.canonical(url)
            if let index = backup.library.groups.firstIndex(where: { there in
                there.isRemote && there.subscription.map { SubscriptionAddress.canonical($0.url) == address } == true
            }) {
                if policy != .preferExisting, backup.library.groups[index].isEnabled != group.isEnabled {
                    backup.library.groups[index].isEnabled = group.isEnabled
                    plan.listsSwitched.append("\(backup.library.groups[index].name): \(group.isEnabled ? "on" : "off")")
                } else {
                    plan.listsAlreadyThere.append(backup.library.groups[index].name)
                }
            } else {
                backup.library.groups.append(group)
                plan.subscriptionsAdded.append(group.name)
            }
        }
        let newEntries = disabledEntries.subtracting(backup.library.disabledEntries)
        backup.library.disabledEntries.formUnion(newEntries)
        plan.disabledEntriesAdded = newEntries.count
    }

    static func sameName(_ a: String, _ b: String) -> Bool {
        a.trimmingCharacters(in: .whitespaces).caseInsensitiveCompare(b.trimmingCharacters(in: .whitespaces)) == .orderedSame
    }

    /// The same list: the same catalog entry, or the same address (a GitHub mirror of a file is the file).
    static func sameList(_ a: Blocklist, _ b: Blocklist) -> Bool {
        if let one = a.catalogID, let other = b.catalogID, one == other { return true }
        guard let one = a.subscription?.url, let other = b.subscription?.url else { return false }
        return SubscriptionAddress.canonical(one) == SubscriptionAddress.canonical(other)
    }
}

/// What importing a backup does: the backup put in place, and what it changes, for saying so before and after.
public struct MigrationPlan: Sendable, Equatable {
    /// GuardDog's backup with what's imported merged in, to restore.
    public var backup: FilterBackup
    public var parts: Set<Migration.Part>
    public var policy: MergePolicy
    public var rulesAdded = 0
    /// GuardDog's rules about the same connections, changed to do what the imported ones do (prefer imported).
    public var rulesChanged = 0
    /// Imported rules about the same connections as one GuardDog has, left out (keep), or the same as another imported one.
    public var rulesAlreadyThere = 0
    /// GuardDog's own rules removed (replace).
    public var rulesRemoved = 0
    /// Of the rules added, those listed under To Review.
    public var rulesToReview = 0
    public var groupsAdded: [String] = []
    public var groupsRemoved: [String] = []
    /// GuardDog's own groups turned on or off: "macOS Services: off".
    public var groupsSwitched: [String] = []
    public var profilesAdded: [String] = []
    public var blocklistsAdded: [String] = []
    /// Rule groups subscribed to at an address.
    public var subscriptionsAdded: [String] = []
    /// Lists GuardDog has already, as they are.
    public var listsAlreadyThere: [String] = []
    /// Lists GuardDog has already, turned on or off as they were there: "Peter Lowe: on".
    public var listsSwitched: [String] = []
    public var disabledEntriesAdded = 0
    /// The filter's settings that change.
    public var settingsChanged: [Migration.Setting] = []
    /// The person's own settings, for GuardDog (or guarddog) to set once the backup is in place.
    public var personalSettings: [Migration.Setting] = []

    public init(backup: FilterBackup, parts: Set<Migration.Part>, policy: MergePolicy) {
        self.backup = backup
        self.parts = parts
        self.policy = policy
    }

    /// Whether it changes nothing the filter has.
    public var changesNothing: Bool {
        rulesAdded == 0 && rulesChanged == 0 && rulesRemoved == 0 && groupsAdded.isEmpty && groupsRemoved.isEmpty && groupsSwitched.isEmpty
            && profilesAdded.isEmpty && blocklistsAdded.isEmpty && subscriptionsAdded.isEmpty && listsSwitched.isEmpty && disabledEntriesAdded == 0
            && settingsChanged.isEmpty
    }

    /// What it does, a line a change: "Adds 41 rules (12 to review)", "Adds the blocklists Peter Lowe, URLhaus".
    public var lines: [String] {
        var lines: [String] = []
        if rulesRemoved > 0 { lines.append("Removes \(CommandLineTool.count(rulesRemoved, "rule")) GuardDog has") }
        if !groupsRemoved.isEmpty { lines.append("Removes the \(groupsRemoved.count == 1 ? "group" : "groups") \(Self.names(groupsRemoved))") }
        if rulesAdded > 0 {
            lines.append("Adds \(CommandLineTool.count(rulesAdded, "rule"))" + (rulesToReview > 0 ? " (\(rulesToReview) to review)" : ""))
        }
        if rulesChanged > 0 { lines.append("Changes \(CommandLineTool.count(rulesChanged, "rule")) GuardDog has to do what the imported ones do") }
        if rulesAlreadyThere > 0 {
            lines.append("Leaves out \(CommandLineTool.count(rulesAlreadyThere, "rule")) about the same connections as rules GuardDog has")
        }
        if !groupsAdded.isEmpty { lines.append("Adds the \(groupsAdded.count == 1 ? "group" : "groups") \(Self.names(groupsAdded))") }
        if !profilesAdded.isEmpty { lines.append("Adds the \(profilesAdded.count == 1 ? "profile" : "profiles") \(Self.names(profilesAdded))") }
        if !groupsSwitched.isEmpty { lines.append("Turns \(Self.names(groupsSwitched))") }
        if !blocklistsAdded.isEmpty {
            lines.append("Subscribes to the \(blocklistsAdded.count == 1 ? "blocklist" : "blocklists") \(Self.names(blocklistsAdded))")
        }
        if !subscriptionsAdded.isEmpty {
            lines.append("Subscribes to the rule \(subscriptionsAdded.count == 1 ? "group" : "groups") \(Self.names(subscriptionsAdded))")
        }
        if !listsSwitched.isEmpty { lines.append("Turns \(Self.names(listsSwitched))") }
        if !listsAlreadyThere.isEmpty { lines.append("Keeps \(Self.names(listsAlreadyThere)), which GuardDog has already") }
        if disabledEntriesAdded > 0 { lines.append("Turns off \(CommandLineTool.count(disabledEntriesAdded, "blocklist entry", "blocklist entries"))") }
        for setting in settingsChanged { lines.append("Sets “\(setting.title)” to \(setting.valueText)") }
        return lines
    }

    static func names(_ names: [String]) -> String {
        switch names.count {
        case 0: ""
        case 1: names[0]
        default: names.dropLast().joined(separator: ", ") + " and " + names[names.count - 1]
        }
    }
}

// MARK: - The reader

private struct Reader {
    let top: [String: Any]
    let context: MigrationContext
    var migration = Migration()

    /// The backup's people, by user ID: their short names.
    private var people: [UInt32: String] = [:]
    /// Group identifiers in the backup, and what each became.
    private var localGroupIDs: [String: UUID] = [:]
    private var subscribedGroups: Set<String> = []
    private var factoryGroupIDs: Set<String> = []
    /// Profile identifiers and names in the backup, and the profile each became.
    private var profileIDs: [String: UUID] = [:]
    /// The home folder of the one person a backup is of, when this Mac has no account with their name, and the home of
    /// the person importing: paths in the one become paths in the other, as on a new Mac with a new account.
    private var homeMove: (from: String, to: String)?

    init(top: [String: Any], context: MigrationContext) {
        self.top = top
        self.context = context
    }

    mutating func read() {
        readPeople()
        readProfiles()
        readGroups()
        readRules()
        readDisabledEntries()
        readSettings()
        migration.groups.sort { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        migration.blocklists.sort { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    // MARK: People

    private mutating func readPeople() {
        for case let person as [String: Any] in top["users"] as? [Any] ?? [] {
            guard let uid = Self.number(person["uid"]).flatMap(UInt32.init(exactly:)) else { continue }
            people[uid] = person["shortName"] as? String ?? ""
        }
        if people.count == 1, let name = people.first?.value, !name.isEmpty, !name.contains("/"), context.accountID(name) == nil,
           let home = context.home, home != "/Users/" + name {
            homeMove = ("/Users/" + name + "/", home + "/")
        }
    }

    /// A program's path in the person's home there, as a path in the home here.
    private func moved(_ identity: ProcessIdentity) -> ProcessIdentity {
        guard let homeMove, identity.path.hasPrefix(homeMove.from) else { return identity }
        var moved = identity
        moved.path = homeMove.to + identity.path.dropFirst(homeMove.from.count)
        return moved
    }

    /// The user ID a rule for one of the backup's people has here: the account with their name, else the person
    /// importing when the backup is one person's, else the same number.
    private func userID(_ backupID: UInt32) -> UInt32 {
        if let name = people[backupID], let here = context.accountID(name) { return here }
        if people.count <= 1, context.userID >= RuleOwner.firstPerson, backupID >= RuleOwner.firstPerson { return context.userID }
        return backupID
    }

    // MARK: Profiles

    private mutating func readProfiles() {
        var entries: [(id: String, value: [String: Any])] = []
        if let byID = top["profiles"] as? [String: Any] {
            for (id, value) in byID.sorted(by: { $0.key < $1.key }) {
                if let value = value as? [String: Any] { entries.append((id, value)) }
            }
        } else if let list = top["profiles"] as? [Any] {
            for (offset, value) in list.enumerated() {
                guard let value = value as? [String: Any] else { continue }
                let id = (value["uuid"] as? String) ?? (value["id"] as? String) ?? (value["identifier"] as? String) ?? "\(offset)"
                entries.append((id, value))
            }
        }
        for entry in entries {
            let name = ((entry.value["name"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !name.isEmpty else { continue }
            let id: UUID
            if let same = migration.profiles.first(where: { Migration.sameName($0.name, name) }) {
                id = same.id
            } else {
                let profile = Profile(name: name, created: context.now)
                migration.profiles.append(profile)
                id = profile.id
            }
            profileIDs[entry.id] = id
            profileIDs[name.lowercased()] = id
        }
    }

    // MARK: Groups, blocklists and subscriptions

    private mutating func readGroups() {
        guard let groups = top["groups"] as? [String: Any] else { return }
        var rulesByGroup: [String: [[String: Any]]] = [:]
        for case let rule as [String: Any] in top["rules"] as? [Any] ?? [] {
            if let group = rule["group"] as? String { rulesByGroup[group, default: []].append(rule) }
        }
        for (id, value) in groups.sorted(by: { $0.key < $1.key }) {
            guard let group = value as? [String: Any] else { continue }
            let isOn = Self.flag(group["isActive"]) ?? true
            switch group["type"] as? String {
            case "builtinMacOSServices":
                factoryGroupIDs.insert(id)
                migration.factoryGroups[FactoryGroups.macOSServicesID] = isOn
            case "builtinICloudServices":
                factoryGroupIDs.insert(id)
                migration.factoryGroups[FactoryGroups.iCloudServicesID] = isOn
            case "loadedFromURL":
                subscribedGroups.insert(id)
                readSubscription(group, isOn: isOn, rules: rulesByGroup[id] ?? [])
            default:
                let name = Self.text(group["name"]) ?? Self.text(group["factoryName"]) ?? "Imported Rules"
                let local = RuleGroup(name: name, kind: .local, isEnabled: isOn, notes: Self.text(group["notes"]) ?? "", created: context.now)
                migration.groups.append(local)
                localGroupIDs[id] = local.id
            }
        }
    }

    /// A group kept up to date from an address: a blocklist when what it holds is names and addresses to deny, else a
    /// rule group.
    private mutating func readSubscription(_ group: [String: Any], isOn: Bool, rules: [[String: Any]]) {
        let given = Self.text(group["loadFromURL"]) ?? Self.text(group["url"])
        let title = Self.text(group["factoryName"]) ?? Self.text(group["name"]) ?? given.flatMap { URL(string: $0)?.host } ?? "A subscription"
        guard let given, let url = URL(string: given), Subscription.isValid(url) else {
            migration.leftOut.append(Migration.LeftOut(part: .lists, what: title,
                                                       why: "GuardDog subscribes only to https addresses, and its address isn’t one."))
            return
        }
        let redirect = Self.text(group["redirectedToURL"]).flatMap(URL.init(string:))
        let interval = Self.interval(Self.number(group["updateInterval"]))
        let isBlocklist: Bool
        if !rules.isEmpty {
            isBlocklist = rules.allSatisfy { $0["remote-list"] != nil || ($0["remote"] as? String)?.lowercased() == "list" }
        } else if let was = Self.flag(group["wasBlocklistOnLastUpdate"]) {
            isBlocklist = was
        } else {
            isBlocklist = !["lsrules", "json"].contains(url.pathExtension.lowercased())
        }
        if isBlocklist {
            let addresses = [url, redirect].compactMap { $0 }.map(SubscriptionAddress.canonical)
            let entry = context.catalog.first { addresses.contains(SubscriptionAddress.canonical($0.url)) }
            let list = Blocklist(name: entry?.name ?? title, catalogID: entry?.id, format: entry?.format ?? .automatic, isEnabled: isOn,
                                 subscription: Subscription(url: entry?.url ?? url, interval: interval), created: context.now)
            if !migration.blocklists.contains(where: { Migration.sameList($0, list) }) { migration.blocklists.append(list) }
        } else {
            let subscribed = RuleGroup(name: title, kind: .remote, isEnabled: isOn, subscription: Subscription(url: url, interval: interval),
                                       ignoresAllowRules: Self.flag(group["disableNewAllowRules"]) ?? false, created: context.now)
            migration.groups.append(subscribed)
        }
    }

    /// The interval closest to the one there, in seconds.
    static func interval(_ seconds: Int?) -> UpdateInterval {
        guard let seconds, seconds > 0 else { return .daily }
        if seconds <= 5 * 3_600 { return .hourly }
        if seconds <= 3 * 86_400 { return .daily }
        return .weekly
    }

    // MARK: Rules

    private mutating func readRules() {
        var factory = 0
        var ended = 0
        var fromFiles: [String] = []
        for (offset, item) in (top["rules"] as? [Any] ?? []).enumerated() {
            guard let entry = item as? [String: Any] else {
                migration.leftOut.append(Migration.LeftOut(part: .rules, what: "Rule \(offset + 1)", why: "it isn’t a rule."))
                continue
            }
            let origin = (entry["origin"] as? String)?.lowercased()
            let action = (entry["action"] as? String ?? "").lowercased()
            if origin == "factory" {
                factory += 1
                continue
            }
            if action == "suggestion" || origin == "expiredtemporary" {
                ended += 1
                continue
            }
            let group = entry["group"] as? String
            // A subscription's rules and lists come again from its address.
            if let group, subscribedGroups.contains(group) { continue }
            if entry["remote-list"] != nil || (entry["remote"] as? String)?.lowercased() == "list" {
                fromFiles.append(Self.text(entry["name"]) ?? Self.describe(entry))
                continue
            }
            switch rules(entry, group: group) {
            case let .success(rules): migration.rules += rules
            case let .failure(skip): migration.leftOut.append(Migration.LeftOut(part: .rules, what: Self.describe(entry), why: skip.message))
            }
        }
        if factory > 0 {
            migration.leftOut.append(Migration.LeftOut(
                part: .rules, what: CommandLineTool.count(factory, "rule that came with the other firewall", "rules that came with the other firewall"),
                why: "GuardDog comes with its own rules for macOS, in its macOS Services and iCloud Services groups."))
        }
        if ended > 0 {
            migration.leftOut.append(Migration.LeftOut(
                part: .rules, what: CommandLineTool.count(ended, "temporary rule that had ended", "temporary rules that had ended"),
                why: "they no longer applied."))
        }
        for name in fromFiles {
            migration.leftOut.append(Migration.LeftOut(
                part: .lists, what: name,
                why: "its entries came from a file rather than an address GuardDog can keep up to date: import the file it came from instead."))
        }
    }

    private struct Skip: Error {
        let message: String
        init(_ message: String) { self.message = message }
    }

    private func rules(_ entry: [String: Any], group: String?) -> Result<[Rule], Skip> {
        let action: RuleAction
        switch (entry["action"] as? String ?? "").lowercased() {
        case "allow": action = .allow
        case "deny": action = .deny
        case "ask": action = .ask
        default: return .failure(Skip("its action isn’t allow, deny or ask."))
        }
        var process: ProcessMatch
        switch processMatch(entry) {
        case let .success(match): process = match
        case let .failure(skip): return .failure(skip)
        }
        if case var .program(program) = process {
            program.identity = located(moved(program.identity), checked: program.checksIdentity)
            program.via = program.via.map { located(moved($0), checked: program.checksViaIdentity) }
            process = .program(program)
        }
        let direction: DirectionMatch = switch (entry["direction"] as? String)?.lowercased() {
        case "incoming": .incoming
        case "both": .both
        default: .outgoing
        }
        var ports = PortSet.any
        if let value = entry["ports"] {
            let text = (value as? String) ?? (value as? NSNumber)?.stringValue ?? ""
            guard let parsed = PortSet(parsing: text) else { return .failure(Skip("its ports “\(text)” can’t be read.")) }
            ports = parsed
        }
        var transport: TransportProtocol?
        if let value = entry["protocol"] {
            let text = ((value as? String) ?? (value as? NSNumber)?.stringValue ?? "").lowercased()
            switch text {
            case "", "any": transport = nil
            case "tcp", "6": transport = .tcp
            case "udp", "17": transport = .udp
            case "icmp", "icmpv6", "1", "58": transport = .icmp
            default: return .failure(Skip("its protocol (\(text)) isn’t TCP, UDP or ICMP, the ones GuardDog’s rules have."))
            }
        }
        var remotes: [RemoteMatch] = []
        let hosts = Self.list(entry["remote-hosts"]).map(HostName.normalized).filter { !$0.isEmpty }
        let domains = Self.list(entry["remote-domains"]).map(HostName.normalized).filter { !$0.isEmpty }
        if !hosts.isEmpty { remotes.append(.hosts(hosts)) }
        if !domains.isEmpty { remotes.append(.domains(domains)) }
        var addresses: [String] = []
        for text in Self.list(entry["remote-addresses"]) {
            guard let address = SharedAddresses.entry(text) else { return .failure(Skip("“\(text)” isn’t an address, a range or a network.")) }
            addresses.append(address)
        }
        if !addresses.isEmpty { remotes.append(.addresses(addresses)) }
        if let remote = (entry["remote"] as? String)?.lowercased() {
            switch remote {
            case "any": remotes.append(.any)
            case "local-net": remotes.append(.localNetwork)
            case "multicast": remotes.append(.multicast)
            case "broadcast": remotes.append(.broadcast)
            case "bonjour": remotes.append(.bonjour)
            case "bpf": return .failure(Skip("GuardDog doesn’t see raw network packets, so it has no rules for them."))
            case "dns-servers": return .failure(Skip("GuardDog has no rules for whichever DNS servers the Mac is using."))
            default: return .failure(Skip("“\(remote)” isn’t a kind of server GuardDog’s rules have."))
            }
        }
        if remotes.isEmpty { remotes = [.any] }
        var profiles: [UUID?] = [nil]
        switch profilesOf(entry) {
        case let .success(found): if !found.isEmpty { profiles = found }
        case let .failure(skip): return .failure(skip)
        }
        let owner: RuleOwner
        if (entry["owner"] as? String)?.lowercased() == "system" {
            owner = .system
        } else if let uid = Self.number(entry["uid"]).flatMap(UInt32.init(exactly:)) {
            owner = RuleOwner(userID: userID(uid))
        } else {
            owner = .anyone
        }
        let created = Self.date(entry["creationDate"]) ?? context.now
        let modified = Self.date(entry["modificationDate"]) ?? created
        let enabled = !(Self.flag(entry["disabled"]) ?? false)
        let review = Self.flag(entry["approved"]) == false
        let notes = (Self.text(entry["notes"]) ?? "")
        let priority: RulePriority = (entry["priority"] as? String)?.lowercased() == "high" ? .high : .normal
        let groupID = group.flatMap { localGroupIDs[$0] }
        return .success(profiles.flatMap { profile in
            remotes.map { remote in
                Rule(process: process, direction: direction, remote: remote, ports: ports, transport: transport, action: action, priority: priority,
                     isEnabled: enabled, needsReview: review, notes: notes, origin: .imported, created: created, modified: modified,
                     profileID: profile, groupID: groupID, owner: owner)
            }
        })
    }

    /// The process a rule is about, and the one it connects through.
    private func processMatch(_ entry: [String: Any]) -> Result<ProcessMatch, Skip> {
        let process: SharedProcessName
        switch SharedProcessName.parse(entry["process"] as? String ?? "any", home: context.home) {
        case let .success(name): process = name
        case let .failure(error): return .failure(Skip(error.message + "."))
        }
        var via: SharedProcessName?
        if let text = entry["via"] as? String, !text.trimmingCharacters(in: .whitespaces).isEmpty {
            switch SharedProcessName.parse(text, home: context.home) {
            case let .success(name): via = name
            case let .failure(error): return .failure(Skip("the process it connects through: " + error.message + "."))
            }
        }
        let anySigned = Self.flag(entry["requiresTrustedSignatureForAnyProcess"]) ?? false
        return SharedProcessName.match(process: process, via: via, anySigned: anySigned).mapError { Skip($0.message + ".") }
    }

    /// A program known by its signature, with where it is when it's an app on this Mac signed the same way.
    private func located(_ identity: ProcessIdentity, checked: Bool) -> ProcessIdentity {
        guard checked, identity.path.isEmpty, let app = context.apps.first(where: { $0.key == identity.key }) else { return identity }
        var located = identity
        located.path = app.path
        located.bundleID = app.bundleID
        located.signer = app.signer
        return located.key == identity.key ? located : identity
    }

    /// The profiles a rule is in, when it says: none (every profile), or the ones the backup describes. A rule in a
    /// profile the backup doesn't describe is left out, as it would apply everywhere here.
    private func profilesOf(_ entry: [String: Any]) -> Result<[UUID?], Skip> {
        var named: [String] = []
        for (key, value) in entry where key.lowercased().contains("profile") {
            if let text = value as? String { named.append(text) }
            if let texts = value as? [Any] { named += texts.compactMap { $0 as? String } }
        }
        named = named.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        var found: [UUID?] = []
        for name in named {
            guard let id = profileIDs[name] ?? profileIDs[name.lowercased()] else {
                return .failure(Skip("it’s in a profile (“\(name)”) the backup doesn’t describe."))
            }
            if !found.contains(id) { found.append(id) }
        }
        return .success(found)
    }

    // MARK: Blocklist entries turned off

    private mutating func readDisabledEntries() {
        for text in Self.list(top["disabledDomainsInLists"]) + Self.list(top["disabledHostNamesInLists"]) {
            let name = HostName.normalized(text)
            if BlocklistParser.isName(name) { migration.disabledEntries.insert(name) }
        }
        for text in Self.list(top["disabledIPAddressRangesInLists"]) {
            if let entry = SharedAddresses.entry(text) { migration.disabledEntries.insert(entry) }
        }
    }

    // MARK: Settings

    private mutating func readSettings() {
        let global = top["globalDefaults"] as? [String: Any] ?? [:]
        if let silent = Self.number(global["activeSilentMode"]) {
            switch silent {
            case 0: migration.settings.append(.mode(.ask))
            case 1: migration.settings.append(.mode(.allowSilently))
            case 2: migration.settings.append(.mode(.denySilently))
            default: break
            }
        }
        if Self.flag(global["networkFilterEnabled"]) == false {
            migration.leftOut.append(Migration.LeftOut(part: .settings, what: "The network filter, which was off",
                                                       why: "GuardDog’s rules go on applying; turn them off in GuardDog if you want."))
        }
        if let servers = global["rawDNSEncryptionConfigurations"] as? [Any],
           servers.contains(where: { Self.flag(($0 as? [String: Any])?["isEnabled"]) ?? true }) {
            migration.leftOut.append(Migration.LeftOut(part: .settings, what: "Encrypted DNS",
                                                       why: "the backup names its servers only by codes GuardDog can’t read: choose servers in GuardDog’s DNS settings."))
        }
        if Self.flag(global["markNewBlocklistEntriesAsUnapproved"]) == true {
            migration.leftOut.append(Migration.LeftOut(part: .lists, what: "New blocklist entries to review",
                                                       why: "GuardDog applies every entry of a list as soon as it’s downloaded."))
        }
        let networks = (top["networkTriggers"] as? [Any])?.count ?? 0
        if networks > 0 {
            migration.leftOut.append(Migration.LeftOut(
                part: .settings, what: CommandLineTool.count(networks, "network that switched profiles", "networks that switched profiles"),
                why: "GuardDog knows networks by their router, so it learns them again as the Mac joins them."))
        }
        guard let defaults = personDefaults() else { return }
        if let on = Self.flag(defaults["markNewRulesAsUnapproved"]) { migration.settings.append(.marksNewRulesForReview(on)) }
        if let on = Self.flag(defaults["allowRuleAndProfileEditing"]) { migration.settings.append(.locksRules(!on)) }
        if let on = Self.flag(defaults["allowGlobalEditing"]) { migration.settings.append(.locksGlobalRules(!on)) }
        if let on = Self.flag(defaults["allowProfileSwitching"]) { migration.settings.append(.locksSwitching(!on)) }
        if let on = Self.flag(defaults["allowSettingsEditing"]) { migration.settings.append(.locksSettings(!on)) }
        if let on = Self.flag(defaults["allowGUIScripting"]) { migration.settings.append(.allowsGUIScripting(on)) }
        switch Self.flag(defaults["confirmAutomatically"]) {
        case false?: migration.settings.append(.autoAnswerOff)
        case true?:
            migration.leftOut.append(Migration.LeftOut(part: .settings, what: "Answering alerts by themselves",
                                                       why: "the backup doesn’t say plainly how they were answered: set it in GuardDog’s Alerts settings."))
        case nil: break
        }
        if let on = Self.flag(defaults["useActiveProfileWhenCreatingRulesInAlert"]) { migration.settings.append(.alertPreselectsActiveProfile(on)) }
        if let on = Self.flag(defaults["confirmWithReturnKey"]) { migration.settings.append(.confirmsWithReturnAndEscape(on)) }
        if let on = Self.flag(defaults["menuBarExtraIsShown"]) { migration.settings.append(.showsMenuBarIcon(on)) }
        if let on = Self.flag(defaults["monitorAndAgentShowLocalnetTraffic"]) { migration.settings.append(.showsLocalNetwork(on)) }
    }

    /// The settings of the person importing: theirs by name, or the one person's the backup has.
    private mutating func personDefaults() -> [String: Any]? {
        let everyone = (top["users"] as? [Any] ?? []).compactMap { $0 as? [String: Any] }
        if let name = context.userName, let person = everyone.first(where: { ($0["shortName"] as? String) == name }) {
            return person["defaults"] as? [String: Any]
        }
        if everyone.count == 1 { return everyone[0]["defaults"] as? [String: Any] }
        if everyone.count > 1 {
            migration.leftOut.append(Migration.LeftOut(
                part: .settings, what: "Each person’s own settings",
                why: "the backup has \(everyone.count) people’s, and none of them has your account’s name."))
        }
        return nil
    }

    // MARK: Reading values

    /// What a left-out rule was about: "Allow Safari to connect to example.com".
    static func describe(_ entry: [String: Any]) -> String {
        let action: String = switch (entry["action"] as? String ?? "").lowercased() {
        case "allow": "Allow"
        case "deny": "Deny"
        case "ask": "Ask"
        default: "Rule for"
        }
        let process = SharedProcessName.shortName(entry["process"] as? String ?? "any")
        let via = (entry["via"] as? String).map { " via " + SharedProcessName.shortName($0) } ?? ""
        let remote = remotePhrase(entry)
        if (entry["direction"] as? String)?.lowercased() == "incoming" { return "\(action) \(remote) to connect to \(process)\(via)" }
        return "\(action) \(process)\(via) to connect to \(remote)"
    }

    private static func remotePhrase(_ entry: [String: Any]) -> String {
        if entry["remote-list"] != nil { return "a blocklist’s servers" }
        for key in ["remote-hosts", "remote-domains", "remote-addresses"] {
            let entries = list(entry[key])
            if let first = entries.first { return entries.count == 1 ? first : "\(first) and \(entries.count - 1) more" }
        }
        switch (entry["remote"] as? String)?.lowercased() {
        case "local-net": return "the local network"
        case "multicast": return "multicast addresses"
        case "broadcast": return "broadcast addresses"
        case "bonjour": return "Bonjour"
        case "bpf": return "raw network packets"
        case "dns-servers": return "the DNS servers"
        case "list": return "a blocklist’s servers"
        case let other?: return other == "any" ? "any server" : other
        case nil: return "any server"
        }
    }

    /// A list given as an array of strings, or as one string with commas or new lines between entries.
    static func list(_ value: Any?) -> [String] {
        if let items = value as? [Any] {
            return items.compactMap { $0 as? String }.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        }
        if let text = value as? String {
            return text.split(whereSeparator: { $0 == "," || $0.isNewline }).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        }
        return []
    }

    static func text(_ value: Any?) -> String? {
        guard let text = (value as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else { return nil }
        return text
    }

    static func number(_ value: Any?) -> Int? {
        if let number = value as? NSNumber { return Int(exactly: number.doubleValue) }
        if let text = value as? String { return Int(text) }
        return nil
    }

    static func flag(_ value: Any?) -> Bool? {
        if let number = value as? NSNumber { return number.doubleValue != 0 }
        switch (value as? String)?.lowercased() {
        case "1", "true", "yes": return true
        case "0", "false", "no": return false
        default: return nil
        }
    }

    static func date(_ value: Any?) -> Date? {
        guard let text = value as? String else { return nil }
        let formatter = ISO8601DateFormatter()
        if let date = formatter.date(from: text) { return date }
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter.date(from: text)
    }
}
