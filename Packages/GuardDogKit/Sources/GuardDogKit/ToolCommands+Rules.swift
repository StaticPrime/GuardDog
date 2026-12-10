import Foundation

// Rules from the command line: listing, showing, adding, changing, checking, approving, deleting and cleaning them up,
// importing and exporting them; and the connections waiting for an answer (`alerts`). They say things in the words of
// the app's Rules section, its inspector, its rule editor, Clean Up and its alert window. The commands are spread over
// the ToolCommands+Rules…swift files; this one has the lists, a rule shown in full, and what the others share.

extension ToolCatalog {
    static var rulesCommands: [any ToolCommand.Type] {
        [ToolCommands.AlertsList.self, ToolCommands.AlertsAnswer.self, ToolCommands.AlertsFollow.self,
         ToolCommands.RulesList.self, ToolCommands.RulesReview.self, ToolCommands.RulesShow.self, ToolCommands.RulesCheck.self,
         ToolCommands.RulesAdd.self, ToolCommands.RulesEdit.self, ToolCommands.RulesEnable.self, ToolCommands.RulesDisable.self,
         ToolCommands.RulesApprove.self, ToolCommands.RulesDelete.self, ToolCommands.RulesCleanUp.self, ToolCommands.RulesEnded.self,
         ToolCommands.RulesRestore.self, ToolCommands.RulesForget.self, ToolCommands.RulesExport.self, ToolCommands.RulesImport.self,
         ToolCommands.RulesUpdateAppGroups.self]
    }

    static var rulesGroups: [CommandGroup] {
        [CommandGroup("rules", topic: .rules, summary: "The rules: list them, look at one, add, change, check and tidy them up",
                      discussion: "A rule says what to do with the connections it matches: which app, which way, to where, on which "
                          + "ports and with which protocol. When several rules match a connection, the most specific one decides, and "
                          + "a high-priority rule decides before every normal one. Rules are named by the ID “guarddog rules” lists "
                          + "(its first few characters are enough), or by their name. “guarddog rules” alone lists every rule.",
                      defaultCommand: "list"),
         CommandGroup("alerts", topic: .alerts, summary: "The connections waiting for an answer, and answering them",
                      discussion: "In Ask, a connection no rule covers waits while GuardDog asks about it. “guarddog alerts” lists the "
                          + "connections waiting, numbered, and “guarddog alerts answer” answers one as its alert window would, making "
                          + "the rule it says.",
                      defaultCommand: "list")]
    }
}

/// What the rules and alerts commands share: finding rules, and the words for them.
enum RulesSupport {
    /// Rules made or changed this lately are Recent Changes.
    static let recentSpan: TimeInterval = 7 * 86_400

    // MARK: Finding rules

    /// The rule a person named: by its ID (whole, or its first characters as the lists show it), or by its name.
    static func rule(_ text: String, in rules: [Rule]) throws -> Rule {
        do {
            return try ToolLookup.find(text, in: rules, kind: "rule", id: \.id, name: \.name)
        } catch let error as CommandLineError where error.message.hasPrefix("There’s no rule") {
            throw CommandLineError(.failure, "There’s no rule “\(text.trimmingCharacters(in: .whitespaces))”. Run “guarddog rules” to see "
                                   + "the rules and their IDs.")
        }
    }

    /// The rules named, each once, in the order they were named.
    static func rules(_ texts: [String], in rules: [Rule]) throws -> [Rule] {
        var found: [Rule] = []
        for text in texts {
            let rule = try rule(text, in: rules)
            if !found.contains(where: { $0.id == rule.id }) { found.append(rule) }
        }
        return found
    }

    /// A temporary rule that ended, as a person named it.
    static func ended(_ text: String, in ended: [EndedRule]) throws -> EndedRule {
        do {
            return try ToolLookup.find(text, in: ended, kind: "ended rule", id: \.id, name: \.rule.name)
        } catch let error as CommandLineError where error.message.hasPrefix("There’s no ended rule") {
            throw CommandLineError(.failure, "There’s no ended rule “\(text.trimmingCharacters(in: .whitespaces))”. Run “guarddog rules "
                                   + "ended” to see them and their IDs.")
        }
    }

    /// The group a rule is filed in when it's a subscribed one: its rules are kept as the group's maintainer writes them.
    static func subscribedGroup(of rule: Rule, in library: RuleLibrary) -> RuleGroup? {
        library.group(rule.groupID).flatMap { $0.isRemote ? $0 : nil }
    }

    // MARK: Words

    /// The word guarddog takes for an action: allow, deny, ask, notify, play-sound or hide.
    static func word(_ action: RuleAction) -> String {
        switch action {
        case .allow: "allow"
        case .deny: "deny"
        case .ask: "ask"
        case .hide: "hide"
        case .notify: "notify"
        case .playSound: "play-sound"
        }
    }

