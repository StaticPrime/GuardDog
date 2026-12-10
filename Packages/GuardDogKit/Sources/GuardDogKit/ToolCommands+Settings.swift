import Foundation

// Every setting from the command line: the filter's, and the person's own preferences. `guarddog settings` lists every
// setting in GuardDog's Settings window, pane by pane; `get` shows some with what they do and the words they take;
// `set` changes them and `reset` puts them back. The filter's go through the filter, as Settings ▸ Security says;
// GuardDog Helper's and GuardDog's own are written to the defaults they share with guarddog, and they're told to read
// them again.

extension ToolCatalog {
    static var settingsCommands: [any ToolCommand.Type] {
        [ToolCommands.SettingsList.self, ToolCommands.SettingsGet.self, ToolCommands.SettingsSet.self, ToolCommands.SettingsReset.self]
    }

    static var settingsGroups: [CommandGroup] {
        [CommandGroup("settings", topic: .settings, summary: "Every setting in GuardDog’s Settings window: list, show, change and reset them",
                      discussion: "Each setting has a key: the network filter’s keep the ones they always had (mode, dns.isOn, "
                          + "security.locksRules), and GuardDog Helper’s and GuardDog’s own start with their pane (menuBar.iconStyle, "
                          + "monitor.mapStyle). “guarddog settings” lists them all, pane by pane.\n\n"
                          + "A change asks for an administrator’s name and password first, unless Settings ▸ Security lets guarddog "
                          + "make changes without asking (security.allowsCommandLine); then only what Settings ▸ Security locks asks, as "
                          + "in GuardDog. The filter’s settings are changed through the filter, and with sudo, guarddog changes them as "
                          + "an administrator. GuardDog Helper’s and GuardDog’s own are each person’s, so they’re changed without sudo, "
                          + "and GuardDog and GuardDog Helper pick a change up straight away.",
                      defaultCommand: "list")]
    }
}

extension ToolCommands {
    /// The panes `--pane` takes.
    static let settingsPaneChoices = SettingsPane.allCases.map { OptionSpec.Choice($0.word, $0.title) }

    /// `settings list`: every setting, pane by pane.
    public struct SettingsList: ToolCommand {
        public static let spec = CommandSpec(
            ["settings", "list"], topic: .settings, summary: "List every setting with its value, pane by pane",
            discussion: "Lists every setting in GuardDog’s Settings window: its key, its value as you’d type it, and what it does. "
                + "“guarddog settings get <key>” says more about one, and the words it takes.",
            options: [.value("pane", "<pane>", "Only the settings in this pane of GuardDog’s Settings window", choices: settingsPaneChoices),
                      .flag("changed", "Only the settings that aren’t as they start")],
            examples: [CommandExample("guarddog settings", "Every setting, pane by pane"),
                       CommandExample("guarddog settings --pane menu-bar", "How GuardDog shows itself in the menu bar"),
                       CommandExample("guarddog settings list --changed", "Only what was changed from how GuardDog starts")],
            json: "a list of settings, each {\"key\", \"value\", \"default\", \"pane\", \"summary\"}, with \"choices\" when it takes only some "
                + "words and \"readOnly\" when only GuardDog changes it.")

        public var pane: SettingsPane?
        public var changedOnly: Bool

        public init(_ input: CommandInput) throws {
            pane = input.string("pane").flatMap(SettingsPane.init(word:))
            changedOnly = input.has("changed")
        }

        public func run(_ context: CommandContext) async throws {
            let values = try await SettingsValues.read(context, filter: try await context.filter())
            let snapshot = SettingsSnapshot(values)
            let defaults = SettingsSnapshot(values.defaults)
            var items = SettingsTable.items.filter { snapshot.isListed($0) && (pane == nil || $0.pane == pane) }
            if let problem = values.personalProblem, items.contains(where: \.storage.isPersonal) {
                items.removeAll { $0.storage.isPersonal }
                guard !items.isEmpty else { throw problem }
                context.output.note("Only the filter’s settings are listed. \(problem.message)")
            }
            if changedOnly { items = items.filter { snapshot.value($0) != defaults.value($0) } }
            let inPane = pane.map { " in \($0.title)" } ?? ""
            context.output.show(items.map { SettingsOutput.json($0, snapshot, defaults: defaults) },
                                items.isEmpty ? "Every setting\(inPane) is as it starts." : SettingsOutput.table(items, snapshot, context: context))
        }
    }

