import Foundation

// Making and changing rules from the command line, as the rule editor makes them: `rules add`, `rules edit`, and
// turning rules on and off, approving and deleting them, as the app's Rules section does.

/// Finds the programs a person names, as GuardDog knows them: the apps installed, the ones the history has seen
/// connect, the ones the rules and the connections waiting are about, and the processes seen connecting for them; and,
/// last, a program on disk named by its full path.
struct RulesProgramFinder: Sendable {
    let context: CommandContext
    let filter: FilterConnection
    let rules: [Rule]

    /// How far back the history is looked through for the apps it has seen.
    static let historySpan: TimeInterval = 30 * 86_400

    /// The apps the history has seen connect lately, the most recent first.
    func historyApps() async -> [ProcessIdentity] {
        let now = context.now
        let query = HistoryQuery(interval: DateInterval(start: now.addingTimeInterval(-Self.historySpan), end: now))
        let hosts = (try? await filter.ask(.history(query)) { response -> [HistoryHost]? in
            if case let .history(hosts) = response { return hosts }
            return nil
        }) ?? []
        return hosts.sorted { $0.lastActivity > $1.lastActivity }.map(\.app).filter { !$0.isUnknown }
    }

    /// The connections the filter knows now, and the ones waiting for an answer.
    func liveFacts() async -> [FlowFacts] {
        let records = (try? await filter.ask(.snapshot) { response -> [FlowRecord]? in
            if case let .snapshot(records) = response { return records }
            return nil
        }) ?? []
        let alerts = (try? await filter.alerts()) ?? []
        return alerts.map(\.facts) + records.map(\.facts)
    }

    /// The app a person named: by its name, bundle ID or path (as ToolLookup.app matches them).
    func app(_ text: String) async throws -> ProcessIdentity {
        let typed = text.trimmingCharacters(in: .whitespaces)
        let programs = rules.compactMap(\.process.program)
        if let found = try Self.pick(typed, among: context.environment.installedApps()) { return found }
        if let found = try Self.pick(typed, among: await historyApps()) { return found }
        if let found = try Self.pick(typed, among: programs.map(\.identity)) { return found }
        let live = await liveFacts()
        if let found = try Self.pick(typed, among: live.map(\.app)) { return found }
        if let found = try Self.pick(typed, among: programs.compactMap(\.via) + live.compactMap(\.via)) { return found }
        if let onDisk = Self.onDisk(typed) { return onDisk }
        throw CommandLineError(.failure, "GuardDog doesn’t know an app called “\(typed)”: name an app in the Applications folder, one "
                               + "GuardDog has seen connect, or a program by its full path. For any process, say any.")
    }

    /// The process a person named as connecting for an app: one seen connecting for it first, then any GuardDog knows.
    func via(_ text: String, for app: ProcessIdentity) async throws -> ProcessIdentity {
        let typed = text.trimmingCharacters(in: .whitespaces)
        let programs = rules.compactMap(\.process.program)
        let live = await liveFacts()
        let forApp = programs.filter { $0.identity.key == app.key }.compactMap(\.via) + live.filter { $0.app.key == app.key }.compactMap(\.via)
        let anywhere = programs.compactMap(\.via) + live.compactMap(\.via) + programs.map(\.identity) + live.map(\.app)
        for candidates in [forApp, anywhere] {
            if let found = try Self.pick(typed, among: candidates) { return found }
        }
        if let found = try Self.pick(typed, among: await historyApps()) { return found }
        if let found = try Self.pick(typed, among: context.environment.installedApps()) { return found }
        if let onDisk = Self.onDisk(typed) { return onDisk }
        throw CommandLineError(.failure, "GuardDog hasn’t seen “\(typed)” connect for \(app.displayName): name a process it has seen, or "
                               + "a program by its full path.")
    }

    /// The one program among `candidates` a person named; nil when none is. Versions of one program (at one place) are
    /// one program: the first is taken. Programs at different places named alike are refused, saying their paths.
    static func pick(_ typed: String, among candidates: [ProcessIdentity]) throws -> ProcessIdentity? {
        var found: [ProcessIdentity] = []
        for identity in candidates where ToolLookup.app(identity, matches: typed) && !found.contains(where: { $0.location == identity.location }) {
            found.append(identity)
        }
        guard found.count > 1 else { return found.first }
        let paths = found.map(\.path).sorted()
        throw CommandLineError(.failure, "More than one program is called “\(typed)”: name it by its path (\(Self.or(paths))).")
    }

