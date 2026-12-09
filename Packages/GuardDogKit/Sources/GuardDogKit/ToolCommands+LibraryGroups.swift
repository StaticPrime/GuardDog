import Foundation

// `guarddog groups …`: the Rule Groups page, its New Group and Subscribe sheets, and a group's banner over its rules,
// from the command line.

extension ToolCatalog {
    static var libraryGroupCommands: [any ToolCommand.Type] {
        [ToolCommands.GroupsList.self, ToolCommands.GroupsShow.self, ToolCommands.GroupsAdd.self, ToolCommands.GroupsSubscribe.self,
         ToolCommands.GroupsEnable.self, ToolCommands.GroupsDisable.self, ToolCommands.GroupsUpdate.self, ToolCommands.GroupsEdit.self,
         ToolCommands.GroupsRename.self, ToolCommands.GroupsDelete.self]
    }
}

/// A rule group, as the groups commands write it with --json.
struct LibraryGroupItem: Codable, Equatable, Sendable {
    var id: UUID
    var name: String
    /// local (your own), factory (comes with GuardDog) or subscribed.
    var kind: String
    var isEnabled: Bool
    var notes: String
    var ruleCount: Int
    /// A subscribed group's address, and how its downloads went.
    var subscription: LibrarySubscriptionInfo?
    /// Whether a subscribed group's allow rules are left out, so only what it denies applies.
    var ignoresAllowRules: Bool?
    /// How many names and addresses a subscribed group denies, as a blocklist.
    var entryCount: Int?
    /// What a subscribed group says it is.
    var summary: String?
    var created: Date
    /// Its rules (`groups show`).
    var rules: [LibraryRuleItem]?
}

/// What `groups list` writes with --json.
struct LibraryGroupList: Codable, Equatable, Sendable {
    var groups: [LibraryGroupItem]
}

/// What `groups add`, `subscribe`, `edit` and `rename` write with --json.
struct LibraryGroupChange: Codable, Equatable, Sendable {
    var changed: Bool
    var group: LibraryGroupItem
}

/// What `groups enable` and `disable` write with --json: the groups named, as they are now, and those that changed.
struct LibraryGroupToggle: Codable, Equatable, Sendable {
    var groups: [LibraryGroupItem]
    var changed: [UUID]
}

/// What the groups commands share.
enum LibraryGroups {
    /// The library and the rules, as a group command needs them.
    struct State {
        var library: RuleLibrary
        var rules: [Rule]

        static func read(_ filter: FilterConnection) async throws -> State {
            State(library: try await filter.library(), rules: try await filter.rules())
        }

        func item(_ group: RuleGroup, withRules: Bool = false) -> LibraryGroupItem {
            let own = rules.filter { $0.groupID == group.id }
            let isRemote = group.isRemote
            return LibraryGroupItem(id: group.id, name: group.name, kind: LibraryTool.kindWord(group.kind), isEnabled: group.isEnabled,
                                    notes: group.notes, ruleCount: own.count, subscription: group.subscription.map(LibraryTool.subscriptionInfo),
                                    ignoresAllowRules: isRemote ? group.ignoresAllowRules : nil, entryCount: isRemote ? group.entryCount : nil,
                                    summary: isRemote && !group.summary.isEmpty ? group.summary : nil, created: group.created,
                                    rules: withRules ? own.map(LibraryTool.ruleItem) : nil)
        }

        func ruleCount(_ group: RuleGroup) -> Int { rules.count { $0.groupID == group.id } }
    }

    /// The groups named by words, as `LibraryTool.several` finds them.
    static func named(_ words: [String], in library: RuleLibrary) throws -> [RuleGroup] {
        try LibraryTool.several(words, in: library.groups, kind: "rule group", id: \.id, name: \.name)
    }

