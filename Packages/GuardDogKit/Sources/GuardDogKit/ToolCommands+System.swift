import Foundation

// Backups, capturing traffic, GuardDog's messages in macOS's log, the administrator lock, and what GuardDog knows about
// programs and servers, from the command line. The lock and the log are here; backups, captures and `about` have files
// of their own (ToolCommands+SystemBackups.swift, +SystemCapture, +SystemAbout).

extension ToolCatalog {
    static var systemCommands: [any ToolCommand.Type] {
        [ToolCommands.SystemBackup.self, ToolCommands.SystemBackups.self, ToolCommands.SystemRestore.self, ToolCommands.SystemMigrate.self,
         ToolCommands.SystemCapture.self, ToolCommands.SystemLog.self,
         ToolCommands.SystemLockStatus.self, ToolCommands.SystemAbout.self]
    }

    static var systemGroups: [CommandGroup] { [ToolCommands.SystemLockStatus.group] }
}

// MARK: Shared

/// What the System commands write the same way.
enum SystemText {
    /// How wide to wrap: the terminal's width (at most 100), or nil when the output isn't a terminal, so lines stay whole
    /// for grep.
    static func width(_ context: CommandContext) -> Int? {
        let console = context.environment.console
        return console.outputIsTerminal ? min(console.columns, 100) : nil
    }

    /// Labels and their values in two columns, as the inspector's rows: each value wrapped under itself when `width` is
    /// given, the labels dimmed on a terminal.
    static func rows(_ rows: [(String, String)], indent: Int = 2, width: Int?, style: TextStyle) -> String {
        let labelWidth = rows.map(\.0.count).max() ?? 0
        let column = indent + labelWidth + 2
        return rows.map { label, value in
            let lead = String(repeating: " ", count: indent) + style.dim(label) + String(repeating: " ", count: labelWidth - label.count + 2)
            guard let width, width - column >= 24 else { return lead + value }
            return lead + ToolHelp.wrap(value, width: width, indent: column).dropFirst(column)
        }.joined(separator: "\n")
    }

    /// A paragraph wrapped to `width`, when it's given.
    static func paragraph(_ text: String, width: Int?) -> String {
        guard let width else { return text }
        return ToolHelp.wrap(text, width: width, indent: 0)
    }

    /// "48 KB", as the app writes sizes.
    static func bytes(_ count: Int) -> String {
        ByteCountFormatter.string(fromByteCount: Int64(count), countStyle: .file)
    }

    /// Who signed a program, as the inspector says it: "Apple", "Ad hoc signature (not verified)".
    static func signedBy(_ signer: SignerKind) -> String {
        signer.isTrusted || signer == .unsigned || signer == .unchecked ? signer.title : "\(signer.title) (not verified)"
    }
}

/// Files named on the command line.
enum SystemFiles {
    /// A path as typed, "~" read as the home folder.
    static func expanded(_ path: String) -> String {
        (path as NSString).expandingTildeInPath
    }

    /// Whether there's a folder at a path.
    static func isFolder(_ path: String) -> Bool {
        var folder: ObjCBool = false
        return FileManager.default.fileExists(atPath: path, isDirectory: &folder) && folder.boolValue
    }

    /// Whether there's a file (not a folder) at a path.
    static func isFile(_ path: String) -> Bool {
        var folder: ObjCBool = false
        return FileManager.default.fileExists(atPath: path, isDirectory: &folder) && !folder.boolValue
    }

    /// Where to write: the path given, `name` inside it when it's a folder, or `name` in the current folder when none is
    /// given.
    static func destination(_ given: String?, name: String) -> String {
        guard let given else { return name }
        let path = expanded(given)
        return isFolder(path) ? (path as NSString).appendingPathComponent(name) : path
    }
}

// MARK: The administrator lock

extension ToolCommands {
    /// `security status`: what Settings ▸ Security locks, and whether guarddog asks before every change. Each guarddog
    /// starts locked (the filter unlocks a connection, and each guarddog makes its own), so only root is ever unlocked
    /// here.
    public struct SystemLockStatus: ToolCommand {
        static let group = CommandGroup(
            "security", topic: .security, summary: "The administrator lock: which changes need an administrator’s name and password",
            discussion: "Settings ▸ Security chooses what needs an administrator: changing rules (or only the rules for everyone), "
                + "switching the mode, the filter or the profile, and changing other settings. From guarddog, every change needs "
                + "one too, and so does testing a DNS server Settings ▸ DNS doesn’t use, unless Settings ▸ Security lets the command make changes without asking (security.allowsCommandLine). "
                + "Its switches are settings like the others, under “security.” in “guarddog settings” (security.locksRules and "
                + "the rest). A change that needs an administrator asks for one with macOS’s dialog, as GuardDog does; with sudo, "
                + "guarddog makes it as one.",
            defaultCommand: "status")