    static func action(named word: String) -> RuleAction? {
        RuleAction.allCases.first { self.word($0) == word.lowercased() }
    }

    /// The actions, as the rule editor offers them, with what each does.
    static let actionChoices: [OptionSpec.Choice] = [
        OptionSpec.Choice("allow", "Allow the connections"),
        OptionSpec.Choice("deny", "Deny them"),
        OptionSpec.Choice("ask", "Ask about each, with an alert"),
        OptionSpec.Choice("notify", "Decide nothing: show a notification once the other rules have decided"),
        OptionSpec.Choice("play-sound", "Decide nothing: play a sound once the other rules have decided"),
        OptionSpec.Choice("hide", "Decide nothing: keep the connections out of the Monitor and the history"),
    ]

    /// An action's title in a list's narrow column, as the app's lists show it: "Notify" and "Sound" for the long ones.
    static func shortTitle(_ action: RuleAction) -> String {
        switch action {
        case .notify: "Notify"
        case .playSound: "Sound"
        default: action.title
        }
    }

    /// An action's text in its color: allow in green, deny in red, ask in orange.
    static func colored(_ action: RuleAction, _ text: String, style: TextStyle) -> String {
        switch action {
        case .allow: style.verdict(.allowed, text)
        case .deny: style.verdict(.denied, text)
        case .ask: style.verdict(.waiting, text)
        case .hide, .notify, .playSound: text
        }
    }

    /// What a rule is about, as a list's column says it: its own name, else its process ("Terminal via curl").
    static func appTitle(_ rule: Rule) -> String { rule.name ?? rule.process.title }

    /// The broad choices the rule editor offers for the process, by the words guarddog takes for them.
    static let processWords: [(word: String, match: ProcessMatch)] = [
        ("any", .any), ("any-signed", .anySigned), ("any-macos", .macOS), ("macos-services", .macOSServices), ("any-simulator", .simulator),
    ]

    /// The broad process a word names: any, any-signed, any-macos, macos-services or any-simulator, or the editor's own
    /// words for them ("Any process", "macOS services").
    static func broadProcess(_ text: String) -> ProcessMatch? {
        let typed = text.trimmingCharacters(in: .whitespaces)
        return processWords.first { word, match in
            typed.caseInsensitiveCompare(word) == .orderedSame || typed.caseInsensitiveCompare(match.title) == .orderedSame
        }?.match
    }

    /// "TCP 443", "UDP", "80, 443", or "Any": the ports and protocol, as a list's column says them.
    static func portText(_ rule: Rule) -> String {
        let parts = [rule.transport?.title ?? "", rule.ports.isAny ? "" : rule.ports.description].filter { !$0.isEmpty }
        return parts.isEmpty ? "Any" : parts.joined(separator: " ")
    }

    static func directionText(_ direction: DirectionMatch) -> String {
        switch direction {
        case .outgoing: "Outgoing"
        case .incoming: "Incoming"
        case .both: "Both"
        }
    }

    /// How long a rule lasts, as a list says it: "Forever", "45 minutes left", "Ended", "Until the app quits".
    static func lasts(_ lifetime: RuleLifetime, now: Date) -> String {
        switch lifetime {
        case .forever: "Forever"
        case let .until(end): end <= now ? "Ended" : CommandLineTool.duration(end.timeIntervalSince(now)) + " left"
        case .untilQuit: "Until the app quits"
        case .untilLogout: "Until logout"
        case .untilRestart: "Until restart"
        }
    }

    /// As `lasts`, with the time a rule ends: "Until 2026-12-09 15:30 (45 minutes left)".
    static func lastsInFull(_ lifetime: RuleLifetime, now: Date, timeZone: TimeZone) -> String {
        guard case let .until(end) = lifetime else { return lasts(lifetime, now: now) }
        let time = CommandLineTool.timestamp(end, seconds: false, timeZone: timeZone)
        return end <= now ? "Ended \(time)" : "Until \(time) (\(lasts(lifetime, now: now)))"
    }

    /// Where a rule came from, as the inspector says it.
    static func origin(_ origin: RuleOrigin) -> String {
        switch origin {
        case .user: "Made in the rules editor"
        case .alert: "An answer to an alert"
        case .monitor: "Made in the Monitor"
        case .silentMode: "Made while GuardDog decided silently"
        case .fallback: "Made when no one could answer"
        case .autoAnswer: "Made when an alert went unanswered"
        case .factory: "Comes with GuardDog"
        case .identityChange: "Made when the app’s code changed"
        case .imported: "Imported from a rule file"
        case .subscription: "From a subscribed rule group"
        case .installedApps: "Made for the apps already on the Mac"
        }
    }

