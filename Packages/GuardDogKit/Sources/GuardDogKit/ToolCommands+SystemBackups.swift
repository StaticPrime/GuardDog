import Foundation

// Backing up and restoring, from the command line: File ▸ Back Up… and File ▸ Restore…, and the backups GuardDog's
// network filter makes by itself once a day.

extension ToolCommands {
    /// `backup`: everything the filter decides by, saved to a file.
    public struct SystemBackup: ToolCommand {
        public static let spec = CommandSpec(
            ["backup"], topic: .backups, summary: "Save the rules, groups, blocklists, profiles and settings to a file",
            discussion: "Saves everything GuardDog decides by to a .guarddogbackup file, as File ▸ Back Up… does: every rule, group, "
                + "blocklist, profile, network and setting. Subscribed groups’ rules aren’t kept: they’re downloaded again. With no "
                + "file, the backup goes in the current folder as “GuardDog Backup <date>.guarddogbackup” (in a folder given, the same "
                + "name); - writes it to the output. “guarddog restore” puts it back.",
            arguments: [.optional("file", "Where to save it: a file, a folder, or - for the output")],
            examples: [CommandExample("guarddog backup", "Save a backup in the current folder, named for today"),
                       CommandExample("guarddog backup ~/Documents/guarddog.guarddogbackup", "Save it as this file"),
                       CommandExample("guarddog backup -", "Write it to the output, to send somewhere else")],
            json: "{\"file\": \"…\", \"created\": \"…\", \"appVersion\": \"…\", \"contents\": {\"rules\": 12, \"groups\": 3, \"blocklists\": 2, "
                + "\"profiles\": 2, \"networks\": 1}}; with - the output is the backup itself.")

        /// The file, the folder, or "-"; nil for a file named for the day in the current folder.
        public var file: String?

        public init(_ input: CommandInput) throws {
            file = input.argument(0)
            if file?.trimmingCharacters(in: .whitespaces).isEmpty == true {
                throw CommandLineError(.misuse, "Give the file a name: guarddog backup <file>.")
            }
        }

        struct Report: Encodable {
            var file: String
            var created: Date
            var appVersion: String
            var contents: SystemBackupContents
        }

        /// "GuardDog Backup 2026-12-09.guarddogbackup", as File ▸ Back Up… names it.
        static func defaultName(for date: Date, timeZone: TimeZone) -> String {
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.calendar = Calendar(identifier: .gregorian)
            formatter.timeZone = timeZone
            formatter.dateFormat = "yyyy-MM-dd"
            return "GuardDog Backup \(formatter.string(from: date)).\(FilterBackup.fileExtension)"
        }

        public func run(_ context: CommandContext) async throws {
            let filter = try await context.filter()
            let backup: FilterBackup = try await filter.ask(.backup) { if case let .backup(backup) = $0 { backup } else { nil } }
            let data: Data
            do {
                data = try backup.encoded()
            } catch {
                throw CommandLineError(.failure, "The backup couldn’t be made: \(error.localizedDescription)")
            }
            let summary = CommandLineTool.backupSummary(backup)
            if file == "-" {
                // The backup is the output (it's JSON already); what it holds goes beside it.
                context.output.data(data + Data("\n".utf8))
                if !context.output.isJSON { context.output.note("Backed up \(summary) to the output.") }
                return
            }
            let path = SystemFiles.destination(file, name: Self.defaultName(for: backup.created, timeZone: context.timeZone))
            try context.write(data, to: path)
            context.output.show(Report(file: path, created: backup.created, appVersion: backup.appVersion, contents: SystemBackupContents(backup)),
                                "Backed up \(summary) to \(path).")
        }
    }

    /// `backups`: the backups the filter makes by itself.
    public struct SystemBackups: ToolCommand {
        public static let spec = CommandSpec(
            ["backups"], topic: .backups, summary: "List the backups GuardDog makes by itself, once a day",
            discussion: "GuardDog’s network filter backs itself up once a day and keeps the last \(BackupStore.kept), and keeps what was in "
                + "place before the last restore (“before-restore”), so a restore can be undone. Each is listed by the name "
                + "“guarddog restore” takes: the day it was made, or before-restore.",
            examples: [CommandExample("guarddog backups", "List them, newest first"),
                       CommandExample("guarddog backups --json", "The same, as JSON")],
            json: "a list, newest first: [{\"name\": \"2026-12-08\", \"file\": \"GuardDog 2026-12-08.guarddogbackup\", \"created\": \"…\", "
                + "\"size\": 48120, \"beforeRestore\": false}].",
            aliases: [["backups", "list"]])