    /// Turns groups on or off, as their On box does, saying how each is now.
    static func setEnabled(_ words: [String], on: Bool, context: CommandContext) async throws {
        let filter = try await context.filter()
        let state = try await State.read(filter)
        let groups = try named(words, in: state.library)
        let changing = groups.filter { $0.isEnabled != on }
        let after = groups.map { group -> LibraryGroupItem in
            var group = group
            group.isEnabled = on
            return state.item(group)
        }
        let value = LibraryGroupToggle(groups: after, changed: changing.map(\.id))
        let word = on ? "on" : "off"
        if context.isDryRun, !changing.isEmpty {
            context.output.wouldChange("turn \(CommandLineTool.list(changing.map { LibraryTool.quoted($0.name) })) \(word)", value)
            return
        }
        for group in changing {
            var group = group
            group.isEnabled = on
            try await filter.perform(.saveGroup(group))
        }
        context.output.show(value, groups.map { group in
            group.isEnabled == on ? "\(group.name) is already \(word)." : "\(group.name) is \(word) now."
        }.joined(separator: "\n"))
    }

    /// Saves a group changed by `groups edit` or `rename`, saying what changed.
    static func save(_ edited: RuleGroup, from original: RuleGroup, state: State, context: CommandContext, filter: FilterConnection) async throws {
        guard edited != original else {
            context.output.show(LibraryGroupChange(changed: false, group: state.item(original)), "Nothing to change: “\(original.name)” is already so.")
            return
        }
        if edited.name != original.name,
           LibraryTool.isTaken(edited.name, among: state.library.groups.filter { $0.id != original.id }.map(\.name)) {
            throw CommandLineError(.failure, "There’s a group named “\(edited.name)” already: give this one another name.")
        }
        var changes: [String] = []
        if edited.name != original.name { changes.append("it’s named “\(edited.name)” now") }
        if edited.notes != original.notes { changes.append(edited.notes.isEmpty ? "it has no notes now" : "its notes are “\(edited.notes)”") }
        if let subscription = edited.subscription, let before = original.subscription {
            if subscription.url != before.url { changes.append("it comes from \(subscription.url.absoluteString) now, downloaded again at once") }
            if subscription.interval != before.interval { changes.append("it’s updated \(subscription.interval.title.lowercased())") }
        }
        if edited.ignoresAllowRules != original.ignoresAllowRules {
            changes.append(edited.ignoresAllowRules ? "its allow rules are ignored: only what it denies applies" : "its allow rules apply again")
        }
        let value = LibraryGroupChange(changed: true, group: state.item(edited))
        if context.isDryRun {
            context.output.wouldChange("change “\(original.name)”: \(CommandLineTool.list(changes))", value)
            return
        }
        try await filter.perform(.saveGroup(edited))
        context.output.show(value, "Changed “\(original.name)”: \(CommandLineTool.list(changes)).")
    }
}

extension ToolCommands {
    /// `groups list`: the Rule Groups page.
    public struct GroupsList: ToolCommand {
        public static let spec = CommandSpec(
            ["groups", "list"], topic: .lists, summary: "List the rule groups, their rules, and how subscribed ones update",
            discussion: "Kind says whether a group is your own, comes with GuardDog, or is subscribed to (with the server it comes "
                + "from). Updated says when a subscribed group was last downloaded, or that the last try failed, and why below.",
            examples: [CommandExample("guarddog groups", "List the rule groups"),
                       CommandExample("guarddog groups list --json", "The same, as JSON")],
            json: "{\"groups\": [{\"id\", \"name\", \"kind\" (local, factory or subscribed), \"isEnabled\", \"notes\", \"ruleCount\", "
                + "\"created\", and for a subscribed group \"subscription\": {\"url\", \"every\", \"lastUpdated\", \"lastChecked\", "
                + "\"lastError\"}, \"ignoresAllowRules\", \"entryCount\", \"summary\"}]}.")

        public init(_ input: CommandInput) throws {}

        public func run(_ context: CommandContext) async throws {
            let state = try await LibraryGroups.State.read(try await context.filter())
            let groups = state.library.groups
            context.output.show(LibraryGroupList(groups: groups.map { state.item($0) }), text(groups, state: state, context: context))
        }

