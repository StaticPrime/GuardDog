import Foundation
import Testing
@testable import GuardDogKit

/// Tab completion, worked out from the commands' descriptions.
struct ToolCompletionTests {
    static func words(_ words: String...) -> [String] { ToolCompletion.candidates(words).map(\.word) }

    @Test("nothing typed: every command's first word and every group, each with what it is")
    func firstWords() throws {
        let all = ToolCompletion.candidates([""])
        for command in ToolCatalog.commands where !command.spec.isHidden {
            #expect(all.contains { $0.word == command.spec.path[0] }, "\(command.spec.name)")
        }
        #expect(!all.contains { $0.word == "__complete" })
        #expect(all.first { $0.word == "mode" }?.summary == ToolCommands.Mode.spec.summary)
        #expect(Self.words("mo") == ["mode"])
        #expect(Self.words("xyz").isEmpty)
    }

    @Test("an argument's words, an option's values, and options only when a dash is typed")
    func argumentsAndOptions() {
        #expect(Self.words("mode", "") == ["ask", "allow", "deny"])
        #expect(Self.words("mode", "a") == ["ask", "allow"])
        #expect(Self.words("completion", "") == ["zsh", "bash", "fish"])
        #expect(Self.words("mode", "ask", "").isEmpty)
        #expect(Self.words("mode", "--d") == ["--dry-run"])
        #expect(Self.words("version", "--").contains("--json"))
        #expect(!Self.words("version", "--").contains("--dry-run"))
        #expect(Self.words("help", "--a") == ["--all"])
        #expect(Self.words("--json", "mo") == ["mode"])
        #expect(Self.words("--json", "mode", "d") == ["deny"])
    }

    @Test("help completes the names of the commands it explains")
    func help() {
        #expect(Self.words("help", "mo") == ["mode"])
        #expect(Self.words("help", "mode", "").isEmpty)
    }

    @Test("__complete writes a candidate a line with what it is after a tab; the scripts call it")
    func command() async throws {
        let channel = ScriptedChannel { _ in .failure("Completion doesn’t ask the filter.") }
        let run = await ToolHarness.run(["__complete", "--", "mode", ""], channel: channel)
        #expect(run.status == 0)
        let lines = String(decoding: run.data, as: UTF8.self).split(separator: "\n").map(String.init)
        #expect(lines.map { $0.split(separator: "\t").first.map(String.init) ?? "" } == ["ask", "allow", "deny"])
        #expect(lines.allSatisfy { $0.contains("\t") })
        #expect(channel.requests.isEmpty)
        let options = await ToolHarness.run(["__complete", "--", "mode", "--js"], channel: channel)
        #expect(String(decoding: options.data, as: UTF8.self).hasPrefix("--json\t"))
        for shell in ToolCompletion.Shell.allCases {
            let script = await ToolHarness.run(["completion", shell.rawValue], channel: channel)
            let text = String(decoding: script.data, as: UTF8.self)
            #expect(text.contains("guarddog __complete --"), "\(shell)")
            #expect(text.hasSuffix("\n"))
        }
        #expect(await ToolHarness.run("completion tcsh", channel: channel).status == 2)
        #expect(!ToolHelp.overview(width: 100, style: TextStyle(isOn: false)).contains("__complete"))
    }
}