    /// `settings get`: settings, with what they do and the words they take.
    public struct SettingsGet: ToolCommand {
        public static let spec = CommandSpec(
            ["settings", "get"], topic: .settings, summary: "Show settings: their values, what they do and the words they take",
            discussion: "Name a setting by its key (capitals don’t matter), a pane of GuardDog’s Settings window (alerts, menu-bar), "
                + "or the first part of some keys (dns, security) for every one under it.",
            arguments: [.variadic("key", "A setting’s key, a pane, or the first part of some keys")],
            examples: [CommandExample("guarddog settings get mode", "The mode, what it does, and the words it takes"),
                       CommandExample("guarddog settings get dns", "Every DNS setting"),
                       CommandExample("guarddog settings get menuBar.panelHotKey --json", "A keyboard shortcut, for a script")],
            json: "a list of settings, as “guarddog settings list” writes them.")

        public var targets: [SettingsLookup.Target]

        public init(_ input: CommandInput) throws {
            targets = try input.arguments.map(SettingsLookup.target)
        }

        public func run(_ context: CommandContext) async throws {
            let values = try await SettingsValues.read(context, filter: try await context.filter())
            let snapshot = SettingsSnapshot(values)
            let defaults = SettingsSnapshot(values.defaults)
            var items: [SettingsItem] = []
            var leftOut = false
            for target in targets {
                switch target {
                case let .item(item):
                    if item.storage.isPersonal, let problem = values.personalProblem { throw problem }
                    items.append(item)
                case let .group(_, group):
                    for item in group where snapshot.isListed(item) {
                        if item.storage.isPersonal, values.personalProblem != nil {
                            leftOut = true
                        } else {
                            items.append(item)
                        }
                    }
                }
            }
            items = items.reduce(into: []) { kept, item in if !kept.contains(where: { $0.key == item.key }) { kept.append(item) } }
            if let problem = values.personalProblem, leftOut {
                guard !items.isEmpty else { throw problem }
                context.output.note("Only the filter’s settings are shown. \(problem.message)")
            }
            let json = items.map { SettingsOutput.json($0, snapshot, defaults: defaults) }
            if items.count == 1, let item = items.first {
                context.output.show(json, SettingsOutput.detail(item, snapshot, defaults: defaults, context: context))
            } else {
                context.output.show(json, SettingsOutput.table(items, snapshot, context: context))
            }
        }
    }

    /// `settings set`: changes settings.
    public struct SettingsSet: ToolCommand {
        public static let spec = CommandSpec(
            ["settings", "set"], topic: .settings, summary: "Change settings",
            discussion: "Give each setting’s key and its value, as “guarddog settings” shows it: on or off, a number, one of the words "
                + "the setting takes, or JSON for a list or a structure. Several settings can be changed at once. A value a setting "
                + "can’t take is refused, saying what it takes, and nothing changes.\n\n"
                + "Some take more: a profile by its name; a time for filterSwitch (15m, or off until 2026-12-09 18:00); a country or "
                + "a place for monitor.myLocation; a keyboard shortcut such as ⌃⌥G or control-option-g; the panel’s widgets as a "
                + "list (denied, blocked, trafficRing wide); none to empty a list or a choice. Choosing monitor.myLocation turns "
                + "Location Services off for the map, as the Settings window does.",
            usage: "<key> <value> [<key> <value>…]",
            arguments: [.required("key", "The setting’s key: mode, dns.isOn, menuBar.iconStyle"),
                        .variadic("value", "Its value; then more keys and values, to change several")],
            examples: [CommandExample("guarddog settings set mode ask", "Ask about every connection no rule covers"),
                       CommandExample("guarddog settings set menuBar.iconStyle glyphAndChart menuBar.iconInColor on",
                                      "The shield with a chart of the traffic, in color"),
                       CommandExample("guarddog settings set menuBar.panelHotKey control-option-g", "Open the panel with ⌃⌥G in every app"),
                       CommandExample("guarddog settings set monitor.myLocation Switzerland", "Start the map’s lines in Switzerland"),
                       CommandExample("guarddog settings set autoAnswer \"deny after 2m\" --dry-run",
                                      "See what answering alerts by themselves would change")],
            changes: true,
            json: "the settings changed, as “guarddog settings list” writes them, each with \"previous\" and \"changed\".")