        private func text(_ groups: [RuleGroup], state: LibraryGroups.State, context: CommandContext) -> String {
            guard !groups.isEmpty else {
                return "There are no rule groups. Make one with “guarddog groups add <name>”, or subscribe to one with “guarddog groups "
                    + "subscribe <address>”."
            }
            let style = context.output.style
            let table = TextTable([.init("On"), .init("Name"), .init("Kind"), .init("Rules", .right), .init("Updated"), .init("ID")],
                                  rows: groups.map { group in
                [group.isEnabled ? "on" : "off", group.name, LibraryTool.kind(group), CommandLineTool.number(state.ruleCount(group)),
                 group.subscription.map { LibraryTool.updated($0, now: context.now, timeZone: context.timeZone) } ?? "",
                 ToolLookup.shortID(group.id)]
            })
            var lines = [table.render(style: style) { _, column, text in
                switch column {
                case 0: LibraryTool.stateCell(text, style: style)
                case 4 where text.hasPrefix("Failed"): style.red(text)
                default: text
                }
            }]
            for group in groups {
                guard let subscription = group.subscription, let error = subscription.lastError else { continue }
                lines.append(style.red("“\(group.name)” couldn’t be updated: \(error)"))
            }
            return lines.joined(separator: "\n")
        }
    }

    /// `groups show`: a group's page, its banner and its rules.
    public struct GroupsShow: ToolCommand {
        public static let spec = CommandSpec(
            ["groups", "show"], topic: .lists, summary: "Show a rule group: what it is, how it updates, and its rules",
            arguments: [.required("group", "The group, by name or ID")],
            examples: [CommandExample("guarddog groups show \"Work Tools\"", "Work Tools and its rules"),
                       CommandExample("guarddog groups show \"Example Team Rules\" --json", "A subscribed group, as JSON")],
            json: "the group as “groups list” writes it, with \"rules\": [{\"id\", \"sentence\", \"action\", \"isEnabled\", \"needsReview\", "
                + "\"isTemporary\", \"until\", \"profileID\"}].")

        var target: String

        public init(_ input: CommandInput) throws {
            target = input.arguments[0]
        }

        public func run(_ context: CommandContext) async throws {
            let state = try await LibraryGroups.State.read(try await context.filter())
            let group = try LibraryTool.group(target, in: state.library)
            context.output.show(state.item(group, withRules: true), text(group, state: state, context: context))
        }

        private func text(_ group: RuleGroup, state: LibraryGroups.State, context: CommandContext) -> String {
            let style = context.output.style
            var rows = [("Group", style.bold(group.name)), ("State", group.isEnabled ? style.green("On") : "Off")]
            switch group.kind {
            case .local: rows.append(("Kind", "Your group"))
            case .factory: rows.append(("Kind", "Comes with GuardDog: its rules can be turned off, not changed"))
            case .remote: rows.append(("Kind", "Subscribed" + (group.subscription.map { ", " + $0.interval.title.lowercased() } ?? "")))
            }
            if let subscription = group.subscription {
                rows.append(("Address", subscription.url.absoluteString))
                let status = LibraryTool.status(subscription, now: context.now, timeZone: context.timeZone)
                rows.append(("Updated", subscription.lastError == nil ? status : style.red(status)))
                if subscription.lastUpdated != nil {
                    rows.append(("Denies", "\(CommandLineTool.count(group.entryCount, "name or address", "names and addresses")), as a blocklist"))
                }
                rows.append(("Allow rules", group.ignoresAllowRules ? "Ignored: only what it denies applies" : "Kept"))
                if !group.summary.isEmpty { rows.append(("About", group.summary)) }
            }
            if !group.notes.isEmpty { rows.append(("Notes", group.notes.replacingOccurrences(of: "\n", with: " "))) }
            rows.append(("ID", group.id.uuidString.lowercased()))
            let rules = state.rules.filter { $0.groupID == group.id }
            var text = CommandLineTool.table(rows) + "\n\n"
            if rules.isEmpty {
                text += group.isRemote && group.subscription?.lastUpdated == nil ? "It hasn’t been downloaded yet." : "It has no rules yet."
            } else {
                let count = CommandLineTool.count(rules.count, "rule")
                text += group.isRemote ? "Its \(count), as the file has them (each can be turned off, not changed):\n" : "Its \(count):\n"
                text += LibraryTool.rulesTable(rules, library: state.library, showsGroup: false, showsProfile: true, context: context)
            }
            return text
        }
    }

