import Foundation

// The commands every other leans on: the help, the version, the mode and the filter switch.

extension ToolCatalog {
    static var coreCommands: [any ToolCommand.Type] { [ToolCommands.Mode.self, ToolCommands.Filter.self] }
    static var helpCommands: [any ToolCommand.Type] {
        [ToolCommands.Help.self, ToolCommands.Version.self, ToolCommands.Completion.self, ToolCommands.CompleteWords.self]
    }
}

extension CommandLineTool {
    /// The word guarddog uses for a mode: ask, allow or deny.
    public static func modeWord(_ mode: FilterMode) -> String {
        switch mode {
        case .ask: "ask"
        case .allowSilently: "allow"
        case .denySilently: "deny"
        }
    }

    /// The choices a mode is given as, with what each does.
    public static let modeChoices: [OptionSpec.Choice] = FilterMode.allCases.map { OptionSpec.Choice(modeWord($0), $0.explanation) }
}

extension ToolCommands {
    public struct Help: ToolCommand {
        public static let spec = CommandSpec(
            ["help"], topic: .help, summary: "Show the commands, or a command’s options and examples",
            discussion: "With no command, lists every command by topic. With a command (or the first word of several, such as "
                + "rules), shows what it takes and how it’s used. --all shows every command’s help; --json writes every command, "
                + "its arguments and options as JSON, for scripts.",
            arguments: [.variadic("command", "The command to explain: help rules add", optional: true)],
            options: [.flag("all", "Every command’s help, one after another")],
            examples: [CommandExample("guarddog help rules add", "How to add a rule: what it can cover, how long it lasts"),
                       CommandExample("guarddog rules add --help", "The same"),
                       CommandExample("guarddog help rules", "Every command for rules"),
                       CommandExample("guarddog help --json", "Every command, its arguments and options, as JSON")],
            json: "a list of commands, each with its usage, arguments, options (and the words they take) and examples.")

        public var words: [String]
        public var all: Bool

        public init(_ input: CommandInput) throws {
            words = input.arguments.map { $0.lowercased() }
            all = input.has("all")
        }

        public func run(_ context: CommandContext) async throws {
            let console = context.environment.console
            let width = console.outputIsTerminal ? console.columns : 80
            let style = context.output.style
            if !words.isEmpty, ToolCatalog.command(at: words) == nil, ToolCatalog.group(named: words[0]) == nil || words.count > 1 {
                let typed = words.joined(separator: " ")
                let hint = ToolParser.closest(to: typed, among: ToolCatalog.commands.map { $0.spec.name } + ToolCatalog.groups.map(\.name))
                    .map { " Did you mean “\($0)”?" } ?? ""
                throw CommandLineError(.misuse, "“\(typed)” isn’t a guarddog command.\(hint) Run “guarddog help” to see them.")
            }
            if context.output.isJSON {
                let path = ToolCatalog.command(at: words)?.spec.path ?? words
                context.output.json(ToolHelp.reference(under: path))
            } else if all {
                context.output.text(ToolHelp.all(width: width, style: style))
            } else if words.isEmpty {
                context.output.text(ToolHelp.overview(width: width, style: style))
            } else if let command = ToolCatalog.command(at: words) {
                context.output.text(ToolHelp.command(command.spec, width: width, style: style))
            } else if let group = ToolCatalog.group(named: words[0]) {
                context.output.text(ToolHelp.group(group, width: width, style: style))
            }
        }
    }

    public struct Version: ToolCommand {
        public static let spec = CommandSpec(["version"], topic: .help, summary: "Show guarddog’s version (also --version)",
                                             json: "{\"version\": \"1.0.0 (3)\"}.")

        public init(_ input: CommandInput) throws {}

        public func run(_ context: CommandContext) async throws {
            let version = context.environment.version.isEmpty ? "(unknown version)" : context.environment.version
            context.output.show(["version": version], "guarddog \(version)")
        }
    }

    /// `mode`: what happens to a connection no rule covers.
    public struct Mode: ToolCommand {
        public static let spec = CommandSpec(
            ["mode"], topic: .switches, summary: "Show or set what happens to a connection no rule covers",
            discussion: "In Ask, an alert asks about each connection no rule covers. Allow and Deny decide those connections "
                + "silently and list them under To Review, to look over later. The setup recommends Allow for the first days, "
                + "so the rules fill in from what the Mac really does, then Ask.",
            usage: "[ask|allow|deny]",
            arguments: [.optional("mode", "The mode to switch to; none shows the mode", choices: CommandLineTool.modeChoices)],
            examples: [CommandExample("guarddog mode", "Show the mode"),
                       CommandExample("guarddog mode deny", "Deny every connection no rule covers, silently")],
            changes: true,
            json: "{\"mode\": \"ask\", \"title\": \"Ask\", \"explanation\": \"…\"}, with \"changed\" when one was given.")

        public var mode: FilterMode?

        public init(_ input: CommandInput) throws {
            mode = input.argument(0).flatMap(CommandLineTool.mode(named:))
        }