    /// A program on disk named by its full path, as its code signature says it is.
    static func onDisk(_ path: String) -> ProcessIdentity? {
        guard path.hasPrefix("/"), FileManager.default.fileExists(atPath: path) else { return nil }
        let identity = CodeIdentityResolver.resolve(path: path, quick: true)
        return identity.path.isEmpty ? nil : identity
    }

    /// "a", "a or b", "a, b or c".
    static func or(_ items: [String]) -> String {
        guard items.count > 1 else { return items.first ?? "" }
        return items.dropLast().joined(separator: ", ") + " or " + items[items.count - 1]
    }
}

/// The settings `rules add` and `rules edit` take, as the rule editor offers them.
struct RulesRuleOptions: Sendable, Equatable {
    enum Remote: Sendable, Equatable {
        case any, hosts([String]), domains([String]), addresses([String]), localNetwork, multicast, broadcast, bonjour

        var match: RemoteMatch {
            switch self {
            case .any: .any
            case let .hosts(list): .hosts(list)
            case let .domains(list): .domains(list)
            case let .addresses(list): .addresses(list)
            case .localNetwork: .localNetwork
            case .multicast: .multicast
            case .broadcast: .broadcast
            case .bonjour: .bonjour
            }
        }
    }

    enum Lifetime: Sendable, Equatable {
        case forever
        case lasting(TimeInterval)
    }

    var remote: Remote?
    var ports: PortSet?
    /// `.some(nil)`: any protocol.
    var transport: TransportProtocol??
    var direction: DirectionMatch?
    var via: String?
    var lifetime: Lifetime?
    var priority: RulePriority?
    var profile: String?
    var everyProfile = false
    var group: String?
    var noGroup = false
    var note: String?
    var review = false
    var off = false
    /// anyone, macos or me.
    var runBy: String?
    var checksSignature: Bool?
    var tells: NoticeScope?
    /// The sound's identifier, "bell" or "system:Glass"; `.some(nil)` for the standard one, as the editor keeps it.
    var sound: String??

    static let remoteOptions = ["host", "domain", "ip", "local-network", "multicast", "broadcast", "bonjour", "any-server"]

    /// The sounds, as --sound takes them: GuardDog's own by their identifiers, macOS's by their names.
    static let soundChoices: [OptionSpec.Choice] = RuleSound.tones.map { tone in
        OptionSpec.Choice(tone.id, tone == RuleSound.standard ? "GuardDog’s standard sound"
                          : tone.followsTraffic ? "GuardDog’s, following the traffic" : "GuardDog’s")
    } + RuleSound.systemNames.map { OptionSpec.Choice($0, "macOS’s") }