        /// A key, and the value typed for it.
        public struct Pair: Sendable {
            public var target: SettingsLookup.Target
            public var key: String
            public var value: String
        }

        public var pairs: [Pair]

        public init(_ input: CommandInput) throws {
            let words = input.arguments
            let keys = stride(from: 0, to: words.count, by: 2).map { words[$0] }
            var pairs: [(String, String)]
            if keys.allSatisfy(SettingsLookup.isKey) {
                if words.count % 2 == 1, let last = words.last {
                    throw CommandLineError(.misuse, "Give \(last) a value: \(Self.spec.usageLine).", command: Self.spec.path)
                }
                pairs = keys.indices.map { (words[$0 * 2], words[$0 * 2 + 1]) }
            } else {
                // A value with spaces, given without quotes, as the earlier guarddog took it.
                pairs = [(words[0], words.dropFirst().joined(separator: " "))]
            }
            self.pairs = try pairs.map { key, value in
                let target = try SettingsLookup.target(key)
                if case let .group(_, items) = target, SettingsLookup.filterStructure(key) == nil {
                    throw CommandLineError(.misuse, "“\(key)” names several settings: set them one at a time, such as \(items[0].key).")
                }
                return Pair(target: target, key: key, value: value)
            }
        }

        public func run(_ context: CommandContext) async throws {
            let filter = try await context.filter()
            var change = SettingsChange(before: try await SettingsValues.read(context, filter: filter), verb: .set)
            for pair in pairs {
                switch pair.target {
                case let .item(item):
                    try change.after.set(item, to: pair.value)
                    change.name(item)
                case let .group(_, items):
                    // A structure of the filter's, whole, as JSON: dns, security, advanced.
                    guard let path = SettingsLookup.filterStructure(pair.key) else { continue }
                    change.after.filter = try SettingsKeys.setting(path: path, to: pair.value, of: change.after.filter, named: path)
                    for item in items where item.storage == .filter { change.name(item, alone: false) }
                }
            }
            try await change.apply(context, filter: filter)
        }
    }

    /// `settings reset`: puts settings back as they start.
    public struct SettingsReset: ToolCommand {
        public static let spec = CommandSpec(
            ["settings", "reset"], topic: .settings, summary: "Put settings back as they start",
            discussion: "Name settings by their keys, a pane of GuardDog’s Settings window, or the first part of some keys (dns, "
                + "menuBar) for every one under it; or give --all for every setting, which asks first. A pane, a group or --all "
                + "leave hasChosenMode as it is, unless named: GuardDog would ask for the mode again.",
            usage: "<key>… | --all",
            arguments: [.variadic("key", "A setting’s key, a pane, or the first part of some keys", optional: true)],
            options: [.flag("all", "Every setting, but hasChosenMode")],
            examples: [CommandExample("guarddog settings reset menuBar.iconStyle", "The menu bar icon as it starts: the shield alone"),
                       CommandExample("guarddog settings reset notifications", "Every notification and sound setting"),
                       CommandExample("guarddog settings reset --all --dry-run", "See what putting every setting back would change")],
            asksFirst: true,
            json: "the settings put back, as “guarddog settings set” writes them.")

        public var targets: [SettingsLookup.Target]
        public var all: Bool

        public init(_ input: CommandInput) throws {
            all = input.has("all")
            if all, let key = input.argument(0) {
                throw CommandLineError(.misuse, "Give --all or the settings to put back, not both: “\(key)” and --all.")
            }
            guard all || !input.arguments.isEmpty else {
                throw CommandLineError(.misuse, "Name the settings to put back, or give --all: \(Self.spec.usageLine).", command: Self.spec.path)
            }
            targets = try input.arguments.map(SettingsLookup.target)
        }