    /// `groups add`: New Group.
    public struct GroupsAdd: ToolCommand {
        public static let spec = CommandSpec(
            ["groups", "add"], topic: .lists, summary: "Make a rule group of your own",
            discussion: "A new group has no rules: rules are filed in it from the Rules page, or with the rules commands.",
            arguments: [.required("name", "The group’s name")],
            options: [.value("notes", "<text>", "Notes: what the group is for")],
            examples: [CommandExample("guarddog groups add \"Work Tools\" --notes \"Scripts and tools for work\"", "A group for work’s tools")],
            changes: true,
            json: "{\"changed\": true, \"group\"}: the group as “groups list” writes it.")

        var name: String
        var notes: String

        public init(_ input: CommandInput) throws {
            name = try LibraryTool.newName(input.arguments[0], what: "group", usage: "guarddog groups add <name>")
            notes = input.string("notes")?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        }

        public func run(_ context: CommandContext) async throws {
            let filter = try await context.filter()
            let state = try await LibraryGroups.State.read(filter)
            guard !LibraryTool.isTaken(name, among: state.library.groups.map(\.name)) else {
                throw CommandLineError(.failure, "There’s a group named “\(name)” already: give the new one another name.")
            }
            let group = RuleGroup(name: name, kind: .local, notes: notes, created: context.now)
            let value = LibraryGroupChange(changed: true, group: state.item(group))
            if context.isDryRun {
                context.output.wouldChange("add the group “\(name)”", value)
                return
            }
            try await filter.perform(.saveGroup(group))
            context.output.show(value, "Added the group “\(name)”. It has no rules yet.")
        }
    }

    /// `groups subscribe`: Subscribe to a Rule Group.
    public struct GroupsSubscribe: ToolCommand {
        public static let spec = CommandSpec(
            ["groups", "subscribe"], topic: .lists, summary: "Subscribe to a rule group on the web",
            discussion: "The group is a rule file on the web, in GuardDog’s own format or the JSON rule-group format (.lsrules) many "
                + "firewalls for the Mac share. GuardDog’s network filter downloads it over https from servers with publicly trusted "
                + "certificates, and again every hour, day or week. Its rules can be turned off one by one, but not changed. "
                + "--ignore-allow-rules keeps a list from letting anything through: only what it denies applies. Without --name, the "
                + "group is named after the file.",
            arguments: [.required("address", "The group’s https address")],
            options: [.value("name", "<name>", "Its name"),
                      .value("every", "<interval>", "How often it’s downloaded again", choices: LibraryTool.intervalChoices, default: "daily"),
                      .flag("ignore-allow-rules", "Leave its allow rules out: only what it denies applies"),
                      .value("notes", "<text>", "Notes: what the group is for")],
            examples: [CommandExample("guarddog groups subscribe https://rules.example.com/team.lsrules --name \"Team Rules\"",
                                      "Subscribe to a team’s rules, downloaded every day"),
                       CommandExample("guarddog groups subscribe https://lists.example.org/deny.json --every weekly --ignore-allow-rules",
                                      "Only what a group denies, downloaded every week")],
            changes: true,
            json: "{\"changed\", \"group\"}: the group as “groups list” writes it; changed is false when you’re subscribed to the address already.")

        var url: URL
        var name: String?
        var interval: UpdateInterval
        var ignoresAllowRules: Bool
        var notes: String

        public init(_ input: CommandInput) throws {
            url = try LibraryTool.address(input.arguments[0])
            name = try input.string("name").map { try LibraryTool.newName($0, what: "group", usage: "--name <name>") }
            interval = input.string("every").flatMap(UpdateInterval.init(rawValue:)) ?? .daily
            ignoresAllowRules = input.has("ignore-allow-rules")
            notes = input.string("notes")?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        }