        public static let spec = CommandSpec(
            ["security", "status"], topic: .security, summary: "Show which changes need an administrator",
            discussion: "Lists what Settings ▸ Security locks, and whether guarddog asks before every change. A guarddog command "
                + "that makes a change needing an administrator asks for one’s name and password with macOS’s dialog, once for "
                + "everything it changes; with sudo, guarddog makes the change as an administrator without asking. Changing "
                + "Settings ▸ Security itself always needs an administrator.",
            examples: [CommandExample("guarddog security", "What needs an administrator"),
                       CommandExample("guarddog security --json", "The same, as JSON")],
            json: "{\"locks\": {\"rules\": true, \"rulesForEveryone\": false, \"switching\": false, \"settings\": false, "
                + "\"commandLine\": true}, \"isLocking\": true, \"asRoot\": false}; \"commandLine\" is true while every change from "
                + "guarddog needs an administrator, and \"asRoot\" is true under sudo, which makes changes without asking.")

        public init(_ input: CommandInput) throws {}

        public func run(_ context: CommandContext) async throws {
            let filter = try await context.filter()
            let state = try await SystemLockState.read(filter)
            context.output.show(state, state.text(width: SystemText.width(context), style: context.output.style))
        }
    }
}

/// The administrator lock as `security` shows it: what Settings ▸ Security locks, whether guarddog asks before every
/// change, and whether this guarddog runs as root.
struct SystemLockState: Encodable, Sendable {
    struct Locks: Encodable, Sendable {
        var rules: Bool
        var rulesForEveryone: Bool
        var switching: Bool
        var settings: Bool
        /// Every change from guarddog: Settings ▸ Security doesn't let it make changes without asking.
        var commandLine: Bool
    }

    var locks: Locks
    /// Whether anything needs an administrator.
    var isLocking: Bool
    /// guarddog runs as root: the filter takes it for an administrator, so it makes locked changes without asking.
    var asRoot: Bool

    static func read(_ filter: FilterConnection) async throws -> SystemLockState {
        let security = try await filter.settings().security
        // The filter unlocks root's connections for good, and no one else's until a change asks.
        let until: Date?? = try await filter.ask(.access) { response -> Date?? in
            if case let .access(until) = response { return .some(until) }
            return nil
        }
        return SystemLockState(locks: Locks(rules: security.locksRules, rulesForEveryone: security.locksGlobalRules,
                                            switching: security.locksSwitching, settings: security.locksSettings,
                                            commandLine: !security.allowsCommandLine),
                               isLocking: security.isLocking, asRoot: until.flatMap { $0 } == .distantFuture)
    }

    /// Settings ▸ Security's switches and status, as text.
    func text(width: Int?, style: TextStyle) -> String {
        let mark = { (on: Bool) in on ? style.orange("Needs an administrator") : "No" }
        var lines = ["Settings ▸ Security requires an administrator for:"]
        lines.append(SystemText.rows([
            ("Changing rules", mark(locks.rules)),
            ("Changing rules for everyone", mark(locks.rulesForEveryone)),
            ("Switching the mode, the filter or the profile", mark(locks.switching)),
            ("Changing other settings", mark(locks.settings)),
            ("Any change from guarddog", mark(locks.commandLine)),
            ("Changing Settings ▸ Security", "Always needs an administrator"),
        ], width: nil, style: style))
        lines.append("")
        let status: String
        if asRoot {
            status = "guarddog runs as root, so it makes changes as an administrator, without asking."
        } else if locks.commandLine {
            status = "Any change from guarddog asks for an administrator’s name and password, once for each guarddog command. With "
                + "sudo, guarddog makes it as one. GuardDog’s Settings ▸ Security can let guarddog make changes without asking."
        } else if isLocking {
            status = "A locked change asks for an administrator’s name and password, once for each guarddog command. With sudo, "
                + "guarddog makes it as one."
        } else {
            status = "Nothing else is locked, so only changing Settings ▸ Security asks for an administrator."
        }
        lines.append(SystemText.paragraph(status, width: width))
        return lines.joined(separator: "\n")
    }
}

// MARK: GuardDog's messages