    /// Whose programs a rule is about: "Me" for the person's own, as the app's list says it.
    static func owner(_ owner: RuleOwner, userID: UInt32) -> String {
        owner == .user(userID) ? "Me" : owner.title
    }

    /// "just now", "2 hours ago", "in 45 minutes".
    static func ago(_ date: Date, now: Date) -> String {
        let seconds = now.timeIntervalSince(date)
        if abs(seconds) < 60 { return "just now" }
        return seconds > 0 ? CommandLineTool.duration(seconds) + " ago" : "in " + CommandLineTool.duration(-seconds)
    }

    /// "2026-12-09 14:05 (2 hours ago)".
    static func when(_ date: Date, now: Date, timeZone: TimeZone) -> String {
        CommandLineTool.timestamp(date, seconds: false, timeZone: timeZone) + " (\(ago(date, now: now)))"
    }

    /// What a list notes about a rule beside its columns: off, to review, its group and profile, and whose programs.
    static func marks(_ rule: Rule, library: RuleLibrary, userID: UInt32) -> [String] {
        var marks: [String] = []
        if !rule.isEnabled { marks.append("off") }
        if rule.needsReview { marks.append("to review") }
        if let group = library.group(rule.groupID) { marks.append("group “\(group.name)”") }
        if let profile = library.profile(rule.profileID) { marks.append("in “\(profile.name)”") }
        if rule.owner != .anyone { marks.append("run by " + (rule.owner == .user(userID) ? "me" : rule.owner.title)) }
        return marks
    }

    /// Where each rule comes in the order the rules are consulted: 1 first, as the app's Precedence column says.
    static func precedence(_ rules: [Rule]) -> [UUID: Int] {
        Dictionary(RuleMaintenance.precedence(rules).enumerated().map { ($1.id, $0 + 1) }) { first, _ in first }
    }

    /// Whether a rule applies now by itself, as the app's lists tell it: with the network filter taken as on (whether it
    /// is is said elsewhere).
    static func inEffect(_ rule: Rule, library: RuleLibrary, settings: FilterSettings, now: Date) -> Bool {
        var settings = settings
        settings.filterSwitch = .on
        return RuleMaintenance.whyInactive(rule, library: library, settings: settings, now: now).isEmpty
    }

    /// “Allow Safari to connect to any server” (5a3b1e00): a rule in a sentence, as a message names it.
    static func named(_ rule: Rule) -> String {
        "“\(rule.sentence)” (\(ToolLookup.shortID(rule.id)))"
    }

    /// Labels and values in two columns, the values lined up across every section; a value of several lines keeps them
    /// under each other. Sections are separated by a blank line.
    static func labelled(_ sections: [[(String, String)]]) -> String {
        let width = sections.flatMap { $0 }.map(\.0.count).max() ?? 0
        let indent = String(repeating: " ", count: width + 2)
        return sections.filter { !$0.isEmpty }.map { rows in
            rows.map { label, value in
                let lines = value.components(separatedBy: "\n")
                return label + String(repeating: " ", count: width - label.count + 2) + lines[0]
                    + lines.dropFirst().map { "\n" + indent + $0 }.joined()
            }.joined(separator: "\n")
        }.joined(separator: "\n\n")
    }
}

// MARK: - JSON

/// A program as guarddog writes it with --json.
struct RulesProgramJSON: Encodable, Sendable {
    var name: String
    var path: String
    var bundleID: String?
    var signingID: String?
    var teamID: String?
    /// apple, appStore, developerID, development, adHoc, unsigned, invalid or unchecked.
    var signer: String
    var signedBy: String

    init(_ identity: ProcessIdentity) {
        name = identity.displayName
        path = identity.path
        bundleID = identity.bundleID
        signingID = identity.signingID
        teamID = identity.teamID
        signer = identity.signer.rawValue
        signedBy = identity.signer.title
    }
}

/// A rule as guarddog writes it with --json.
struct RulesRuleJSON: Encodable, Sendable {
    struct Process: Encodable, Sendable {
        /// any, anySigned, macOS, macOSServices, simulator or program.
        var kind: String
        var title: String
        var app: RulesProgramJSON?
        var via: RulesProgramJSON?
        var checksSignature: Bool?
    }

    struct Remote: Encodable, Sendable {
        /// any, hosts, domains, addresses, localNetwork, multicast, broadcast or bonjour.
        var kind: String
        var title: String
        var entries: [String]
    }

    struct Lifetime: Encodable, Sendable {
        /// forever, until, untilQuit, untilLogout or untilRestart.
        var kind: String
        var title: String
        var ends: Date?
    }

    struct Owner: Encodable, Sendable {
        /// anyone, system or user.
        var kind: String
        var userID: UInt32?
        var title: String
    }