        public func run(_ context: CommandContext) async throws {
            let filter = try await context.filter()
            let state = try await LibraryGroups.State.read(filter)
            if let existing = state.library.groups.first(where: { $0.subscription?.url == url }) {
                context.output.show(LibraryGroupChange(changed: false, group: state.item(existing)),
                                    "You’re subscribed to that address already: “\(existing.name)”.")
                return
            }
            let names = state.library.groups.map(\.name)
            if let name, LibraryTool.isTaken(name, among: names) {
                throw CommandLineError(.failure, "There’s a group named “\(name)” already: give the new one another name.")
            }
            let group = RuleGroup(name: name ?? LibraryTool.name(for: url, taken: names), kind: .remote, notes: notes,
                                  subscription: Subscription(url: url, interval: interval), ignoresAllowRules: ignoresAllowRules, created: context.now)
            let value = LibraryGroupChange(changed: true, group: state.item(group))
            if context.isDryRun {
                context.output.wouldChange("subscribe to “\(group.name)” at \(url.absoluteString)", value)
                return
            }
            try await filter.perform(.saveGroup(group))
            context.output.show(value, "Subscribed to “\(group.name)”, downloaded \(interval.title.lowercased()). GuardDog’s network filter "
                                + "downloads it now: “guarddog groups show \(LibraryTool.typed(group.name))” says how it went.")
        }
    }

    /// `groups enable`: a group's On box.
    public struct GroupsEnable: ToolCommand {
        public static let spec = CommandSpec(
            ["groups", "enable"], topic: .lists, summary: "Turn rule groups on",
            discussion: "A group that’s on lets its rules apply (those that are on themselves).",
            arguments: [.variadic("group", "The groups, by name or ID")],
            examples: [CommandExample("guarddog groups enable \"Work Tools\"", "Turn Work Tools on")],
            changes: true,
            json: "{\"groups\": [the groups as “groups list” writes them], \"changed\": [the IDs of those turned on]}.",
            aliases: [["groups", "on"]])

        var targets: [String]

        public init(_ input: CommandInput) throws {
            targets = input.arguments
        }

        public func run(_ context: CommandContext) async throws {
            try await LibraryGroups.setEnabled(targets, on: true, context: context)
        }
    }

    /// `groups disable`: a group's On box, unticked.
    public struct GroupsDisable: ToolCommand {
        public static let spec = CommandSpec(
            ["groups", "disable"], topic: .lists, summary: "Turn rule groups off, and their rules with them",
            discussion: "A group that’s off takes its rules with it. GuardDog’s own groups can be turned off, though not deleted.",
            arguments: [.variadic("group", "The groups, by name or ID")],
            examples: [CommandExample("guarddog groups disable \"Work Tools\"", "Turn Work Tools and its rules off"),
                       CommandExample("guarddog groups disable \"macOS Services\" \"iCloud Services\"", "Turn GuardDog’s own groups off")],
            changes: true,
            json: "{\"groups\": [the groups as “groups list” writes them], \"changed\": [the IDs of those turned off]}.",
            aliases: [["groups", "off"]])

        var targets: [String]

        public init(_ input: CommandInput) throws {
            targets = input.arguments
        }

        public func run(_ context: CommandContext) async throws {
            try await LibraryGroups.setEnabled(targets, on: false, context: context)
        }
    }

    /// `groups update`: Update Now and Update All on the Rule Groups page.
    public struct GroupsUpdate: ToolCommand {
        public static let spec = CommandSpec(
            ["groups", "update"], topic: .lists, summary: "Download subscribed rule groups again now",
            discussion: "With no group named, every subscribed group. guarddog waits for each download (up to a few minutes, or "
                + "until Ctrl-C) and says how each went; a group that couldn’t be downloaded keeps its last copy. Groups that are "
                + "off aren’t downloaded.",
            arguments: [.variadic("group", "The subscribed groups, by name or ID; none for every one", optional: true)],
            examples: [CommandExample("guarddog groups update", "Download every subscribed group now"),
                       CommandExample("guarddog groups update \"Example Team Rules\"", "Download one now")],
            changes: true,
            json: "{\"results\": [{\"id\", \"name\", \"kind\", \"result\" (updated, failed, downloading or off), \"entries\", \"rules\", "
                + "\"error\", \"checked\"}]}.")

