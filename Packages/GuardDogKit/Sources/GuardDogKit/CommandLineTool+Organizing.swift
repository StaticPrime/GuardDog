import Foundation

// `guarddog settings`, `groups`, `blocklists`, `alerts` and `answer`: what they're asked, and what they say.

extension CommandLineTool {
    // MARK: Reading the arguments

    static func settingsAction(_ rest: [String]) throws -> GuardDogCommand.SettingsAction {
        switch rest.first ?? "list" {
        case "list":
            try noMore(rest.dropFirst(), after: "settings list")
            return .list
        case "get":
            let keys = Array(rest.dropFirst())
            guard !keys.isEmpty else { throw misuse("Name the setting: guarddog settings get <key>. Run “guarddog settings” to see them.") }
            return .get(keys)
        case "set":
            guard rest.count >= 3 else { throw misuse("Give the setting and its value: guarddog settings set <key> <value>.") }
            // A value with spaces can be given in quotes or not.
            return .set(rest[1], rest.dropFirst(2).joined(separator: " "))
        case "reset":
            let keys = Array(rest.dropFirst())
            guard !keys.isEmpty else { throw misuse("Name the setting to put back: guarddog settings reset <key>.") }
            return .reset(keys)
        case let other:
            throw misuse("Settings are listed, read, set or reset (settings, settings get, settings set, settings reset), not “\(other)”.")
        }
    }

    static func libraryCommand(_ command: String, _ rest: [String]) throws -> GuardDogCommand {
        let wrap: (GuardDogCommand.LibraryAction) -> GuardDogCommand = command == "groups" ? { .groups($0) } : { .blocklists($0) }
        let what = command == "groups" ? "rule group" : "blocklist"
        switch rest.first ?? "list" {
        case "list":
            try noMore(rest.dropFirst(), after: "\(command) list")
            return wrap(.list)
        case "enable", "disable":
            // A name with spaces can be given in quotes or not.
            let name = rest.dropFirst().joined(separator: " ").trimmingCharacters(in: .whitespaces)
            guard !name.isEmpty else { throw misuse("Name the \(what): guarddog \(command) \(rest[0]) <name>.") }
            return wrap(.setEnabled(name, rest[0] == "enable"))
        case "update" where command == "blocklists":
            return wrap(.update(Array(rest.dropFirst())))
        case let other:
            let verbs = command == "groups" ? "listed, enabled or disabled" : "listed, enabled, disabled or updated"
            throw misuse("\(what.prefix(1).uppercased() + what.dropFirst())s are \(verbs), not “\(other)”.")
        }
    }

    static func alertChoice(_ rest: [String]) throws -> GuardDogCommand.AlertChoice {
        guard rest.count >= 2 else { throw misuse("Give the alert’s number and the answer: guarddog answer <number> allow|deny.") }
        guard let number = Int(rest[0]), number >= 1 else {
            throw misuse("An alert is answered by its number, as “guarddog alerts” lists it, not “\(rest[0])”.")
        }
        let action: RuleAction
        switch rest[1].lowercased() {
        case "allow": action = .allow
        case "deny": action = .deny
        default: throw misuse("An alert is answered allow or deny, not “\(rest[1])”.")
        }
        var choice = GuardDogCommand.AlertChoice(number: number, action: action)
        var index = 2
        func setLifetime(_ lifetime: AlertLifetime, _ flag: String) throws {
            guard choice.lifetime == nil else { throw misuse("Say how long the answer lasts once (\(flag) and another).") }
            choice.lifetime = lifetime
        }
        func setScope(_ scope: GuardDogCommand.AlertChoice.Scope) throws {
            guard choice.scope == nil else { throw misuse("Say what the answer covers once: --any, --domain or --host.") }
            choice.scope = scope
        }
        while index < rest.count {
            let flag = rest[index]
            switch flag {
            case "--once": try setLifetime(.once, flag)
            case "--forever": try setLifetime(.forever, flag)
            case "--until-quit": try setLifetime(.untilQuit, flag)
            case "--until-logout": try setLifetime(.untilLogout, flag)
            case "--until-restart": try setLifetime(.untilRestart, flag)
            case "--for":
                guard index + 1 < rest.count else { throw misuse("Say for how long: --for \(answerDurations).") }
                let text = rest[index + 1]
                guard let seconds = parseDuration(text), let lifetime = AlertLifetime.allCases.first(where: { $0.duration == seconds }) else {
                    throw misuse("An answer lasts --for \(answerDurations), not “\(text)”.")
                }
                try setLifetime(lifetime, flag)
                index += 1
            case "--any": try setScope(.any)
            case "--domain": try setScope(.domain)
            case "--host": try setScope(.host)
            case "--port": choice.onlyPort = true
            default:
                throw misuse("“answer” doesn’t take “\(flag)”.")
            }
            index += 1
        }
        return choice
    }