    /// The options, for a new rule or for changing one.
    static func options(editing: Bool) -> [OptionSpec] {
        var options: [OptionSpec] = []
        if editing {
            options += [
                .value("action", "<action>", "Its action", choices: RulesSupport.actionChoices.map { OptionSpec.Choice($0.name) }),
                .value("app", "<app>", "The app it’s about: its name, bundle ID or path, or any, any-signed, any-macos, macos-services or any-simulator"),
            ]
        }
        options += [
            .list("host", "<name>", "Only connections to these host names"),
            .list("domain", "<domain>", "Only connections to these domains, and every name in them"),
            .list("ip", "<address>", "Only connections to these addresses, ranges (192.0.2.1-192.0.2.50) or networks (192.0.2.0/24)"),
            .flag("local-network", "Only connections to devices on the same network as the Mac"),
            .flag("multicast", "Only connections to multicast addresses"),
            .flag("broadcast", "Only connections to broadcast addresses"),
            .flag("bonjour", "Only Bonjour, how devices on the network find each other"),
            .flag("any-server", editing ? "Connections to any server" : "Connections to any server (as when none of the above is given)"),
            .list("port", "<ports>", "Only these ports: 443, 80,443 or 8000-8100; any for every port"),
            .value("protocol", "<protocol>", "Only this protocol", choices: [OptionSpec.Choice("any"), OptionSpec.Choice("tcp"),
                                                                              OptionSpec.Choice("udp"), OptionSpec.Choice("icmp")],
                   default: editing ? nil : "any"),
            .value("direction", "<direction>", "Which way the connections go", choices: [
                OptionSpec.Choice("outgoing", "Made by the app"),
                OptionSpec.Choice("incoming", "Made to the app, from other computers"),
                OptionSpec.Choice("both", "Either way"),
            ], default: editing ? nil : "outgoing"),
            .value("via", "<process>", "Only when this process connects for the app (any: the app itself, or any process connecting for it)"),
            .value("for", "<time>", "How long the rule lasts: a time such as 5m, 1h or 24h, or forever", default: editing ? nil : "forever"),
            .value("priority", "<priority>", "High decides before every normal rule, however specific",
                   choices: [OptionSpec.Choice("normal"), OptionSpec.Choice("high")], default: editing ? nil : "normal"),
            .value("profile", "<profile>", "Applies only while this profile is on"),
            .flag("every-profile", "Applies in every profile" + (editing ? "" : " (as when --profile isn’t given)")),
            .value("group", "<group>", "Files the rule in this rule group of your own"),
        ]
        if editing { options.append(.flag("no-group", "Takes the rule out of its group")) }
        options += [
            .value("note", "<text>", editing ? "Its notes: why it’s here (\"\" for none)" : "Notes: why the rule is here"),
            .flag("review", "Lists the rule under To Review"),
        ]
        if !editing { options.append(.flag("off", "Makes the rule turned off")) }
        options += [
            .value("run-by", "<who>", "Whose programs it’s about", choices: [
                OptionSpec.Choice("anyone", "Everyone’s"),
                OptionSpec.Choice("macos", "macOS’s: root and the system accounts"),
                OptionSpec.Choice("me", "Yours"),
            ], default: editing ? nil : "anyone"),
            .value("check-signature", "<yes|no>", "Whether the app must still be signed as it is now; no matches whatever is at its path",
                   choices: [OptionSpec.Choice("yes"), OptionSpec.Choice("no")], default: editing ? nil : "yes"),
            .value("tells", "<which>", "For notify and play-sound: the connections it tells about", choices: [
                OptionSpec.Choice("both", "Allowed or denied"), OptionSpec.Choice("allowed", "Only allowed ones"),
                OptionSpec.Choice("denied", "Only denied ones"),
            ], default: editing ? nil : "both"),
            .value("sound", "<sound>", "For play-sound: GuardDog’s own sound or one of macOS’s", choices: soundChoices,
                   default: editing ? nil : "woof"),
        ]
        return options
    }

    init(_ input: CommandInput) throws {
        switch try input.oneOf(Self.remoteOptions) ?? "" {
        case "host": remote = .hosts(try Self.names(input.strings("host"), kind: "host"))
        case "domain": remote = .domains(try Self.names(input.strings("domain"), kind: "domain"))
        case "ip": remote = .addresses(try Self.addresses(input.strings("ip")))
        case "local-network": remote = .localNetwork
        case "multicast": remote = .multicast
        case "broadcast": remote = .broadcast
        case "bonjour": remote = .bonjour
        case "any-server": remote = .any
        default: remote = nil
        }
        ports = try input.ports("port")
        if let word = input.string("protocol") {
            transport = .some(word == "any" ? nil : TransportProtocol(rawValue: word))
        }
        direction = input.string("direction").flatMap(DirectionMatch.init(rawValue:))
        via = input.string("via")
        if let text = input.string("for") {
            lifetime = text.lowercased() == "forever" ? .forever : .lasting(try CommandInput.duration(text, named: "--for"))
        }
        priority = input.string("priority").flatMap(RulePriority.init(rawValue:))
        _ = try input.oneOf(["profile", "every-profile"])
        profile = input.string("profile")
        everyProfile = input.has("every-profile")
        _ = try input.oneOf(["group", "no-group"])
        group = input.string("group")
        noGroup = input.has("no-group")
        note = input.string("note")
        review = input.has("review")
        off = input.has("off")
        runBy = input.string("run-by")
        checksSignature = input.string("check-signature").map { $0 == "yes" }
        tells = input.string("tells").flatMap(NoticeScope.init(rawValue:))
        if let word = input.string("sound") {
            if word == RuleSound.standard.id {
                sound = .some(nil)
            } else {
                sound = .some(RuleSound.tones.contains { $0.id == word } ? word : RuleSound.systemPrefix + word)
            }
        }
    }

    /// Whether nothing at all was given.
    var isEmpty: Bool { self == RulesRuleOptions() }

    private init() {}

