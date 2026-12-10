import Foundation

// guarddog's help, written from the commands' descriptions: the overview (`guarddog help`), a group's commands
// (`guarddog help rules`), one command's usage, options and examples (`guarddog help rules add`, or `--help`), all of
// them (`--all`), and all of them as JSON for scripts (`guarddog help --json`).

public enum ToolHelp {
    /// What the help says about everything, after the commands.
    public static let conventions = """
        Every command takes --json, to write JSON for scripts, and --help. Commands that change something take \
        --dry-run, to see what they would change without changing it; deleting or replacing something asks first, \
        or goes ahead with --yes.

        Times are lengths such as 30s, 10m, 2h, 3d or 1w (“--since 2h”: the last two hours), or dates such as \
        2026-12-01 or 2026-12-01T09:30. Rules, profiles, groups and blocklists are named by their name, or by the ID \
        their list shows.

        Anyone can use guarddog to look. A command that changes something asks for an administrator’s name and \
        password first, with macOS’s dialog, unless GuardDog’s Settings ▸ Security ▸ Let the guarddog command make \
        changes without asking is on; then only what Settings ▸ Security locks asks, as in GuardDog. With sudo, \
        guarddog makes changes as an administrator, without the dialog (over ssh, say).

        Exit status: 0 when it worked, 1 when it failed, 2 when it isn’t allowed or was given wrongly.
        """

    /// The widest the help is written, however wide the terminal.
    static let widest = 100

    /// What `guarddog help` writes: every command in a line, by topic.
    public static func overview(width: Int, style: TextStyle) -> String {
        let width = min(width, widest)
        var lines = [wrap("guarddog: GuardDog from the command line. See what it sees and decides, and change any of its settings.",
                          width: width, indent: 0), "",
                     "\(style.bold("Usage:")) guarddog <command> [<arguments>] [<options>]"]
        for topic in CommandTopic.allCases {
            let commands = ToolCatalog.commands.filter { $0.spec.topic == topic && !$0.spec.isHidden }
            guard !commands.isEmpty else { continue }
            lines += ["", style.bold(topic.rawValue)]
            lines += commands.map { line(left: shortUsage($0.spec), right: $0.spec.summary, width: width) }
        }
        lines += ["", wrap(conventions, width: width, indent: 0), "",
                  wrap("“guarddog help <command>” shows a command’s options and examples, and “guarddog help --all” shows every "
                       + "command’s.", width: width, indent: 0)]
        return lines.joined(separator: "\n")
    }

    /// What `guarddog help rules` writes: what the group is for, and its commands.
    public static func group(_ group: CommandGroup, width: Int, style: TextStyle) -> String {
        let width = min(width, widest)
        var lines = [wrap(group.summary, width: width, indent: 0)]
        if !group.discussion.isEmpty { lines += ["", wrap(group.discussion, width: width, indent: 0)] }
        lines += ["", style.bold("Commands:")]
        lines += ToolCatalog.commands(in: group.name).filter { !$0.spec.isHidden }.map { line(left: shortUsage($0.spec), right: $0.spec.summary, width: width) }
        lines += ["", "“guarddog help \(group.name) <command>” shows a command’s options and examples."]
        return lines.joined(separator: "\n")
    }

    /// What `guarddog help <command>` and `--help` write.
    public static func command(_ spec: CommandSpec, width: Int, style: TextStyle) -> String {
        let width = min(width, widest)
        var lines = ["\(style.bold("Usage:")) \(spec.usageLine)", "", wrap(sentence(spec.summary), width: width, indent: 0)]
        if !spec.discussion.isEmpty { lines += ["", wrap(spec.discussion, width: width, indent: 0)] }
        if !spec.arguments.isEmpty {
            lines += ["", style.bold("Arguments:")]
            for argument in spec.arguments {
                lines.append(line(left: "<\(argument.name)>", right: argument.summary, width: width))
                lines += choiceLines(argument.choices, width: width)
            }
        }
        let options = spec.options.filter { !$0.isHidden }
        if !options.isEmpty {
            lines += ["", style.bold("Options:")]
            for option in options {
                var summary = option.summary
                if let value = option.defaultValue { summary += " (unless given: \(value))" }
                lines.append(line(left: option.display, right: summary, width: width))
                lines += choiceLines(option.choices, width: width)
            }
        }
        if !spec.examples.isEmpty {
            lines += ["", style.bold("Examples:")]
            for example in spec.examples {
                lines.append("  " + example.command)
                lines.append(wrap(sentence(example.summary), width: width, indent: 6))
            }
        }
        if let json = spec.json { lines += ["", wrap("With --json: \(json)", width: width, indent: 0)] }
        var also = ["--json"]
        if spec.changes { also.append("--dry-run") }
        if spec.asksFirst { also.append("--yes") }
        also.append("--help")
        lines += ["", "Also takes \(CommandLineTool.list(also)) (see “guarddog help”)."]
        return lines.joined(separator: "\n")
    }

    /// What `guarddog help --all` writes: the overview, then every command's help.
    public static func all(width: Int, style: TextStyle) -> String {
        let rule = String(repeating: "─", count: min(width, widest))
        let commands = ToolCatalog.commands.filter { !$0.spec.isHidden }.map { command($0.spec, width: width, style: style) }
        return ([overview(width: width, style: style)] + commands).joined(separator: "\n\n\(rule)\n\n")
    }

