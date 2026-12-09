import Foundation

// Reading what guarddog was given: which command, its arguments and its options, checked against the command's own
// description (`CommandSpec`), with what's wrong said plainly and a close spelling suggested for a typo.

/// The options every command takes.
public struct GlobalOptions: Sendable, Equatable {
    /// JSON on the output in place of text: for scripts.
    public var json: Bool
    /// Delete or replace without asking first.
    public var yes: Bool
    /// Say what would change, and change nothing.
    public var dryRun: Bool

    public init(json: Bool = false, yes: Bool = false, dryRun: Bool = false) {
        self.json = json
        self.yes = yes
        self.dryRun = dryRun
    }
}

/// What a command was given: its arguments, and its options by name. Read by the command's `init`.
public struct CommandInput: Sendable {
    public var spec: CommandSpec
    /// The values given in place, in order.
    public var arguments: [String]
    /// Each option given, by its long name: its values in order (an empty string for a flag), a list's already split
    /// at its commas, and a word from a list of choices spelled as the choice is.
    public var values: [String: [String]]
    /// When the command runs, for times given as "2h" (two hours ago) or "today".
    public var now: Date
    public var timeZone: TimeZone

    public init(spec: CommandSpec, arguments: [String] = [], values: [String: [String]] = [:], now: Date = Date(),
                timeZone: TimeZone = .current) {
        self.spec = spec
        self.arguments = arguments
        self.values = values
        self.now = now
        self.timeZone = timeZone
    }

    /// Whether the option was given.
    public func has(_ name: String) -> Bool { values[name] != nil }

    /// An option's value; the last one when it was given more than once.
    public func string(_ name: String) -> String? { values[name]?.last }

    /// An option's values: each time it was given, and each part between commas for a list.
    public func strings(_ name: String) -> [String] { values[name] ?? [] }

    /// The argument at `index`, when there is one.
    public func argument(_ index: Int) -> String? { arguments.indices.contains(index) ? arguments[index] : nil }

    /// The arguments from `index` on.
    public func arguments(from index: Int) -> [String] { Array(arguments.dropFirst(index)) }

    /// A whole number in `range`.
    public func int(_ name: String, in range: ClosedRange<Int>) throws -> Int? {
        guard let text = string(name) else { return nil }
        guard let value = Int(text.trimmingCharacters(in: .whitespaces)), range.contains(value) else {
            throw CommandLineError(.misuse, "--\(name) is a whole number from \(CommandLineTool.number(range.lowerBound)) to "
                                   + "\(CommandLineTool.number(range.upperBound)), not “\(text)”.")
        }
        return value
    }

    /// A number in `range`.
    public func number(_ name: String, in range: ClosedRange<Double>) throws -> Double? {
        guard let text = string(name) else { return nil }
        guard let value = Double(text.trimmingCharacters(in: .whitespaces)), value.isFinite, range.contains(value) else {
            throw CommandLineError(.misuse, "--\(name) is a number from \(Self.plain(range.lowerBound)) to \(Self.plain(range.upperBound)), not “\(text)”.")
        }
        return value
    }

    /// A length of time: "30s", "10m", "2h", "3d", "1w", "1h30m". `plainUnit` reads a bare number in that unit (seconds
    /// in one; 60 reads a bare number as minutes); `longest` is the most it may be.
    public func duration(_ name: String, plainUnit: TimeInterval? = nil, longest: TimeInterval? = nil) throws -> TimeInterval? {
        guard let text = string(name) else { return nil }
        return try Self.duration(text, named: "--\(name)", plainUnit: plainUnit, longest: longest)
    }

    /// A moment: "now", "today", "yesterday", a time ago ("2h": two hours ago), or a date ("2026-12-01",
    /// "2026-12-01T09:30", "2026-12-01T09:30:00Z").
    public func moment(_ name: String) throws -> Date? {
        guard let text = string(name) else { return nil }
        guard let date = CommandValues.moment(text, now: now, timeZone: timeZone) else {
            throw CommandLineError(.misuse, "--\(name) is a time ago (30m, 2h, 3d), today, yesterday or a date (2026-12-01, "
                                   + "2026-12-01T09:30), not “\(text)”.")
        }
        return date
    }