    /// Host names or domains as the editor takes them: separated by commas or spaces, written the way rules compare
    /// them, and each a name.
    static func names(_ values: [String], kind: String) throws -> [String] {
        let names = values.flatMap { $0.split(whereSeparator: { $0 == " " || $0 == "\n" }) }.map { HostName.normalized(String($0)) }
            .filter { !$0.isEmpty }
        guard !names.isEmpty else { throw CommandLineError(.misuse, "Name at least one \(kind).") }
        if let address = names.first(where: { IPAddress($0) != nil }) {
            throw CommandLineError(.misuse, "“\(address)” is an address: give addresses with --ip.")
        }
        if let bad = names.first(where: { !isHostName($0) }) { throw CommandLineError(.misuse, "“\(bad)” isn’t a host name.") }
        return names
    }

    /// Addresses, ranges and networks, each checked.
    static func addresses(_ values: [String]) throws -> [String] {
        let list = values.flatMap { $0.split(whereSeparator: { $0 == " " || $0 == "\n" }) }.map(String.init).filter { !$0.isEmpty }
        guard !list.isEmpty else { throw CommandLineError(.misuse, "Name at least one address.") }
        if let bad = list.first(where: { AddressPattern($0) == nil }) {
            throw CommandLineError(.misuse, "“\(bad)” isn’t an address, a range or a network.")
        }
        return list
    }

    /// Letters, digits, hyphens and dots, as names are written (an international name in its Punycode form, or in its
    /// own letters), as the rule editor checks them.
    static func isHostName(_ name: String) -> Bool {
        !name.isEmpty && name.count <= 253 && !name.hasPrefix("-") && !name.contains("..")
            && name.allSatisfy { $0.isLetter || $0.isNumber || $0 == "-" || $0 == "." || $0 == "_" }
    }

    /// The options' settings put on a rule, as the rule editor saves its fields. The process is the caller's to set.
    func apply(to rule: inout Rule, library: RuleLibrary, userID: UInt32, now: Date) throws {
        if let remote { rule.remote = remote.match }
        if let ports { rule.ports = ports }
        if let transport { rule.transport = transport }
        if let direction { rule.direction = direction }
        if let priority { rule.priority = priority }
        switch lifetime {
        case .forever: rule.lifetime = .forever
        case let .lasting(seconds): rule.lifetime = .until(now.addingTimeInterval(seconds))
        case nil: break
        }
        if review { rule.needsReview = true }
        if off { rule.isEnabled = false }
        if let note { rule.notes = note.trimmingCharacters(in: .whitespacesAndNewlines) }
        switch runBy {
        case "anyone": rule.owner = .anyone
        case "macos": rule.owner = .system
        case "me": rule.owner = .user(userID)
        default: break
        }
        if let tells {
            guard rule.action.tells else { throw CommandLineError(.misuse, "--tells is for notification and sound rules (notify, play-sound).") }
            rule.noticeScope = tells
        }
        if let sound {
            guard rule.action == .playSound else { throw CommandLineError(.misuse, "--sound is for sound rules (play-sound).") }
            rule.sound = sound
        }
        // As the editor saves it: only a sound rule keeps a sound.
        if rule.action != .playSound { rule.sound = nil }
        if group != nil || noGroup {
            // A rule that comes in a group of GuardDog's stays there, as the editor keeps it.
            if let fixed = library.group(rule.groupID), fixed.kind != .local {
                throw CommandLineError(.failure, "The rule stays in “\(fixed.name)”, which comes with GuardDog.")
            }
            rule.groupID = try group.map { try Self.ownGroup($0, in: library).id }
        }
        if let profile { rule.profileID = try ToolLookup.find(profile, in: library.profiles, kind: "profile", id: \.id, name: \.name).id }
        if everyProfile { rule.profileID = nil }
    }

    /// A group of the person's own, as the editor offers them: one that comes with GuardDog, or a subscribed one, isn't.
    static func ownGroup(_ text: String, in library: RuleLibrary) throws -> RuleGroup {
        let group = try ToolLookup.find(text, in: library.groups, kind: "rule group", id: \.id, name: \.name)
        switch group.kind {
        case .local: return group
        case .factory: throw CommandLineError(.failure, "“\(group.name)” comes with GuardDog: rules are filed only in groups of your own.")
        case .remote:
            throw CommandLineError(.failure, "“\(group.name)” is a subscribed group: its rules come from its address. File the rule in a group of your own.")
        }
    }

