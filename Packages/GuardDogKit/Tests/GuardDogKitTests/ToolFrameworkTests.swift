import Foundation
import Testing
@testable import GuardDogKit

/// How guarddog reads what it's given, against the commands' own descriptions.
struct ToolParserTests {
    static func parse(_ line: String) throws -> ParsedCommand {
        try ToolParser.parse(ToolSpecTests.words(line), now: ToolHarness.now, timeZone: ToolHarness.utc)
    }

    static func error(_ line: String) -> CommandLineError? {
        do {
            _ = try parse(line)
            return nil
        } catch {
            return error as? CommandLineError
        }
    }

    @Test("nothing, help, --help and -h give the help, for the command they're about")
    func help() throws {
        for line in ["", "help", "--help", "-h"] {
            let parsed = try Self.parse(line)
            #expect(same(parsed.command, ToolCommands.Help.self), "\(line)")
            #expect(parsed.input.arguments.isEmpty, "\(line)")
        }
        let modeHelp = try Self.parse("mode --help")
        #expect(same(modeHelp.command, ToolCommands.Help.self))
        #expect(modeHelp.input.arguments == ["mode"])
        #expect(try Self.parse("help mode").input.arguments == ["mode"])
        #expect(same(try Self.parse("--version").command, ToolCommands.Version.self))
        #expect(same(try Self.parse("version").command, ToolCommands.Version.self))
    }

    @Test("global options are read wherever they are, and --dry-run only for a command that changes something")
    func globalOptions() throws {
        let parsed = try Self.parse("--json mode ask --dry-run -y")
        #expect(same(parsed.command, ToolCommands.Mode.self))
        #expect(parsed.options == GlobalOptions(json: true, yes: true, dryRun: true))
        #expect(parsed.input.arguments == ["ask"])
        let refused = try #require(Self.error("version --dry-run"))
        #expect(refused.kind == .misuse)
        #expect(refused.message.contains("doesn’t change anything"))
    }

    @Test("a word that isn't a command is misuse, with a close spelling suggested")
    func unknownCommand() throws {
        let error = try #require(Self.error("mdoe ask"))
        #expect(error.kind == .misuse)
        #expect(error.exitCode == 2)
        #expect(error.message.contains("Did you mean “mode”?"))
        #expect(Self.error("--app Safari")?.message.contains("Give a command before its options") == true)
    }

    @Test("an argument's choices are matched apart from capitals and spelled as the choice is; others are refused")
    func choices() throws {
        #expect(try Self.parse("mode ASK").input.arguments == ["ask"])
        let error = try #require(Self.error("mode ak"))
        #expect(error.message.contains("ask, allow or deny"))
        #expect(error.message.contains("Did you mean “ask”?"))
    }

    @Test("too many arguments is misuse; so is an option the command doesn't take, with a suggestion")
    func extras() throws {
        #expect(Self.error("mode ask deny")?.message.contains("doesn’t take “deny”") == true)
        let option = try #require(Self.error("help --al"))
        #expect(option.message.contains("Did you mean --all?"))
    }