    /// The times an answer can last, as `--for` takes them: "1m|5m|1h|24h".
    public static var answerDurations: String {
        AlertLifetime.allCases.compactMap(\.duration).map(durationWord).joined(separator: "|")
    }

    /// "30s", "10m", "1h", "24h": how long, the way `--for` and `--last` take it.
    static func durationWord(_ seconds: TimeInterval) -> String {
        let whole = Int(seconds)
        if whole % 3_600 == 0 { return "\(whole / 3_600)h" }
        if whole % 60 == 0 { return "\(whole / 60)m" }
        return "\(whole)s"
    }

    /// Reads "30s", "10m", "1h", "1d" (or a number of seconds) as seconds. Nil for anything else, or for none.
    public static func parseDuration(_ text: String) -> TimeInterval? {
        let text = text.trimmingCharacters(in: .whitespaces).lowercased()
        let units: [Character: TimeInterval] = ["s": 1, "m": 60, "h": 3_600, "d": 86_400]
        let unit = text.last.flatMap { units[$0] }
        let digits = unit == nil ? text : String(text.dropLast())
        guard !digits.isEmpty, digits.allSatisfy(\.isASCII), let value = Int(digits), value > 0 else { return nil }
        return TimeInterval(value) * (unit ?? 1)
    }

    // MARK: Settings

    /// What `settings` and `settings get` print: a line for each, "key = value".
    public static func settingsText(_ entries: [SettingsKeys.Entry]) -> String {
        entries.map(\.line).joined(separator: "\n")
    }

    /// The settings `settings set` sends: one changed, and the mode marked chosen when it's the mode, as `mode` does.
    public static func settings(_ settings: FilterSettings, setting key: String, to value: String) throws -> FilterSettings {
        markingMode(try SettingsKeys.setting(key, to: value, in: settings), from: settings)
    }

    /// The settings `settings reset` sends: these back as they start.
    public static func settings(_ settings: FilterSettings, resetting keys: [String]) throws -> FilterSettings {
        var changed = settings
        for key in keys { changed = try SettingsKeys.resetting(key, in: changed) }
        return changed
    }

    private static func markingMode(_ changed: FilterSettings, from settings: FilterSettings) -> FilterSettings {
        guard changed.mode != settings.mode else { return changed }
        var changed = changed
        changed.hasChosenMode = true
        return changed
    }

    // MARK: Groups and blocklists