    /// "rules [list]", "rules show <rule>", "mode [ask|allow|deny]": a command's words and its arguments.
    static func shortUsage(_ spec: CommandSpec) -> String {
        var words = spec.path
        if spec.path.count == 2, ToolCatalog.group(named: spec.path[0])?.defaultCommand == spec.path[1] { words[1] = "[\(spec.path[1])]" }
        if let usage = spec.usage, !usage.contains("<options>") { return (words + [usage]).joined(separator: " ") }
        return (words + spec.arguments.map(\.display)).joined(separator: " ")
    }

    /// The word on the left, and what's said about it on the right, wrapped under itself; on a line of its own first
    /// when the word is too long.
    static func line(left: String, right: String, width: Int) -> String {
        let column = 28
        let indent = column + 2
        if left.count + 2 > column {
            return "  " + left + "\n" + wrap(right, width: width, indent: indent)
        }
        let wrapped = wrap(right, width: width, indent: indent)
        let start = "  " + left + String(repeating: " ", count: column - left.count)
        return start + wrapped.dropFirst(indent)
    }

    /// The words an option or argument takes, each with what it means, under it.
    static func choiceLines(_ choices: [OptionSpec.Choice], width: Int) -> [String] {
        guard choices.contains(where: { !$0.summary.isEmpty }) else {
            return choices.isEmpty ? [] : [wrap(CommandLineTool.list(choices.map(\.name)), width: width, indent: 32)]
        }
        let column = (choices.map(\.name.count).max() ?? 0) + 2
        return choices.map { choice in
            let lead = String(repeating: " ", count: 32) + choice.name + String(repeating: " ", count: column - choice.name.count)
            let rest = wrap(choice.summary, width: width, indent: 32 + column)
            return lead + rest.dropFirst(32 + column)
        }
    }

    /// Paragraphs wrapped to `width`, each line indented. Lines that start with spaces are kept as they are (examples
    /// in a discussion).
    public static func wrap(_ text: String, width: Int, indent: Int) -> String {
        let margin = String(repeating: " ", count: indent)
        let room = max(20, width - indent)
        var lines: [String] = []
        for paragraph in text.components(separatedBy: "\n\n") {
            if !lines.isEmpty { lines.append("") }
            var current = ""
            for raw in paragraph.components(separatedBy: "\n") {
                if raw.hasPrefix("  ") {
                    if !current.isEmpty { lines.append(margin + current) }
                    current = ""
                    lines.append(margin + raw)
                    continue
                }
                for word in raw.split(separator: " ", omittingEmptySubsequences: true) {
                    if current.isEmpty {
                        current = String(word)
                    } else if current.count + 1 + word.count <= room {
                        current += " " + word
                    } else {
                        lines.append(margin + current)
                        current = String(word)
                    }
                }
            }
            if !current.isEmpty { lines.append(margin + current) }
        }
        return lines.joined(separator: "\n")
    }

    /// A summary as a sentence: a full stop at its end.
    static func sentence(_ text: String) -> String {
        guard let last = text.last, !".?!:".contains(last) else { return text }
        return text + "."
    }

    // MARK: For scripts

    /// A command, as `guarddog help --json` writes it.
    public struct CommandReference: Codable, Equatable, Sendable {
        public struct Argument: Codable, Equatable, Sendable {
            public var name: String
            public var summary: String
            public var optional: Bool
            public var repeats: Bool
            public var choices: [Choice]
        }

        public struct Option: Codable, Equatable, Sendable {
            public var name: String
            public var short: String?
            /// "flag", "value" or "list".
            public var kind: String
            public var placeholder: String?
            public var summary: String
            public var choices: [Choice]
            public var defaultValue: String?
        }

        public struct Choice: Codable, Equatable, Sendable {
            public var name: String
            public var summary: String
        }

        public struct Example: Codable, Equatable, Sendable {
            public var command: String
            public var summary: String
        }

        public var command: String
        public var topic: String
        public var summary: String
        public var discussion: String
        public var usage: String
        public var arguments: [Argument]
        public var options: [Option]
        public var examples: [Example]
        public var changes: Bool
        public var asksFirst: Bool
        public var follows: Bool
        public var json: String?
    }

    /// Every command (or those under these words), for scripts.
    public static func reference(under words: [String] = []) -> [CommandReference] {
        ToolCatalog.commands.map { $0.spec }.filter { !$0.isHidden && Array($0.path.prefix(words.count)) == words }.map { spec in
            CommandReference(
                command: spec.name, topic: spec.topic.rawValue, summary: spec.summary, discussion: spec.discussion, usage: spec.usageLine,
                arguments: spec.arguments.map { argument in
                    .init(name: argument.name, summary: argument.summary, optional: argument.isOptional, repeats: argument.isVariadic,
                          choices: argument.choices.map { .init(name: $0.name, summary: $0.summary) })
                },
                options: spec.options.filter { !$0.isHidden }.map { option in
                    .init(name: "--" + option.name, short: option.short.map { "-\($0)" }, kind: option.kind.rawValue,
                          placeholder: option.kind == .flag ? nil : option.placeholder, summary: option.summary,
                          choices: option.choices.map { .init(name: $0.name, summary: $0.summary) }, defaultValue: option.defaultValue)
                },
                examples: spec.examples.map { .init(command: $0.command, summary: $0.summary) },
                changes: spec.changes, asksFirst: spec.asksFirst, follows: spec.follows, json: spec.json)
        }
    }
}