    /// True or false: true, yes, on or 1; false, no, off or 0.
    public func bool(_ name: String) throws -> Bool? {
        guard let text = string(name) else { return nil }
        guard let value = CommandValues.bool(text) else { throw CommandLineError(.misuse, "--\(name) is true or false, not “\(text)”.") }
        return value
    }

    /// Ports: "443", "80,443", "8000-8100" or "any".
    public func ports(_ name: String) throws -> PortSet? {
        guard has(name) else { return nil }
        let text = strings(name).joined(separator: ",")
        guard let ports = PortSet(parsing: text) else {
            throw CommandLineError(.misuse, "--\(name) takes ports such as 443, 80,443 or 8000-8100, not “\(text)”.")
        }
        return ports
    }

    /// The one of these flags that was given, if any: refuses more than one (`--allow` with `--deny`).
    public func oneOf(_ names: [String]) throws -> String? {
        let given = names.filter(has)
        guard given.count <= 1 else {
            throw CommandLineError(.misuse, "Give only one of \(CommandLineTool.list(given.map { "--\($0)" })).")
        }
        return given.first
    }

    /// A length of time typed for something (an option or an argument), read as `duration` reads it.
    public static func duration(_ text: String, named name: String, plainUnit: TimeInterval? = nil, longest: TimeInterval? = nil) throws -> TimeInterval {
        let trimmed = text.trimmingCharacters(in: .whitespaces)
        var seconds = CommandValues.duration(trimmed)
        if seconds == nil, let plainUnit, let number = Double(trimmed), number.isFinite { seconds = number * plainUnit }
        guard let seconds, seconds > 0 else {
            throw CommandLineError(.misuse, "\(name) is a time such as 30s, 10m, 2h, 3d or 1w, not “\(text)”.")
        }
        if let longest, seconds > longest {
            throw CommandLineError(.misuse, "\(name) is at most \(CommandLineTool.duration(longest)), not “\(text)”.")
        }
        return seconds
    }

    private static func plain(_ value: Double) -> String {
        value.rounded() == value ? String(Int(value)) : String(value)
    }
}

/// Reading the values people type: times, moments and yes-or-no.
public enum CommandValues {
    /// The units a length of time is given in, and their seconds.
    private static let units: [(names: [String], seconds: TimeInterval)] = [
        (["s", "sec", "secs", "second", "seconds"], 1),
        (["m", "min", "mins", "minute", "minutes"], 60),
        (["h", "hr", "hrs", "hour", "hours"], 3_600),
        (["d", "day", "days"], 86_400),
        (["w", "wk", "wks", "week", "weeks"], 604_800),
    ]

    /// "30s", "10m", "2h", "3d", "1w", "1h30m", "1h 30m": the seconds. Nil when the text isn't a length of time (a bare
    /// number isn't: its unit isn't said).
    public static func duration(_ text: String) -> TimeInterval? {
        var characters = Substring(text.lowercased().replacingOccurrences(of: " ", with: ""))
        guard !characters.isEmpty else { return nil }
        var total: TimeInterval = 0
        while !characters.isEmpty {
            let digits = characters.prefix { $0.isNumber || $0 == "." }
            guard !digits.isEmpty, let amount = Double(digits) else { return nil }
            characters = characters.dropFirst(digits.count)
            let word = characters.prefix { $0.isLetter }
            guard !word.isEmpty, let unit = units.first(where: { $0.names.contains(String(word)) }) else { return nil }
            characters = characters.dropFirst(word.count)
            total += amount * unit.seconds
        }
        return total
    }

    /// "now", "today" (its midnight), "yesterday" (its midnight), a time ago ("2h": two hours before `now`), or a date
    /// as `CommandLineTool.parseDate` reads one.
    public static func moment(_ text: String, now: Date, timeZone: TimeZone) -> Date? {
        let word = text.trimmingCharacters(in: .whitespaces).lowercased()
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        switch word {
        case "now": return now
        case "today": return calendar.startOfDay(for: now)
        case "yesterday": return calendar.date(byAdding: .day, value: -1, to: calendar.startOfDay(for: now))
        default: break
        }
        if let ago = duration(word.hasSuffix("ago") ? String(word.dropLast(3)) : word) { return now.addingTimeInterval(-ago) }
        return CommandLineTool.parseDate(text, timeZone: timeZone)
    }