    @Test("options: --name value, --name=value, short letters, lists split at commas, given twice refused")
    func options() throws {
        let spec = CommandSpec(["test"], topic: .help, summary: "Test", arguments: [.variadic("item", "Items", optional: true)],
                               options: [.value("for", short: "f", "<time>", "How long"), .list("host", "<name>", "Hosts"),
                                         .flag("quiet", "Quietly"), .value("way", "<way>", "Which way", choices: [.init("in"), .init("out")])])
        let input = try ToolParser.read(["a", "--for", "1h", "--host=a.com,b.com", "-", "--host", "c.com", "--quiet", "--way", "OUT", "--", "--x"],
                                        for: spec, now: ToolHarness.now, timeZone: ToolHarness.utc)
        #expect(input.arguments == ["a", "-", "--x"])
        #expect(input.string("for") == "1h")
        #expect(input.strings("host") == ["a.com", "b.com", "c.com"])
        #expect(input.has("quiet"))
        #expect(input.string("way") == "out")
        let short = try ToolParser.read(["-f", "30m"], for: spec, now: ToolHarness.now, timeZone: ToolHarness.utc)
        #expect(short.string("for") == "30m")
        for wrong in [["--for"], ["--for", "--quiet"], ["--for", "1h", "--for", "2h"], ["--quiet=yes"], ["--way", "up"], ["-z"]] {
            #expect(throws: CommandLineError.self, "\(wrong)") { try ToolParser.read(wrong, for: spec, now: ToolHarness.now, timeZone: ToolHarness.utc) }
        }
        // A negative number, or "-", is a value, not an option.
        #expect(try ToolParser.read(["-5"], for: spec, now: ToolHarness.now, timeZone: ToolHarness.utc).arguments == ["-5"])
    }

    @Test("a missing argument names what's missing and shows the usage")
    func missingArgument() throws {
        let spec = CommandSpec(["show"], topic: .help, summary: "Show", arguments: [.required("rule", "The rule")])
        do {
            _ = try ToolParser.read([], for: spec, now: ToolHarness.now, timeZone: ToolHarness.utc)
            Issue.record("No error")
        } catch let error as CommandLineError {
            #expect(error.message == "Say which rule: guarddog show <rule>.")
        }
    }

    @Test("lengths of time: units, several together, and a bare number only when a unit is given for one")
    func durations() throws {
        #expect(CommandValues.duration("30s") == 30)
        #expect(CommandValues.duration("10m") == 600)
        #expect(CommandValues.duration("2h") == 7_200)
        #expect(CommandValues.duration("3d") == 259_200)
        #expect(CommandValues.duration("1w") == 604_800)
        #expect(CommandValues.duration("1h30m") == 5_400)
        #expect(CommandValues.duration("1h 30m") == 5_400)
        #expect(CommandValues.duration("2 hours") == 7_200)
        #expect(CommandValues.duration("90") == nil)
        #expect(CommandValues.duration("soon") == nil)
        #expect(CommandValues.duration("") == nil)
        #expect(try CommandInput.duration("90", named: "x", plainUnit: 60) == 5_400)
        #expect(throws: CommandLineError.self) { try CommandInput.duration("2w", named: "x", longest: 604_800) }
        #expect(throws: CommandLineError.self) { try CommandInput.duration("0m", named: "x") }
    }

    @Test("moments: now, today, yesterday, a time ago and dates")
    func moments() throws {
        let now = ToolHarness.now
        let utc = ToolHarness.utc
        #expect(CommandValues.moment("now", now: now, timeZone: utc) == now)
        #expect(CommandValues.moment("2h", now: now, timeZone: utc) == now.addingTimeInterval(-7_200))
        #expect(CommandValues.moment("2h ago", now: now, timeZone: utc) == now.addingTimeInterval(-7_200))
        #expect(CommandValues.moment("today", now: now, timeZone: utc) == CommandLineTool.parseDate("2025-12-06", timeZone: utc))
        #expect(CommandValues.moment("yesterday", now: now, timeZone: utc) == CommandLineTool.parseDate("2025-12-05", timeZone: utc))
        #expect(CommandValues.moment("2025-12-01T09:30", now: now, timeZone: utc) == CommandLineTool.parseDate("2025-12-01T09:30:00Z"))
        #expect(CommandValues.moment("whenever", now: now, timeZone: utc) == nil)
    }

