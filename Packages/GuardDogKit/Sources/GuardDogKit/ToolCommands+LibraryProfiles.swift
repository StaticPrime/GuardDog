import Foundation

// `guarddog profiles …`: the Profiles page, its editor, and the profile switch of Settings ▸ Profiles & Networks, from
// the command line. And `guarddog profile`, the command's first spelling, kept so scripts that use it keep working.

extension ToolCatalog {
    static var libraryProfileCommands: [any ToolCommand.Type] {
        [ToolCommands.ProfilesList.self, ToolCommands.ProfilesShow.self, ToolCommands.ProfilesUse.self, ToolCommands.ProfilesAdd.self,
         ToolCommands.ProfilesEdit.self, ToolCommands.ProfilesRename.self, ToolCommands.ProfilesDelete.self, ToolCommands.ProfilesLegacy.self]
    }
}

/// A profile, as the profiles commands write it with --json.
struct LibraryProfileItem: Codable, Equatable, Sendable {
    var id: UUID
    var name: String
    /// The mode while it's on: ask, allow or deny; as-set when it keeps the mode set for GuardDog.
    var mode: String
    var notes: String
    var isOn: Bool
    var ruleCount: Int
    /// The networks that turn it on when the Mac joins them.
    var turnedOnBy: [LibraryNetworkRef]
    var created: Date
    /// Its rules (`profiles show`).
    var rules: [LibraryRuleItem]?
}

/// A network, named.
struct LibraryNetworkRef: Codable, Equatable, Sendable {
    /// Its router's hardware address.
    var id: String
    var name: String
}

/// What `profiles list` writes with --json.
struct LibraryProfileList: Codable, Equatable, Sendable {
    /// The profile that's on; absent when none is.
    var activeProfileID: UUID?
    var profiles: [LibraryProfileItem]
}

/// What `profiles use` (and `profile`) write with --json.
struct LibraryProfileSwitch: Codable, Equatable, Sendable {
    /// Whether a profile was turned on or off; absent when nothing was asked to change.
    var changed: Bool?
    /// The profile that's on; absent when none is.
    var activeProfile: LibraryProfileItem?
}

/// What `profiles add`, `edit` and `rename` write with --json.
struct LibraryProfileChange: Codable, Equatable, Sendable {
    var changed: Bool
    var profile: LibraryProfileItem
}

/// What the profiles commands share.
enum LibraryProfiles {
    /// The library, the settings and the rules, as a profile command needs them.
    struct State {
        var library: RuleLibrary
        var settings: FilterSettings
        var rules: [Rule]

        static func read(_ filter: FilterConnection) async throws -> State {
            State(library: try await filter.library(), settings: try await filter.settings(), rules: try await filter.rules())
        }

        func item(_ profile: Profile, isOn: Bool? = nil, withRules: Bool = false) -> LibraryProfileItem {
            let own = rules.filter { $0.profileID == profile.id }
            return LibraryProfileItem(id: profile.id, name: profile.name, mode: LibraryTool.modeWord(profile.mode), notes: profile.notes,
                                      isOn: isOn ?? (settings.activeProfileID == profile.id), ruleCount: own.count,
                                      turnedOnBy: networks(turningOn: profile).map { LibraryNetworkRef(id: $0.id, name: $0.name) },
                                      created: profile.created, rules: withRules ? own.map(LibraryTool.ruleItem) : nil)
        }

        func networks(turningOn profile: Profile) -> [KnownNetwork] {
            library.networks.filter { $0.action == .activate(profile.id) }
        }
    }

    /// The words that turn every profile off, in place of a profile's name.
    static func meansNone(_ text: String) -> Bool {
        ["none", "off"].contains(text.trimmingCharacters(in: .whitespaces).lowercased())
    }

    /// What `profiles list` writes.
    static func list(_ state: State, context: CommandContext) {
        let profiles = state.library.profiles
        let value = LibraryProfileList(activeProfileID: state.library.profile(state.settings.activeProfileID)?.id,
                                       profiles: profiles.map { state.item($0) })
        context.output.show(value, listText(state, context: context))
    }