    struct Place: Encodable, Sendable {
        var id: UUID
        var name: String
        /// For a group: local, factory or remote.
        var kind: String?
    }

    var id: UUID
    var sentence: String
    var action: String
    var process: Process
    var direction: String
    var remote: Remote
    /// Empty for any port.
    var ports: [String]
    var `protocol`: String?
    var priority: String
    var lifetime: Lifetime
    var enabled: Bool
    var needsReview: Bool
    var inEffect: Bool
    /// Why it isn't in effect, when it isn't (`rules show`).
    var notInEffect: [String]?
    var origin: String
    var name: String?
    var notes: String
    var created: Date
    var modified: Date
    var lastUsed: Date?
    var useCount: Int
    var group: Place?
    var profile: Place?
    var owner: Owner
    var precedence: Int?
    /// For a notification or sound rule: allowed, denied or both.
    var tells: String?
    /// For a sound rule: the sound's identifier ("woof", "system:Glass").
    var sound: String?

    init(_ rule: Rule, library: RuleLibrary, now: Date, inEffect: Bool, precedence: Int? = nil, notInEffect: [String]? = nil) {
        id = rule.id
        sentence = rule.sentence
        action = rule.action.rawValue
        let kind: String = switch rule.process {
        case .any: "any"
        case .anySigned: "anySigned"
        case .macOS: "macOS"
        case .macOSServices: "macOSServices"
        case .simulator: "simulator"
        case .program: "program"
        }
        let program = rule.process.program
        process = Process(kind: kind, title: rule.process.title, app: program.map { RulesProgramJSON($0.identity) },
                          via: program?.via.map(RulesProgramJSON.init), checksSignature: program?.checksIdentity)
        direction = rule.direction.rawValue
        let remoteKind: String = switch rule.remote {
        case .any: "any"
        case .hosts: "hosts"
        case .domains: "domains"
        case .addresses: "addresses"
        case .localNetwork: "localNetwork"
        case .multicast: "multicast"
        case .broadcast: "broadcast"
        case .bonjour: "bonjour"
        }
        remote = Remote(kind: remoteKind, title: rule.remote.title, entries: rule.remote.entries)
        ports = rule.ports.ranges.map { $0.lowerBound == $0.upperBound ? "\($0.lowerBound)" : "\($0.lowerBound)-\($0.upperBound)" }
        self.protocol = rule.transport?.rawValue
        priority = rule.priority.rawValue
        lifetime = switch rule.lifetime {
        case .forever: Lifetime(kind: "forever", title: RulesSupport.lasts(rule.lifetime, now: now))
        case let .until(end): Lifetime(kind: "until", title: RulesSupport.lasts(rule.lifetime, now: now), ends: end)
        case .untilQuit: Lifetime(kind: "untilQuit", title: RulesSupport.lasts(rule.lifetime, now: now))
        case .untilLogout: Lifetime(kind: "untilLogout", title: RulesSupport.lasts(rule.lifetime, now: now))
        case .untilRestart: Lifetime(kind: "untilRestart", title: RulesSupport.lasts(rule.lifetime, now: now))
        }
        enabled = rule.isEnabled
        needsReview = rule.needsReview
        self.inEffect = inEffect
        self.notInEffect = notInEffect
        origin = rule.origin.rawValue
        name = rule.name
        notes = rule.notes
        created = rule.created
        modified = rule.modified
        lastUsed = rule.lastUsed
        useCount = rule.useCount
        group = library.group(rule.groupID).map { Place(id: $0.id, name: $0.name, kind: $0.kind.rawValue) }
        profile = library.profile(rule.profileID).map { Place(id: $0.id, name: $0.name) }
        owner = switch rule.owner {
        case .anyone: Owner(kind: "anyone", title: rule.owner.title)
        case .system: Owner(kind: "system", title: rule.owner.title)
        case let .user(userID): Owner(kind: "user", userID: userID, title: rule.owner.title)
        }
        self.precedence = precedence
        tells = rule.action.tells ? rule.noticeScope.rawValue : nil
        sound = rule.action == .playSound ? (rule.sound ?? RuleSound.standard.id) : nil
    }

    /// A rule as a change or a finding writes it: in effect as the lists tell it, without its precedence.
    init(_ rule: Rule, library: RuleLibrary, settings: FilterSettings, now: Date) {
        self.init(rule, library: library, now: now, inEffect: RulesSupport.inEffect(rule, library: library, settings: settings, now: now))
    }
}

/// What a command that changes rules writes with --json: what it says, and the rules it's about.
struct RulesChangeJSON: Encodable, Sendable {
    var message: String
    var changed: Bool
    var rules: [RulesRuleJSON]
}

// MARK: - Listing