    @Test("typed options: numbers in range, true or false, ports, and only one of several flags")
    func typedOptions() throws {
        let spec = CommandSpec(["t"], topic: .help, summary: "T", options: [
            .value("limit", "<n>", "N"), .value("volume", "<v>", "V"), .value("on", "<b>", "B"), .list("port", "<ports>", "P"),
            .flag("allow", "A"), .flag("deny", "D"), .value("since", "<time>", "S"),
        ])
        func input(_ words: [String]) throws -> CommandInput {
            try ToolParser.read(words, for: spec, now: ToolHarness.now, timeZone: ToolHarness.utc)
        }
        #expect(try input(["--limit", "20"]).int("limit", in: 1...100) == 20)
        #expect(throws: CommandLineError.self) { try input(["--limit", "0"]).int("limit", in: 1...100) }
        #expect(try input(["--volume", "0.5"]).number("volume", in: 0...1) == 0.5)
        #expect(try input(["--on", "off"]).bool("on") == false)
        #expect(throws: CommandLineError.self) { try input(["--on", "maybe"]).bool("on") }
        #expect(try input(["--port", "80,443", "--port", "8000-8100"]).ports("port") == PortSet([80...80, 443...443, 8000...8100]))
        #expect(throws: CommandLineError.self) { try input(["--port", "http"]).ports("port") }
        #expect(try input(["--deny"]).oneOf(["allow", "deny"]) == "deny")
        #expect(throws: CommandLineError.self) { try input(["--allow", "--deny"]).oneOf(["allow", "deny"]) }
        #expect(try input(["--since", "1h"]).moment("since") == ToolHarness.now.addingTimeInterval(-3_600))
        #expect(throws: CommandLineError.self) { try input(["--since", "later"]).moment("since") }
    }

    @Test("typos: close words are suggested, far ones aren't")
    func closest() {
        #expect(ToolParser.closest(to: "stauts", among: ["status", "stats"]) == "status")
        #expect(ToolParser.closest(to: "blocklist", among: ["blocklists", "groups"]) == "blocklists")
        #expect(ToolParser.closest(to: "xyz", among: ["status", "rules"]) == nil)
        #expect(ToolParser.editDistance("kitten", "sitting") == 3)
    }
}

/// The commands' descriptions: every one well formed, and its examples ones guarddog reads.
struct ToolSpecTests {
    static func words(_ line: String) -> [String] { ToolHarness.words(line) }

    @Test("every command has its own words, and so does every other spelling of them")
    func uniquePaths() {
        var seen: Set<[String]> = []
        for command in ToolCatalog.commands {
            for path in [command.spec.path] + command.spec.aliases {
                #expect(!seen.contains(path), "\(path) names two commands")
                seen.insert(path)
            }
            #expect(!command.spec.path.isEmpty)
        }
        for group in ToolCatalog.groups {
            #expect(ToolCatalog.command(at: [group.name]) == nil, "\(group.name) is a group and a command")
            if let defaultCommand = group.defaultCommand {
                #expect(ToolCatalog.command(at: [group.name, defaultCommand]) != nil, "\(group.name)'s default \(defaultCommand) isn't a command")
            }
        }
        for command in ToolCatalog.commands where command.spec.path.count > 1 {
            #expect(ToolCatalog.group(named: command.spec.path[0]) != nil, "\(command.spec.name) has no group")
        }
    }

