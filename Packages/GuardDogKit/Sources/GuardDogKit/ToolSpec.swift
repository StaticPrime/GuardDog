import Foundation

// The guarddog command's commands, described: what each is called, what it takes, what it does, and how it's used. The
// arguments are read by these descriptions (`ToolParser`) and the help is written from them (`ToolHelp`), so what a
// command takes and what its help says can't drift apart. Each command is a type of its own (`ToolCommand`), listed in
// `ToolCatalog`.

/// Where `guarddog help` lists a command.
public enum CommandTopic: String, CaseIterable, Sendable {
    case overview = "Overview"
    case switches = "Mode and filter"
    case monitor = "Monitor"
    case alerts = "Alerts"
    case rules = "Rules"
    case profiles = "Profiles and networks"
    case lists = "Rule groups and blocklists"
    case dns = "DNS"
    case settings = "Settings"
    case security = "Security"
    case backups = "Backups"
    case tools = "Capture and logs"
    case help = "Help"
}

/// An option a command takes: `--host example.com`, `--for 1h`, `--json`.
public struct OptionSpec: Sendable, Hashable {
    public enum Kind: String, Sendable, Hashable {
        /// On when given: `--json`.
        case flag
        /// Takes one value: `--for 1h`.
        case value
        /// Takes values: given again, or separated by commas (`--host a.com,b.com`).
        case list
    }

    /// A word an option (or an argument) takes, and what it means.
    public struct Choice: Sendable, Hashable {
        public var name: String
        public var summary: String

        public init(_ name: String, _ summary: String = "") {
            self.name = name
            self.summary = summary
        }
    }

    /// Its long name, without the dashes.
    public var name: String
    public var short: Character?
    public var kind: Kind
    /// What its value is called in the help: "<time>".
    public var placeholder: String
    public var summary: String
    /// The words it takes, when it takes only some: anything else is refused.
    public var choices: [Choice]
    /// What it is when it isn't given, as the help says it.
    public var defaultValue: String?
    /// Left out of the help (kept for a while for an older spelling).
    public var isHidden: Bool

    public init(name: String, short: Character? = nil, kind: Kind, placeholder: String = "", summary: String, choices: [Choice] = [],
                defaultValue: String? = nil, isHidden: Bool = false) {
        self.name = name
        self.short = short
        self.kind = kind
        self.placeholder = placeholder
        self.summary = summary
        self.choices = choices
        self.defaultValue = defaultValue
        self.isHidden = isHidden
    }

    public static func flag(_ name: String, short: Character? = nil, _ summary: String, hidden: Bool = false) -> OptionSpec {
        OptionSpec(name: name, short: short, kind: .flag, summary: summary, isHidden: hidden)
    }

    public static func value(_ name: String, short: Character? = nil, _ placeholder: String, _ summary: String, choices: [Choice] = [],
                             default defaultValue: String? = nil, hidden: Bool = false) -> OptionSpec {
        OptionSpec(name: name, short: short, kind: .value, placeholder: placeholder, summary: summary, choices: choices,
                   defaultValue: defaultValue, isHidden: hidden)
    }

    public static func list(_ name: String, short: Character? = nil, _ placeholder: String, _ summary: String, choices: [Choice] = [],
                            hidden: Bool = false) -> OptionSpec {
        OptionSpec(name: name, short: short, kind: .list, placeholder: placeholder, summary: summary, choices: choices, isHidden: hidden)
    }

    /// "--for <time>", "-y, --yes", "--host <name>…".
    public var display: String {
        var text = short.map { "-\($0), " } ?? ""
        text += "--\(name)"
        switch kind {
        case .flag: break
        case .value: text += " \(placeholder)"
        case .list: text += " \(placeholder)…"
        }
        return text
    }
}

/// A value a command takes in its place: `guarddog rules show <rule>`.
public struct ArgumentSpec: Sendable, Hashable {
    /// What it's called in the help: "rule" for <rule>.
    public var name: String
    public var summary: String
    public var isOptional: Bool
    /// Takes any number (at least one unless optional).
    public var isVariadic: Bool
    /// The words it takes, when it takes only some.
    public var choices: [OptionSpec.Choice]

    public init(name: String, summary: String, isOptional: Bool = false, isVariadic: Bool = false, choices: [OptionSpec.Choice] = []) {
        self.name = name
        self.summary = summary
        self.isOptional = isOptional
        self.isVariadic = isVariadic
        self.choices = choices
    }

    public static func required(_ name: String, _ summary: String, choices: [OptionSpec.Choice] = []) -> ArgumentSpec {
        ArgumentSpec(name: name, summary: summary, choices: choices)
    }