/// What `rules list` (and `rules review`) shows: which rules, in which order.
struct RulesListQuery: Sendable {
    enum Sort: String, Sendable, CaseIterable {
        case precedence, app, changed, used
    }

    var app: String?
    var host: String?
    var action: RuleAction?
    var review = false
    var temporary = false
    var disabled = false
    var recent = false
    var group: String?
    var profile: String?
    var search: String?
    var sort: Sort?
    var limit: Int?

    /// The options, with --review or without it (`rules review` is To Review already).
    static func options(review: Bool) -> [OptionSpec] {
        var options: [OptionSpec] = [
            .value("app", "<app>", "Only the rules about this app: its name, bundle ID or path, or a process connecting for it"),
            .value("host", "<name>", "Only the rules that would apply to connections to this host name or address"),
            .value("action", "<action>", "Only the rules with this action", choices: RulesSupport.actionChoices.map { OptionSpec.Choice($0.name) }),
        ]
        if review { options.append(.flag("review", "Only the rules to review (To Review): made without asking you")) }
        options += [
            .flag("temporary", "Only the rules that last for a while, until an app quits, a logout or a restart (Temporary)"),
            .flag("disabled", "Only the rules that are turned off"),
            .flag("recent", "Only the rules added or changed in the last seven days, the newest first (Recent Changes)"),
            .value("group", "<group>", "Only the rules in this rule group"),
            .value("profile", "<profile>", "Only the rules in this profile"),
            .value("search", "<text>", "Only the rules whose app, path, bundle ID, servers or notes have this text"),
            .value("sort", "<order>", "How they’re ordered", choices: [
                OptionSpec.Choice("app", "By the app, as the app’s list starts"),
                OptionSpec.Choice("precedence", "The order the rules are consulted in: the one that decides first, first"),
                OptionSpec.Choice("changed", "The newest change first"),
                OptionSpec.Choice("used", "The one used last first"),
            ], default: "app; changed with --recent"),
            .value("limit", "<number>", "At most this many rules"),
        ]
        return options
    }

    init(_ input: CommandInput, review: Bool = false) throws {
        app = input.string("app")
        host = input.string("host")
        action = input.string("action").flatMap(RulesSupport.action(named:))
        self.review = review || input.has("review")
        temporary = input.has("temporary")
        disabled = input.has("disabled")
        recent = input.has("recent")
        group = input.string("group")
        profile = input.string("profile")
        search = input.string("search").map { $0.trimmingCharacters(in: .whitespaces).lowercased() }.flatMap { $0.isEmpty ? nil : $0 }
        sort = input.string("sort").flatMap(Sort.init(rawValue:))
        limit = try input.int("limit", in: 1...1_000_000)
    }

    /// Whether anything leaves rules out.
    var isNarrowed: Bool {
        app != nil || host != nil || action != nil || review || temporary || disabled || recent || group != nil || profile != nil || search != nil
    }

    /// What an empty list says: the app's words for its list when only one of its lists is asked for.
    func emptyText() -> String {
        let only: (Bool) -> Bool = { $0 && [app, host, group, profile, search].allSatisfy { $0 == nil } }
        if !isNarrowed {
            return "No rules yet. Rules decide which connections are allowed. They’re made when you answer an alert, or with "
                + "“guarddog rules add”."
        }
        if only(review && !temporary && !disabled && !recent && action == nil) {
            return "Nothing to review. Rules GuardDog makes without asking you (in a silent mode, or when no one could answer) wait "
                + "here for you to look over."
        }
        if only(temporary && !review && !disabled && !recent && action == nil) {
            return "No temporary rules. Rules that last for a while, or until an app quits, you log out or the Mac restarts, are "
                + "listed here."
        }
        if only(recent && !review && !temporary && !disabled && action == nil) {
            return "No recent changes. Rules added or changed in the last seven days are listed here, the newest change first."
        }
        if only(action == .deny && !review && !temporary && !disabled && !recent) {
            return "No deny rules. Rules that deny connections are listed here. Blocklists deny too: “guarddog blocklists” lists them."
        }
        return "No rules match. Run “guarddog rules” to see them all."
    }