    private static func listText(_ state: State, context: CommandContext) -> String {
        let profiles = state.library.profiles
        guard !profiles.isEmpty else { return "There are no profiles. Make one with “guarddog profiles add <name>”." }
        let table = TextTable([.init("On"), .init("Name"), .init("Mode"), .init("Rules", .right), .init("Turned on by"), .init("ID")],
                              rows: profiles.map { profile in
            [state.settings.activeProfileID == profile.id ? "on" : "off", profile.name, LibraryTool.modeTitle(profile.mode),
             CommandLineTool.number(state.rules.count { $0.profileID == profile.id }),
             state.networks(turningOn: profile).map(\.name).joined(separator: ", "), ToolLookup.shortID(profile.id)]
        })
        let style = context.output.style
        return table.render(style: style) { _, column, text in column == 0 ? LibraryTool.stateCell(text, style: style) : text }
    }

    /// What turning a profile on (or every one off) did: "Presenting is on now: …".
    static func switchedText(_ profile: Profile?) -> String {
        guard let profile else { return "Every profile is off now: only the rules for every profile apply." }
        guard let mode = profile.mode else { return "\(profile.name) is on now: its rules apply, along with the rules for every profile." }
        return "\(profile.name) is on now: its rules apply, and the mode is \(mode.title) while it’s on."
    }

    /// Turns a profile on, or (nil) every profile off, as `profiles use` and `profile` do.
    static func use(_ target: String, context: CommandContext) async throws {
        let filter = try await context.filter()
        let state = try await State.read(filter)
        let wanted: Profile? = meansNone(target) ? nil : try LibraryTool.profile(target, in: state.library)
        let current = state.library.profile(state.settings.activeProfileID)
        let after = wanted.map { state.item($0, isOn: true) }
        guard current?.id != wanted?.id else {
            context.output.show(LibraryProfileSwitch(changed: false, activeProfile: after),
                                wanted.map { "\($0.name) is already on." } ?? "Every profile is already off.")
            return
        }
        if context.isDryRun {
            let sentence = if let wanted {
                "turn \(wanted.name) on" + (current.map { " (and \($0.name) off)" } ?? "")
            } else {
                "turn \(current?.name ?? "the profile") off, so no profile is on"
            }
            context.output.wouldChange(sentence, LibraryProfileSwitch(changed: true, activeProfile: after))
            return
        }
        try await filter.perform(.activateProfile(wanted?.id))
        context.output.show(LibraryProfileSwitch(changed: true, activeProfile: after), switchedText(wanted))
    }

    /// Saves a profile changed by `profiles edit` or `rename`, saying what changed.
    static func save(_ edited: Profile, from original: Profile, state: State, context: CommandContext, filter: FilterConnection) async throws {
        let isOn = state.settings.activeProfileID == original.id
        guard edited != original else {
            context.output.show(LibraryProfileChange(changed: false, profile: state.item(original)),
                                "Nothing to change: “\(original.name)” is already so.")
            return
        }
        if edited.name != original.name,
           LibraryTool.isTaken(edited.name, among: state.library.profiles.filter { $0.id != original.id }.map(\.name)) {
            throw CommandLineError(.failure, "There’s a profile named “\(edited.name)” already: give this one another name.")
        }
        var changes: [String] = []
        if edited.name != original.name { changes.append("it’s named “\(edited.name)” now") }
        if edited.mode != original.mode {
            changes.append(edited.mode.map { "the mode is \($0.title) while it’s on" } ?? "it keeps the mode set for GuardDog")
        }
        if edited.notes != original.notes { changes.append(edited.notes.isEmpty ? "it has no notes now" : "its notes are “\(edited.notes)”") }
        let value = LibraryProfileChange(changed: true, profile: state.item(edited))
        if context.isDryRun {
            context.output.wouldChange("change “\(original.name)”: \(CommandLineTool.list(changes))", value)
            return
        }
        try await filter.perform(.saveProfile(edited))
        var text = "Changed “\(original.name)”: \(CommandLineTool.list(changes))."
        if isOn, edited.mode != original.mode {
            text += " It’s on, so the mode is \((edited.mode ?? state.settings.mode).title) now."
        }
        context.output.show(value, text)
    }
}

