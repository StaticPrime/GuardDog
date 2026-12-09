import Foundation

/// Tab completion: what can come next on a guarddog command line, worked out from the commands' own descriptions, so
/// it can't fall behind them. The shells' scripts (`guarddog completion zsh`) ask `guarddog __complete` each time Tab is
/// pressed; nothing is asked of the filter, so it's quick and works with the command turned off.
public enum ToolCompletion {
    /// A word that can come next, and what it is.
    public struct Candidate: Equatable, Sendable {
        public var word: String
        public var summary: String

        public init(_ word: String, _ summary: String) {
            self.word = word
            self.summary = summary
        }

        /// "word<tab>summary": the line the scripts read.
        public var line: String { summary.isEmpty ? word : "\(word)\t\(summary)" }
    }

    /// What can complete the last of `words`: the words after "guarddog", the last being the one typed so far (empty when
    /// nothing is typed yet). An empty answer lets the shell offer file names.
    public static func candidates(_ words: [String]) -> [Candidate] {
        var words = words
        let typed = words.popLast() ?? ""
        let found = command(in: words)
        guard let found else {
            // Still choosing a command: the words that can come next in a command's name.
            let named = words.filter { !$0.hasPrefix("-") }.map { $0.lowercased() }
            if typed.hasPrefix("-") { return matching(typed, in: globalCandidates(changes: false)) }
            return matching(typed, in: nextWords(after: named))
        }
        let spec = found.type.spec
        // The value of the option just given.
        if let last = found.rest.last, let option = option(last, in: spec), option.kind != .flag, !last.contains("=") {
            return matching(typed, in: option.choices.map { Candidate($0.name, $0.summary) })
        }
        if typed.hasPrefix("-") {
            if let equals = typed.firstIndex(of: "="), let option = option(String(typed[..<equals]), in: spec) {
                let prefix = String(typed[...equals])
                return matching(typed, in: option.choices.map { Candidate(prefix + $0.name, $0.summary) })
            }
            let own = spec.options.filter { !$0.isHidden }.map { Candidate("--\($0.name)", $0.summary) }
            return matching(typed, in: own + globalCandidates(changes: spec.changes))
        }
        // `help` completes the name of the command it's about.
        if same(found.type, ToolCommands.Help.self) {
            return matching(typed, in: nextWords(after: arguments(found.rest, spec: spec).map { $0.lowercased() }))
        }
        let index = arguments(found.rest, spec: spec).count
        guard !spec.arguments.isEmpty else { return [] }
        let argument = index < spec.arguments.count ? spec.arguments[index] : spec.arguments.last.flatMap { $0.isVariadic ? $0 : nil }
        return matching(typed, in: argument?.choices.map { Candidate($0.name, $0.summary) } ?? [])
    }

    // MARK: Finding the command

    private struct Found {
        var type: any ToolCommand.Type
        /// What comes after the command's name.
        var rest: [String]
    }

    /// The command the words name so far, as the parser would find it: the longest run of leading words that names one,
    /// or a group's word followed by what isn't a word of the group (its default command's arguments).
    private static func command(in words: [String]) -> Found? {
        let global = Set(ToolParser.globalOptions.map { "--\($0.name)" })
        let rest = words.drop { global.contains($0) }
        let leading = Array(rest.prefix { !$0.hasPrefix("-") }).map { $0.lowercased() }
        for length in stride(from: min(leading.count, 3), through: 1, by: -1) {
            if let type = ToolCatalog.command(at: Array(leading.prefix(length))) {
                return Found(type: type, rest: Array(rest.dropFirst(length)))
            }
        }
        return nil
    }

    /// The words that can follow `path` in a command's name (or a group's), with what each is.
    private static func nextWords(after path: [String]) -> [Candidate] {
        var seen: Set<String> = []
        var candidates: [Candidate] = []
        func add(_ word: String, _ summary: String) {
            guard seen.insert(word).inserted else { return }
            candidates.append(Candidate(word, summary))
        }
        let commands = ToolCatalog.commands.filter { !$0.spec.isHidden }
        if path.isEmpty {
            for group in ToolCatalog.groups { add(group.name, group.summary) }
        }
        for command in commands {
            for name in [command.spec.path] + command.spec.aliases where name.count > path.count && Array(name.prefix(path.count)) == path {
                let word = name[path.count]
                // A word that's only the start of longer names says what its group is for.
                let summary = name.count == path.count + 1 ? command.spec.summary : ToolCatalog.group(named: word)?.summary ?? ""
                add(word, summary)
            }
        }
        return candidates.sorted { $0.word < $1.word }
    }

    /// The options every command takes; --dry-run only where it means something.
    private static func globalCandidates(changes: Bool) -> [Candidate] {
        ToolParser.globalOptions.filter { changes || $0.name != "dry-run" }.map { Candidate("--\($0.name)", $0.summary) }
    }

    /// The option a word names: `--for`, `--for=1h`, `-f`.
    private static func option(_ word: String, in spec: CommandSpec) -> OptionSpec? {
        if word.hasPrefix("--") {
            let name = String(word.dropFirst(2).prefix { $0 != "=" })
            return spec.option(named: name) ?? spec.option(named: name.lowercased())
        }
        guard word.hasPrefix("-"), word.count == 2, let letter = word.last else { return nil }
        return spec.option(short: letter)
    }