    /// The rules shown, filtered and sorted.
    func select(_ rules: [Rule], library: RuleLibrary, now: Date) throws -> [Rule] {
        let groupID = try group.map { try ToolLookup.find($0, in: library.groups, kind: "rule group", id: \.id, name: \.name).id }
        let profileID = try profile.map { try ToolLookup.find($0, in: library.profiles, kind: "profile", id: \.id, name: \.name).id }
        let hostName = host.flatMap { IPAddress($0) == nil ? HostName.normalized($0) : nil }
        let hostAddress = host.flatMap { IPAddress($0.trimmingCharacters(in: .whitespaces)) }
        var shown = rules.filter { rule in
            if let action, rule.action != action { return false }
            if review, !rule.needsReview { return false }
            if temporary, !rule.lifetime.isTemporary { return false }
            if disabled, rule.isEnabled { return false }
            if recent, now.timeIntervalSince(rule.modified) > RulesSupport.recentSpan { return false }
            if let groupID, rule.groupID != groupID { return false }
            if let profileID, rule.profileID != profileID { return false }
            if let app, !Self.rule(rule, isAbout: app) { return false }
            if host != nil, rule.remote.score(host: hostName, address: hostAddress) == nil { return false }
            if let search, !Self.rule(rule, has: search) { return false }
            return true
        }
        switch sort ?? (recent ? .changed : .app) {
        case .precedence:
            let order = RulesSupport.precedence(rules)
            shown.sort { (order[$0.id] ?? 0) < (order[$1.id] ?? 0) }
        case .app:
            shown.sort { a, b in
                let first = RulesSupport.appTitle(a), second = RulesSupport.appTitle(b)
                if first != second { return first.localizedStandardCompare(second) == .orderedAscending }
                return (a.sentence, a.id.uuidString) < (b.sentence, b.id.uuidString)
            }
        case .changed:
            shown.sort { ($0.modified, $0.id.uuidString) > ($1.modified, $1.id.uuidString) }
        case .used:
            shown.sort { a, b in
                let first = a.lastUsed ?? .distantPast, second = b.lastUsed ?? .distantPast
                if first != second { return first > second }
                return (a.useCount, a.id.uuidString) > (b.useCount, b.id.uuidString)
            }
        }
        if let limit { shown = Array(shown.prefix(limit)) }
        return shown
    }

    /// Whether a rule is about an app a person typed: made for it, or for a process connecting for it (by name, bundle
    /// ID or path), or about the broad kind of process the word names ("any").
    static func rule(_ rule: Rule, isAbout typed: String) -> Bool {
        if let broad = RulesSupport.broadProcess(typed) { return rule.process == broad }
        if let name = rule.name, name.compare(typed, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame { return true }
        guard let program = rule.process.program else { return false }
        return ToolLookup.app(program.identity, matches: typed) || program.via.map { ToolLookup.app($0, matches: typed) } == true
    }

    /// Whether a rule has the text (lower case) anywhere a person would look: what it says, its notes and name, its
    /// programs' names, paths and identifiers, and every server it names.
    static func rule(_ rule: Rule, has term: String) -> Bool {
        func has(_ text: String?) -> Bool { text?.lowercased().contains(term) ?? false }
        let programs = [rule.process.program?.identity, rule.process.program?.via].compactMap { $0 }
        return has(rule.sentence) || has(rule.notes) || has(rule.name) || has(rule.process.title) || rule.remote.entries.contains(where: has)
            || programs.contains { has($0.path) || has($0.bundleID) || has($0.signingID) || has($0.displayName) || has($0.executableName) }
    }

    func run(_ context: CommandContext) async throws {
        let filter = try await context.filter()
        let rules = try await filter.rules()
        let library = try await filter.library()
        let settings = try await filter.settings()
        let now = context.now
        let shown = try select(rules, library: library, now: now)
        let order = RulesSupport.precedence(rules)
        let listed = shown.map {
            RulesRuleJSON($0, library: library, now: now, inEffect: RulesSupport.inEffect($0, library: library, settings: settings, now: now),
                          precedence: order[$0.id])
        }
        context.output.show(RulesListJSON(rules: listed, total: rules.count),
                            Self.text(shown, total: rules.count, library: library, userID: context.environment.userID, now: now,
                                      style: context.output.style, empty: emptyText()))
    }

    /// The rules in a table, with a line saying how many there are.
    static func text(_ rules: [Rule], total: Int, library: RuleLibrary, userID: UInt32, now: Date, style: TextStyle, empty: String) -> String {
        guard !rules.isEmpty else { return empty }
        let table = TextTable([.init("ID"), .init("App", limit: 30), .init("Action"), .init("Server", limit: 32), .init("Port", limit: 16),
                               .init("Direction"), .init("Lasts"), .init("Marks")],
                              rows: rules.map { rule in
                                  [ToolLookup.shortID(rule.id), RulesSupport.appTitle(rule), RulesSupport.shortTitle(rule.action),
                                   rule.remote.title, RulesSupport.portText(rule), RulesSupport.directionText(rule.direction),
                                   RulesSupport.lasts(rule.lifetime, now: now),
                                   RulesSupport.marks(rule, library: library, userID: userID).joined(separator: ", ")]
                              })
        let body = table.render(style: style) { row, column, cell in
            let rule = rules[row]
            if !rule.isEnabled { return style.dim(cell) }
            if column == 2 { return RulesSupport.colored(rule.action, cell, style: style) }
            if column == 7, rule.needsReview { return style.blue(cell) }
            return cell
        }
        let count = rules.count == total ? CommandLineTool.count(total, "rule") + "." : "\(CommandLineTool.number(rules.count)) of "
            + CommandLineTool.count(total, "rule") + "."
        return body + "\n" + style.dim(count)
    }
}

/// What `rules list --json` writes.
struct RulesListJSON: Encodable, Sendable {
    var rules: [RulesRuleJSON]
    /// How many rules there are in all.
    var total: Int
}

extension ToolCommands {
    /// `rules list`: the rules, as the app's lists show them.
    public struct RulesList: ToolCommand {
        public static let spec = CommandSpec(
            ["rules", "list"], topic: .rules, summary: "List the rules, filtered and sorted as you like",
            discussion: "Each rule is listed with the ID to name it by, the app it’s about, its action, the server, ports and "
                + "direction it covers, how long it lasts, and whether it’s off, waits for review, or is filed in a group or a "
                + "profile. The options narrow the list as the app’s lists do: --review is To Review, --temporary is Temporary, "
                + "--recent is Recent Changes and --action deny is Denied.",
            options: RulesListQuery.options(review: true),
            examples: [CommandExample("guarddog rules", "Every rule, by app"),
                       CommandExample("guarddog rules list --app Safari", "The rules about Safari"),
                       CommandExample("guarddog rules list --host www.example.com --sort precedence",
                                      "The rules that would apply to www.example.com, the one consulted first at the top"),
                       CommandExample("guarddog rules list --recent", "The rules added or changed in the last week"),
                       CommandExample("guarddog rules list --action deny --search curl", "The deny rules that mention curl")],
            json: "{\"rules\": [{\"id\", \"sentence\", \"action\", \"process\", \"direction\", \"remote\", \"ports\", \"protocol\", "
                + "\"priority\", \"lifetime\", \"enabled\", \"needsReview\", \"inEffect\", \"origin\", \"name\", \"notes\", \"created\", "
                + "\"modified\", \"lastUsed\", \"useCount\", \"group\", \"profile\", \"owner\", \"precedence\", \"tells\", \"sound\"}], "
                + "\"total\": 42}. A key with nothing to say is left out.")