    /// The one named so: exactly, else apart from capitals and accents when that leaves one.
    static func named<Item>(_ name: String, in items: [Item], what: String, name itemName: (Item) -> String) throws -> Item {
        if let exact = items.first(where: { itemName($0) == name }) { return exact }
        let close = items.filter { itemName($0).compare(name, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame }
        if close.count == 1 { return close[0] }
        if close.count > 1 { throw CommandLineError(.failure, "More than one \(what) is named “\(name)”. Give its name exactly.") }
        guard !items.isEmpty else { throw CommandLineError(.failure, "There’s no \(what) named “\(name)”: there are none.") }
        throw CommandLineError(.failure, "There’s no \(what) named “\(name)”. They’re named \(list(items.map { "“\(itemName($0))”" })).")
    }

    public static func group(named name: String, in library: RuleLibrary) throws -> RuleGroup {
        try named(name, in: library.groups, what: "rule group") { $0.name }
    }

    public static func blocklist(named name: String, in library: RuleLibrary) throws -> Blocklist {
        try named(name, in: library.blocklists, what: "blocklist") { $0.name }
    }

    /// What `groups` prints: each group, on or off, with how many rules it has and where it comes from.
    public static func groupsText(_ library: RuleLibrary, rules: [Rule], timeZone: TimeZone = .current) -> String {
        guard !library.groups.isEmpty else { return "There are no rule groups." }
        return columns(library.groups.map { group in
            var notes: [String] = []
            switch group.kind {
            case .factory: notes.append("comes with GuardDog")
            case .remote:
                if let subscription = group.subscription {
                    notes.append("subscribed, \(subscription.interval.title.lowercased()): \(subscription.url.absoluteString)")
                    notes.append(subscriptionText(subscription, timeZone: timeZone))
                }
            case .local:
                break
            }
            if !group.notes.isEmpty, group.kind == .local { notes.append(group.notes.replacingOccurrences(of: "\n", with: " ")) }
            return [group.isEnabled ? "on" : "off", group.name, count(rules.count { $0.groupID == group.id }, "rule"), notes.joined(separator: "; ")]
        })
    }

    /// What `blocklists` prints: each list, on or off, with its entries, when it was downloaded, and its address.
    public static func blocklistsText(_ library: RuleLibrary, timeZone: TimeZone = .current) -> String {
        guard !library.blocklists.isEmpty else { return "There are no blocklists." }
        return columns(library.blocklists.map { list in
            [list.isEnabled ? "on" : "off", list.name, count(list.entryCount, "entry", "entries"),
             "\(list.subscription.interval.title.lowercased()), \(subscriptionText(list.subscription, timeZone: timeZone))",
             list.subscription.url.absoluteString]
        })
    }

    /// "updated 2026-12-09 10:00", "failed 2026-12-09 10:00: The server answered 404 (not found).", "not downloaded yet".
    static func subscriptionText(_ subscription: Subscription, timeZone: TimeZone) -> String {
        if let error = subscription.lastError {
            return "failed" + (subscription.lastChecked.map { " " + timestamp($0, seconds: false, timeZone: timeZone) } ?? "") + ": " + error
        }
        guard let updated = subscription.lastUpdated else { return "not downloaded yet" }
        return "updated " + timestamp(updated, seconds: false, timeZone: timeZone)
    }

    /// A blocklist or a subscribed rule group, for `blocklists update`.
    public struct SubscriptionItem: Equatable, Sendable {
        public var id: UUID
        public var name: String
        public var isEnabled: Bool
        public var subscription: Subscription
        public var entryCount: Int
        /// A rule group's rules; nil for a blocklist.
        public var ruleCount: Int?
    }

    /// What `blocklists update` downloads: the blocklists and subscribed rule groups named (blocklists first), or every
    /// one when none is.
    public static func subscriptions(named names: [String], in library: RuleLibrary, rules: [Rule]) throws -> [SubscriptionItem] {
        let lists = library.blocklists.map {
            SubscriptionItem(id: $0.id, name: $0.name, isEnabled: $0.isEnabled, subscription: $0.subscription, entryCount: $0.entryCount)
        }
        let groups = library.groups.filter(\.isRemote).compactMap { group in
            group.subscription.map { subscription in
                SubscriptionItem(id: group.id, name: group.name, isEnabled: group.isEnabled, subscription: subscription,
                                 entryCount: group.entryCount, ruleCount: rules.count { $0.groupID == group.id })
            }
        }
        let all = lists + groups
        guard !names.isEmpty else { return all }
        // A name with spaces may come in pieces: the whole line names one list, or each word names one.
        let wanted = all.contains { $0.name.compare(names.joined(separator: " "), options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame }
            ? [names.joined(separator: " ")] : names
        var found: [SubscriptionItem] = []
        for name in wanted {
            let item = try named(name, in: all, what: "blocklist or subscribed rule group") { $0.name }
            if !found.contains(item) { found.append(item) }
        }
        return found
    }

    /// How an update went, once the filter has tried since `since`: nil while it hasn't.
    public static func updateResult(_ item: SubscriptionItem, since: Date) -> String? {
        guard let checked = item.subscription.lastChecked, checked >= since else { return nil }
        if let error = item.subscription.lastError { return "\(item.name) couldn’t be updated: \(error)" }
        var what = count(item.entryCount, "entry", "entries")
        if let rules = item.ruleCount { what = count(rules, "rule") + (item.entryCount > 0 ? " and " + what : "") }
        return "Updated \(item.name): \(what)."
    }

    // MARK: The groups for the apps on the Mac

    /// One group `rules update-app-groups` brings up to date: its name, and what's added to it.
    public struct AppGroupUpdate: Equatable, Sendable {
        public let kind: InstalledApps.Kind
        /// The group's name in the library (it may have been renamed), or the name it's made with.
        public let name: String
        public let changes: RuleChanges

        /// Whether the group is made now.
        public var makesGroup: Bool { changes.groups.contains { $0.id == kind.groupID } }
    }

    /// The kinds `rules update-app-groups` brings up to date: those named, or with none named, each one whose group
    /// the library has. (A kind named whose group is missing has it made, once there's an app for it.)
    public static func appGroupKinds(named: [InstalledApps.Kind], library: RuleLibrary) -> [InstalledApps.Kind] {
        named.isEmpty ? InstalledApps.Kind.allCases.filter { library.group($0.groupID) != nil } : named
    }

    /// What's added to each group: a rule for each app of its kind that has none in it yet.
    public static func appGroupUpdates(_ kinds: [InstalledApps.Kind], apps: [ProcessIdentity], existing: [Rule],
                                       library: RuleLibrary, now: Date = Date()) -> [AppGroupUpdate] {
        kinds.map { kind in
            AppGroupUpdate(kind: kind, name: library.group(kind.groupID)?.name ?? kind.groupName,
                           changes: InstalledApps.changes(kind, apps: apps, existing: existing, library: library, now: now))
        }
    }

    /// Every group's changes as one, so the filter is asked once (and an administrator at most once).
    public static func combined(_ updates: [AppGroupUpdate]) -> RuleChanges {
        RuleChanges(groups: updates.flatMap(\.changes.groups), add: updates.flatMap(\.changes.add))
    }

    /// What `rules update-app-groups` prints: "Added 3 rules to “Apple Apps”." for each group, or "Nothing to add to
    /// “Third Party Apps”."
    public static func appGroupsText(_ updates: [AppGroupUpdate]) -> String {
        updates.map { update in
            guard !update.changes.add.isEmpty else { return "Nothing to add to “\(update.name)”." }
            return "Added \(count(update.changes.add.count, "rule")) to “\(update.name)”" + (update.makesGroup ? ", a new group." : ".")
        }.joined(separator: "\n")
    }

    /// Why `rules update-app-groups` with no kind named does nothing: neither group is there.
    public static let noAppGroups = "There’s no “\(InstalledApps.Kind.apple.groupName)” or “\(InstalledApps.Kind.thirdParty.groupName)” "
        + "group to bring up to date. To make one, name it: guarddog rules update-app-groups --apple-apps (or --third-party-apps)."

    // MARK: Alerts

    /// The alerts in the order `alerts` numbers them: oldest first.
    public static func numbered(_ alerts: [PendingAlert]) -> [PendingAlert] {
        alerts.sorted { ($0.firstSeen, $0.id.uuidString) < ($1.firstSeen, $1.id.uuidString) }
    }

    /// What `alerts` prints: each alert numbered, with when it came, the app, where it goes and what to know about it.
    public static func alertsText(_ alerts: [PendingAlert], timeZone: TimeZone = .current) -> String {
        guard !alerts.isEmpty else { return "No connections are waiting for an answer." }
        return numbered(alerts).enumerated().map { index, alert in alertLine(alert, number: index + 1, timeZone: timeZone) }
            .joined(separator: "\n")
    }

    /// "1  2026-12-09 14:05:09  Safari  →  www.example.com:443  TCP  (3 connections; Unsigned)".
    public static func alertLine(_ alert: PendingAlert, number: Int, timeZone: TimeZone = .current) -> String {
        let facts = alert.facts
        var notes: [String] = []
        if let via = facts.via { notes.append("via \(appName(via))") }
        if alert.connectionCount > 1 { notes.append(count(alert.connectionCount, "connection")) }
        notes += alert.warnings.map(\.title)
        let fields = [String(number), timestamp(alert.firstSeen, timeZone: timeZone), appName(facts.app), facts.direction == .outgoing ? "→" : "←",
                      remoteText(name: facts.remoteHostname, endpoint: facts.remote, transport: facts.transport), facts.transport.title]
        return fields.joined(separator: "  ") + (notes.isEmpty ? "" : "  (\(notes.joined(separator: "; ")))")
    }

    /// The alerts `alerts` listed last, kept so `answer` answers the one the person saw under its number even when
    /// others came or went since.
    public struct AlertListing: Codable, Equatable, Sendable {
        public var listed: Date
        public var ids: [UUID]

        public init(listed: Date, ids: [UUID]) {
            self.listed = listed
            self.ids = ids
        }

        /// How long a listing is gone by: after that, the alerts are numbered as they are.
        public static let lasts: TimeInterval = 3_600

        public func isFresh(at now: Date) -> Bool { now.timeIntervalSince(listed) < Self.lasts && now >= listed }
    }

    /// The alert a number names: in the list `alerts` printed last, when there's one, else as they're numbered now.
    public static func alert(number: Int, listing: AlertListing?, current: [PendingAlert]) throws -> PendingAlert {
        if let listing, !listing.ids.isEmpty {
            guard number <= listing.ids.count else {
                throw CommandLineError(.misuse, "There’s no alert \(number): “guarddog alerts” listed \(count(listing.ids.count, "alert")).")
            }
            guard let alert = current.first(where: { $0.id == listing.ids[number - 1] }) else {
                throw CommandLineError(.failure, "Alert \(number) has been answered, or has gone. Run “guarddog alerts” again.")
            }
            return alert
        }
        let ordered = numbered(current)
        guard !ordered.isEmpty else { throw CommandLineError(.failure, "No connections are waiting for an answer.") }
        guard number <= ordered.count else {
            throw CommandLineError(.misuse, "There’s no alert \(number): \(ordered.count == 1 ? "there’s 1" : "there are \(ordered.count)").")
        }
        return ordered[number - 1]
    }

    /// The answer `answer` sends: what isn't given is chosen as Settings ▸ Alerts has an alert start.
    public static func answer(_ choice: GuardDogCommand.AlertChoice, to alert: PendingAlert, settings: FilterSettings) throws -> AlertAnswer {
        let remote: AlertRemoteScope
        switch choice.scope {
        case nil:
            remote = alert.defaultRemote(settings.defaultRemote)
        case .any:
            remote = .any
        case .domain:
            guard let domain = alert.remoteChoices.first(where: { if case .domain = $0 { true } else { false } }) else {
                throw CommandLineError(.failure, "There’s no domain to choose for \(alert.facts.remoteName): use --host or --any.")
            }
            remote = domain
        case .host:
            remote = alert.remoteChoices.last ?? .any
        }
        return AlertAnswer(alertID: alert.id, action: choice.action, remote: remote, onlyPort: choice.onlyPort ?? settings.alertPreselectsPort,
                           lifetime: choice.lifetime ?? settings.defaultLifetime,
                           profileID: settings.alertPreselectsActiveProfile ? settings.activeProfileID : nil)
    }

    /// What `answer` prints: "Allowed Safari to connect to example.com (the domain), forever."
    public static func answerText(_ answer: AlertAnswer, alert: PendingAlert, library: RuleLibrary) -> String {
        let facts = alert.facts
        let app = appName(facts.app)
        let incoming = facts.direction == .incoming
        var whom: String
        switch answer.remote {
        case .any: whom = incoming ? "from anywhere" : "anywhere"
        case let .domain(domain): whom = (incoming ? "from " : "") + "\(domain) (the domain)"
        case let .host(host): whom = (incoming ? "from " : "") + host
        case let .address(address): whom = (incoming ? "from " : "") + address
        }
        if answer.onlyPort, let port = facts.remote?.port, port != 0 { whom += " on \(facts.transport.title) port \(port)" }
        let verb = answer.action == .allow ? "Allowed" : "Denied"
        let what = incoming ? "\(verb) connections to \(app) \(whom)" : "\(verb) \(app) to connect to \(whom)"
        var text = "\(what), \(lifetimeText(answer.lifetime, appName: app))"
        if let profile = library.profile(answer.profileID) { text += ", in \(profile.name)" }
        return text + "."
    }

    /// "this once", "for 5 minutes", "until Safari quits", "forever".
    public static func lifetimeText(_ lifetime: AlertLifetime, appName: String) -> String {
        switch lifetime {
        case .once: return "this once"
        case .untilQuit: return "until \(appName) quits"
        case .untilLogout: return "until logout"
        case .untilRestart: return "until restart"
        case .forever: return "forever"
        default: return lifetime.duration.map { "for " + duration($0) } ?? lifetime.rawValue
        }
    }

    // MARK: Pieces

    /// Rows in columns: each column as wide as its widest field, the last left as it is.
    static func columns(_ rows: [[String]]) -> String {
        let width = rows.map(\.count).max() ?? 0
        var widths = [Int](repeating: 0, count: width)
        for row in rows {
            for (index, field) in row.enumerated() where index < width - 1 { widths[index] = max(widths[index], field.count) }
        }
        return rows.map { row in
            row.enumerated().map { index, field in
                index < row.count - 1 ? field + String(repeating: " ", count: widths[index] - field.count) : field
            }.joined(separator: "  ").trimmingCharacters(in: .whitespaces)
        }.joined(separator: "\n")
    }
}