    /// true, yes, on or 1; false, no, off or 0.
    public static func bool(_ text: String) -> Bool? {
        switch text.trimmingCharacters(in: .whitespaces).lowercased() {
        case "true", "yes", "on", "1": true
        case "false", "no", "off", "0": false
        default: nil
        }
    }
}

/// A command found in what guarddog was given, with what it was given.
public struct ParsedCommand {
    public var command: any ToolCommand.Type
    public var input: CommandInput
    public var options: GlobalOptions
}

public enum ToolParser {
    /// The options every command takes. `-y` and `-h` are kept for them: no command gives them other meanings.
    public static let globalOptions: [OptionSpec] = [
        .flag("json", "Write JSON instead of text, for scripts; commands that follow along write a JSON object a line"),
        .flag("dry-run", "Say what the command would change, and change nothing (commands that change something)"),
        .flag("yes", short: "y", "Go ahead without asking before deleting or replacing anything"),
        .flag("help", short: "h", "Show the command’s help"),
    ]

    /// Reads the arguments (without the tool's own name). Nothing given, or help asked for, gives the help command.
    public static func parse(_ arguments: [String], now: Date = Date(), timeZone: TimeZone = .current) throws -> ParsedCommand {
        var options = GlobalOptions()
        var wantsHelp = false
        var rest: [String] = []
        var afterDashes = false
        for argument in arguments {
            if afterDashes {
                rest.append(argument)
                continue
            }
            switch argument {
            case "--":
                afterDashes = true
                rest.append(argument)
            case "--json": options.json = true
            case "--dry-run": options.dryRun = true
            case "--yes", "-y": options.yes = true
            case "--help", "-h": wantsHelp = true
            default: rest.append(argument)
            }
        }
        guard let first = rest.first, first != "--" else {
            return help([], options: options, now: now, timeZone: timeZone)
        }
        if first.lowercased() == "--version" { return try found(ToolCatalog.command(at: ["version"]), rest: [], options: options, now: now, timeZone: timeZone) }
        if isOption(first) {
            throw CommandLineError(.misuse, "Give a command before its options: “\(first)” isn’t one. Run “guarddog help” to see them.")
        }

        // The longest run of leading words that names a command.
        let leading = Array(rest.prefix { !isOption($0) && $0 != "--" }).map { $0.lowercased() }
        for length in stride(from: min(leading.count, 3), through: 1, by: -1) {
            guard let type = ToolCatalog.command(at: Array(leading.prefix(length))) else { continue }
            if wantsHelp { return help(type.spec.path, options: options, now: now, timeZone: timeZone) }
            return try found(type, rest: Array(rest.dropFirst(length)), options: options, now: now, timeZone: timeZone)
        }

        // A group's word alone, or followed by what its default command takes.
        if let group = ToolCatalog.group(named: leading[0]) {
            if wantsHelp { return help([group.name], options: options, now: now, timeZone: timeZone) }
            let next = rest.dropFirst().first
            guard let defaultName = group.defaultCommand, let type = ToolCatalog.command(at: [group.name, defaultName]) else {
                if let next, !isOption(next) { throw notInGroup(next, group: group) }
                return help([group.name], options: options, now: now, timeZone: timeZone)
            }
            if let next, !isOption(next), next != "--", type.spec.arguments.isEmpty { throw notInGroup(next, group: group) }
            return try found(type, rest: Array(rest.dropFirst()), options: options, now: now, timeZone: timeZone)
        }
        let words = ToolCatalog.commands.filter { !$0.spec.isHidden }.map { $0.spec.path[0] } + ToolCatalog.groups.map(\.name)
        let hint = closest(to: leading[0], among: words).map { " Did you mean “\($0)”?" } ?? ""
        throw CommandLineError(.misuse, "“\(first)” isn’t a guarddog command.\(hint) Run “guarddog help” to see them.")
    }