        public init(_ input: CommandInput) throws {}

        struct Item: Encodable {
            var name: String
            var file: String
            var created: Date
            var size: Int
            var beforeRestore: Bool

            init(_ info: BackupInfo) {
                name = SystemBackupNames.name(of: info)
                file = info.name
                created = info.created
                size = info.size
                beforeRestore = info.isBeforeRestore
            }
        }

        public func run(_ context: CommandContext) async throws {
            let filter = try await context.filter()
            let backups = try await SystemBackupNames.list(filter)
            let items = backups.map(Item.init)
            guard !items.isEmpty else {
                context.output.show(items, "There are no backups yet: GuardDog makes its first one a while after its network filter starts.")
                return
            }
            let style = context.output.style
            let timeZone = context.timeZone
            var columns = [TextTable.Column("Name"), TextTable.Column("Made"), TextTable.Column("Size", .right)]
            let marksBefore = items.contains(where: \.beforeRestore)
            if marksBefore { columns.append(TextTable.Column("")) }
            let table = TextTable(columns, rows: items.map { item in
                var row = [item.name, CommandLineTool.timestamp(item.created, seconds: false, timeZone: timeZone), SystemText.bytes(item.size)]
                if marksBefore { row.append(item.beforeRestore ? "What was in place before the last restore" : "") }
                return row
            })
            let rendered = table.render(style: style) { _, column, text in column == 0 ? style.bold(text) : text }
            context.output.show(items, rendered + "\n\n" + SystemText.paragraph(
                "GuardDog backs itself up once a day and keeps the last \(BackupStore.kept). “guarddog restore <name>” puts one back.",
                width: SystemText.width(context)))
        }
    }

    /// `restore`: a backup put in place of the rules and settings, with an administrator's say-so, as File ▸ Restore… does.
    public struct SystemRestore: ToolCommand {
        public static let spec = CommandSpec(
            ["restore"], topic: .backups, summary: "Replace the rules and settings with a backup’s",
            discussion: "Restoring replaces every rule, group, blocklist, profile and setting with the backup’s, as File ▸ Restore… "
                + "does. Give a backup file, the name of one GuardDog made by itself (as “guarddog backups” lists them), or - to read "
                + "one from the input. It asks first (--yes goes ahead), then for an administrator’s name and password. What was in "
                + "place is kept as before-restore, so “guarddog restore before-restore” undoes it; subscriptions are downloaded "
                + "again. --dry-run says what the backup holds and what it would replace.",
            arguments: [.required("backup", "A backup file, the name of one of GuardDog’s own backups, or - for the input")],
            examples: [CommandExample("guarddog restore ~/Documents/guarddog.guarddogbackup", "Put a backup file back"),
                       CommandExample("guarddog restore 2026-12-08", "Put back the backup GuardDog made on 8 December"),
                       CommandExample("guarddog restore before-restore", "Undo the last restore"),
                       CommandExample("guarddog restore 2026-12-08 --dry-run", "See what it would replace, changing nothing")],
            asksFirst: true,
            json: "{\"restored\": true, \"backup\": {\"source\": \"file\", \"file\": \"…\", \"created\": \"…\", \"appVersion\": \"…\", "
                + "\"mode\": \"ask\", \"contents\": {\"rules\": 12, …}}, \"replaced\": {\"rules\": 14, …}}; \"source\" is \"file\", \"input\" "
                + "or \"kept\", and one of GuardDog’s own has its \"name\" and \"size\" in place of the file and what it holds. A dry run "
                + "writes {\"dryRun\": true, \"wouldChange\": …} around it.")

        /// A file, "-", or the name of one of the filter's own backups.
        public var source: String

        public init(_ input: CommandInput) throws {
            source = (input.argument(0) ?? "").trimmingCharacters(in: .whitespaces)
            guard !source.isEmpty else { throw CommandLineError(.misuse, "Say which backup: guarddog restore <file or name>.") }
        }

        /// The backup to put in place.
        enum Chosen: Sendable {
            case file(FilterBackup, path: String)
            case input(FilterBackup)
            /// One of the filter's own.
            case kept(BackupInfo)
        }