extension ToolCommands {
    /// `profiles list`: the Profiles page.
    public struct ProfilesList: ToolCommand {
        public static let spec = CommandSpec(
            ["profiles", "list"], topic: .profiles, summary: "List the profiles: which is on, and their modes, rules and networks",
            discussion: "Each profile’s mode is the one it sets while it’s on, or As set when it keeps the mode set for GuardDog. Turned "
                + "on by names the networks that turn it on when the Mac joins them. Name a profile by its name or the ID shown.",
            examples: [CommandExample("guarddog profiles", "List the profiles"),
                       CommandExample("guarddog profiles list --json", "The profiles as JSON, for a script")],
            json: "{\"activeProfileID\", \"profiles\": [{\"id\", \"name\", \"mode\" (ask, allow, deny or as-set), \"notes\", \"isOn\", "
                + "\"ruleCount\", \"turnedOnBy\": [{\"id\", \"name\"}], \"created\"}]}; activeProfileID is absent when no profile is on.")

        public init(_ input: CommandInput) throws {}

        public func run(_ context: CommandContext) async throws {
            LibraryProfiles.list(try await LibraryProfiles.State.read(try await context.filter()), context: context)
        }
    }

    /// `profiles show`: a profile, its rules and the networks that turn it on.
    public struct ProfilesShow: ToolCommand {
        public static let spec = CommandSpec(
            ["profiles", "show"], topic: .profiles, summary: "Show a profile: its mode, rules and the networks that turn it on",
            arguments: [.required("profile", "The profile, by name or ID")],
            examples: [CommandExample("guarddog profiles show Presenting", "Presenting’s mode, rules and networks"),
                       CommandExample("guarddog profiles show \"Public Wi-Fi\" --json", "A profile with spaces in its name, as JSON")],
            json: "the profile as “profiles list” writes it, with \"rules\": [{\"id\", \"sentence\", \"action\", \"isEnabled\", "
                + "\"needsReview\", \"isTemporary\", \"until\", \"groupID\"}].")

        var target: String

        public init(_ input: CommandInput) throws {
            target = input.arguments[0]
        }

        public func run(_ context: CommandContext) async throws {
            let state = try await LibraryProfiles.State.read(try await context.filter())
            let profile = try LibraryTool.profile(target, in: state.library)
            context.output.show(state.item(profile, withRules: true), text(profile, state: state, context: context))
        }

        private func text(_ profile: Profile, state: LibraryProfiles.State, context: CommandContext) -> String {
            let isOn = state.settings.activeProfileID == profile.id
            let style = context.output.style
            let networks = state.networks(turningOn: profile).map(\.name)
            var rows = [("Profile", style.bold(profile.name)),
                         ("State", isOn ? style.green("On") : "Off"),
                         ("Mode", profile.mode.map { "\($0.title) while it’s on" } ?? "As set for GuardDog")]
            if !profile.notes.isEmpty { rows.append(("Notes", profile.notes.replacingOccurrences(of: "\n", with: " "))) }
            rows.append(("Turned on by", networks.isEmpty ? "No network" : networks.joined(separator: ", ")))
            rows.append(("Created", CommandLineTool.timestamp(profile.created, seconds: false, timeZone: context.timeZone)))
            rows.append(("ID", profile.id.uuidString.lowercased()))
            let rules = state.rules.filter { $0.profileID == profile.id }
            var text = CommandLineTool.table(rows) + "\n\n"
            if rules.isEmpty {
                text += "It has no rules of its own yet: while it’s on, only the rules for every profile apply."
            } else {
                text += "Its \(CommandLineTool.count(rules.count, "rule")), which \(rules.count == 1 ? "applies" : "apply") only while it’s on:\n"
                text += LibraryTool.rulesTable(rules, library: state.library, showsGroup: true, showsProfile: false, context: context)
            }
            return text
        }
    }