extension ToolCommands {
    /// `syslog`: GuardDog's messages in macOS's log, read with macOS's own log tool.
    public struct SystemLog: ToolCommand {
        public static let spec = CommandSpec(
            ["syslog"], topic: .tools, summary: "Show GuardDog’s own messages from macOS’s log",
            discussion: "Shows what GuardDog’s app, GuardDog Helper and its network filter write to macOS’s log: the last 10 minutes’ "
                + "messages, those since a time (--since 2h, --since today, --since boot), or with --follow, new ones as they come, "
                + "until Ctrl-C. It runs macOS’s log tool, which writes them; with --json the log tool writes them as JSON (with "
                + "--follow, a JSON object a line). The filter isn’t asked, so it works while the filter is off.",
            options: [
                .value("since", "<time>", "From when: a time ago (30s, 10m, 2h, 3d), today, yesterday, boot or a date", default: "10m"),
                .value("until", "<time>", "Up to when, as --since takes it (not with --follow)"),
                .flag("follow", short: "f", "New messages as they come, until Ctrl-C"),
                .flag("stream", "The same as --follow", hidden: true),
                .value("last", "<time>", "The same as --since with a time ago", hidden: true),
            ],
            examples: [CommandExample("guarddog syslog", "The last 10 minutes’ messages"),
                       CommandExample("guarddog syslog --since 2h", "The last two hours’"),
                       CommandExample("guarddog syslog --since 2026-12-09T09:00 --until 2026-12-09T09:30", "Half an hour’s"),
                       CommandExample("guarddog syslog --follow", "Each new message as it comes, until Ctrl-C")],
            follows: true,
            json: "macOS’s log tool writes the messages as a JSON list; with --follow, a JSON object a line.")

        /// Where the messages start.
        public enum Start: Equatable, Sendable {
            /// The last while, as the log tool takes it: "10m", "1h", "boot".
            case last(String)
            case date(Date)
        }

        public var follow: Bool
        public var start: Start
        public var end: Date?

        public init(_ input: CommandInput) throws {
            follow = input.has("follow") || input.has("stream")
            if input.has("since"), input.has("last") { throw CommandLineError(.misuse, "Give --since or --last, not both: they’re the same.") }
            if follow, let given = ["since", "until", "last"].first(where: input.has) {
                throw CommandLineError(.misuse, "“syslog --follow” shows new messages as they come: it doesn’t take --\(given).")
            }
            end = try input.moment("until")
            // --last is the older spelling: a time ago, as the log tool takes it.
            if let last = input.string("last"), !CommandLineTool.isLogSpan(last.trimmingCharacters(in: .whitespaces).lowercased()) {
                throw CommandLineError(.misuse, "--last takes a time such as 30s, 10m, 1h or 1d, not “\(last)”.")
            }
            let name = input.has("last") ? "last" : "since"
            if let since = input.string(name) {
                let text = since.trimmingCharacters(in: .whitespaces).lowercased()
                if text == "boot" {
                    guard end == nil else { throw CommandLineError(.misuse, "--until takes --since with a time or a date, not boot.") }
                    start = .last("boot")
                } else if end == nil, CommandLineTool.isLogSpan(text) {
                    // "10m", "1h", "1d": passed on as they are.
                    start = .last(text)
                } else {
                    guard let moment = try input.moment(name) else { throw CommandLineError.unexpectedAnswer }
                    start = .date(moment)
                }
            } else if let end {
                // The 10 minutes before it.
                start = .date(end.addingTimeInterval(-600))
            } else {
                start = .last(CommandLineTool.systemLogSpan)
            }
            if case let .date(from) = start, let end, from >= end {
                throw CommandLineError(.misuse, "--since is after --until: give a time before it.")
            }
        }

        /// What the log tool is run with.
        func arguments(json: Bool, timeZone: TimeZone) -> [String] {
            let predicate = CommandLineTool.systemLogPredicate
            if follow {
                return ["stream", "--level", "debug", "--style", json ? "ndjson" : "compact", "--predicate", predicate]
            }
            var arguments = ["show"]
            switch start {
            case let .last(span): arguments += ["--last", span]
            case let .date(date): arguments += ["--start", Self.logDate(date, timeZone: timeZone)]
            }
            if let end { arguments += ["--end", Self.logDate(end, timeZone: timeZone)] }
            return arguments + ["--info", "--debug", "--style", json ? "json" : "compact", "--predicate", predicate]
        }

        /// "2026-12-09 09:30:00+0000": a time as the log tool reads one.
        static func logDate(_ date: Date, timeZone: TimeZone) -> String {
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.calendar = Calendar(identifier: .gregorian)
            formatter.timeZone = timeZone
            formatter.dateFormat = "yyyy-MM-dd HH:mm:ssZ"
            return formatter.string(from: date)
        }

        public func run(_ context: CommandContext) async throws {
            // macOS's log, read with its own tool: the filter isn't asked. The tool takes this process's place, so its
            // output, Ctrl-C and exit status are the command's.
            try context.environment.runSystemLog(arguments(json: context.output.isJSON, timeZone: context.timeZone))
        }
    }
}