    /// The process a rule is about, with `--via` and `--check-signature` put on it.
    func process(_ base: ProcessMatch, finder: RulesProgramFinder) async throws -> ProcessMatch {
        guard via != nil || checksSignature != nil else { return base }
        guard case var .program(program) = base else {
            let option = via != nil ? "--via" : "--check-signature"
            throw CommandLineError(.misuse, "\(option) is for a rule about one app, not “\(base.title)”.")
        }
        if let via {
            program.via = ["any", "none"].contains(via.lowercased()) ? nil : try await finder.via(via, for: program.identity)
        }
        if let checksSignature { program.checksIdentity = checksSignature }
        return .program(program)
    }
}

extension ToolCommands {
    /// `rules add`: a new rule, as the rule editor makes it.
    public struct RulesAdd: ToolCommand {
        public static let spec = CommandSpec(
            ["rules", "add"], topic: .rules, summary: "Add a rule, as the rule editor makes it",
            discussion: "Give the action and the app. The app is named by its name, bundle ID or path, as installed, as GuardDog has "
                + "seen it connect, or as a rule has it; or any (any process), any-signed (any validly signed process), any-macos "
                + "(any macOS process), macos-services or any-simulator. Without options the rule covers the app’s outgoing "
                + "connections to any server, on any port, forever, in every profile. The rule checks the app’s code signature, so "
                + "it applies while the app is signed as it is now.\n\n"
                + "Notification and sound rules (notify, play-sound) decide nothing: once the other rules have allowed or denied a "
                + "connection, GuardDog Helper tells you about it. A hide rule keeps the connections out of the Monitor and the history.",
            usage: "<action> <app> [<options>]",
            arguments: [.required("action", "What the rule does", choices: RulesSupport.actionChoices),
                        .required("app", "The app it’s about: its name, bundle ID or path; or any, any-signed, any-macos, macos-services "
                                  + "or any-simulator")],
            options: RulesRuleOptions.options(editing: false),
            examples: [CommandExample("guarddog rules add allow Safari --domain example.com", "Let Safari reach example.com and every name in it"),
                       CommandExample("guarddog rules add deny Terminal --via curl --host example.com --note \"No scripts here\"",
                                      "Deny curl, run from Terminal, the host example.com"),
                       CommandExample("guarddog rules add allow any --local-network --direction incoming --port 22 --protocol tcp",
                                      "Let devices on the local network reach any app on port 22"),
                       CommandExample("guarddog rules add allow PuggleDocs --host api.example.com --for 1h",
                                      "Allow PuggleDocs one host for an hour"),
                       CommandExample("guarddog rules add play-sound Mail --tells allowed --sound bell", "A bell for each connection Mail is allowed")],
            changes: true,
            json: "{\"message\": \"…\", \"changed\": true, \"rules\": [the rule added, as “guarddog rules list” writes each]}.")

        public var action: RuleAction
        public var app: String
        var options: RulesRuleOptions

        public init(_ input: CommandInput) throws {
            guard let action = RulesSupport.action(named: input.arguments[0]) else {
                throw CommandLineError(.misuse, "“\(input.arguments[0])” isn’t an action: say allow, deny, ask, hide, notify or play-sound.")
            }
            self.action = action
            app = input.arguments[1]
            options = try RulesRuleOptions(input)
            if options.tells != nil, !action.tells {
                throw CommandLineError(.misuse, "--tells is for notification and sound rules (notify, play-sound).")
            }
            if options.sound != nil, action != .playSound { throw CommandLineError(.misuse, "--sound is for sound rules (play-sound).") }
        }

        public func run(_ context: CommandContext) async throws {
            let filter = try await context.filter()
            let rules = try await filter.rules()
            let library = try await filter.library()
            let settings = try await filter.settings()
            let now = context.now
            let finder = RulesProgramFinder(context: context, filter: filter, rules: rules)
            let base: ProcessMatch
            if let broad = RulesSupport.broadProcess(app) {
                base = broad
            } else {
                base = .program(ProgramMatch(identity: try await finder.app(app)))
            }
            let process = try await options.process(base, finder: finder)
            var rule = Rule(process: process, action: action, origin: .user, created: now)
            try options.apply(to: &rule, library: library, userID: context.environment.userID, now: now)
            if let twin = rules.first(where: { Self.same($0, rule) }) {
                let message = "There’s already a rule that does this: \(RulesSupport.named(twin)). Nothing changed."
                context.output.show(RulesChangeJSON(message: message, changed: false,
                                                    rules: [RulesRuleJSON(twin, library: library, settings: settings, now: now)]), message)
                return
            }
            let json = RulesRuleJSON(rule, library: library, settings: settings, now: now)
            if context.isDryRun {
                context.output.wouldChange("add the rule “\(rule.sentence)”", json)
                return
            }
            try await filter.perform(.addRules([rule]))
            let message = "Added the rule \(RulesSupport.named(rule))."
            context.output.show(RulesChangeJSON(message: message, changed: true, rules: [json]), message)
        }