        /// A backup, as a restore says it.
        struct Described: Encodable {
            /// "file", "input" or "kept".
            var source: String
            var file: String?
            var name: String?
            var created: Date
            var appVersion: String?
            var size: Int?
            /// What it holds; nil for one of GuardDog's own, which the filter keeps.
            var contents: SystemBackupContents?
            var mode: String?
        }

        struct Report: Encodable {
            var restored: Bool
            var backup: Described
            var replaced: SystemBackupContents
        }

        public func run(_ context: CommandContext) async throws {
            let filter = try await context.filter()
            let chosen = try await choose(filter, context)
            let current: FilterBackup = try await filter.ask(.backup) { if case let .backup(backup) = $0 { backup } else { nil } }
            let described = Self.describe(chosen)
            let replaced = SystemBackupContents(current)
            if context.isDryRun {
                context.output.text(Self.dryRunText(chosen, current: current, timeZone: context.timeZone, width: SystemText.width(context)))
                context.output.wouldChange("replace them all with the backup’s", Report(restored: false, backup: described, replaced: replaced))
                return
            }
            try context.confirm("Replace every rule, group, blocklist, profile and setting with the backup’s?")
            try await filter.asAdministrator(right: CommandLineTool.restoreRight, prompt: CommandLineTool.restorePrompt) { authorization in
                switch chosen {
                case let .file(backup, _), let .input(backup): try await filter.perform(.restore(backup, authorization: authorization))
                case let .kept(info): try await filter.perform(.restoreBackup(info.name, authorization: authorization))
                }
            }
            let undo = "What was in place is kept as before-restore: “guarddog restore before-restore” puts it back."
            context.output.show(Report(restored: true, backup: described, replaced: replaced),
                                Self.restoredText(chosen, timeZone: context.timeZone) + "\n" + SystemText.paragraph(undo, width: SystemText.width(context)))
        }

        /// The backup a person named: "-" for the input, a file there is, else one of the filter's own by its name.
        func choose(_ filter: FilterConnection, _ context: CommandContext) async throws -> Chosen {
            if source == "-" {
                return .input(try Self.read(context.read("-"), named: "The input"))
            }
            let path = SystemFiles.expanded(source)
            if SystemFiles.isFile(path) {
                return .file(try Self.read(context.read(path), named: source), path: source)
            }
            let kept = try await SystemBackupNames.list(filter)
            if let info = SystemBackupNames.find(source, in: kept) { return .kept(info) }
            if SystemFiles.isFolder(path) {
                throw CommandLineError(.failure, "\(source) is a folder: give a backup file in it, or one of GuardDog’s own backups by name.")
            }
            if source.contains("/") || source.lowercased().hasSuffix("." + FilterBackup.fileExtension) {
                throw CommandLineError(.failure, "There’s no file \(source). Give a backup file, or one of GuardDog’s own backups by name.")
            }
            let names = kept.map { "“\(SystemBackupNames.name(of: $0))”" }
            let hint = names.isEmpty ? "GuardDog hasn’t made one yet." : "GuardDog keeps \(CommandLineTool.list(names))."
            throw CommandLineError(.failure, "There’s no backup “\(source)”, and no file by that name. \(hint)")
        }

        /// A backup read from a file, or why it can't be restored.
        static func read(_ data: Data, named name: String) throws -> FilterBackup {
            do {
                return try FilterBackup.read(data)
            } catch {
                throw CommandLineError(.failure, "\(name) can’t be restored. \(error.localizedDescription)")
            }
        }

        static func describe(_ chosen: Chosen) -> Described {
            switch chosen {
            case let .file(backup, path):
                Described(source: "file", file: path, created: backup.created, appVersion: backup.appVersion, contents: SystemBackupContents(backup),
                          mode: CommandLineTool.modeWord(backup.settings.mode))
            case let .input(backup):
                Described(source: "input", created: backup.created, appVersion: backup.appVersion, contents: SystemBackupContents(backup),
                          mode: CommandLineTool.modeWord(backup.settings.mode))
            case let .kept(info):
                Described(source: "kept", name: SystemBackupNames.name(of: info), created: info.created, size: info.size)
            }
        }