    /// `profiles use`: the Profile menu, in the toolbar, Filter ▸ Profiles and Settings ▸ Profiles & Networks.
    public struct ProfilesUse: ToolCommand {
        public static let spec = CommandSpec(
            ["profiles", "use"], topic: .profiles, summary: "Turn a profile on, or every profile off",
            discussion: "One profile is on at a time, or none: turning one on turns the one before off. Its rules apply along with "
                + "the rules for every profile, and its mode, if it sets one. none (or off) turns every profile off.",
            usage: "<profile>|none",
            arguments: [.variadic("profile", "The profile to turn on, by name or ID (quotes are optional); none turns every profile off")],
            examples: [CommandExample("guarddog profiles use Presenting", "Turn Presenting on"),
                       CommandExample("guarddog profiles use Public Wi-Fi", "Turn Public Wi-Fi on"),
                       CommandExample("guarddog profiles use none", "Turn every profile off")],
            changes: true,
            json: "{\"changed\", \"activeProfile\"}: the profile as “profiles list” writes it, absent when none is on.")

        var target: String

        public init(_ input: CommandInput) throws {
            // One profile: its name may come in pieces, as the old `profile` command took it.
            target = input.arguments.joined(separator: " ").trimmingCharacters(in: .whitespaces)
            guard !target.isEmpty else {
                throw CommandLineError(.misuse, "Name the profile to turn on, or none to turn every profile off.", command: Self.spec.path)
            }
        }

        public func run(_ context: CommandContext) async throws {
            try await LibraryProfiles.use(target, context: context)
        }
    }

    /// `profiles add`: New Profile.
    public struct ProfilesAdd: ToolCommand {
        public static let spec = CommandSpec(
            ["profiles", "add"], topic: .profiles, summary: "Make a profile",
            discussion: "A profile is a set of rules for a situation: at work, on a café’s Wi-Fi, while presenting. It can set the "
                + "mode too, while it’s on. A new profile has no rules: rules are filed in a profile from the Rules page, or "
                + "made in it by an alert answered while it’s on.",
            arguments: [.required("name", "The profile’s name")],
            options: [.value("mode", "<mode>", "The mode while it’s on", choices: LibraryTool.profileModeChoices, default: "as-set"),
                      .value("notes", "<text>", "Notes: when to use it"),
                      .flag("use", "Turn it on now")],
            examples: [CommandExample("guarddog profiles add Presenting --mode deny --notes \"Nothing new while the screen is shared\"",
                                      "A profile that denies silently whatever no rule covers"),
                       CommandExample("guarddog profiles add \"Public Wi-Fi\" --use", "Make a profile and turn it on")],
            changes: true,
            json: "{\"changed\": true, \"profile\"}: the profile as “profiles list” writes it.")

        var name: String
        var mode: FilterMode?
        var notes: String
        var use: Bool

        public init(_ input: CommandInput) throws {
            name = try LibraryTool.newName(input.arguments[0], what: "profile", usage: "guarddog profiles add <name>")
            mode = input.string("mode").flatMap(LibraryTool.profileMode)
            notes = input.string("notes")?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            use = input.has("use")
        }

        public func run(_ context: CommandContext) async throws {
            let filter = try await context.filter()
            let state = try await LibraryProfiles.State.read(filter)
            guard !LibraryTool.isTaken(name, among: state.library.profiles.map(\.name)) else {
                throw CommandLineError(.failure, "There’s a profile named “\(name)” already: give the new one another name.")
            }
            let profile = Profile(name: name, mode: mode, notes: notes, created: context.now)
            let value = LibraryProfileChange(changed: true, profile: state.item(profile, isOn: use))
            if context.isDryRun {
                context.output.wouldChange("add the profile “\(name)”" + (use ? " and turn it on" : ""), value)
                return
            }
            try await filter.perform(.saveProfile(profile))
            if use { try await filter.perform(.activateProfile(profile.id)) }
            var text = "Added the profile “\(name)”"
            text += mode.map { ", which sets the mode to \($0.title) while it’s on." } ?? "."
            text += use ? " It’s on now." : " Turn it on with “guarddog profiles use \(LibraryTool.typed(name))”."
            context.output.show(value, text)
        }
    }