        public func run(_ context: CommandContext) async throws {
            let filter = try await context.filter()
            let values = try await SettingsValues.read(context, filter: filter)
            var change = SettingsChange(before: values, verb: .reset)
            var leftOut = false
            // Every setting, or those under a pane or a key: all but the few kept, and the person's own when they can't be
            // reached (under sudo).
            func resetting(_ items: [SettingsItem]) throws {
                for item in items where !SettingsTable.keptByResets.contains(item.key) {
                    if item.storage.isPersonal, values.personalProblem != nil {
                        leftOut = true
                        continue
                    }
                    try change.after.reset(item)
                    change.name(item, alone: false)
                }
            }
            if all { try resetting(SettingsTable.items) }
            var groups: [String] = []
            for target in targets {
                switch target {
                case let .item(item):
                    try change.after.reset(item)
                    change.name(item)
                case let .group(name, items):
                    try resetting(items)
                    groups.append(name)
                }
            }
            if !all, !groups.isEmpty { change.scope = "in " + CommandLineTool.list(groups) }
            if let problem = values.personalProblem, leftOut {
                guard !change.named.isEmpty else { throw problem }
                context.output.note("Only the filter’s settings are put back. \(problem.message)")
            }
            try await change.apply(context, filter: filter, asking: all)
        }
    }
}

// MARK: Finding settings

/// The settings a key names.
public enum SettingsLookup {
    public enum Target: Sendable {
        /// One setting.
        case item(SettingsItem)
        /// A pane's settings, or those under a key ("dns", "menuBar").
        case group(String, [SettingsItem])
    }

    /// What a key typed names: a setting (apart from capitals), a pane, or the settings under a key.
    public static func target(_ typed: String) throws -> Target {
        let key = typed.trimmingCharacters(in: .whitespaces)
        if let item = SettingsTable.item(key) { return .item(item) }
        if let pane = SettingsPane(word: key) { return .group(pane.title, SettingsTable.items.filter { $0.pane == pane }) }
        let close = SettingsTable.items.filter { $0.key.caseInsensitiveCompare(key) == .orderedSame }
        if close.count == 1, let item = close.first { return .item(item) }
        let under = SettingsTable.items.filter { $0.key.lowercased().hasPrefix(key.lowercased() + ".") }
        if !under.isEmpty { return .group(key, under) }
        // A setting of GuardDog Helper's or GuardDog's own, typed without its pane: "iconStyle".
        let unprefixed = SettingsTable.items.filter { $0.storage.isPersonal && $0.path.caseInsensitiveCompare(key) == .orderedSame }
        let suggestion = unprefixed.first?.key
            ?? ToolParser.closest(to: key.lowercased(), among: SettingsTable.items.map(\.key) + SettingsPane.allCases.map(\.word))
        let hint = suggestion.map { " Did you mean “\($0)”?" } ?? ""
        throw CommandLineError(.misuse, "“\(key)” isn’t a setting.\(hint) Run “guarddog settings” to see them.")
    }

    /// Whether a word names a setting, a pane or some settings.
    static func isKey(_ word: String) -> Bool {
        (try? target(word)) != nil
    }

    /// The filter's structure a key names, set whole as JSON (dns, security, advanced); nil for anything else.
    static func filterStructure(_ key: String) -> String? {
        guard case let .object(tree) = SettingsKeys.displayTree(FilterSettings()) else { return nil }
        return tree.first { name, value in
            guard name.caseInsensitiveCompare(key.trimmingCharacters(in: .whitespaces)) == .orderedSame, case .object = value else { return false }
            return SettingsTable.items.contains { $0.storage == .filter && $0.path.hasPrefix(name + ".") }
        }?.key
    }
}

// MARK: Changing

/// A change to settings: what they were, what they'll be, and the settings named; written where each is kept.
struct SettingsChange {
    enum Verb { case set, reset }

    let before: SettingsValues
    var after: SettingsValues
    let verb: Verb
    /// The settings named, in the order named.
    private(set) var named: [SettingsItem] = []
    /// The keys of the settings named one by one, rather than with a pane, a group or --all: a change says when one of
    /// them was already as asked.
    private var namedAlone: Set<String> = []
    /// The panes and groups named, for saying their settings were already as they start: "in Menu Bar".
    var scope: String?

    init(before: SettingsValues, verb: Verb) {
        self.before = before
        after = before
        self.verb = verb
    }

    /// `alone`: named by its key, rather than with a pane, a group or --all.
    mutating func name(_ item: SettingsItem, alone: Bool = true) {
        if !named.contains(where: { $0.key == item.key }) { named.append(item) }
        if alone { namedAlone.insert(item.key) }
    }