    @Test("every option is named once, keeps clear of the options every command takes, and says what it does")
    func wellFormedOptions() {
        let global = Set(ToolParser.globalOptions.map(\.name))
        for command in ToolCatalog.commands {
            let spec = command.spec
            let names = spec.options.map(\.name)
            #expect(Set(names).count == names.count, "\(spec.name) names an option twice")
            let shorts = spec.options.compactMap(\.short)
            #expect(Set(shorts).count == shorts.count, "\(spec.name) gives a letter twice")
            for option in spec.options {
                #expect(!global.contains(option.name), "\(spec.name) takes --\(option.name), which every command takes")
                #expect(option.short != "y" && option.short != "h", "\(spec.name) gives -\(option.short.map(String.init) ?? "")")
                #expect(!option.summary.isEmpty, "\(spec.name) --\(option.name) says nothing")
                #expect(option.name == option.name.lowercased(), "\(spec.name) --\(option.name) has capitals")
                #expect(option.kind == .flag || option.placeholder.hasPrefix("<"), "\(spec.name) --\(option.name)'s placeholder")
            }
            for (index, argument) in spec.arguments.enumerated() {
                #expect(!argument.summary.isEmpty, "\(spec.name) <\(argument.name)> says nothing")
                if argument.isVariadic { #expect(index == spec.arguments.count - 1, "\(spec.name): only the last argument repeats") }
            }
            #expect(!spec.summary.isEmpty)
            #expect(spec.summary.first?.isUppercase == true, "\(spec.name)'s summary starts in lower case")
            #expect(spec.summary.last != ".", "\(spec.name)'s summary ends with a full stop")
            // The overview gives a summary what's left of a 100-column line after the usage's 28 and a gap of 2.
            if !spec.isHidden {
                #expect(spec.summary.count <= 70, "\(spec.name)'s summary is too long for one line of the overview (\(spec.summary.count) > 70)")
            }
        }
    }

    @Test("every example in the help is one guarddog reads, as the command it's under")
    func examplesParse() throws {
        for command in ToolCatalog.commands {
            for example in command.spec.examples {
                let words = Self.words(example.command)
                #expect(words.first == "guarddog", "\(example.command)")
                do {
                    let parsed = try ToolParser.parse(Array(words.dropFirst()), now: ToolHarness.now, timeZone: ToolHarness.utc)
                    let shown = same(parsed.command, ToolCommands.Help.self) ? parsed.input.arguments : parsed.command.spec.path
                    #expect(same(parsed.command, command) || shown == command.spec.path || same(command, ToolCommands.Help.self),
                            "“\(example.command)” runs \(parsed.command.spec.name), not \(command.spec.name)")
                    _ = try parsed.command.init(parsed.input)
                } catch {
                    Issue.record("“\(example.command)” isn’t read: \(error.localizedDescription)")
                }
            }
        }
    }

    @Test("the help lists every command; each command's help has its usage, options and examples")
    func help() throws {
        let overview = ToolHelp.overview(width: 100, style: TextStyle(isOn: false))
        for command in ToolCatalog.commands where !command.spec.isHidden {
            #expect(overview.contains(command.spec.summary), "\(command.spec.name) isn’t in the overview")
        }
        let mode = ToolHelp.command(ToolCommands.Mode.spec, width: 100, style: TextStyle(isOn: false))
        #expect(mode.hasPrefix("Usage: guarddog mode [ask|allow|deny]"))
        #expect(mode.contains("Examples:"))
        #expect(mode.contains("guarddog mode deny"))
        #expect(mode.contains("--dry-run"))
        for line in overview.split(separator: "\n") { #expect(line.count <= 100, "Too wide: \(line)") }
    }

    @Test("text is wrapped to the width, under its indent, keeping indented lines as they are")
    func wrapping() {
        let text = ToolHelp.wrap("one two three four five six\n\n  keep   this", width: 24, indent: 2)
        #expect(text == "  one two three four\n  five six\n\n    keep   this")
    }
}

/// The help, the version, the mode and the filter switch, run as typed.
struct ToolCoreCommandTests {
    /// A filter whose settings change as they're set.
    final class SettingsFilter: @unchecked Sendable {
        private let lock = NSLock()
        private var current: FilterSettings
        let channel: ScriptedChannel

        init(_ settings: FilterSettings = FilterSettings(mode: .ask), locked: Bool = false, administratorSaysYes: Bool = true) {
            current = settings
            let box = Box()
            channel = ScriptedChannel(administratorSaysYes: administratorSaysYes) { request in box.filter?.answer(request, locked: locked) ?? .failure("gone") }
            box.filter = self
        }

        var settings: FilterSettings { lock.withLock { current } }

        private var unlocked = false