        /// Whether a rule already does what a new one would: about the same connections, with the same action, priority,
        /// owner, group and state, lasting forever, telling the same way.
        static func same(_ there: Rule, _ new: Rule) -> Bool {
            RuleMerge.key(there) == RuleMerge.key(new) && there.action == new.action && there.priority == new.priority
                && there.owner == new.owner && there.groupID == new.groupID && there.isEnabled == new.isEnabled
                && there.needsReview == new.needsReview && there.lifetime == .forever && new.lifetime == .forever
                && (!new.action.tells || there.noticeScope == new.noticeScope) && there.sound == new.sound
                && there.process == new.process
        }
    }

    /// `rules edit`: some of a rule's settings changed, as the rule editor changes them.
    public struct RulesEdit: ToolCommand {
        public static let spec = CommandSpec(
            ["rules", "edit"], topic: .rules, summary: "Change some of a rule’s settings",
            discussion: "Give the rule, then what to change: the options are the ones “guarddog rules add” takes, with --action and "
                + "--app to change those, --any-server to cover every server again, --no-group and --every-profile to take the rule "
                + "out of its group or profile, and --note \"\" to clear its notes. What isn’t given stays as it is. --for gives a "
                + "temporary rule a new time, or makes it last forever.\n\n"
                + "Rules from a subscribed group can’t be changed: they’re kept as the group’s maintainer writes them. Turn one off "
                + "with “guarddog rules disable” instead.",
            usage: "<rule> [<options>]",
            arguments: [.required("rule", "The rule: its ID as “guarddog rules” lists it, or its name")],
            options: RulesRuleOptions.options(editing: true),
            examples: [CommandExample("guarddog rules edit 5a3b1e00 --port 443 --protocol tcp", "Only TCP port 443 from now on"),
                       CommandExample("guarddog rules edit 5a3b1e00 --for 1h", "Make the rule end in an hour"),
                       CommandExample("guarddog rules edit 5a3b1e00 --action deny --note \"Not any more\"", "Deny what it allowed, saying why")],
            changes: true,
            json: "{\"message\": \"…\", \"changed\": true, \"rules\": [the rule as it is now]}.")

        public var rule: String
        public var action: RuleAction?
        public var app: String?
        var options: RulesRuleOptions

        public init(_ input: CommandInput) throws {
            rule = input.arguments[0]
            action = input.string("action").flatMap(RulesSupport.action(named:))
            app = input.string("app")
            options = try RulesRuleOptions(input)
            if options.isEmpty, action == nil, app == nil {
                throw CommandLineError(.misuse, "Say what to change, such as --port 443 or --for 1h. Run “guarddog help rules edit” to see "
                                       + "what can be.")
            }
        }

        public func run(_ context: CommandContext) async throws {
            let filter = try await context.filter()
            let rules = try await filter.rules()
            let library = try await filter.library()
            let settings = try await filter.settings()
            let now = context.now
            let original = try RulesSupport.rule(self.rule, in: rules)
            if let group = RulesSupport.subscribedGroup(of: original, in: library) {
                throw CommandLineError(.failure, "This rule comes from “\(group.name)”: rules in a subscribed group are kept as the group’s "
                                       + "maintainer writes them, and come back when the group updates. You can turn it off: guarddog rules "
                                       + "disable \(ToolLookup.shortID(original.id)).")
            }
            let finder = RulesProgramFinder(context: context, filter: filter, rules: rules)
            var base = original.process
            if let app {
                if let broad = RulesSupport.broadProcess(app) {
                    base = broad
                } else {
                    let identity = try await finder.app(app)
                    base = .program(ProgramMatch(identity: identity, checksIdentity: original.process.program?.checksIdentity ?? true))
                }
            }
            var rule = original
            rule.process = try await options.process(base, finder: finder)
            if let action { rule.action = action }
            try options.apply(to: &rule, library: library, userID: context.environment.userID, now: now)
            guard !rule.sameSettings(as: original) else {
                let message = "Nothing changed: the rule already reads “\(original.sentence)”."
                context.output.show(RulesChangeJSON(message: message, changed: false,
                                                    rules: [RulesRuleJSON(original, library: library, settings: settings, now: now)]), message)
                return
            }
            let json = RulesRuleJSON(rule, library: library, settings: settings, now: now)
            if context.isDryRun {
                context.output.wouldChange("change the rule \(ToolLookup.shortID(rule.id)) to “\(rule.sentence)”", json)
                return
            }
            try await filter.perform(.updateRules([rule]))
            let message = "Changed the rule \(ToolLookup.shortID(rule.id)): it reads “\(rule.sentence)” now."
            context.output.show(RulesChangeJSON(message: message, changed: true, rules: [json]), message)
        }
    }