    /// Does what GuardDog's own windows do with a change: choosing the mode marks it chosen, and choosing where the map's
    /// lines start turns Location Services off for the map.
    private mutating func finish() {
        if after.filter.mode != before.filter.mode, !named.contains(where: { $0.key == "hasChosenMode" }) {
            after.filter.hasChosenMode = true
        }
        let choosesPlace = after.app.myLocation != before.app.myLocation || (verb == .set && named.contains { $0.key == "monitor.myLocation" })
        if choosesPlace, after.personalProblem == nil, !named.contains(where: { $0.key == "monitor.usesLocationServices" }) {
            after.helper.usesLocationServices = false
        }
    }

    /// The settings that change, each once: a structure changed whole (an alert answering by itself) stands for its parts.
    func changedItems(_ old: SettingsSnapshot, _ new: SettingsSnapshot) -> [SettingsItem] {
        let changed = SettingsTable.items.filter { old.value($0) != new.value($0) }
        return changed.filter { item in !changed.contains { $0.storage == item.storage && item.path.hasPrefix($0.path + ".") } }
    }

    /// GuardDog's own preferences to write: those that change, and those named that aren't kept where guarddog reads
    /// them yet (GuardDog reads them over from where it kept them before the next time it opens; written, they stay).
    private var appFields: [String] {
        let old = SettingsKeys.displayTree(before.app)
        let new = SettingsKeys.displayTree(after.app)
        let given = Set(named.filter { $0.storage == .app }.map(\.path))
        return AppPreferences.CodingKeys.allCases.map(\.rawValue).filter { field in
            SettingsKeys.value(at: field, in: old) != SettingsKeys.value(at: field, in: new) || (given.contains(field) && before.storedApp[field] == nil)
        }
    }

    private var writesAutomaticUpdates: Bool {
        after.automaticUpdates != before.automaticUpdates
            || (!before.storesAutomaticUpdates && named.contains { $0.storage == .updates })
    }

    /// Says what would change, or changes it and says what changed. `asking`: asks first, for every setting at once.
    mutating func apply(_ context: CommandContext, filter: FilterConnection, asking: Bool = false) async throws {
        finish()
        let old = SettingsSnapshot(before)
        let new = SettingsSnapshot(after)
        let defaults = SettingsSnapshot(before.defaults)
        let changed = changedItems(old, new)
        // Those named by their keys that were already as asked: a pane's, a group's or every one's go unsaid.
        let unchanged = named.filter { item in
            namedAlone.contains(item.key) && !changed.contains { $0.key == item.key || (item.storage == $0.storage && item.path.hasPrefix($0.path + ".")) }
        }.filter { new.value($0) != nil }
        let json = changed.map { SettingsOutput.json($0, new, defaults: defaults, previous: old.value($0) ?? .null, changed: true) }
            + unchanged.map { SettingsOutput.json($0, new, defaults: defaults, previous: old.value($0) ?? .null, changed: false) }
        // The mode marked chosen goes with choosing it, unsaid.
        let shown = changed.filter { $0.key != "hasChosenMode" || named.contains { $0.key == "hasChosenMode" } || changed.count == 1 }
        guard !changed.isEmpty else {
            if !context.isDryRun { try await write(context, filter: filter) }
            context.output.show(json, alreadyText(unchanged, new))
            return
        }
        if context.isDryRun {
            context.output.wouldChange(wouldText(shown, new), json)
            return
        }
        if asking { try context.confirm("Put \(CommandLineTool.count(shown.count, "setting")) back as \(shown.count == 1 ? "it starts" : "they start")?") }
        try await write(context, filter: filter)
        var lines = [doneText(shown, old, new)]
        lines += unchanged.map { "\($0.key) is already \(new.values.text($0, new.value($0) ?? .null))." }
        context.output.show(json, lines.joined(separator: "\n"))
        for note in notes(changed) { context.output.note(note) }
    }