        struct State: Encodable {
            var mode: String
            var title: String
            var explanation: String
            var changed: Bool?

            init(_ mode: FilterMode, changed: Bool? = nil) {
                self.mode = CommandLineTool.modeWord(mode)
                title = mode.title
                explanation = mode.explanation
                self.changed = changed
            }
        }

        public func run(_ context: CommandContext) async throws {
            let filter = try await context.filter()
            let settings = try await filter.settings()
            guard let mode else {
                context.output.show(State(settings.mode), CommandLineTool.modeText(settings.mode))
                return
            }
            let changed = CommandLineTool.settings(settings, withMode: mode)
            guard changed != settings else {
                context.output.show(State(mode, changed: false), "The mode is already \(mode.title).")
                return
            }
            if context.isDryRun {
                context.output.wouldChange("switch the mode from \(settings.mode.title) to \(mode.title)", State(mode))
                return
            }
            try await filter.perform(.setSettings(changed))
            context.output.show(State(mode, changed: true), "The mode is now \(mode.title): \(mode.explanation)")
        }
    }

    /// `filter`: whether the rules apply.
    public struct Filter: ToolCommand {
        public static let spec = CommandSpec(
            ["filter"], topic: .switches, summary: "Show or switch whether the rules apply",
            discussion: "Off, GuardDog allows every connection and still shows them in the Monitor. off-for turns it back on by "
                + "itself after a while: give a time (30m, 2h, 1d) or a number of minutes, at most a week.",
            usage: "[on|off|off-for <time>]",
            arguments: [.optional("switch", "On, off, or off for a while; none shows whether the rules apply", choices: [
                OptionSpec.Choice("on", "The rules apply"),
                OptionSpec.Choice("off", "Every connection is allowed, until it’s turned on"),
                OptionSpec.Choice("off-for", "Every connection is allowed for a while: give the time after it"),
            ]),
                        .optional("time", "How long off-for lasts: 30m, 2h, 1d, or a number of minutes")],
            examples: [CommandExample("guarddog filter", "Show whether the rules apply"),
                       CommandExample("guarddog filter off-for 15m", "Allow everything for 15 minutes, then apply the rules again")],
            changes: true,
            json: "{\"filter\": \"on\", \"rulesApply\": true}; off for a while is \"offUntil\", with \"until\".")

        public enum Change: Equatable, Sendable {
            case on, off
            case offFor(TimeInterval)
        }

        public var change: Change?

        public init(_ input: CommandInput) throws {
            switch input.argument(0) {
            case nil:
                change = nil
            case "on", "off":
                if let extra = input.argument(1) { throw CommandLineError(.misuse, "“guarddog filter \(input.arguments[0])” doesn’t take “\(extra)”.") }
                change = input.argument(0) == "on" ? .on : .off
            default:
                guard let text = input.argument(1) else {
                    throw CommandLineError(.misuse, "Say for how long: guarddog filter off-for <time> (30m, 2h, or minutes).")
                }
                let longest = TimeInterval(CommandLineTool.longestPause * 60)
                change = .offFor(try CommandInput.duration(text, named: "The time off", plainUnit: 60, longest: longest))
            }
        }

        struct State: Encodable {
            var filter: String
            var until: Date?
            var rulesApply: Bool
            var changed: Bool?

            init(_ filterSwitch: FilterSwitch, now: Date, changed: Bool? = nil) {
                switch filterSwitch {
                case .on: filter = "on"
                case .off: filter = "off"
                case let .offUntil(end): filter = end > now ? "offUntil" : "on"
                }
                if case let .offUntil(end) = filterSwitch, end > now { until = end }
                rulesApply = filterSwitch.isOn(at: now)
                self.changed = changed
            }
        }

        public func run(_ context: CommandContext) async throws {
            let filter = try await context.filter()
            var settings = try await filter.settings()
            let now = context.now
            guard let change else {
                context.output.show(State(settings.filterSwitch, now: now),
                                    CommandLineTool.switchText(settings.filterSwitch, now: now, timeZone: context.timeZone))
                return
            }
            let wanted: FilterSwitch = switch change {
            case .on: .on
            case .off: .off
            case let .offFor(seconds): .offUntil(now.addingTimeInterval(seconds))
            }
            if case .on = change, settings.filterSwitch.isOn(at: now) {
                context.output.show(State(settings.filterSwitch, now: now, changed: false), "The filter is already on: the rules apply.")
                return
            }
            if case .off = change, case .off = settings.filterSwitch {
                context.output.show(State(settings.filterSwitch, now: now, changed: false), "The filter is already off.")
                return
            }
            if context.isDryRun {
                context.output.wouldChange("switch the filter \(CommandLineTool.switchSummary(wanted, now: now, timeZone: context.timeZone).lowercased())",
                                           State(wanted, now: now))
                return
            }
            settings.filterSwitch = wanted
            try await filter.perform(.setSettings(settings))
            context.output.show(State(wanted, now: now, changed: true), CommandLineTool.switchText(wanted, now: now, timeZone: context.timeZone))
        }
    }
}
