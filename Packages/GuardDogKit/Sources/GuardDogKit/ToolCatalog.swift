import Foundation

// Every guarddog command, and running one. Each area of GuardDog keeps its commands in a file of its own
// (ToolCommands+Rules.swift, +Library, +Settings, +Monitor, +System), listed here.

/// Where the commands' types live: `ToolCommands.Mode`, `ToolCommands.Rules.Add`.
public enum ToolCommands {}

public enum ToolCatalog {
    /// Every command, in the order the help lists them.
    public static var commands: [any ToolCommand.Type] {
        monitorCommands + coreCommands + rulesCommands + libraryCommands + systemCommands + settingsCommands + helpCommands
    }

    /// The words commands share: `guarddog rules …`.
    public static var groups: [CommandGroup] {
        monitorGroups + rulesGroups + libraryGroups + systemGroups + settingsGroups
    }

    /// The command these words name, by its own words or by another spelling of them.
    public static func command(at path: [String]) -> (any ToolCommand.Type)? {
        commands.first { $0.spec.path == path } ?? commands.first { $0.spec.aliases.contains(path) }
    }

    public static func group(named name: String) -> CommandGroup? {
        groups.first { $0.name == name }
    }

    /// The commands under a group's word.
    public static func commands(in group: String) -> [any ToolCommand.Type] {
        commands.filter { $0.spec.path.count > 1 && $0.spec.path[0] == group }
    }
}

/// Runs guarddog.
public enum GuardDogTool {
    /// Reads the arguments (without the tool's own name), runs the command, and returns the exit status: 0 when it
    /// worked, 1 when it failed, 2 when it wasn't allowed or was given wrongly. What went wrong is written on standard
    /// error (as JSON with --json).
    public static func run(_ arguments: [String], environment: ToolEnvironment) async -> Int32 {
        let json = arguments.prefix { $0 != "--" }.contains("--json")
        do {
            let parsed = try ToolParser.parse(arguments, now: environment.now(), timeZone: environment.timeZone)
            let command = try parsed.command.init(parsed.input)
            try await command.run(CommandContext(environment: environment, options: parsed.options))
            return 0
        } catch {
            return report(error, json: json, console: environment.console)
        }
    }

    /// Says why the command stopped, and returns the exit status it stops with.
    public static func report(_ error: Error, json: Bool, console: any ToolConsole) -> Int32 {
        let failure = error as? CommandLineError ?? CommandLineError(.failure, error.localizedDescription)
        if json {
            console.write(ToolJSON.text(ErrorReport(failure)) + "\n", toError: true)
        } else {
            console.write(failure.message + "\n", toError: true)
        }
        return failure.exitCode
    }

    /// What --json writes on standard error when a command stops: `{"error": {"kind": "misuse", "message": "…",
    /// "exitStatus": 2}}`.
    struct ErrorReport: Encodable {
        struct Details: Encodable {
            var kind: String
            var message: String
            var exitStatus: Int32
        }

        var error: Details

        init(_ failure: CommandLineError) {
            let kind = switch failure.kind {
            case .failure: "failure"
            case .notAllowed: "notAllowed"
            case .misuse: "misuse"
            }
            error = Details(kind: kind, message: failure.message, exitStatus: failure.exitCode)
        }
    }
}