        var targets: [String]

        public init(_ input: CommandInput) throws {
            targets = input.arguments
        }

        public func run(_ context: CommandContext) async throws {
            let filter = try await context.filter()
            let state = try await LibraryGroups.State.read(filter)
            let items = LibraryTool.subscriptions(state.library, rules: state.rules).filter { $0.ruleCount != nil }
            var chosen = items
            if !targets.isEmpty {
                let groups = try LibraryGroups.named(targets, in: state.library)
                if let local = groups.first(where: { !$0.isRemote }) {
                    throw CommandLineError(.failure, "“\(local.name)” isn’t subscribed to, so there’s nothing to download: only subscribed "
                                           + "groups are updated.")
                }
                chosen = groups.compactMap { group in items.first { $0.id == group.id } }
            } else if items.isEmpty {
                context.output.show(LibraryUpdateReport(results: []), "There are no subscribed rule groups to update. Subscribe to one with "
                                    + "“guarddog groups subscribe <address>”.")
                return
            }
            try await LibraryTool.download(chosen, everything: false, listCommand: "groups", context: context, filter: filter)
        }
    }

    /// `groups edit`: Edit Group.
    public struct GroupsEdit: ToolCommand {
        public static let spec = CommandSpec(
            ["groups", "edit"], topic: .lists, summary: "Change a rule group’s name, notes, or subscription",
            discussion: "Give what to change. A subscribed group’s address, how often it’s downloaded, and whether its allow rules "
                + "are ignored can change too; a new address is downloaded at once. GuardDog’s own groups keep their names.",
            arguments: [.required("group", "The group, by name or ID")],
            options: [.value("name", "<name>", "Its new name"),
                      .value("notes", "<text>", "Its notes: what it’s for"),
                      .value("url", "<address>", "A subscribed group’s new https address"),
                      .value("every", "<interval>", "How often a subscribed group is downloaded", choices: LibraryTool.intervalChoices),
                      .flag("ignore-allow-rules", "Leave a subscribed group’s allow rules out: only what it denies applies"),
                      .flag("keep-allow-rules", "Let a subscribed group’s allow rules apply again")],
            examples: [CommandExample("guarddog groups edit \"Example Team Rules\" --every hourly", "Download a group every hour"),
                       CommandExample("guarddog groups edit \"Work Tools\" --notes \"Only for the office\"", "Change a group’s notes")],
            changes: true,
            json: "{\"changed\", \"group\"}: the group as “groups list” writes it.")

        var target: String
        var name: String?
        var notes: String?
        var url: URL?
        var interval: UpdateInterval?
        var ignoresAllowRules: Bool?

        public init(_ input: CommandInput) throws {
            target = input.arguments[0]
            name = try input.string("name").map { try LibraryTool.newName($0, what: "group", usage: "--name <name>") }
            notes = input.string("notes")?.trimmingCharacters(in: .whitespacesAndNewlines)
            url = try input.string("url").map(LibraryTool.address)
            interval = input.string("every").flatMap(UpdateInterval.init(rawValue:))
            ignoresAllowRules = try input.oneOf(["ignore-allow-rules", "keep-allow-rules"]).map { $0 == "ignore-allow-rules" }
            guard name != nil || notes != nil || url != nil || interval != nil || ignoresAllowRules != nil else {
                throw CommandLineError(.misuse, "Say what to change: --name, --notes, --url, --every, --ignore-allow-rules or --keep-allow-rules.",
                                       command: Self.spec.path)
            }
        }