        /// What a dry run says, before "Would replace them all…": the backup, what it holds, and what's in place.
        static func dryRunText(_ chosen: Chosen, current: FilterBackup, timeZone: TimeZone, width: Int?) -> String {
            let made = { (date: Date) in CommandLineTool.timestamp(date, seconds: false, timeZone: timeZone) }
            var lines: [String] = []
            switch chosen {
            case let .file(backup, _), let .input(backup):
                let from = if case let .file(_, path) = chosen { path } else { "The input" }
                lines.append("\(from): a backup made \(made(backup.created)) by GuardDog \(backup.appVersion).")
                lines.append("It holds \(contentsText(backup)), and its settings (the mode: \(backup.settings.mode.title)).")
            case let .kept(info):
                let what = info.isBeforeRestore ? "What was in place before the last restore" : "The backup GuardDog made by itself"
                lines.append("\(what), \(made(info.created)) (\(SystemText.bytes(info.size))). GuardDog’s network filter keeps it, so "
                             + "what it holds shows once it’s restored.")
            }
            lines.append("In place now: \(contentsText(current)), and the settings (the mode: \(current.settings.mode.title)).")
            return lines.map { SystemText.paragraph($0, width: width) }.joined(separator: "\n")
        }

        /// "Restored 12 rules, 3 groups, 2 blocklists and 2 profiles from backup.guarddogbackup."
        static func restoredText(_ chosen: Chosen, timeZone: TimeZone) -> String {
            switch chosen {
            case let .file(backup, path): "Restored \(CommandLineTool.backupSummary(backup)) from \(path)."
            case let .input(backup): "Restored \(CommandLineTool.backupSummary(backup)) from the input."
            case let .kept(info):
                info.isBeforeRestore ? "Restored what was in place before the last restore."
                    : "Restored the backup GuardDog made \(CommandLineTool.timestamp(info.created, seconds: false, timeZone: timeZone))."
            }
        }

        /// "12 rules, 3 groups, 2 blocklists, 2 profiles and 1 network".
        static func contentsText(_ backup: FilterBackup) -> String {
            let library = backup.library
            return CommandLineTool.list([CommandLineTool.count(backup.rules.count, "rule"), CommandLineTool.count(library.groups.count, "group"),
                                         CommandLineTool.count(library.blocklists.count, "blocklist"),
                                         CommandLineTool.count(library.profiles.count, "profile"),
                                         CommandLineTool.count(library.networks.count, "network")])
        }
    }
}

/// What a backup holds, counted.
struct SystemBackupContents: Encodable, Sendable {
    var rules: Int
    var groups: Int
    var blocklists: Int
    var profiles: Int
    var networks: Int

    init(_ backup: FilterBackup) {
        rules = backup.rules.count
        groups = backup.library.groups.count
        blocklists = backup.library.blocklists.count
        profiles = backup.library.profiles.count
        networks = backup.library.networks.count
    }
}

/// The names people give the filter's own backups: the day each was made ("2026-12-08"), or before-restore.
enum SystemBackupNames {
    static let beforeRestore = "before-restore"

    /// The backups the filter keeps, newest first.
    static func list(_ filter: FilterConnection) async throws -> [BackupInfo] {
        let backups: [BackupInfo] = try await filter.ask(.backups) { if case let .backups(list) = $0 { list } else { nil } }
        return backups.sorted { ($0.created, $0.name) > ($1.created, $1.name) }
    }

    /// "2026-12-08" for "GuardDog 2026-12-08.guarddogbackup", before-restore for what was in place before the last
    /// restore, and any other by its file's name without the extension.
    static func name(of info: BackupInfo) -> String {
        if info.isBeforeRestore { return beforeRestore }
        var name = info.name
        if name.hasSuffix("." + FilterBackup.fileExtension) { name = String(name.dropLast(FilterBackup.fileExtension.count + 1)) }
        if name.hasPrefix("GuardDog "), name.count > 9 { name = String(name.dropFirst(9)) }
        return name
    }

    /// The backup a person named: by the name `backups` lists, or its file's name (with or without the extension), apart
    /// from capitals, and with spaces for dashes.
    static func find(_ text: String, in backups: [BackupInfo]) -> BackupInfo? {
        let wanted = simplified(text)
        return backups.first { info in
            [name(of: info), info.name, (info.name as NSString).deletingPathExtension].contains { simplified($0) == wanted }
        }
    }

    private static func simplified(_ text: String) -> String {
        text.trimmingCharacters(in: .whitespaces).lowercased().replacingOccurrences(of: " ", with: "-")
    }
}
