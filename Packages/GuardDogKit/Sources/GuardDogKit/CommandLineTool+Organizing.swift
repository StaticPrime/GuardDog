import Foundation

// What `guarddog`'s commands for blocklists, the app groups and alerts share.

extension CommandLineTool {
    /// "30s", "10m", "1h", "24h": how long, the way the commands take it.
    static func durationWord(_ seconds: TimeInterval) -> String {
        let whole = Int(seconds)
        if whole % 3_600 == 0 { return "\(whole / 3_600)h" }
        if whole % 60 == 0 { return "\(whole / 60)m" }
        return "\(whole)s"
    }

    // MARK: Blocklists and subscribed groups

    /// The one named so: exactly, else apart from capitals and accents when that leaves one.
    static func named<Item>(_ name: String, in items: [Item], what: String, name itemName: (Item) -> String) throws -> Item {
        if let exact = items.first(where: { itemName($0) == name }) { return exact }
        let close = items.filter { itemName($0).compare(name, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame }
        if close.count == 1 { return close[0] }
        if close.count > 1 { throw CommandLineError(.failure, "More than one \(what) is named “\(name)”. Give its name exactly.") }
        guard !items.isEmpty else { throw CommandLineError(.failure, "There’s no \(what) named “\(name)”: there are none.") }
        throw CommandLineError(.failure, "There’s no \(what) named “\(name)”. They’re named \(list(items.map { "“\(itemName($0))”" })).")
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
        // (A list kept on this Mac, from a file, isn't downloaded.)
        let lists = library.blocklists.compactMap { list in
            list.subscription.map { SubscriptionItem(id: list.id, name: list.name, isEnabled: list.isEnabled, subscription: $0, entryCount: list.entryCount) }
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
}
