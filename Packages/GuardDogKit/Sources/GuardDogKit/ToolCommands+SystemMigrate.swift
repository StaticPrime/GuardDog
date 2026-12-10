import Foundation

// Moving from another firewall, from the command line: its backup read, merged with what GuardDog has, and put in place
// as a restore is, as File ▸ Import from Another Firewall… does in GuardDog.

extension ToolCommands {
    /// `migrate`: another firewall's backup brought into GuardDog.
    public struct SystemMigrate: ToolCommand {
        public static let spec = CommandSpec(
            ["migrate"], topic: .backups, summary: "Bring in another firewall’s rules, blocklists and settings",
            discussion: "Reads the backup another firewall for the Mac makes of everything it has (an .\(Migration.fileExtension) file) "
                + "and brings into GuardDog what GuardDog has a place for: the rules, their groups and profiles; the blocklists and "
                + "rule groups subscribed to at an address, and the blocklist entries turned off; and the settings: the mode, what "
                + "needs an administrator, alerts, the menu bar and the Monitor. What it leaves out is listed, with why.\n\n"
                + "It joins what GuardDog has. --merge says what happens to a rule GuardDog has for the same connections as an "
                + "imported one: it stays as it is (keep), it takes the imported rule’s action, priority and state (prefer-imported), "
                + "or every rule of your own goes and the imported ones take their place (replace). --only brings in some parts.\n\n"
                + "It asks first (--yes goes ahead), then for an administrator’s name and password, as a restore does: what was in "
                + "place is kept as before-restore, so “guarddog restore before-restore” undoes it. --dry-run says what it would "
                + "bring in and changes nothing. Your own settings (alerts, the menu bar, the Monitor) aren’t set under sudo.",
            usage: "<file> [<options>]",
            arguments: [.required("file", "The other firewall’s backup; - to read it from the input")],
            options: [
                .list("only", "<parts>", "Bring in only these parts (all three when not given)", choices: [
                    OptionSpec.Choice("rules", "Rules, their groups and profiles, and whether GuardDog’s macOS and iCloud groups are on"),
                    OptionSpec.Choice("lists", "Blocklists and rule groups subscribed to at an address, and the entries turned off"),
                    OptionSpec.Choice("settings", "The mode, what needs an administrator, alerts, the menu bar and the Monitor"),
                ]),
                .value("merge", "<policy>", "What happens to a rule GuardDog has for the same connections as an imported one", choices: [
                    OptionSpec.Choice("keep", "GuardDog’s rule stays as it is; the imported one is left out"),
                    OptionSpec.Choice("prefer-imported", "GuardDog’s rule takes the imported one’s action, priority and state"),
                    OptionSpec.Choice("replace", "Every rule and group of your own goes, and the imported ones take their place"),
                ], default: "keep"),
            ],
            examples: [CommandExample("guarddog migrate ~/Downloads/Backup.\(Migration.fileExtension) --dry-run",
                                      "See what it would bring in, changing nothing"),
                       CommandExample("guarddog migrate ~/Downloads/Backup.\(Migration.fileExtension)", "Bring it all in, keeping your own rules"),
                       CommandExample("guarddog migrate Backup.\(Migration.fileExtension) --only lists", "Only its blocklists and subscriptions"),
                       CommandExample("guarddog migrate Backup.\(Migration.fileExtension) --merge prefer-imported --yes",
                                      "The backup’s rules win, without being asked")],
            asksFirst: true,
            json: "{\"imported\": true, \"file\": \"…\", \"parts\": [\"rules\", \"lists\", \"settings\"], \"merge\": \"keep\", \"changes\": "
                + "[what it does, a line each], \"rules\": {\"added\", \"changed\", \"alreadyThere\", \"removed\", \"toReview\"}, \"groupsAdded\", "
                + "\"groupsRemoved\", \"groupsSwitched\", \"profilesAdded\", \"blocklistsAdded\", \"subscriptionsAdded\", \"listsAlreadyThere\", "
                + "\"listsSwitched\": [names], \"disabledEntriesAdded\": 0, \"settings\" and \"personalSettings\": [{\"key\", \"title\", "
                + "\"value\"}], \"leftOut\": [{\"part\", \"what\", \"why\"}]}. A dry run writes {\"dryRun\": true, \"wouldChange\": …} around it.")

        public var file: String
        public var parts: Set<Migration.Part>
        public var merge: MergePolicy

        public init(_ input: CommandInput) throws {
            file = (input.argument(0) ?? "").trimmingCharacters(in: .whitespaces)
            guard !file.isEmpty else { throw CommandLineError(.misuse, "Say which backup: guarddog migrate <file>.") }
            let named = input.strings("only").compactMap(Migration.Part.init(rawValue:))
            parts = named.isEmpty ? Set(Migration.Part.allCases) : Set(named)
            merge = switch input.string("merge") {
            case "prefer-imported": .preferImported
            case "replace": .replace
            default: .preferExisting
            }
        }