        var query: RulesListQuery

        public init(_ input: CommandInput) throws {
            query = try RulesListQuery(input)
        }

        public func run(_ context: CommandContext) async throws {
            try await query.run(context)
        }
    }

    /// `rules review`: To Review.
    public struct RulesReview: ToolCommand {
        public static let spec = CommandSpec(
            ["rules", "review"], topic: .rules, summary: "List the rules waiting under To Review",
            discussion: "Rules GuardDog makes without asking you, in a silent mode or when no one could answer an alert, wait under "
                + "To Review for you to look over. Approve the ones you keep with “guarddog rules approve”, and change or delete "
                + "the others. The same as “guarddog rules list --review”, and it takes the same options.",
            options: RulesListQuery.options(review: false),
            examples: [CommandExample("guarddog rules review", "The rules to look over"),
                       CommandExample("guarddog rules review --app PuggleDocs", "The ones about PuggleDocs")],
            json: "as “guarddog rules list”.")

        var query: RulesListQuery

        public init(_ input: CommandInput) throws {
            query = try RulesListQuery(input, review: true)
        }

        public func run(_ context: CommandContext) async throws {
            try await query.run(context)
        }
    }

    /// `rules show`: one rule, as the inspector shows it.
    public struct RulesShow: ToolCommand {
        public static let spec = CommandSpec(
            ["rules", "show"], topic: .rules, summary: "Show a rule in full, and why it isn’t in effect when it isn’t",
            discussion: "Shows what the rule does in a sentence, then each of its settings: the process and its code signature, the "
                + "direction, servers, ports and protocol, priority, where it comes in precedence, how long it lasts, whether it’s on, "
                + "the group and profile it’s filed in, where it came from, when it was made, changed and last used, and its notes. "
                + "When it decides nothing now, it says why: turned off, ended, its group or profile off, or a rule that always "
                + "comes first.",
            arguments: [.required("rule", "The rule: its ID as “guarddog rules” lists it (the first few characters are enough), or its name")],
            examples: [CommandExample("guarddog rules show 5a3b1e00", "Everything about the rule whose ID starts 5a3b1e00")],
            json: "the rule, as “guarddog rules list” writes each, with \"notInEffect\": the reasons it decides nothing now.")

        public var rule: String

        public init(_ input: CommandInput) throws {
            rule = input.arguments[0]
        }