        func answer(_ request: FilterRequest, locked: Bool) -> FilterResponse {
            lock.withLock {
                switch request {
                case .settings: return .settings(current)
                case let .setSettings(settings):
                    if locked, !unlocked { return .locked("GuardDog wants to change its settings.") }
                    current = settings
                    return .ok
                case .unlock: unlocked = true; return .access(unlockedUntil: nil)
                default: return .failure("Not in this test.")
                }
            }
        }

        final class Box: @unchecked Sendable { weak var filter: SettingsFilter? }
    }

    @Test("mode shows the mode, sets it, says when it's already so, and a dry run changes nothing")
    func mode() async throws {
        let filter = SettingsFilter()
        let shown = await ToolHarness.run("mode", channel: filter.channel)
        #expect(shown.status == 0)
        #expect(shown.output.hasPrefix("Ask: "))
        let dry = await ToolHarness.run("mode deny --dry-run", channel: filter.channel)
        #expect(dry.output == "Would switch the mode from Ask to Deny Silently. Nothing changed: this was a dry run.\n")
        #expect(filter.settings.mode == .ask)
        let set = await ToolHarness.run("mode deny", channel: filter.channel)
        #expect(set.status == 0)
        #expect(set.output.hasPrefix("The mode is now Deny Silently"))
        #expect(filter.settings.mode == .denySilently)
        #expect(filter.settings.hasChosenMode)
        let again = await ToolHarness.run("mode deny", channel: filter.channel)
        #expect(again.output == "The mode is already Deny Silently.\n")
        let json = try await ToolHarness.run("mode --json", channel: filter.channel).json() as? [String: Any]
        #expect(json?["mode"] as? String == "deny")
        #expect(json?["title"] as? String == "Deny Silently")
    }

    @Test("filter shows and switches the rules, off for a while included, with JSON")
    func filterSwitch() async throws {
        let filter = SettingsFilter()
        #expect(await ToolHarness.run("filter", channel: filter.channel).output == "The filter is on: the rules apply.\n")
        let off = await ToolHarness.run("filter off-for 90", channel: filter.channel)
        #expect(off.status == 0)
        #expect(filter.settings.filterSwitch == .offUntil(ToolHarness.now.addingTimeInterval(5_400)))
        let json = try await ToolHarness.run("filter --json", channel: filter.channel).json() as? [String: Any]
        #expect(json?["filter"] as? String == "offUntil")
        #expect(json?["rulesApply"] as? Bool == false)
        #expect(json?["until"] as? String == "2025-12-06T07:16:40Z")
        _ = await ToolHarness.run("filter on", channel: filter.channel)
        #expect(filter.settings.filterSwitch == .on)
        #expect(await ToolHarness.run("filter off-for", channel: filter.channel).status == 2)
        #expect(await ToolHarness.run("filter off-for 2w", channel: filter.channel).status == 2)
        #expect(await ToolHarness.run("filter on now", channel: filter.channel).status == 2)
    }

    @Test("a locked change asks an administrator, then goes through; refused, nothing changes and the exit status is 2")
    func administrator() async throws {
        let filter = SettingsFilter(locked: true)
        let run = await ToolHarness.run("mode allow", channel: filter.channel)
        #expect(run.status == 0)
        #expect(filter.channel.administratorAsked == 1)
        #expect(filter.settings.mode == .allowSilently)
        let refusing = SettingsFilter(locked: true, administratorSaysYes: false)
        let refused = await ToolHarness.run("mode allow", channel: refusing.channel)
        #expect(refused.status == 2)
        #expect(refused.error.contains("No administrator"))
        #expect(refusing.settings.mode == .ask)
    }