    /// `profiles edit`: Edit Profile.
    public struct ProfilesEdit: ToolCommand {
        public static let spec = CommandSpec(
            ["profiles", "edit"], topic: .profiles, summary: "Change a profile’s name, mode or notes",
            discussion: "Give what to change. --mode as-set keeps the mode set for GuardDog while the profile is on; when the "
                + "profile is on, its new mode applies at once. --notes \"\" takes its notes away.",
            arguments: [.required("profile", "The profile, by name or ID")],
            options: [.value("name", "<name>", "Its new name"),
                      .value("mode", "<mode>", "The mode while it’s on", choices: LibraryTool.profileModeChoices),
                      .value("notes", "<text>", "Its notes: when to use it")],
            examples: [CommandExample("guarddog profiles edit Presenting --mode allow", "Allow silently what no rule covers while presenting"),
                       CommandExample("guarddog profiles edit Presenting --mode as-set --notes \"\"", "Keep GuardDog’s own mode, and no notes")],
            changes: true,
            json: "{\"changed\", \"profile\"}: the profile as “profiles list” writes it.")

        var target: String
        var name: String?
        var mode: FilterMode??
        var notes: String?

        public init(_ input: CommandInput) throws {
            target = input.arguments[0]
            name = try input.string("name").map { try LibraryTool.newName($0, what: "profile", usage: "--name <name>") }
            mode = input.string("mode").map(LibraryTool.profileMode)
            notes = input.string("notes")?.trimmingCharacters(in: .whitespacesAndNewlines)
            guard name != nil || mode != nil || notes != nil else {
                throw CommandLineError(.misuse, "Say what to change: --name, --mode or --notes.", command: Self.spec.path)
            }
        }

        public func run(_ context: CommandContext) async throws {
            let filter = try await context.filter()
            let state = try await LibraryProfiles.State.read(filter)
            let original = try LibraryTool.profile(target, in: state.library)
            var edited = original
            if let name { edited.name = name }
            if let mode { edited.mode = mode }
            if let notes { edited.notes = notes }
            try await LibraryProfiles.save(edited, from: original, state: state, context: context, filter: filter)
        }
    }

    /// `profiles rename`.
    public struct ProfilesRename: ToolCommand {
        public static let spec = CommandSpec(
            ["profiles", "rename"], topic: .profiles, summary: "Rename a profile",
            arguments: [.required("profile", "The profile, by name or ID"), .required("name", "Its new name")],
            examples: [CommandExample("guarddog profiles rename Presenting \"On Stage\"", "Call Presenting “On Stage”")],
            changes: true,
            json: "{\"changed\", \"profile\"}: the profile as “profiles list” writes it.")

        var target: String
        var name: String

        public init(_ input: CommandInput) throws {
            target = input.arguments[0]
            name = try LibraryTool.newName(input.arguments[1], what: "profile", usage: "guarddog profiles rename <profile> <name>")
        }

        public func run(_ context: CommandContext) async throws {
            let filter = try await context.filter()
            let state = try await LibraryProfiles.State.read(filter)
            let original = try LibraryTool.profile(target, in: state.library)
            var edited = original
            edited.name = name
            try await LibraryProfiles.save(edited, from: original, state: state, context: context, filter: filter)
        }
    }

    /// `profiles delete`: Delete… on the Profiles page.
    public struct ProfilesDelete: ToolCommand {
        public static let spec = CommandSpec(
            ["profiles", "delete"], topic: .profiles, summary: "Delete a profile and its rules",
            discussion: "The profile’s own rules are deleted with it: to keep them, move them to every profile first. Networks that "
                + "turn it on do nothing instead, and when it’s on, no profile is on afterwards.",
            arguments: [.required("profile", "The profile, by name or ID")],
            examples: [CommandExample("guarddog profiles delete Presenting", "Delete Presenting and its rules, after asking"),
                       CommandExample("guarddog profiles delete Presenting --yes", "The same, without asking")],
            asksFirst: true,
            json: "{\"deleted\"}: the profile as “profiles list” writes it, as it was.")