        public func run(_ context: CommandContext) async throws {
            let filter = try await context.filter()
            let rules = try await filter.rules()
            let library = try await filter.library()
            let settings = try await filter.settings()
            let now = context.now
            let rule = try RulesSupport.rule(self.rule, in: rules)
            let reasons = RuleMaintenance.whyNotInEffect(rule, rules: rules, library: library, settings: settings, now: now)
            let precedence = RulesSupport.precedence(rules)[rule.id]
            let json = RulesRuleJSON(rule, library: library, now: now, inEffect: reasons.isEmpty, precedence: precedence, notInEffect: reasons)
            context.output.show(json, Self.text(rule, reasons: reasons, precedence: precedence, of: rules.count, library: library,
                                                settings: settings, context: context))
        }

        /// The rule as the inspector shows it: its sentence, why it's not in effect, its settings, and its history.
        static func text(_ rule: Rule, reasons: [String], precedence: Int?, of total: Int, library: RuleLibrary, settings: FilterSettings,
                         context: CommandContext) -> String {
            let style = context.output.style
            let now = context.now
            let zone = context.timeZone
            var lines = [style.bold(rule.sentence)]
            if !reasons.isEmpty {
                lines += ["", style.orange("Not in effect:")] + reasons.map { "  " + $0 }
            }
            var settingsRows: [(String, String)] = [("Process", rule.process.title)]
            if let program = rule.process.program {
                settingsRows.append(("Path", program.identity.path))
                if let via = program.via { settingsRows.append(("Through", "\(via.displayName) (\(via.path))")) }
                settingsRows.append(("Signed by", program.identity.signer.title))
                settingsRows.append(("Signature", program.checksIdentity ? "Checked" : "Not checked"))
            }
            settingsRows.append(("Action", rule.action.title))
            if rule.action.tells { settingsRows.append(("Tells about", rule.noticeScope.title)) }
            if rule.action == .playSound { settingsRows.append(("Sound", RuleSound.named(rule.sound).title)) }
            settingsRows.append(("Direction", rule.direction.title))
            let entries = rule.remote.entries
            let serverLabel: String = switch rule.remote {
            case .hosts: entries.count == 1 ? "Host" : "Hosts"
            case .domains: entries.count == 1 ? "Domain" : "Domains"
            case .addresses: entries.count == 1 ? "Address" : "Addresses"
            default: "Server"
            }
            settingsRows.append((serverLabel, entries.isEmpty ? rule.remote.title : entries.joined(separator: "\n")))
            settingsRows.append(("Ports", rule.ports.description))
            settingsRows.append(("Protocol", rule.transport?.title ?? "Any"))
            if rule.owner != .anyone { settingsRows.append(("Run by", RulesSupport.owner(rule.owner, userID: context.environment.userID))) }
            settingsRows.append(("Priority", rule.priority.title))
            if let precedence { settingsRows.append(("Precedence", "\(CommandLineTool.number(precedence)) of \(CommandLineTool.number(total))")) }
            settingsRows.append(("Lasts", RulesSupport.lastsInFull(rule.lifetime, now: now, timeZone: zone)))
            settingsRows.append(("State", rule.isEnabled ? (rule.needsReview ? "On, to review" : "On") : "Off"))
            if let group = library.group(rule.groupID) {
                let kind: String = switch group.kind {
                case .local: group.isEnabled ? "" : " (off)"
                case .factory: group.isEnabled ? " (comes with GuardDog)" : " (comes with GuardDog; off)"
                case .remote: " (subscribed" + (group.subscription.map { ": " + $0.url.absoluteString } ?? "") + (group.isEnabled ? ")" : "; off)")
                }
                settingsRows.append(("Group", group.name + kind))
            }
            if let profile = library.profile(rule.profileID) {
                settingsRows.append(("Profile", profile.name + (profile.id == settings.activeProfileID ? " (on)" : " (not on)")))
            } else {
                settingsRows.append(("Profile", "Every profile"))
            }
            var history: [(String, String)] = [("Origin", RulesSupport.origin(rule.origin)), ("Made", RulesSupport.when(rule.created, now: now, timeZone: zone))]
            if rule.modified > rule.created.addingTimeInterval(1) {
                history.append(("Changed", RulesSupport.when(rule.modified, now: now, timeZone: zone)))
            }
            history.append(("Last used", rule.lastUsed.map { RulesSupport.when($0, now: now, timeZone: zone) } ?? "Never"))
            history.append(("Uses", CommandLineTool.number(rule.useCount)))
            if !rule.notes.isEmpty { history.append(("Notes", rule.notes)) }
            history.append(("ID", rule.id.uuidString.lowercased()))
            lines += ["", RulesSupport.labelled([settingsRows, history])]
            return lines.joined(separator: "\n")
        }
    }
}