        struct SettingJSON: Encodable {
            var key: String
            var title: String
            var value: JSONValue

            init(_ setting: Migration.Setting) {
                key = setting.key
                title = setting.title
                value = setting.value
            }
        }

        struct RuleCounts: Encodable {
            var added: Int
            var changed: Int
            var alreadyThere: Int
            var removed: Int
            var toReview: Int
        }

        struct Report: Encodable {
            var imported: Bool
            var file: String
            var parts: [String]
            var merge: String
            var changes: [String]
            var rules: RuleCounts
            var groupsAdded: [String]
            var groupsRemoved: [String]
            var groupsSwitched: [String]
            var profilesAdded: [String]
            var blocklistsAdded: [String]
            var subscriptionsAdded: [String]
            var listsAlreadyThere: [String]
            var listsSwitched: [String]
            var disabledEntriesAdded: Int
            var settings: [SettingJSON]
            var personalSettings: [SettingJSON]
            var leftOut: [Migration.LeftOut]

            init(imported: Bool, file: String, plan: MigrationPlan, personal: [Migration.Setting], leftOut: [Migration.LeftOut]) {
                self.imported = imported
                self.file = file
                parts = Migration.Part.allCases.filter(plan.parts.contains).map(\.rawValue)
                merge = SystemMigrate.word(plan.policy)
                changes = plan.lines + personal.map(SystemMigrate.personalLine)
                rules = RuleCounts(added: plan.rulesAdded, changed: plan.rulesChanged, alreadyThere: plan.rulesAlreadyThere,
                                   removed: plan.rulesRemoved, toReview: plan.rulesToReview)
                groupsAdded = plan.groupsAdded
                groupsRemoved = plan.groupsRemoved
                groupsSwitched = plan.groupsSwitched
                profilesAdded = plan.profilesAdded
                blocklistsAdded = plan.blocklistsAdded
                subscriptionsAdded = plan.subscriptionsAdded
                listsAlreadyThere = plan.listsAlreadyThere
                listsSwitched = plan.listsSwitched
                disabledEntriesAdded = plan.disabledEntriesAdded
                settings = plan.settingsChanged.map(SettingJSON.init)
                personalSettings = personal.map(SettingJSON.init)
                self.leftOut = leftOut
            }
        }

        static func word(_ policy: MergePolicy) -> String {
            switch policy {
            case .preferExisting: "keep"
            case .preferImported: "prefer-imported"
            case .replace: "replace"
            }
        }

        static func personalLine(_ setting: Migration.Setting) -> String { "Sets your own “\(setting.title)” to \(setting.valueText)" }