    /// The help command, for these words.
    private static func help(_ path: [String], options: GlobalOptions, now: Date, timeZone: TimeZone) -> ParsedCommand {
        let type = ToolCommands.Help.self
        return ParsedCommand(command: type, input: CommandInput(spec: type.spec, arguments: path, now: now, timeZone: timeZone), options: options)
    }

    private static func notInGroup(_ word: String, group: CommandGroup) -> CommandLineError {
        let names = ToolCatalog.commands(in: group.name).filter { !$0.spec.isHidden }.map { $0.spec.path[1] }
        let hint = closest(to: word.lowercased(), among: names).map { " Did you mean “\(group.name) \($0)”?" } ?? ""
        return CommandLineError(.misuse, "“\(word)” isn’t a “\(group.name)” command.\(hint) Run “guarddog help \(group.name)” to see them.")
    }

    private static func found(_ type: (any ToolCommand.Type)?, rest: [String], options: GlobalOptions, now: Date,
                              timeZone: TimeZone) throws -> ParsedCommand {
        guard let type else { throw CommandLineError(.misuse, "Run “guarddog help” to see the commands.") }
        let spec = type.spec
        let input = try read(rest, for: spec, now: now, timeZone: timeZone)
        if options.dryRun, !spec.changes {
            throw CommandLineError(.misuse, "“guarddog \(spec.name)” doesn’t change anything, so it doesn’t take --dry-run.")
        }
        return ParsedCommand(command: type, input: input, options: options)
    }

    /// Reads a command's arguments and options, as its description says it takes them.
    static func read(_ tokens: [String], for spec: CommandSpec, now: Date, timeZone: TimeZone) throws -> CommandInput {
        var positional: [String] = []
        var values: [String: [String]] = [:]
        var index = 0
        var afterDashes = false
        while index < tokens.count {
            let token = tokens[index]
            index += 1
            if afterDashes {
                positional.append(token)
                continue
            }
            if token == "--" {
                afterDashes = true
                continue
            }
            let option: OptionSpec
            var inline: String?
            let shown: String
            if token.hasPrefix("--") {
                var name = String(token.dropFirst(2))
                if let equals = name.firstIndex(of: "=") {
                    inline = String(name[name.index(after: equals)...])
                    name = String(name[..<equals])
                }
                guard let named = spec.option(named: name) ?? spec.option(named: name.lowercased()) else {
                    throw unknownOption(token, spec: spec)
                }
                option = named
                shown = "--\(named.name)"
            } else if isOption(token) {
                guard token.count == 2, let letter = token.last, let named = spec.option(short: letter) else {
                    throw unknownOption(token, spec: spec)
                }
                option = named
                shown = token
            } else {
                positional.append(token)
                continue
            }
            switch option.kind {
            case .flag:
                if let inline { throw CommandLineError(.misuse, "\(shown) doesn’t take a value, not even “\(inline)”.") }
                values[option.name] = [""]
            case .value, .list:
                var value: String
                if let inline {
                    value = inline
                } else {
                    guard index < tokens.count, !tokens[index].hasPrefix("--") else {
                        throw CommandLineError(.misuse, "Give \(shown) a value: \(shown) \(option.placeholder).")
                    }
                    value = tokens[index]
                    index += 1
                }
                if option.kind == .value {
                    if values[option.name] != nil { throw CommandLineError(.misuse, "\(shown) is given more than once.") }
                    value = try chosen(value, among: option.choices, for: shown)
                    values[option.name] = [value]
                } else {
                    let parts = value.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
                    guard !parts.isEmpty else { throw CommandLineError(.misuse, "Give \(shown) a value: \(shown) \(option.placeholder).") }
                    values[option.name, default: []] += try parts.map { try chosen($0, among: option.choices, for: shown) }
                }
            }
        }
        try check(&positional, for: spec)
        return CommandInput(spec: spec, arguments: positional, values: values, now: now, timeZone: timeZone)
    }