    @Test("as it starts, guarddog reads without asking, and a change asks an administrator once for the command, then goes through: catches a command that's locked out, or changes GuardDog quietly")
    func asksBeforeChanging() async throws {
        let sample = SampleChannel(allowsCommandLine: false)
        #expect(await ToolHarness.run("mode", sample: sample).output.hasPrefix("Ask: "))
        for line in ["status", "filter", "rules", "log", "settings get mode", "security", "dns", "profiles"] {
            let run = await ToolHarness.run(line, sample: sample)
            #expect(run.status == 0, "\(line): \(run.error)")
        }
        #expect(sample.administratorAsked == 0, "reading asks no one")

        let changed = await ToolHarness.run("mode deny", sample: sample)
        #expect(changed.status == 0, "\(changed.error)")
        #expect(sample.administratorAsked == 1 && sample.settings.mode == .denySilently)
        #expect(sample.requests.contains { if case .unlock = $0 { true } else { false } }, "the filter checks the administrator's say-so")

        // Let make changes without asking, guarddog changes what the lock doesn't cover as GuardDog does, and asks for what it does.
        sample.relock()
        sample.allowsCommandLine = true
        _ = await ToolHarness.run("mode ask", sample: sample)
        #expect(sample.administratorAsked == 1 && sample.settings.mode == .ask)
        sample.change { $0.security.locksSwitching = true }
        _ = await ToolHarness.run("mode allow", sample: sample)
        #expect(sample.administratorAsked == 2 && sample.settings.mode == .allowSilently)
    }

    @Test("a change no administrator says yes to changes nothing, exit status 2; with --json, the error is JSON")
    func refused() async throws {
        let sample = SampleChannel(administratorSaysYes: false, allowsCommandLine: false)
        let run = await ToolHarness.run("mode deny", sample: sample)
        #expect(run.status == 2 && run.error.contains("No administrator"))
        #expect(sample.settings.mode == .ask)
        let json = await ToolHarness.run("mode deny --json", sample: sample)
        let object = try JSONSerialization.jsonObject(with: Data(json.error.utf8)) as? [String: [String: Any]]
        #expect(object?["error"]?["kind"] as? String == "notAllowed")
        #expect(object?["error"]?["exitStatus"] as? Int == 2)
        #expect(json.output.isEmpty)
        #expect(CommandLineError.noAdministratorDialog.exitCode == 2 && CommandLineError.noAdministratorDialog.message.contains("sudo"))
    }

    @Test("with sudo, guarddog changes without asking, whatever Settings ▸ Security says: catches root asked for a password")
    func rootNeverAsks() async throws {
        let sample = SampleChannel(allowsCommandLine: false, userID: 0)
        sample.change {
            $0.security.locksSwitching = true
            $0.security.locksRules = true
        }
        let mode = await ToolHarness.run("mode deny", sample: sample)
        #expect(mode.status == 0, "\(mode.error)")
        let rule = await ToolHarness.run("rules add deny any --host root.example", sample: sample)
        #expect(rule.status == 0, "\(rule.error)")
        #expect(sample.administratorAsked == 0)
        #expect(sample.settings.mode == .denySilently && sample.rules.contains { $0.remote == .hosts(["root.example"]) })
    }

    @Test("against the sample filter: its mode shown and set, a lock asked of an administrator")
    func sample() async throws {
        let sample = SampleChannel()
        #expect(await ToolHarness.run("mode", sample: sample).output.hasPrefix("Ask: "))
        sample.change { $0.security.locksSwitching = true }
        let locked = await ToolHarness.run("mode deny", sample: sample)
        #expect(locked.status == 0, "\(locked.error)")
        #expect(sample.administratorAsked == 1)
        #expect(sample.settings.mode == .denySilently)
    }