    /// Writes each change where it's kept: the filter's through the filter (an administrator asked, when it says one
    /// is needed), the person's own in the defaults GuardDog shares, telling GuardDog and GuardDog Helper. While
    /// Settings ▸ Security has guarddog ask before every change, the person's own ask an administrator too, first, so
    /// nothing changes unless one says yes.
    private func write(_ context: CommandContext, filter: FilterConnection) async throws {
        let changesPersonal = after.helper != before.helper || after.app != before.app || after.automaticUpdates != before.automaticUpdates
        if changesPersonal, !before.filter.security.allowsCommandLine, context.environment.userID != 0 {
            try await filter.unlock(prompt: ChangeKind.settings.prompt)
        }
        if after.filter != before.filter {
            var settings = after.filter
            // The profile that's on is switched as GuardDog switches it: the filter doesn't take it with the rest.
            settings.activeProfileID = before.filter.activeProfileID
            if settings != before.filter { try await filter.perform(.setSettings(settings)) }
            if after.filter.activeProfileID != before.filter.activeProfileID { try await filter.perform(.activateProfile(after.filter.activeProfileID)) }
        }
        let fields = appFields
        guard after.helper != before.helper || !fields.isEmpty || writesAutomaticUpdates else { return }
        let store = try context.preferences()
        if after.helper != before.helper {
            store.set(try JSONEncoder().encode(after.helper), forKey: HelperPreferences.key)
            // Turned off, where Location Services said the Mac is is forgotten at once, as GuardDog forgets it.
            if before.helper.usesLocationServices, !after.helper.usesLocationServices {
                store.set(nil as Data?, forKey: LocationServicesPlace.key)
                store.set(nil as Bool?, forKey: LocationServicesPlace.notAllowedKey)
                store.announce(LocationServicesPlace.changedNotification.rawValue)
            }
            store.announce(HelperPreferences.changedNotification.rawValue)
        }
        if !fields.isEmpty {
            var stored = before.storedApp
            let tree = SettingsKeys.displayTree(after.app)
            for field in fields { stored[field] = SettingsKeys.value(at: field, in: tree) ?? .null }
            store.set(try JSONEncoder.sorted.encode(stored), forKey: AppPreferences.key)
        }
        if writesAutomaticUpdates { store.set(after.automaticUpdates, forKey: AppPreferences.automaticUpdatesKey) }
        if !fields.isEmpty || writesAutomaticUpdates { store.announce(AppPreferences.changedNotification.rawValue) }
    }

    // MARK: What it says

    private func alreadyText(_ unchanged: [SettingsItem], _ new: SettingsSnapshot) -> String {
        guard !unchanged.isEmpty else {
            return verb == .reset ? "Every setting\(scope.map { " " + $0 } ?? "") is already as it starts." : "Nothing changed."
        }
        return unchanged.map { item in
            let value = new.values.text(item, new.value(item) ?? .null)
            return verb == .set ? "\(item.key) is already \(value)." : "\(item.key) is already as it starts: \(value)."
        }.joined(separator: "\n")
    }

    private func wouldText(_ changed: [SettingsItem], _ new: SettingsSnapshot) -> String {
        if verb == .reset, changed.count > 3 { return "put \(CommandLineTool.count(changed.count, "setting")) back as they start" }
        let parts = changed.map { "\($0.key) to \(new.values.text($0, new.value($0) ?? .null))" }
        return (verb == .set ? "set " : "put back ") + CommandLineTool.list(parts)
    }

    private func doneText(_ changed: [SettingsItem], _ old: SettingsSnapshot, _ new: SettingsSnapshot) -> String {
        if changed.count == 1, let item = changed.first {
            let value = new.values.text(item, new.value(item) ?? .null)
            return verb == .set ? "\(item.key) is now \(value)." : "\(item.key) is back to \(value), as it starts."
        }
        let rows = changed.map { item in
            [item.key, old.values.text(item, old.value(item) ?? .null, brief: true) + " → " + new.values.text(item, new.value(item) ?? .null, brief: true)]
        }
        let heading = verb == .set ? "Changed \(CommandLineTool.count(changed.count, "setting")):"
            : "Put \(CommandLineTool.count(changed.count, "setting")) back as they start:"
        return ([heading] + SettingsOutput.rows(rows).map { "  " + $0 }).joined(separator: "\n")
    }

    /// What else a person should know about a change.
    private func notes(_ changed: [SettingsItem]) -> [String] {
        var notes: [String] = []
        if changed.contains(where: { $0.key == "mode" }), let profile = after.library.profile(after.filter.activeProfileID), let mode = profile.mode {
            notes.append("The profile “\(profile.name)” is on, and sets the mode to \(mode.title) while it is.")
        }
        if before.filter.security.allowsCommandLine, !after.filter.security.allowsCommandLine {
            notes.append("guarddog asks for an administrator before each change again, as it starts.")
        }
        if changed.contains(where: { $0.key == "monitor.usesLocationServices" }), before.helper.usesLocationServices,
           !after.helper.usesLocationServices, !named.contains(where: { $0.key == "monitor.usesLocationServices" }) {
            notes.append("Location Services no longer places this Mac on the map, so the lines start at the place chosen.")
        }
        return notes
    }
}