        public func run(_ context: CommandContext) async throws {
            let shown = file == "-" ? "The backup on the input" : file
            let person = Self.person(context)
            let catalog = (try? LibraryBlocklists.catalog(context)) ?? []
            let migrationContext = MigrationContext.person(person, apps: context.environment.installedApps(), catalog: catalog, now: context.now)
            let migration: Migration
            do {
                migration = try Migration.read(try context.read(file == "-" ? "-" : SystemFiles.expanded(file)), context: migrationContext)
            } catch let error as CommandLineError {
                throw error
            } catch {
                throw CommandLineError(.failure, "\(shown) can’t be imported. \(error.localizedDescription)")
            }
            let filter = try await context.filter()
            let current: FilterBackup = try await filter.ask(.backup) { if case let .backup(backup) = $0 { backup } else { nil } }
            let plan = migration.plan(into: current, parts: parts, policy: merge, now: context.now)
            var leftOut = migration.leftOut.filter { parts.contains($0.part) }
            // Each person's own settings are kept in their preferences, which sudo can't reach.
            var personal: [Migration.Setting] = []
            var preferences: (store: any PreferencesStore, helper: HelperPreferences, app: AppPreferences, stored: [String: JSONValue])?
            if !plan.personalSettings.isEmpty {
                if context.environment.userID == 0 {
                    leftOut.append(Migration.LeftOut(
                        part: .settings, what: "Your own settings (\(plan.personalSettings.map(\.title).joined(separator: "; ")))",
                        why: "GuardDog keeps them for each person, which sudo can’t reach: import the backup in GuardDog to bring them in."))
                } else if let store = try? context.preferences() {
                    let helper = store.data(forKey: HelperPreferences.key).flatMap { try? JSONDecoder().decode(HelperPreferences.self, from: $0) }
                        ?? HelperPreferences()
                    let appData = store.data(forKey: AppPreferences.key)
                    let app = appData.flatMap { try? JSONDecoder().decode(AppPreferences.self, from: $0) } ?? AppPreferences()
                    let stored = appData.flatMap { try? JSONDecoder().decode([String: JSONValue].self, from: $0) } ?? [:]
                    preferences = (store, helper, app, stored)
                    personal = Migration.Setting.changing(plan.personalSettings, helper: helper, app: app)
                }
            }
            let width = SystemText.width(context)
            guard !plan.changesNothing || !personal.isEmpty else {
                let message = "Nothing to import: GuardDog has everything in \(file == "-" ? "the backup" : file) it can take."
                context.output.show(Report(imported: false, file: file, plan: plan, personal: personal, leftOut: leftOut),
                                    message + Self.leftOutText(leftOut, width: width))
                return
            }
            let preview = Self.previewText(plan, personal: personal, leftOut: leftOut, file: file, width: width)
            if context.isDryRun {
                context.output.text(preview)
                context.output.wouldChange("bring this in", Report(imported: false, file: file, plan: plan, personal: personal, leftOut: leftOut))
                return
            }
            if !context.output.isJSON, !context.options.yes { context.output.note(preview) }
            try context.confirm(merge == .replace ? "Replace your own rules and groups with the backup’s, and bring the rest in?"
                                : "Bring this into GuardDog?")
            if !plan.changesNothing {
                try await filter.asAdministrator(right: CommandLineTool.restoreRight, prompt: CommandLineTool.restorePrompt) { authorization in
                    try await filter.perform(.restore(plan.backup, authorization: authorization))
                }
            } else if !personal.isEmpty, !current.settings.security.allowsCommandLine {
                // The person's own settings alone: an administrator says yes to them, as to any change from guarddog.
                try await filter.unlock(prompt: ChangeKind.settings.prompt)
            }
            if let preferences, !personal.isEmpty { try Self.write(personal, to: preferences) }
            var message = "Imported from \(file == "-" ? "the input" : file):\n" + (plan.lines + personal.map(Self.personalLine)).map { "  " + $0 }.joined(separator: "\n")
            if !plan.changesNothing {
                message += "\n" + SystemText.paragraph("What was in place is kept as before-restore: “guarddog restore before-restore” puts it back.",
                                                       width: width)
            }
            context.output.show(Report(imported: true, file: file, plan: plan, personal: personal, leftOut: leftOut), message)
        }

        /// The person whose rules and settings these are: under sudo, the one who ran it.
        static func person(_ context: CommandContext) -> UInt32 {
            let userID = context.environment.userID
            if userID == 0, let sudo = context.environment.variables["SUDO_UID"].flatMap(UInt32.init), sudo != 0 { return sudo }
            return userID
        }

        /// The person's own settings written where GuardDog and GuardDog Helper keep them, telling both. GuardDog's own
        /// preferences are written field by field, so a choice an earlier GuardDog kept elsewhere isn't covered up.
        static func write(_ settings: [Migration.Setting],
                          to preferences: (store: any PreferencesStore, helper: HelperPreferences, app: AppPreferences, stored: [String: JSONValue])) throws {
            var helper = preferences.helper
            var app = preferences.app
            for setting in settings {
                setting.apply(to: &helper)
                setting.apply(to: &app)
            }
            let store = preferences.store
            if helper != preferences.helper {
                store.set(try JSONEncoder().encode(helper), forKey: HelperPreferences.key)
                store.announce(HelperPreferences.changedNotification.rawValue)
            }
            if app != preferences.app {
                var stored = preferences.stored
                let tree = SettingsKeys.displayTree(app)
                for setting in settings where setting.storage == .app {
                    guard let path = SettingsTable.item(setting.key)?.path else { continue }
                    stored[path] = SettingsKeys.value(at: path, in: tree) ?? .null
                }
                store.set(try JSONEncoder.sorted.encode(stored), forKey: AppPreferences.key)
                store.announce(AppPreferences.changedNotification.rawValue)
            }
        }

        /// What it would do, then what it leaves out.
        static func previewText(_ plan: MigrationPlan, personal: [Migration.Setting], leftOut: [Migration.LeftOut], file: String, width: Int?) -> String {
            let lines = plan.lines + personal.map(personalLine)
            let from = file == "-" ? "The backup on the input" : file
            return "\(from), as GuardDog would take it:\n" + lines.map { "  " + $0 }.joined(separator: "\n") + leftOutText(leftOut, width: width)
        }

        /// "\nLeft out:\n  …", or nothing.
        static func leftOutText(_ leftOut: [Migration.LeftOut], width: Int?) -> String {
            guard !leftOut.isEmpty else { return "" }
            // Each on its own lines, wrapped under itself.
            let items = leftOut.map { item in
                guard let width else { return "  " + item.sentence }
                return "  " + ToolHelp.wrap(item.sentence, width: width, indent: 4).dropFirst(4)
            }
            return "\nLeft out:\n" + items.joined(separator: "\n")
        }
    }
}