    /// `rules enable`: rules turned on.
    public struct RulesEnable: ToolCommand {
        public static let spec = CommandSpec(
            ["rules", "enable"], topic: .rules, summary: "Turn rules on",
            discussion: "Turns the rules on, so they decide again. A rule from a subscribed group can be turned on and off too.",
            arguments: [.variadic("rule", "The rules: their IDs as “guarddog rules” lists them, or their names")],
            examples: [CommandExample("guarddog rules enable 5a3b1e00", "Turn the rule back on")],
            changes: true,
            json: "{\"message\": \"…\", \"changed\": true, \"rules\": [the rules turned on]}.")

        public var rules: [String]

        public init(_ input: CommandInput) throws {
            rules = input.arguments
        }

        public func run(_ context: CommandContext) async throws {
            try await RulesSwitch.run(rules, on: true, context: context)
        }
    }

    /// `rules disable`: rules turned off.
    public struct RulesDisable: ToolCommand {
        public static let spec = CommandSpec(
            ["rules", "disable"], topic: .rules, summary: "Turn rules off",
            discussion: "Turns the rules off: they decide nothing until they’re turned on again, and are kept as they are. A rule from "
                + "a subscribed group can be turned off too, though not changed or deleted.",
            arguments: [.variadic("rule", "The rules: their IDs as “guarddog rules” lists them, or their names")],
            examples: [CommandExample("guarddog rules disable 5a3b1e00 7c1d2e00", "Turn two rules off")],
            changes: true,
            json: "{\"message\": \"…\", \"changed\": true, \"rules\": [the rules turned off]}.")

        public var rules: [String]

        public init(_ input: CommandInput) throws {
            rules = input.arguments
        }

        public func run(_ context: CommandContext) async throws {
            try await RulesSwitch.run(rules, on: false, context: context)
        }
    }

    /// `rules approve`: rules made without asking, looked at.
    public struct RulesApprove: ToolCommand {
        public static let spec = CommandSpec(
            ["rules", "approve"], topic: .rules, summary: "Approve rules made without asking, so they leave To Review",
            discussion: "Rules GuardDog makes without asking you wait under To Review (“guarddog rules review”) until you approve them. "
                + "Approving one keeps it as it is. --all approves every rule waiting, as the app’s Approve All does.",
            usage: "<rule>… | --all",
            arguments: [.variadic("rule", "The rules: their IDs as “guarddog rules review” lists them, or their names", optional: true)],
            options: [.flag("all", "Every rule waiting under To Review")],
            examples: [CommandExample("guarddog rules approve 5a3b1e00", "Approve one rule"),
                       CommandExample("guarddog rules approve --all", "Approve every rule to review")],
            changes: true,
            json: "{\"message\": \"…\", \"changed\": true, \"rules\": [the rules approved]}.")

        public var rules: [String]
        public var all: Bool

        public init(_ input: CommandInput) throws {
            rules = input.arguments
            all = input.has("all")
            if rules.isEmpty, !all { throw CommandLineError(.misuse, "Say which rules to approve, or --all: guarddog rules approve <rule>….") }
            if !rules.isEmpty, all { throw CommandLineError(.misuse, "Give the rules to approve or --all, not both.") }
        }

        public func run(_ context: CommandContext) async throws {
            let filter = try await context.filter()
            let current = try await filter.rules()
            let library = try await filter.library()
            let settings = try await filter.settings()
            let now = context.now
            let named = all ? current.filter(\.needsReview) : try RulesSupport.rules(rules, in: current)
            let approved = named.filter(\.needsReview).map { rule -> Rule in
                var rule = rule
                rule.needsReview = false
                return rule
            }
            let json = approved.map { RulesRuleJSON($0, library: library, settings: settings, now: now) }
            guard !approved.isEmpty else {
                let message = all ? "Nothing to review." : (named.count == 1 ? "The rule isn’t waiting for review."
                                                           : "None of the rules is waiting for review.")
                context.output.show(RulesChangeJSON(message: message, changed: false, rules: []), message)
                return
            }
            let what = approved.count == 1 ? "the rule \(RulesSupport.named(approved[0]))" : CommandLineTool.count(approved.count, "rule")
            if context.isDryRun {
                context.output.wouldChange("approve \(what)", json)
                return
            }
            try await filter.perform(.updateRules(approved))
            let message = "Approved \(what): " + (approved.count == 1 ? "it’s left To Review." : "they’ve left To Review.")
            context.output.show(RulesChangeJSON(message: message, changed: true, rules: json), message)
        }
    }