// MARK: Writing

/// A setting as --json writes it.
struct SettingsJSON: Encodable {
    var key: String
    var value: JSONValue
    var `default`: JSONValue
    /// The pane's word: "menu-bar".
    var pane: String
    var summary: String
    var choices: [String]?
    /// Only GuardDog's Settings window changes it.
    var readOnly: Bool?
    /// What it was before a change.
    var previous: JSONValue?
    var changed: Bool?
}

/// How `guarddog settings` writes settings: a table, pane by pane; one in detail; as JSON.
enum SettingsOutput {
    static func json(_ item: SettingsItem, _ snapshot: SettingsSnapshot, defaults: SettingsSnapshot, previous: JSONValue? = nil,
                     changed: Bool? = nil) -> SettingsJSON {
        SettingsJSON(key: item.key, value: snapshot.value(item) ?? .null, default: defaults.value(item) ?? .null, pane: item.pane.word,
                     summary: item.summary, choices: item.choices.isEmpty ? nil : item.choices.map(\.name),
                     readOnly: item.readOnlyReason == nil ? nil : true, previous: previous, changed: changed)
    }

    /// The settings with their values and what they do, under their panes' names. What they do is cut to the terminal's
    /// width, and left out when there's no room for it.
    static func table(_ items: [SettingsItem], _ snapshot: SettingsSnapshot, context: CommandContext) -> String {
        let style = context.output.style
        let console = context.environment.console
        let values = items.map { snapshot.values.text($0, snapshot.value($0) ?? .null, brief: true) }
        let valueLimit = 28
        let keyWidth = items.map(\.key.count).max() ?? 0
        let valueWidth = min(values.map(\.count).max() ?? 0, valueLimit)
        let room = console.outputIsTerminal ? console.columns - (2 + keyWidth + 2 + valueWidth + 2) : nil
        let showsSummary = room.map { $0 >= 24 } ?? true
        var columns = [TextTable.Column(""), TextTable.Column("", limit: valueLimit)]
        if showsSummary { columns.append(TextTable.Column("", limit: room)) }
        let rows = zip(items, values).map { item, value in showsSummary ? [item.key, value, item.summary] : [item.key, value] }
        let rendered = TextTable(columns, rows: rows).render { _, column, text in column == 2 ? style.dim(text) : text }
        var lines: [String] = []
        var pane: SettingsPane?
        for (item, line) in zip(items, rendered.components(separatedBy: "\n").dropFirst()) {
            if item.pane != pane {
                if pane != nil { lines.append("") }
                lines.append(style.bold(item.pane.title))
                pane = item.pane
            }
            lines.append("  " + line)
        }
        return lines.joined(separator: "\n")
    }

    /// One setting: its value, what it does, where it is, how it starts, and the words it takes.
    static func detail(_ item: SettingsItem, _ snapshot: SettingsSnapshot, defaults: SettingsSnapshot, context: CommandContext) -> String {
        let style = context.output.style
        let console = context.environment.console
        let width = min(console.outputIsTerminal ? console.columns : 100, ToolHelp.widest)
        let values = snapshot.values
        let value = snapshot.value(item) ?? .null
        let start = values.text(item, SettingsValues.resetValue(item, defaults: defaults.values))
        var lines = ["\(style.bold(item.key)) = \(values.text(item, value))"]
        var about = ToolHelp.sentence(item.summary) + " In Settings ▸ \(item.pane.title); it starts as \(start)."
        if item.key.hasPrefix("autoAnswer."), snapshot.value(item) == nil { about += " It’s used once autoAnswer is on." }
        lines.append(ToolHelp.wrap(about, width: width, indent: 2))
        if !item.choices.isEmpty {
            lines.append("")
            lines += rows(item.choices.map { [$0.name, $0.summary] }).map { "  " + $0 }
        }
        return lines.joined(separator: "\n")
    }

    /// Rows of text in columns, without headers.
    static func rows(_ rows: [[String]]) -> [String] {
        Array(TextTable(rows.first.map { $0.map { _ in TextTable.Column("") } } ?? [], rows: rows).render().components(separatedBy: "\n").dropFirst())
    }
}