        public func run(_ context: CommandContext) async throws {
            let filter = try await context.filter()
            let state = try await LibraryGroups.State.read(filter)
            let original = try LibraryTool.group(target, in: state.library)
            if original.kind == .factory, name != nil {
                throw CommandLineError(.failure, "“\(original.name)” comes with GuardDog, so it keeps its name.")
            }
            if !original.isRemote, url != nil || interval != nil || ignoresAllowRules != nil {
                throw CommandLineError(.misuse, "“\(original.name)” isn’t subscribed to: --url, --every and the allow rules are for "
                                       + "subscribed groups.")
            }
            var edited = original
            if let name { edited.name = name }
            if let notes { edited.notes = notes }
            if var subscription = edited.subscription {
                if let url { subscription.url = url }
                if let interval { subscription.interval = interval }
                edited.subscription = subscription
            }
            if let ignoresAllowRules { edited.ignoresAllowRules = ignoresAllowRules }
            try await LibraryGroups.save(edited, from: original, state: state, context: context, filter: filter)
        }
    }

    /// `groups rename`.
    public struct GroupsRename: ToolCommand {
        public static let spec = CommandSpec(
            ["groups", "rename"], topic: .lists, summary: "Rename a rule group",
            discussion: "GuardDog’s own groups keep their names.",
            arguments: [.required("group", "The group, by name or ID"), .required("name", "Its new name")],
            examples: [CommandExample("guarddog groups rename \"Work Tools\" \"Office Tools\"", "Call Work Tools “Office Tools”")],
            changes: true,
            json: "{\"changed\", \"group\"}: the group as “groups list” writes it.")

        var target: String
        var name: String

        public init(_ input: CommandInput) throws {
            target = input.arguments[0]
            name = try LibraryTool.newName(input.arguments[1], what: "group", usage: "guarddog groups rename <group> <name>")
        }

        public func run(_ context: CommandContext) async throws {
            let filter = try await context.filter()
            let state = try await LibraryGroups.State.read(filter)
            let original = try LibraryTool.group(target, in: state.library)
            guard original.kind != .factory else { throw CommandLineError(.failure, "“\(original.name)” comes with GuardDog, so it keeps its name.") }
            var edited = original
            edited.name = name
            try await LibraryGroups.save(edited, from: original, state: state, context: context, filter: filter)
        }
    }

    /// `groups delete`: Delete… on the Rule Groups page.
    public struct GroupsDelete: ToolCommand {
        public static let spec = CommandSpec(
            ["groups", "delete"], topic: .lists, summary: "Delete a rule group and its rules",
            discussion: "A group’s rules are deleted with it: to keep them, move them out of the group first. Deleting a subscribed "
                + "group stops its updates. GuardDog’s own groups can be turned off (“guarddog groups disable”), not deleted.",
            arguments: [.required("group", "The group, by name or ID")],
            examples: [CommandExample("guarddog groups delete \"Work Tools\"", "Delete Work Tools and its rules, after asking"),
                       CommandExample("guarddog groups delete \"Example Team Rules\" --yes", "Unsubscribe from a group, without asking")],
            asksFirst: true,
            json: "{\"deleted\"}: the group as “groups list” writes it, as it was.")

        var target: String

        public init(_ input: CommandInput) throws {
            target = input.arguments[0]
        }

        struct Deleted: Codable, Equatable, Sendable {
            var deleted: LibraryGroupItem
        }

        public func run(_ context: CommandContext) async throws {
            let filter = try await context.filter()
            let state = try await LibraryGroups.State.read(filter)
            let group = try LibraryTool.group(target, in: state.library)
            guard group.kind != .factory else {
                throw CommandLineError(.failure, "“\(group.name)” comes with GuardDog, so it can be turned off but not deleted: "
                                       + "guarddog groups disable \(LibraryTool.typed(group.name)).")
            }
            let count = state.ruleCount(group)
            let rules = count == 0 ? "" : " and its \(CommandLineTool.count(count, "rule"))"
            let value = Deleted(deleted: state.item(group))
            if context.isDryRun {
                context.output.wouldChange("delete the group “\(group.name)”\(rules)", value)
                return
            }
            try context.confirm("Delete the group “\(group.name)”\(rules)?" + (group.isRemote ? " GuardDog stops updating it." : ""))
            try await filter.perform(.deleteGroup(group.id))
            context.output.show(value, "Deleted the group “\(group.name)”\(rules)." + (group.isRemote ? " GuardDog doesn’t update it any more." : ""))
        }
    }
}