    /// `rules delete`: rules deleted, after asking.
    public struct RulesDelete: ToolCommand {
        public static let spec = CommandSpec(
            ["rules", "delete"], topic: .rules, summary: "Delete rules",
            discussion: "Deletes the rules, after asking. The connections they decided are decided by the other rules, or asked about. "
                + "Rules from a subscribed group can’t be deleted: turn them off with “guarddog rules disable”, or unsubscribe from "
                + "the group.",
            arguments: [.variadic("rule", "The rules: their IDs as “guarddog rules” lists them, or their names")],
            examples: [CommandExample("guarddog rules delete 5a3b1e00", "Delete a rule, after asking"),
                       CommandExample("guarddog rules delete 5a3b1e00 7c1d2e00 --yes", "Delete two rules without asking")],
            asksFirst: true,
            json: "{\"message\": \"…\", \"changed\": true, \"rules\": [the rules deleted]}.")

        public var rules: [String]

        public init(_ input: CommandInput) throws {
            rules = input.arguments
        }

        public func run(_ context: CommandContext) async throws {
            let filter = try await context.filter()
            let current = try await filter.rules()
            let library = try await filter.library()
            let settings = try await filter.settings()
            let found = try RulesSupport.rules(rules, in: current)
            for rule in found {
                guard let group = RulesSupport.subscribedGroup(of: rule, in: library) else { continue }
                throw CommandLineError(.failure, "\(RulesSupport.named(rule)) comes from the subscribed group “\(group.name)”: rules there can’t "
                                       + "be deleted. Turn it off instead (guarddog rules disable \(ToolLookup.shortID(rule.id))), or unsubscribe "
                                       + "from the group.")
            }
            let json = found.map { RulesRuleJSON($0, library: library, settings: settings, now: context.now) }
            let what = found.count == 1 ? "the rule \(RulesSupport.named(found[0]))" : CommandLineTool.count(found.count, "rule")
            if context.isDryRun {
                context.output.wouldChange("delete \(what)", json)
                return
            }
            try context.confirm(found.count == 1 ? "Delete the rule “\(found[0].sentence)”?" : "Delete \(found.count) rules?")
            try await filter.perform(.deleteRules(found.map(\.id)))
            let message = "Deleted \(what)."
            context.output.show(RulesChangeJSON(message: message, changed: true, rules: json), message)
        }
    }
}

/// Turning rules on or off, as the app's Turn On and Turn Off do: only the ones not already so are changed.
enum RulesSwitch {
    static func run(_ names: [String], on: Bool, context: CommandContext) async throws {
        let filter = try await context.filter()
        let current = try await filter.rules()
        let library = try await filter.library()
        let settings = try await filter.settings()
        let now = context.now
        let found = try RulesSupport.rules(names, in: current)
        let word = on ? "on" : "off"
        let changed = found.filter { $0.isEnabled != on }.map { rule -> Rule in
            var rule = rule
            rule.isEnabled = on
            return rule
        }
        let json = changed.map { RulesRuleJSON($0, library: library, settings: settings, now: now) }
        guard !changed.isEmpty else {
            let message = found.count == 1 ? "The rule is already \(word)." : "The \(found.count) rules are already \(word)."
            context.output.show(RulesChangeJSON(message: message, changed: false, rules: []), message)
            return
        }
        let what = changed.count == 1 ? "the rule \(RulesSupport.named(changed[0]))" : CommandLineTool.count(changed.count, "rule")
        if context.isDryRun {
            context.output.wouldChange("turn \(word) \(what)", json)
            return
        }
        try await filter.perform(.updateRules(changed))
        let unchanged = found.count - changed.count
        let rest = unchanged == 0 ? "" : "; \(unchanged) " + (unchanged == 1 ? "was" : "were") + " already \(word)"
        let message = "Turned \(word) \(what)\(rest)."
        context.output.show(RulesChangeJSON(message: message, changed: true, rules: json), message)
    }
}