    /// Checks the arguments in place against what the command takes, and spells each chosen word as its choice is.
    private static func check(_ positional: inout [String], for spec: CommandSpec) throws {
        let arguments = spec.arguments
        let required = arguments.filter { !$0.isOptional }
        if positional.count < required.count {
            let missing = required[positional.count]
            throw CommandLineError(.misuse, "Say which \(missing.name): \(spec.usageLine).", command: spec.path)
        }
        let takesMore = arguments.last?.isVariadic == true
        if !takesMore, positional.count > arguments.count {
            let extra = positional[arguments.count]
            let hint = isOption(extra) ? "" : (arguments.isEmpty ? " It takes no arguments." : "")
            throw CommandLineError(.misuse, "“guarddog \(spec.name)” doesn’t take “\(extra)”.\(hint)", command: spec.path)
        }
        for index in positional.indices {
            let argument = index < arguments.count ? arguments[index] : arguments[arguments.count - 1]
            positional[index] = try chosen(positional[index], among: argument.choices, for: "<\(argument.name)>")
        }
    }

    /// A word from a list of choices, spelled as the choice is (they're matched apart from capitals).
    private static func chosen(_ value: String, among choices: [OptionSpec.Choice], for name: String) throws -> String {
        guard !choices.isEmpty else { return value }
        if let choice = choices.first(where: { $0.name.caseInsensitiveCompare(value) == .orderedSame }) { return choice.name }
        let names = choices.map(\.name)
        let words = names.count > 1 ? names.dropLast().joined(separator: ", ") + " or " + names[names.count - 1] : names.joined()
        let hint = closest(to: value.lowercased(), among: names).map { " Did you mean “\($0)”?" } ?? ""
        throw CommandLineError(.misuse, "\(name) is \(words), not “\(value)”.\(hint)")
    }

    private static func unknownOption(_ token: String, spec: CommandSpec) -> CommandLineError {
        let names = spec.options.filter { !$0.isHidden }.map { "--" + $0.name } + globalOptions.map { "--" + $0.name }
        let typed = token.split(separator: "=", maxSplits: 1).first.map(String.init) ?? token
        let hint = closest(to: typed.lowercased(), among: names).map { " Did you mean \($0)?" } ?? ""
        return CommandLineError(.misuse, "“guarddog \(spec.name)” doesn’t take \(typed).\(hint) Run “guarddog help \(spec.name)” to see "
                                + "what it takes.", command: spec.path)
    }

    /// Whether a word is an option rather than a value: "--json", "-y"; not "-" (standard input or output) or "-5".
    static func isOption(_ word: String) -> Bool {
        guard word.hasPrefix("-"), word.count > 1 else { return false }
        return !word.dropFirst().allSatisfy { $0.isNumber || $0 == "." }
    }

    /// The word among `words` closest to a typo, when one is close enough to be what was meant.
    static func closest(to typed: String, among words: [String]) -> String? {
        // The fewest changes; between words as close, the one nearest in length, then the first in the alphabet, so the
        // same typo always gets the same suggestion ("stauts" is "status", not "stats").
        var best: (word: String, distance: Int, length: Int)?
        for word in Set(words).sorted() {
            let distance = editDistance(typed, word.lowercased())
            let allowed = max(1, min(3, word.count / 3))
            let length = abs(word.count - typed.count)
            guard distance <= allowed else { continue }
            if let best, (best.distance, best.length) <= (distance, length) { continue }
            best = (word, distance, length)
        }
        if best == nil, typed.count >= 3, let prefixed = words.filter({ $0.lowercased().hasPrefix(typed) }).min(by: { $0.count < $1.count }) {
            return prefixed
        }
        return best?.word
    }

    /// How many letters must be added, removed, changed or swapped to turn one word into the other.
    static func editDistance(_ a: String, _ b: String) -> Int {
        let a = Array(a), b = Array(b)
        guard !a.isEmpty else { return b.count }
        guard !b.isEmpty else { return a.count }
        var rows = [Array(0...b.count)]
        for i in 1...a.count {
            var row = [i] + Array(repeating: 0, count: b.count)
            for j in 1...b.count {
                let cost = a[i - 1] == b[j - 1] ? 0 : 1
                row[j] = min(rows[i - 1][j] + 1, row[j - 1] + 1, rows[i - 1][j - 1] + cost)
                if i > 1, j > 1, a[i - 1] == b[j - 2], a[i - 2] == b[j - 1] { row[j] = min(row[j], rows[i - 2][j - 2] + 1) }
            }
            rows.append(row)
        }
        return rows[a.count][b.count]
    }
}