    @Test("help: the overview, a command's, an unknown one's, and every command as JSON")
    func help() async throws {
        let channel = ScriptedChannel { _ in .failure("The help doesn’t ask the filter.") }
        let overview = await ToolHarness.run("help", channel: channel)
        #expect(overview.status == 0)
        #expect(overview.output.contains("Mode and filter"))
        let mode = await ToolHarness.run("mode -h", channel: channel)
        #expect(mode.output.hasPrefix("Usage: guarddog mode"))
        #expect(await ToolHarness.run("help nonsense", channel: channel).status == 2)
        let json = try await ToolHarness.run("help --json", channel: channel).decoded([ToolHelp.CommandReference].self)
        #expect(json.contains { $0.command == "mode" && $0.arguments.first?.choices.map(\.name) == ["ask", "allow", "deny"] })
        #expect(channel.requests.isEmpty)
        let version = await ToolHarness.run("--version", channel: channel)
        #expect(version.output == "guarddog 1.0.0 (3)\n")
    }

    @Test("asking first: --yes goes ahead; on a terminal the answer decides; otherwise it stops, saying to add --yes")
    func confirming() throws {
        let environment = { (console: MemoryConsole) in
            ToolEnvironment(console: console, connect: { ScriptedChannel { _ in .ok } })
        }
        let yes = CommandContext(environment: environment(MemoryConsole()), options: GlobalOptions(yes: true))
        #expect(throws: Never.self) { try yes.confirm("Delete 3 rules?") }
        let piped = CommandContext(environment: environment(MemoryConsole()), options: GlobalOptions())
        #expect(throws: CommandLineError.self) { try piped.confirm("Delete 3 rules?") }
        let agreeing = MemoryConsole(terminal: true, lines: ["y"])
        #expect(throws: Never.self) { try CommandContext(environment: environment(agreeing), options: GlobalOptions()).confirm("Delete 3 rules?") }
        #expect(agreeing.error == "Delete 3 rules? [y/N] ")
        let refusing = MemoryConsole(terminal: true, lines: ["n"])
        #expect(throws: CommandLineError.self) { try CommandContext(environment: environment(refusing), options: GlobalOptions()).confirm("Delete?") }
    }

    @Test("finding things by name, by ID or the start of one; more than one or none is said plainly")
    func lookup() throws {
        struct Item { var id: UUID; var name: String }
        let a = Item(id: UUID(uuidString: "3F2A91C0-0000-4000-8000-000000000001")!, name: "Work")
        let b = Item(id: UUID(uuidString: "3F2A91C0-0000-4000-8000-000000000002")!, name: "Home")
        let c = Item(id: UUID(uuidString: "77777777-0000-4000-8000-000000000003")!, name: "work")
        let items = [a, b, c]
        func find(_ text: String) throws -> Item { try ToolLookup.find(text, in: items, kind: "profile", id: \.id, name: \.name) }
        #expect(try find("Work").id == a.id)
        #expect(try find("home").id == b.id)
        #expect(try find("7777").id == c.id)
        #expect(try find(a.id.uuidString).id == a.id)
        #expect(throws: CommandLineError.self) { try find("3f2a") }
        #expect(throws: CommandLineError.self) { try find("Office") }
        // Two spelled exactly alike: neither is picked.
        let twin = Item(id: UUID(uuidString: "99999999-0000-4000-8000-000000000004")!, name: "Home")
        #expect(throws: CommandLineError.self) { try ToolLookup.find("Home", in: items + [twin], kind: "profile", id: \.id, name: \.name) }
        #expect(try ToolLookup.find("9999", in: items + [twin], kind: "profile", id: \.id, name: \.name).id == twin.id)
        #expect(ToolLookup.shortID(a.id) == "3f2a91c0")
        let safari = ProcessIdentity(signingID: "com.apple.Safari", teamID: nil, signer: .apple, path: "/Applications/Safari.app/Contents/MacOS/Safari",
                                     cdhash: nil, bundleID: "com.apple.Safari")
        for typed in ["Safari", "safari", "com.apple.Safari", "/Applications/Safari.app", "Safari.app"] {
            #expect(ToolLookup.app(safari, matches: typed), "\(typed)")
        }
        #expect(!ToolLookup.app(safari, matches: "Saf"))
    }
}