    /// The arguments among what follows a command's name: what isn't an option or an option's value.
    private static func arguments(_ rest: [String], spec: CommandSpec) -> [String] {
        var arguments: [String] = []
        var index = 0
        while index < rest.count {
            let word = rest[index]
            index += 1
            if word == "--" {
                arguments += rest[index...]
                break
            }
            if let option = option(word, in: spec) {
                if option.kind != .flag, !word.contains("=") { index += 1 }
                continue
            }
            if word.hasPrefix("-"), word.count > 1, Int(word) == nil { continue }
            arguments.append(word)
        }
        return arguments
    }

    private static func matching(_ typed: String, in candidates: [Candidate]) -> [Candidate] {
        candidates.filter { $0.word.lowercased().hasPrefix(typed.lowercased()) }
    }

    private static func same(_ a: any ToolCommand.Type, _ b: any ToolCommand.Type) -> Bool {
        ObjectIdentifier(a) == ObjectIdentifier(b)
    }

    // MARK: The shells' scripts

    public enum Shell: String, CaseIterable, Sendable {
        case zsh, bash, fish
    }

    /// The completion script for a shell. Each asks `guarddog __complete -- <words>` for the candidates, one a line,
    /// with what each is after a tab.
    public static func script(for shell: Shell) -> String {
        switch shell {
        case .zsh:
            """
            #compdef guarddog
            # guarddog's tab completion for zsh. Add this line to ~/.zshrc, after compinit:
            #   source <(guarddog completion zsh)
            _guarddog() {
              local -a candidates
              local line
              for line in "${(@f)$(guarddog __complete -- "${(@)words[2,CURRENT]}" 2>/dev/null)}"; do
                [[ -n $line ]] || continue
                candidates+=("${${line%%$'\\t'*}//:/\\\\:}:${line#*$'\\t'}")
              done
              if (( ${#candidates} )); then
                _describe -t guarddog 'guarddog' candidates
              else
                _files
              fi
            }
            if [[ $funcstack[1] == _guarddog ]]; then
              _guarddog "$@"
            else
              compdef _guarddog guarddog
            fi

            """
        case .bash:
            """
            # guarddog's tab completion for bash. Add this line to ~/.bash_profile:
            #   source <(guarddog completion bash)
            _guarddog() {
              local IFS=$'\\n'
              local words
              words=$(guarddog __complete -- "${COMP_WORDS[@]:1:COMP_CWORD}" 2>/dev/null | cut -f1)
              COMPREPLY=($(compgen -W "$words" -- "${COMP_WORDS[COMP_CWORD]}"))
            }
            complete -o default -F _guarddog guarddog

            """
        case .fish:
            """
            # guarddog's tab completion for fish. Save it where fish looks:
            #   guarddog completion fish > ~/.config/fish/completions/guarddog.fish
            complete -c guarddog -f -a '(guarddog __complete -- (commandline -opc)[2..-1] (commandline -ct) 2>/dev/null)'

            """
        }
    }
}

extension ToolCommands {
    /// `guarddog completion zsh`: the script that makes Tab complete guarddog's commands and options.
    public struct Completion: ToolCommand {
        public static let spec = CommandSpec(
            ["completion"], topic: .help, summary: "Write the script that makes Tab complete guarddog’s commands",
            discussion: "Tab then completes guarddog’s commands, their options and the words they take, worked out from the same "
                + "descriptions as this help. For zsh, add “source <(guarddog completion zsh)” to ~/.zshrc (after compinit); for "
                + "bash, “source <(guarddog completion bash)” to ~/.bash_profile; for fish, save the script as "
                + "~/.config/fish/completions/guarddog.fish.",
            arguments: [.required("shell", "The shell", choices: ToolCompletion.Shell.allCases.map { OptionSpec.Choice($0.rawValue) })],
            examples: [CommandExample("guarddog completion zsh", "The script for zsh"),
                       CommandExample("guarddog completion fish", "The script for fish")],
            json: "{\"shell\": \"zsh\", \"script\": \"…\"}.")

        public var shell: ToolCompletion.Shell

        public init(_ input: CommandInput) throws {
            guard let shell = input.argument(0).flatMap(ToolCompletion.Shell.init(rawValue:)) else {
                throw CommandLineError(.misuse, "Say which shell: zsh, bash or fish.")
            }
            self.shell = shell
        }

        public func run(_ context: CommandContext) async throws {
            let script = ToolCompletion.script(for: shell)
            if context.output.isJSON {
                context.output.json(["shell": shell.rawValue, "script": script])
            } else {
                context.output.data(Data(script.utf8))
            }
        }
    }

    /// `guarddog __complete -- <words>`: what the completion scripts ask; not in the help.
    public struct CompleteWords: ToolCommand {
        public static let spec = CommandSpec(
            ["__complete"], topic: .help, summary: "Write what can come next on a guarddog command line, for tab completion",
            arguments: [.variadic("word", "The words after guarddog, the last being the one typed so far", optional: true)],
            isHidden: true)

        public var words: [String]

        public init(_ input: CommandInput) throws {
            words = input.arguments
        }

        public func run(_ context: CommandContext) async throws {
            let lines = ToolCompletion.candidates(words.isEmpty ? [""] : words).map(\.line)
            if !lines.isEmpty { context.output.data(Data((lines.joined(separator: "\n") + "\n").utf8)) }
        }
    }
}