    public static func optional(_ name: String, _ summary: String, choices: [OptionSpec.Choice] = []) -> ArgumentSpec {
        ArgumentSpec(name: name, summary: summary, isOptional: true, choices: choices)
    }

    /// Any number: at least one unless `optional`.
    public static func variadic(_ name: String, _ summary: String, optional: Bool = false) -> ArgumentSpec {
        ArgumentSpec(name: name, summary: summary, isOptional: optional, isVariadic: true)
    }

    /// "<rule>", "[<name>]", "<rule>…", "[ask|allow|deny]".
    public var display: String {
        var word = choices.isEmpty || choices.count > 5 ? "<\(name)>" : choices.map(\.name).joined(separator: "|")
        if isVariadic { word += "…" }
        return isOptional ? "[\(word)]" : word
    }
}

/// A use of a command, for its help: the command typed, and what it does.
public struct CommandExample: Sendable, Hashable {
    public var command: String
    public var summary: String

    public init(_ command: String, _ summary: String) {
        self.command = command
        self.summary = summary
    }
}

/// A command, described.
public struct CommandSpec: Sendable {
    /// Its words: ["rules", "add"].
    public var path: [String]
    public var topic: CommandTopic
    /// What it does, in a line.
    public var summary: String
    /// More about it, in paragraphs (separated by blank lines).
    public var discussion: String
    /// What follows "guarddog rules add" in the usage line, when the one written from the arguments and options won't
    /// do ("[ask|allow|deny]").
    public var usage: String?
    public var arguments: [ArgumentSpec]
    public var options: [OptionSpec]
    public var examples: [CommandExample]
    /// It changes something: it takes --dry-run, which says what it would change and changes nothing.
    public var changes: Bool
    /// It deletes or replaces something: it asks first on a terminal, and needs --yes otherwise.
    public var asksFirst: Bool
    /// It writes as things happen, until Ctrl-C: with --json, a JSON object a line.
    public var follows: Bool
    /// What --json writes, in a line, when that's worth saying.
    public var json: String?
    /// Other words that name it: ["profile", "list"] for ["profiles", "list"].
    public var aliases: [[String]]
    /// Left out of the help.
    public var isHidden: Bool

    public init(_ path: [String], topic: CommandTopic, summary: String, discussion: String = "", usage: String? = nil,
                arguments: [ArgumentSpec] = [], options: [OptionSpec] = [], examples: [CommandExample] = [], changes: Bool = false,
                asksFirst: Bool = false, follows: Bool = false, json: String? = nil, aliases: [[String]] = [], isHidden: Bool = false) {
        self.path = path
        self.topic = topic
        self.summary = summary
        self.discussion = discussion
        self.usage = usage
        self.arguments = arguments
        self.options = options
        self.examples = examples
        self.changes = changes || asksFirst
        self.asksFirst = asksFirst
        self.follows = follows
        self.json = json
        self.aliases = aliases
        self.isHidden = isHidden
    }

    /// "rules add".
    public var name: String { path.joined(separator: " ") }

    /// "guarddog rules add <app> [<options>]".
    public var usageLine: String {
        var parts = ["guarddog"] + path
        if let usage {
            parts.append(usage)
        } else {
            parts += arguments.map(\.display)
            if options.contains(where: { !$0.isHidden }) { parts.append("[<options>]") }
        }
        return parts.joined(separator: " ")
    }

    /// The option with this long name or short letter.
    func option(named name: String) -> OptionSpec? { options.first { $0.name == name } }

    func option(short letter: Character) -> OptionSpec? { options.first { $0.short == letter } }
}

/// Commands that share a first word: `guarddog rules …`. The word alone runs `defaultCommand` (`guarddog rules` lists
/// them), or shows the group's help when there's none.
public struct CommandGroup: Sendable {
    public var name: String
    public var topic: CommandTopic
    public var summary: String
    public var discussion: String
    /// The command the word alone runs: "list" for `guarddog rules`.
    public var defaultCommand: String?

    public init(_ name: String, topic: CommandTopic, summary: String, discussion: String = "", defaultCommand: String? = nil) {
        self.name = name
        self.topic = topic
        self.summary = summary
        self.discussion = discussion
        self.defaultCommand = defaultCommand
    }
}

/// A guarddog command: its description, how it reads what it was given, and what it does.
///
/// `init` reads the arguments into the command's own values, throwing `CommandLineError(.misuse, …)` for anything given
/// wrongly; it can't reach the filter, so all of it can be tested on its own. `run` does the work, through the context:
/// the filter, the output, and the person's preferences.
public protocol ToolCommand: Sendable {
    static var spec: CommandSpec { get }
    init(_ input: CommandInput) throws
    func run(_ context: CommandContext) async throws
}