        var target: String

        public init(_ input: CommandInput) throws {
            target = input.arguments[0]
        }

        struct Deleted: Codable, Equatable, Sendable {
            var deleted: LibraryProfileItem
        }

        public func run(_ context: CommandContext) async throws {
            let filter = try await context.filter()
            let state = try await LibraryProfiles.State.read(filter)
            let profile = try LibraryTool.profile(target, in: state.library)
            let ruleCount = state.rules.count { $0.profileID == profile.id }
            let networks = state.networks(turningOn: profile)
            let isOn = state.settings.activeProfileID == profile.id
            let value = Deleted(deleted: state.item(profile))
            let what = "the profile “\(profile.name)”" + (ruleCount > 0 ? " and its \(CommandLineTool.count(ruleCount, "rule"))" : "")
            if context.isDryRun {
                context.output.wouldChange("delete \(what)", value)
                return
            }
            try context.confirm("Delete \(what)?")
            try await filter.perform(.deleteProfile(profile.id))
            var text = "Deleted \(what)."
            if isOn { text += " No profile is on now." }
            if !networks.isEmpty {
                let names = CommandLineTool.list(networks.map { LibraryTool.quoted($0.name) })
                text += " \(names) \(networks.count == 1 ? "does" : "do") nothing now when the Mac joins \(networks.count == 1 ? "it" : "them")."
            }
            if state.settings.unknownNetwork == .activate(profile.id) {
                text += " On a network GuardDog hasn’t seen, GuardDog does nothing now."
            }
            context.output.show(value, text)
        }
    }

    /// `profile`: the first spelling of `profiles`, kept so the scripts that use it keep working.
    public struct ProfilesLegacy: ToolCommand {
        public static let spec = CommandSpec(
            ["profile"], topic: .profiles, summary: "Show the profile that’s on, list them, or turn one on (none: every one off)",
            discussion: "The first spelling of “guarddog profiles”: profile shows the one that’s on, profile list lists them, profile "
                + "none turns every profile off, and profile <name> turns one on (its name in quotes or not).",
            usage: "[list|none|<name>]",
            arguments: [.variadic("name", "list, none, or the profile to turn on; nothing shows the one that’s on", optional: true)],
            examples: [CommandExample("guarddog profile", "Say which profile is on"),
                       CommandExample("guarddog profile Public Wi-Fi", "Turn Public Wi-Fi on")],
            changes: true,
            json: "as “profiles list” and “profiles use” write it; alone, {\"activeProfile\"}.",
            isHidden: true)

        var words: [String]

        public init(_ input: CommandInput) throws {
            words = input.arguments
            if !words.isEmpty, words.joined(separator: " ").trimmingCharacters(in: .whitespaces).isEmpty {
                throw CommandLineError(.misuse, "Name the profile to turn on.", command: Self.spec.path)
            }
        }

        public func run(_ context: CommandContext) async throws {
            if words.count == 1, words[0].lowercased() == "list" {
                guard !context.isDryRun else { throw CommandLineError(.misuse, "“guarddog profile list” doesn’t change anything, so it doesn’t take --dry-run.") }
                LibraryProfiles.list(try await LibraryProfiles.State.read(try await context.filter()), context: context)
                return
            }
            guard !words.isEmpty else {
                guard !context.isDryRun else { throw CommandLineError(.misuse, "“guarddog profile” alone doesn’t change anything, so it doesn’t take --dry-run.") }
                let state = try await LibraryProfiles.State.read(try await context.filter())
                let active = state.library.profile(state.settings.activeProfileID)
                context.output.show(LibraryProfileSwitch(activeProfile: active.map { state.item($0) }),
                                    CommandLineTool.activeProfileText(state.library, active: state.settings.activeProfileID))
                return
            }
            try await LibraryProfiles.use(words.joined(separator: " ").trimmingCharacters(in: .whitespaces), context: context)
        }
    }
}
