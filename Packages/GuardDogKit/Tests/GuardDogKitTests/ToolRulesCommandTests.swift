import Foundation
import Testing
@testable import GuardDogKit

// guarddog's rules and alerts commands, run as typed: against the sample filter (its rules, groups, profiles,
// blocklists, ended rules and the connection waiting for an answer), and against a scripted filter for what the sample
// can't show (alerts for changed code, alerts coming and going, the connection ending).

/// The sample's rules and apps, as the tests name them.
private enum RulesSample {
    /// The apps "installed": the ones the tests name (sync-tool isn't one: GuardDog has only seen it connect).
    static let apps = [SampleTraffic.safari, SampleTraffic.mail, SampleTraffic.terminal, SampleTraffic.puggleDocs]

    /// A sample rule's ID from its code: "0004" is 5A3B1E00-0004-4000-8000-000000000004.
    static func id(_ code: String) -> UUID { UUID(uuidString: "5A3B1E00-\(code)-4000-8000-00000000\(code)")! }

    static func rule(_ code: String, in sample: SampleChannel) -> Rule? { sample.rules.first { $0.id == id(code) } }

    /// Runs guarddog against the sample, at its time, with the apps installed.
    static func run(_ line: String, _ sample: SampleChannel, console: MemoryConsole = MemoryConsole(), state: URL? = nil) async -> ToolRun {
        await ToolHarness.run(line, sample: sample, console: console, apps: apps, state: state)
    }

    /// The output, read as a JSON object.
    static func object(_ run: ToolRun) throws -> [String: Any] {
        let json = try? run.json()
        return try #require(json as? [String: Any], "\(run.output)\(run.error)")
    }

    /// The IDs of the rules a JSON list holds.
    static func ids(_ object: [String: Any], key: String = "rules") -> [String] {
        (object[key] as? [[String: Any]] ?? []).compactMap { $0["id"] as? String }
    }

    /// The sample, with Settings ▸ Security locking rules.
    static func locked(administratorSaysYes: Bool = true) -> SampleChannel {
        let sample = SampleChannel(administratorSaysYes: administratorSaysYes)
        sample.change { $0.security.locksRules = true }
        return sample
    }

    /// Runs each line and checks its exit status and what it says on standard error.
    static func refusals(_ cases: [(line: String, status: Int32, says: String)], _ sample: SampleChannel, state: URL? = nil) async {
        for refusal in cases {
            let run = await run(refusal.line, sample, state: state)
            #expect(run.status == refusal.status, "\(refusal.line): \(run.output)\(run.error)")
            #expect(run.error.contains(refusal.says), "\(refusal.line): \(run.error)")
        }
    }
}

/// Connections waiting for an answer, made up for a scripted filter.
private enum RulesAlerts {
    static func alert(host: String? = nil, address: String = "203.0.113.9", port: UInt16 = 443, seen: Date = ToolHarness.now,
                      warnings: [AlertWarning] = []) -> PendingAlert {
        let facts = FlowFacts(id: UUID(), started: seen, direction: .outgoing, transport: .tcp, remote: NetworkEndpoint(address: address, port: port),
                              local: nil, remoteHostname: host, app: SampleTraffic.syncTool, via: nil, pid: 42, userID: getuid())
        return PendingAlert(facts: facts, firstSeen: seen, addresses: [address], warnings: warnings, presenter: .helper)
    }

    /// Interrupts as Ctrl-C makes them: one, a moment after the command starts.
    static let controlC: @Sendable () -> AsyncStream<Void> = {
        AsyncStream { continuation in
            Task {
                try? await Task.sleep(for: .milliseconds(150))
                continuation.yield(())
            }
        }
    }
}

/// A filter with the alerts a test gives it, answering them as the filter does: once answered, an alert is gone.
private final class RulesAlertFilter: @unchecked Sendable {
    private let lock = NSLock()
    private var waiting: [PendingAlert]
    private var given: [AlertAnswer] = []
    let channel: ScriptedChannel

    init(_ alerts: [PendingAlert]) {
        waiting = alerts
        let box = Box()
        channel = ScriptedChannel { request in box.filter?.answer(request) ?? .failure("The filter went away.") }
        box.filter = self
    }

    var alerts: [PendingAlert] {
        get { lock.withLock { waiting } }
        set { lock.withLock { waiting = newValue } }
    }

    var answers: [AlertAnswer] { lock.withLock { given } }

    func answer(_ request: FilterRequest) -> FilterResponse {
        lock.withLock {
            switch request {
            case .alerts: return .alerts(waiting)
            case .settings: return .settings(FilterSettings(mode: .ask))
            case .library: return .library(SampleTraffic.library(now: ToolHarness.now))
            case .subscribe: return .ok
            case let .answer(answer):
                guard waiting.contains(where: { $0.id == answer.alertID }) else { return .failure("That connection was already decided.") }
                waiting.removeAll { $0.id == answer.alertID }
                given.append(answer)
                return .ok
            default: return .failure("Not in this test.")
            }
        }
    }

    final class Box: @unchecked Sendable { weak var filter: RulesAlertFilter? }
}

// MARK: - The commands' descriptions

struct ToolRulesSpecTests {
    @Test("what changes, what asks first and what follows; rules and alerts alone list; guarddog answer is alerts answer")
    func specs() throws {
        let changing: [any ToolCommand.Type] = [ToolCommands.RulesAdd.self, ToolCommands.RulesEdit.self, ToolCommands.RulesEnable.self,
                                                ToolCommands.RulesDisable.self, ToolCommands.RulesApprove.self, ToolCommands.RulesRestore.self,
                                                ToolCommands.RulesImport.self, ToolCommands.RulesUpdateAppGroups.self, ToolCommands.AlertsAnswer.self]
        let asking: [any ToolCommand.Type] = [ToolCommands.RulesDelete.self, ToolCommands.RulesForget.self, ToolCommands.RulesCleanUp.self]
        let reading: [any ToolCommand.Type] = [ToolCommands.RulesList.self, ToolCommands.RulesReview.self, ToolCommands.RulesShow.self,
                                               ToolCommands.RulesCheck.self, ToolCommands.RulesEnded.self, ToolCommands.RulesExport.self,
                                               ToolCommands.AlertsList.self, ToolCommands.AlertsFollow.self]
        for command in changing { #expect(command.spec.changes && !command.spec.asksFirst, "\(command.spec.name)") }
        for command in asking { #expect(command.spec.changes && command.spec.asksFirst, "\(command.spec.name)") }
        for command in reading { #expect(!command.spec.changes, "\(command.spec.name)") }
        #expect(ToolCommands.AlertsFollow.spec.follows)
        for command in changing + asking + reading {
            #expect(command.spec.json != nil, "\(command.spec.name)")
            #expect(ToolCatalog.commands.contains { same($0, command) }, "\(command.spec.name)")
        }
        func parsed(_ line: String) throws -> any ToolCommand.Type {
            try ToolParser.parse(ToolHarness.words(line), now: ToolHarness.now, timeZone: ToolHarness.utc).command
        }
        #expect(same(try parsed("rules"), ToolCommands.RulesList.self))
        #expect(same(try parsed("rules --app Safari"), ToolCommands.RulesList.self))
        #expect(same(try parsed("alerts"), ToolCommands.AlertsList.self))
        #expect(same(try parsed("answer 1 allow --forever"), ToolCommands.AlertsAnswer.self))
        #expect(same(try parsed("rules clean-up --kind unused"), ToolCommands.RulesCleanUp.self))
    }
}

// MARK: - Listing and showing

struct ToolRulesListTests {
    @Test("rules lists every rule in a table, with its marks and a count; --json gives each rule in full")
    func list() async throws {
        let sample = SampleChannel()
        let run = await RulesSample.run("rules", sample)
        #expect(run.status == 0, "\(run.error)")
        let lines = run.output.split(separator: "\n").map(String.init)
        #expect(lines.first?.hasPrefix("ID        App") == true)
        #expect(lines.count == 20)
        #expect(lines.last == "18 rules.")
        #expect(lines.contains { $0.contains("PuggleDocs") && $0.contains("github.com") && $0.hasSuffix("to review") })
        #expect(lines.contains { $0.contains("video.example.org") && $0.hasSuffix("in “Presenting”") })
        #expect(lines.contains { $0.contains("pugglesoft.com") && $0.hasSuffix("group “Work Tools”") })
        #expect(lines.contains { $0.contains("203.0.113.0/24") && $0.contains("45 minutes left") })
        #expect(lines.contains { $0.contains("sync-tool") && $0.contains("Sound") && $0.contains("Both") })

        let json = try RulesSample.object(await RulesSample.run("rules list --json", sample))
        #expect(json["total"] as? Int == 18)
        let rules = try #require(json["rules"] as? [[String: Any]])
        #expect(rules.count == 18)
        func rule(_ code: String) throws -> [String: Any] {
            try #require(rules.first { $0["id"] as? String == RulesSample.id(code).uuidString })
        }
        let review = try rule("0004")
        #expect(review["sentence"] as? String == "Allow PuggleDocs to connect to github.com on TCP port 443")
        #expect(review["needsReview"] as? Bool == true)
        #expect(review["origin"] as? String == "silentMode")
        #expect(review["ports"] as? [String] == ["443"])
        #expect(review["protocol"] as? String == "tcp")
        #expect((review["process"] as? [String: Any])?["kind"] as? String == "program")
        #expect(((review["process"] as? [String: Any])?["app"] as? [String: Any])?["bundleID"] as? String == "com.pugglesoft.PuggleDocs")
        let temporary = try rule("0005")
        #expect((temporary["lifetime"] as? [String: Any])?["kind"] as? String == "until")
        #expect((temporary["lifetime"] as? [String: Any])?["ends"] is String)
        let presenting = try rule("0007")
        #expect(presenting["inEffect"] as? Bool == false)
        #expect((presenting["profile"] as? [String: Any])?["name"] as? String == "Presenting")
        let work = try rule("0006")
        #expect((work["group"] as? [String: Any])?["name"] as? String == "Work Tools")
        #expect((work["group"] as? [String: Any])?["kind"] as? String == "local")
        let sound = try rule("00C1")
        #expect(sound["sound"] as? String == "drip")
        #expect(sound["tells"] as? String == "both")
    }

    @Test("the filters: app, host, action, To Review, Temporary, off, Recent Changes, group, profile and text; sorted and limited")
    func filters() async throws {
        let sample = SampleChannel()
        func ids(_ line: String) async throws -> [String] {
            RulesSample.ids(try RulesSample.object(await RulesSample.run(line + " --json", sample)))
        }
        func codes(_ codes: String...) -> [String] { codes.map { RulesSample.id($0).uuidString } }
        #expect(Set(try await ids("rules list --app Terminal")) == Set(codes("0003", "0005", "0006")))
        #expect(Set(try await ids("rules list --app curl")).isSuperset(of: codes("0003", "0005", "0006")))
        #expect(try await ids("rules list --review") == codes("0004"))
        #expect(try await ids("rules review") == codes("0004"))
        #expect(try await ids("rules list --temporary") == codes("0005"))
        #expect(try await ids("rules list --group \"Work Tools\"") == codes("0006"))
        #expect(try await ids("rules list --profile Presenting") == codes("0007"))
        #expect(try await ids("rules list --action deny").count == 3)
        #expect(try await ids("rules list --action deny --app Safari") == codes("0007"))
        #expect(try await ids("rules list --search curl").count == 4)
        #expect(try await ids("rules list --search \"shouldn’t fetch\"") == codes("0003"))
        #expect(try await ids("rules list --host www.example.com").contains(RulesSample.id("0001").uuidString))
        #expect(try await ids("rules list --host 203.0.113.7").contains(RulesSample.id("0005").uuidString))
        #expect(try await ids("rules list --sort precedence --limit 1") == codes("000A"))
        #expect(try await ids("rules list --limit 2").count == 2)
        #expect(try await ids("rules list --disabled").isEmpty)
        let recent = try await ids("rules list --recent")
        #expect(recent.contains(RulesSample.id("0004").uuidString))
        #expect(!recent.contains(RulesSample.id("0001").uuidString))
        let changed = try await ids("rules list --sort changed")
        let newer = try #require(changed.firstIndex(of: RulesSample.id("0005").uuidString))
        let older = try #require(changed.firstIndex(of: RulesSample.id("0004").uuidString))
        #expect(newer < older)

        let narrowed = await RulesSample.run("rules list --app Terminal", sample)
        #expect(narrowed.output.hasSuffix("3 of 18 rules.\n"))
        #expect(await RulesSample.run("rules list --disabled", sample).output == "No rules match. Run “guarddog rules” to see them all.\n")
        #expect(await RulesSample.run("rules list --action hide", sample).output == "No rules match. Run “guarddog rules” to see them all.\n")
        await RulesSample.refusals([
            ("rules list --group Nope", 1, "There’s no rule group “Nope”. There’s “macOS Services”, “iCloud Services”, “Work Tools” and “Example Team Rules”."),
            ("rules list --profile Nope", 1, "There’s no profile “Nope”."),
            ("rules list --limit 0", 2, "--limit"),
            ("rules list --sort sideways", 2, "sideways"),
            ("rules list --action sideways", 2, "sideways"),
            ("rules review --review", 2, "--review"),
        ], sample)
    }

    @Test("the lists' own words when they're empty: no rules at all, nothing to review, nothing temporary")
    func empty() async throws {
        let channel = ScriptedChannel { request in
            switch request {
            case .rules: .rules([])
            case .library: .library(RuleLibrary())
            case .settings: .settings(FilterSettings(mode: .ask))
            default: .failure("Not in this test.")
            }
        }
        #expect(await ToolHarness.run("rules", channel: channel).output.hasPrefix("No rules yet. Rules decide which connections are allowed."))
        #expect(await ToolHarness.run("rules review", channel: channel).output.hasPrefix("Nothing to review. Rules GuardDog makes without asking you"))
        #expect(await ToolHarness.run("rules list --temporary", channel: channel).output.hasPrefix("No temporary rules."))
        #expect(await ToolHarness.run("rules list --recent", channel: channel).output.hasPrefix("No recent changes."))
        #expect(await ToolHarness.run("rules list --action deny", channel: channel).output.hasPrefix("No deny rules."))
        let json = try RulesSample.object(await ToolHarness.run("rules --json", channel: channel))
        #expect((json["rules"] as? [Any])?.isEmpty == true)
        #expect(json["total"] as? Int == 0)
    }

    @Test("rules show: a rule in full, why it isn't in effect, its sound; by the start of its ID; none or several said plainly")
    func show() async throws {
        let sample = SampleChannel()
        let presenting = await RulesSample.run("rules show 5a3b1e00-0007", sample)
        #expect(presenting.status == 0, "\(presenting.error)")
        #expect(presenting.output.hasPrefix("Deny Safari to connect to video.example.org\n\nNot in effect:\n  It’s in the profile “Presenting”, which isn’t on.\n"))
        #expect(presenting.output.contains("Profile     Presenting (not on)"))
        #expect(presenting.output.contains("Notes       No videos while presenting."))
        #expect(presenting.output.hasSuffix("ID          5a3b1e00-0007-4000-8000-000000000007\n"))
        let review = await RulesSample.run("rules show 5a3b1e00-0004", sample)
        #expect(review.output.contains("State       On, to review"))
        #expect(review.output.contains("Origin      Made while GuardDog decided silently"))
        let sound = await RulesSample.run("rules show 5a3b1e00-00c1", sample)
        #expect(sound.output.hasPrefix("Play “Drip” when sync-tool connects to or from any server\n"))
        #expect(sound.output.contains("Sound        Drip"))
        #expect(sound.output.contains("Tells about  Allowed or denied connections"))
        let json = try RulesSample.object(await RulesSample.run("rules show 5a3b1e00-0007 --json", sample))
        #expect(json["id"] as? String == RulesSample.id("0007").uuidString)
        #expect(json["inEffect"] as? Bool == false)
        #expect((json["notInEffect"] as? [String])?.first?.contains("Presenting") == true)
        #expect(json["precedence"] is Int)
        let several = await RulesSample.run("rules show 5a3b1e00", sample)
        #expect(several.status == 1)
        #expect(several.error.contains("More than one rule has an ID starting “5a3b1e00”: give more of it."))
        let none = await RulesSample.run("rules show 0000ffff", sample)
        #expect(none.status == 1)
        #expect(none.error.contains("There’s no rule “0000ffff”. Run “guarddog rules” to see the rules and their IDs."))
        #expect(await RulesSample.run("rules show", sample).status == 2)
    }
}

// MARK: - Adding and changing

struct ToolRulesAddTests {
    @Test("rules add makes the rule the editor makes: the app as installed, its signature checked, outgoing, forever")
    func add() async throws {
        let sample = SampleChannel()
        let run = await RulesSample.run("rules add allow Safari --domain example.com", sample)
        #expect(run.status == 0, "\(run.error)")
        let rule = try #require(sample.rules.first { $0.remote == .domains(["example.com"]) })
        #expect(run.output == "Added the rule “Allow Safari to connect to example.com” (\(ToolLookup.shortID(rule.id))).\n")
        #expect(rule.process == .program(ProgramMatch(identity: SampleTraffic.safari)))
        #expect(rule.action == .allow)
        #expect(rule.direction == .outgoing)
        #expect(rule.ports == .any && rule.transport == nil)
        #expect(rule.lifetime == .forever)
        #expect(rule.origin == .user)
        #expect(rule.isEnabled && !rule.needsReview)
        #expect(rule.profileID == nil && rule.groupID == nil)
        #expect(sample.rules.count == 19)
    }

    @Test("--dry-run says what it would add and adds nothing; --json gives the rule; the same rule twice is said, not added")
    func dryRunAndSame() async throws {
        let sample = SampleChannel()
        let dry = await RulesSample.run("rules add deny Terminal --via curl --host example.org --dry-run", sample)
        #expect(dry.output == "Would add the rule “Deny Terminal via curl to connect to example.org”. Nothing changed: this was a dry run.\n")
        let dryJSON = try RulesSample.object(await RulesSample.run("rules add deny Terminal --via curl --host example.org --dry-run --json", sample))
        #expect(dryJSON["dryRun"] as? Bool == true)
        #expect((dryJSON["wouldChange"] as? [String: Any])?["sentence"] as? String == "Deny Terminal via curl to connect to example.org")
        #expect(sample.rules.count == 18)
        #expect(!sample.requests.contains { if case .addRules = $0 { true } else { false } })

        let json = try RulesSample.object(await RulesSample.run("rules add allow Mail --host smtp.example.net --port 587 --protocol tcp --json", sample))
        #expect(json["changed"] as? Bool == true)
        #expect((json["message"] as? String)?.hasPrefix("Added the rule “Allow Mail to connect to smtp.example.net on TCP port 587”") == true)
        let added = try #require((json["rules"] as? [[String: Any]])?.first)
        #expect(added["ports"] as? [String] == ["587"])
        #expect(added["protocol"] as? String == "tcp")
        let id = try #require((added["id"] as? String).flatMap(UUID.init(uuidString:)))
        #expect(sample.rules.contains { $0.id == id && $0.ports == .single(587) && $0.transport == .tcp })

        let twice = await RulesSample.run("rules add allow Mail --domain mail.example.net", sample)
        #expect(twice.status == 0)
        #expect(twice.output.hasPrefix("There’s already a rule that does this: “Allow Mail to connect to mail.example.net” (5a3b1e00)."))
        #expect(twice.output.hasSuffix(" Nothing changed.\n"))
        let twiceJSON = try RulesSample.object(await RulesSample.run("rules add allow Mail --domain mail.example.net --json", sample))
        #expect(twiceJSON["changed"] as? Bool == false)
        #expect(sample.rules.count == 19)
    }

    @Test("every setting the editor has: time, priority, profile, group, notes, To Review, off, whose programs, the signature check")
    func settings() async throws {
        let sample = SampleChannel()
        let run = await RulesSample.run("rules add deny PuggleDocs --host api.example.com --for 1h --priority high --profile Presenting "
                                        + "--group \"Work Tools\" --note \"Just a test\" --review --off --run-by me --check-signature no", sample)
        #expect(run.status == 0, "\(run.error)")
        let rule = try #require(sample.rules.first { $0.remote == .hosts(["api.example.com"]) })
        #expect(rule.action == .deny)
        #expect(rule.lifetime == .until(sample.now.addingTimeInterval(3_600)))
        #expect(rule.priority == .high)
        #expect(rule.profileID == SampleTraffic.presentingID)
        #expect(rule.groupID == SampleTraffic.workGroupID)
        #expect(rule.notes == "Just a test")
        #expect(rule.needsReview)
        #expect(!rule.isEnabled)
        #expect(rule.owner == .user(getuid()))
        #expect(rule.process == .program(ProgramMatch(identity: SampleTraffic.puggleDocs, checksIdentity: false)))
        #expect(await RulesSample.run("rules add allow Mail --domain example.org --run-by macos", sample).status == 0)
        #expect(sample.rules.contains { $0.remote == .domains(["example.org"]) && $0.owner == .system })
    }

    @Test("broad processes, incoming rules, sounds and notifications")
    func kinds() async throws {
        let sample = SampleChannel()
        let local = await RulesSample.run("rules add allow any --local-network --direction incoming --port 22 --protocol tcp", sample)
        #expect(local.output.hasPrefix("Added the rule “Allow the local network to connect to any process on TCP port 22”"))
        #expect(sample.rules.contains {
            $0.process == .any && $0.remote == .localNetwork && $0.direction == .incoming && $0.ports == .single(22) && $0.transport == .tcp
        })
        let signed = await RulesSample.run("rules add allow any-signed --port 443", sample)
        #expect(signed.output.hasPrefix("Added the rule “Allow any validly signed process to connect to any server on port 443”"))
        let services = await RulesSample.run("rules add allow macos-services --bonjour", sample)
        #expect(services.output.hasPrefix("Added the rule “Allow macOS services to connect to Bonjour”"))
        #expect(await RulesSample.run("rules add play-sound Mail --sound bell --tells allowed", sample).status == 0)
        #expect(sample.rules.contains { $0.action == .playSound && $0.sound == "bell" && $0.noticeScope == .allowed })
        #expect(await RulesSample.run("rules add play-sound Safari --sound Glass", sample).status == 0)
        #expect(sample.rules.contains { $0.action == .playSound && $0.sound == "system:Glass" })
        #expect(await RulesSample.run("rules add play-sound Terminal --sound woof", sample).status == 0)
        #expect(sample.rules.contains { $0.action == .playSound && $0.process.program?.identity == SampleTraffic.terminal && $0.sound == nil })
        let notify = await RulesSample.run("rules add notify Terminal --tells denied --dry-run", sample)
        #expect(notify.output == "Would add the rule “Show a notification when Terminal connects to any server, if it’s denied”. Nothing changed: "
            + "this was a dry run.\n")
        #expect(await RulesSample.run("rules add hide Mail --domain example.net", sample).status == 0)
        #expect(sample.rules.contains { $0.action == .hide && $0.remote == .domains(["example.net"]) })
    }

    @Test("the app is found installed, as GuardDog has seen it connect, by bundle ID or by path; a process connecting for it likewise")
    func findingApps() async throws {
        let sample = SampleChannel()
        // sync-tool isn't installed: GuardDog has seen it connect, so it's known as it's signed now.
        #expect(await RulesSample.run("rules add deny sync-tool --ip 198.51.100.7", sample).status == 0)
        let sync = try #require(sample.rules.first { $0.remote == .addresses(["198.51.100.7"]) })
        #expect(sync.process == .program(ProgramMatch(identity: SampleTraffic.syncTool)))
        #expect(await RulesSample.run("rules add deny com.apple.mail --host tracker.example.net", sample).status == 0)
        #expect(sample.rules.contains { $0.process == .program(ProgramMatch(identity: SampleTraffic.mail)) && $0.remote == .hosts(["tracker.example.net"]) })
        #expect(await RulesSample.run("rules add deny /Applications/Safari.app/Contents/MacOS/Safari --host tracker.example.net", sample).status == 0)
        #expect(sample.rules.contains { $0.process == .program(ProgramMatch(identity: SampleTraffic.safari)) && $0.remote == .hosts(["tracker.example.net"]) })
        #expect(await RulesSample.run("rules add allow Terminal --via curl --domain example.net", sample).status == 0)
        #expect(sample.rules.contains {
            $0.process == .program(ProgramMatch(identity: SampleTraffic.terminal, via: SampleTraffic.curl)) && $0.remote == .domains(["example.net"])
        })
        let unknown = await RulesSample.run("rules add allow Nowhere", sample)
        #expect(unknown.status == 1)
        #expect(unknown.error.contains("GuardDog doesn’t know an app called “Nowhere”: name an app in the Applications folder, one GuardDog has "
                                       + "seen connect, or a program by its full path. For any process, say any."))
    }

    @Test("what the editor wouldn't take is refused, exit status 2; a group or profile that won't do, exit status 1")
    func refused() async throws {
        let sample = SampleChannel()
        await RulesSample.refusals([
            ("rules add allow Safari --host 192.0.2.1", 2, "“192.0.2.1” is an address: give addresses with --ip."),
            ("rules add allow Safari --ip nonsense", 2, "“nonsense” isn’t an address, a range or a network."),
            ("rules add allow Safari --host bad..name", 2, "“bad..name” isn’t a host name."),
            ("rules add allow Safari --host a.example.net --domain example.net", 2, "Give only one of --host and --domain."),
            ("rules add allow Safari --sound bell", 2, "--sound is for sound rules (play-sound)."),
            ("rules add allow Safari --tells allowed", 2, "--tells is for notification and sound rules (notify, play-sound)."),
            ("rules add allow any --via curl", 2, "--via is for a rule about one app, not “Any process”."),
            ("rules add allow Safari --for soon", 2, "soon"),
            ("rules add allow Safari --port 70000", 2, "70000"),
            ("rules add allow Safari --profile Presenting --every-profile", 2, "Give only one of --profile and --every-profile."),
            ("rules add sideways Safari", 2, "sideways"),
            ("rules add allow", 2, "<app>"),
            ("rules add allow Safari --group \"Example Team Rules\"", 1, "“Example Team Rules” is a subscribed group: its rules come from its address."),
            ("rules add allow Safari --group \"iCloud Services\"", 1, "“iCloud Services” comes with GuardDog: rules are filed only in groups of your own."),
            ("rules add allow Safari --profile Nope", 1, "There’s no profile “Nope”."),
        ], sample)
        #expect(sample.rules.count == 18)
    }
}

struct ToolRulesEditTests {
    @Test("rules edit changes what's given and keeps the rest; the same again changes nothing; a dry run says what it would do")
    func edit() async throws {
        let sample = SampleChannel()
        let run = await RulesSample.run("rules edit 5a3b1e00-0002 --port 443 --protocol tcp", sample)
        #expect(run.output == "Changed the rule 5a3b1e00: it reads “Allow Mail to connect to mail.example.net on TCP port 443” now.\n")
        let rule = try #require(RulesSample.rule("0002", in: sample))
        #expect(rule.ports == .single(443) && rule.transport == .tcp)
        #expect(rule.remote == .domains(["mail.example.net"]) && rule.action == .allow && rule.useCount > 0)
        let again = await RulesSample.run("rules edit 5a3b1e00-0002 --port 443 --protocol tcp", sample)
        #expect(again.output == "Nothing changed: the rule already reads “Allow Mail to connect to mail.example.net on TCP port 443”.\n")
        let dry = await RulesSample.run("rules edit 5a3b1e00-0003 --action allow --dry-run", sample)
        #expect(dry.output == "Would change the rule 5a3b1e00 to “Allow Terminal via curl to connect to example.com”. Nothing changed: this was a dry run.\n")
        #expect(RulesSample.rule("0003", in: sample)?.action == .deny)
        let json = try RulesSample.object(await RulesSample.run("rules edit 5a3b1e00-0003 --action allow --note \"\" --json", sample))
        #expect(json["changed"] as? Bool == true)
        #expect((json["rules"] as? [[String: Any]])?.first?["action"] as? String == "allow")
        #expect(RulesSample.rule("0003", in: sample)?.action == .allow)
        #expect(RulesSample.rule("0003", in: sample)?.notes == "")
    }

    @Test("out of a group or profile, another app (its signature check kept), a new time; a subscribed rule can't be changed")
    func more() async throws {
        let sample = SampleChannel()
        #expect(await RulesSample.run("rules edit 5a3b1e00-0006 --no-group", sample).status == 0)
        #expect(RulesSample.rule("0006", in: sample)?.groupID == nil)
        #expect(await RulesSample.run("rules edit 5a3b1e00-0007 --every-profile", sample).status == 0)
        #expect(RulesSample.rule("0007", in: sample)?.profileID == nil)
        #expect(await RulesSample.run("rules edit 5a3b1e00-0009 --app Safari", sample).status == 0)
        #expect(RulesSample.rule("0009", in: sample)?.process == .program(ProgramMatch(identity: SampleTraffic.safari, checksIdentity: false)))
        #expect(await RulesSample.run("rules edit 5a3b1e00-0003 --via none", sample).status == 0)
        #expect(RulesSample.rule("0003", in: sample)?.process == .program(ProgramMatch(identity: SampleTraffic.terminal)))
        #expect(await RulesSample.run("rules edit 5a3b1e00-0005 --for forever", sample).status == 0)
        #expect(RulesSample.rule("0005", in: sample)?.lifetime == .forever)
        #expect(await RulesSample.run("rules edit 5a3b1e00-0001 --for 2h --any-server --ip 192.0.2.0/24", sample).status == 2)
        #expect(await RulesSample.run("rules edit 5a3b1e00-0001 --for 2h", sample).status == 0)
        #expect(RulesSample.rule("0001", in: sample)?.lifetime == .until(sample.now.addingTimeInterval(7_200)))
        #expect(await RulesSample.run("rules edit 5a3b1e00-00c1 --sound swell", sample).status == 0)
        #expect(RulesSample.rule("00C1", in: sample)?.sound == "swell")
        await RulesSample.refusals([
            ("rules edit b05a59aa --port 80", 1, "This rule comes from “Example Team Rules”: rules in a subscribed group are kept as the group’s maintainer"),
            ("rules edit 5a3b1e00-0002", 2, "Say what to change, such as --port 443 or --for 1h."),
            ("rules edit 5a3b1e00-0002 --sound bell", 2, "--sound is for sound rules (play-sound)."),
            ("rules edit 5a3b1e00-0006 --group \"Work Tools\" --no-group", 2, "Give only one of --group and --no-group."),
            ("rules edit 5a3b1e00-0002 --off", 2, "--off"),
        ], sample)
    }
}

// MARK: - Turning on and off, approving, deleting

struct ToolRulesSwitchTests {
    @Test("rules disable and enable change only the rules not already so, and say so; a subscribed rule can be turned off")
    func switching() async throws {
        let sample = SampleChannel()
        #expect(await RulesSample.run("rules disable 5a3b1e00-0001 5a3b1e00-0003", sample).output == "Turned off 2 rules.\n")
        #expect(RulesSample.rule("0001", in: sample)?.isEnabled == false)
        #expect(RulesSample.rule("0003", in: sample)?.isEnabled == false)
        #expect(await RulesSample.run("rules disable 5a3b1e00-0001", sample).output == "The rule is already off.\n")
        let dry = await RulesSample.run("rules enable 5a3b1e00-0001 --dry-run", sample)
        #expect(dry.output == "Would turn on the rule “Allow Safari to connect to any server” (5a3b1e00). Nothing changed: this was a dry run.\n")
        #expect(RulesSample.rule("0001", in: sample)?.isEnabled == false)
        let some = await RulesSample.run("rules enable 5a3b1e00-0001 5a3b1e00-0002", sample)
        #expect(some.output == "Turned on the rule “Allow Safari to connect to any server” (5a3b1e00); 1 was already on.\n")
        let json = try RulesSample.object(await RulesSample.run("rules enable 5a3b1e00-0001 5a3b1e00-0002 --json", sample))
        #expect(json["changed"] as? Bool == false)
        #expect(json["message"] as? String == "The 2 rules are already on.")
        #expect(await RulesSample.run("rules disable b05a59aa", sample).output == "Turned off the rule “Allow curl to connect to example.org” (b05a59aa).\n")
        #expect(sample.rules.first { ToolLookup.shortID($0.id) == "b05a59aa" }?.isEnabled == false)
        #expect(await RulesSample.run("rules list --disabled", sample).output.hasSuffix("2 of 18 rules.\n"))
        #expect(await RulesSample.run("rules disable", sample).status == 2)
        #expect(await RulesSample.run("rules enable 0000ffff", sample).status == 1)
    }

    @Test("rules approve takes rules off To Review, one or all; none waiting is said")
    func approve() async throws {
        let sample = SampleChannel()
        let one = await RulesSample.run("rules approve 5a3b1e00-0004", sample)
        #expect(one.output == "Approved the rule “Allow PuggleDocs to connect to github.com on TCP port 443” (5a3b1e00): it’s left To Review.\n")
        #expect(RulesSample.rule("0004", in: sample)?.needsReview == false)
        #expect(await RulesSample.run("rules approve 5a3b1e00-0004", sample).output == "The rule isn’t waiting for review.\n")
        #expect(await RulesSample.run("rules approve --all", sample).output == "Nothing to review.\n")
        #expect(await RulesSample.run("rules review", sample).output.hasPrefix("Nothing to review. Rules GuardDog makes without asking you"))
        await RulesSample.refusals([
            ("rules approve", 2, "Say which rules to approve, or --all"),
            ("rules approve 5a3b1e00-0004 --all", 2, "Give the rules to approve or --all, not both."),
        ], sample)

        let other = SampleChannel()
        let dry = await RulesSample.run("rules approve --all --dry-run", other)
        #expect(dry.output.hasPrefix("Would approve the rule “Allow PuggleDocs to connect to github.com on TCP port 443” (5a3b1e00)."))
        #expect(RulesSample.rule("0004", in: other)?.needsReview == true)
        let json = try RulesSample.object(await RulesSample.run("rules approve --all --json", other))
        #expect(json["changed"] as? Bool == true)
        #expect(RulesSample.ids(json) == [RulesSample.id("0004").uuidString])
        #expect(RulesSample.rule("0004", in: other)?.needsReview == false)
    }

    @Test("rules delete asks first: --yes, or yes at a terminal, deletes; no, or no terminal, changes nothing")
    func delete() async throws {
        let sample = SampleChannel()
        let piped = await RulesSample.run("rules delete 5a3b1e00-0003", sample)
        #expect(piped.status == 2)
        #expect(piped.error.contains("Delete the rule “Deny Terminal via curl to connect to example.com”? Nothing changed: run the command again "
                                     + "with --yes to go ahead without being asked."))
        let refused = await RulesSample.run("rules delete 5a3b1e00-0003", sample, console: MemoryConsole(terminal: true, lines: ["n"]))
        #expect(refused.status == 1)
        #expect(RulesSample.rule("0003", in: sample) != nil)
        let dry = await RulesSample.run("rules delete 5a3b1e00-0003 --dry-run", sample)
        #expect(dry.output == "Would delete the rule “Deny Terminal via curl to connect to example.com” (5a3b1e00). Nothing changed: this was a dry run.\n")
        let agreed = await RulesSample.run("rules delete 5a3b1e00-0003", sample, console: MemoryConsole(terminal: true, lines: ["y"]))
        #expect(agreed.status == 0)
        #expect(agreed.error == "Delete the rule “Deny Terminal via curl to connect to example.com”? [y/N] ")
        #expect(agreed.output == "Deleted the rule “Deny Terminal via curl to connect to example.com” (5a3b1e00).\n")
        #expect(RulesSample.rule("0003", in: sample) == nil)
        let two = await RulesSample.run("rules delete 5a3b1e00-0005 5a3b1e00-0008 --yes", sample)
        #expect(two.output == "Deleted 2 rules.\n")
        #expect(sample.rules.count == 15)
        let json = await RulesSample.run("rules delete 5a3b1e00-0001 --json", sample)
        #expect(json.status == 2)
        #expect(RulesSample.rule("0001", in: sample) != nil)
        let deleted = try RulesSample.object(await RulesSample.run("rules delete 5a3b1e00-0001 --json --yes", sample))
        #expect(RulesSample.ids(deleted) == [RulesSample.id("0001").uuidString])
        await RulesSample.refusals([
            ("rules delete b05a59aa --yes", 1, "“Allow curl to connect to example.org” (b05a59aa) comes from the subscribed group “Example Team Rules”: "
                + "rules there can’t be deleted. Turn it off instead (guarddog rules disable b05a59aa), or unsubscribe from the group."),
            ("rules delete 5a3b1e00-0003 --yes", 1, "There’s no rule “5a3b1e00-0003”."),
        ], sample)
    }
}

// MARK: - Settings ▸ Security's lock

struct ToolRulesLockTests {
    @Test("with Settings ▸ Security locking rules, each change asks an administrator once, then goes through")
    func locked() async throws {
        let folder = ToolHarness.folder()
        let file = folder.appendingPathComponent("work.guarddogrules").path
        #expect(await RulesSample.run("rules export \(file) --group \"Work Tools\" --name Imported", SampleChannel()).status == 0)
        for line in ["rules add allow Safari --domain example.com", "rules edit 5a3b1e00-0002 --port 443", "rules disable 5a3b1e00-0001",
                     "rules approve --all", "rules delete 5a3b1e00-0003 --yes", "rules clean-up --kind unused --turn-off",
                     "rules clean-up --kind redundant --delete --yes", "rules clean-up --accept-changes", "rules restore --all",
                     "rules forget --all --yes", "rules import \(file)", "rules update-app-groups --apple-apps", "alerts answer 1 allow"] {
            let sample = RulesSample.locked()
            let run = await RulesSample.run(line, sample, state: ToolHarness.folder())
            #expect(run.status == 0, "\(line): \(run.error)")
            #expect(sample.administratorAsked == 1, "\(line)")
        }
    }

    @Test("an administrator who says no: exit status 2, and nothing changes")
    func refused() async throws {
        let sample = RulesSample.locked(administratorSaysYes: false)
        let run = await RulesSample.run("rules add allow Safari --domain example.com", sample)
        #expect(run.status == 2)
        #expect(run.error.contains("No administrator’s authorization was given, so nothing changed."))
        #expect(sample.rules.count == 18)
        #expect(await RulesSample.run("rules delete 5a3b1e00-0003 --yes", sample).status == 2)
        #expect(RulesSample.rule("0003", in: sample) != nil)
        #expect(await RulesSample.run("alerts answer 1 deny", sample, state: ToolHarness.folder()).status == 2)
        #expect(sample.alerts.count == 1)
    }

    @Test("what changes no rule asks no one: the lists, a dry run, a check, an answer for once")
    func unlocked() async throws {
        let sample = RulesSample.locked()
        let folder = ToolHarness.folder()
        for line in ["rules", "rules show 5a3b1e00-0001", "rules review", "rules clean-up", "rules ended", "rules export",
                     "rules check Safari www.example.com", "rules add allow Safari --domain example.com --dry-run",
                     "rules delete 5a3b1e00-0003 --dry-run", "rules clean-up --kind unused --turn-off --dry-run", "alerts",
                     "alerts answer 1 allow --for once"] {
            let run = await RulesSample.run(line, sample, state: folder)
            #expect(run.status == 0, "\(line): \(run.error)")
        }
        #expect(sample.administratorAsked == 0)
        #expect(sample.alerts.isEmpty)
        #expect(sample.rules.count == 18)
    }

    @Test("with only rules for everyone locked, a rule about your own programs needs no administrator")
    func ownRules() async throws {
        let sample = SampleChannel()
        sample.change { $0.security.locksGlobalRules = true }
        #expect(await RulesSample.run("rules add allow Safari --domain example.com --run-by me", sample).status == 0)
        #expect(sample.administratorAsked == 0)
        #expect(await RulesSample.run("rules add allow Safari --domain example.org", sample).status == 0)
        #expect(sample.administratorAsked == 1)
    }
}

// MARK: - Clean Up, and the rules that ended

struct ToolRulesCleanUpTests {
    @Test("rules clean-up lists what Clean Up finds, kind by kind, with why and what to do about it")
    func findings() async throws {
        let sample = SampleChannel()
        let run = await RulesSample.run("rules clean-up", sample)
        #expect(run.status == 0, "\(run.error)")
        #expect(run.output.hasPrefix("Redundant: 1 rule\nEach of these rules does nothing another rule doesn’t already do: deleting it changes "
                                     + "no decision.\n"))
        #expect(run.output.contains("Covered by: Allow Mail to connect to mail.example.net"))
        #expect(run.output.contains("\n\nNever Decide: Every rule can decide. No rule is always beaten by another.\n"))
        #expect(run.output.contains("\n\nPriority: Every high priority counts."))
        #expect(run.output.contains("Unused: 2 rules\nThese rules haven’t decided a connection for three months or more."))
        #expect(run.output.contains("Last used never"))
        #expect(run.output.contains("Ended: 2 rules"))
        #expect(run.output.contains("Ended 2 hours ago"))
        #expect(run.output.contains("\n\nGone: Every program is there."))
        #expect(run.output.contains("Code Changed: 1 rule"))
        #expect(run.output.contains("Now signed by Ad hoc signature"))
        #expect(run.output.contains("Not Checked: 1 rule"))
        #expect(run.output.contains("\nDelete them: guarddog rules clean-up --kind redundant --delete\n"))
        #expect(run.output.contains("\nKeep them: guarddog rules restore --all. Forget them: guarddog rules forget --all.\n"))
        #expect(run.output.hasSuffix("\nCheck the signatures: guarddog rules clean-up --kind not-checked --check-signatures\n"))
        let month = await RulesSample.run("rules clean-up --kind unused --unused-for 30", sample)
        #expect(month.output.hasPrefix("Unused: 2 rules\nThese rules haven’t decided a connection for a month or more."))
        #expect(month.output.contains("\nTurn them off: guarddog rules clean-up --kind unused --unused-for 30 --turn-off\n"))
        let year = await RulesSample.run("rules clean-up --kind unused --unused-for 365", sample)
        #expect(year.output == "Unused: No unused rules. Every rule has decided a connection in the last year.\n")
        let weeks = await RulesSample.run("rules clean-up --kind unused --unused-for 8w", sample)
        #expect(weeks.output.hasPrefix("Unused: 2 rules\nThese rules haven’t decided a connection for 56 days or more."))
        let some = await RulesSample.run("rules clean-up --kind gone,priority", sample)
        #expect(some.output == "Gone: Every program is there. Each rule’s program is where the rule says.\n\nPriority: Every high priority counts. "
            + "Each rule with high priority beats a rule or blocklist that decides otherwise.\n")
    }

    @Test("--json: each kind with its findings, the rule each is about, the rule that covers it and the app as it's signed now")
    func json() async throws {
        let sample = SampleChannel()
        let json = try RulesSample.object(await RulesSample.run("rules clean-up --kind redundant,code-changed --json", sample))
        #expect(json["unusedDays"] as? Int == 90)
        let kinds = try #require(json["kinds"] as? [[String: Any]])
        #expect(kinds.map { $0["kind"] as? String } == ["redundant", "codeChanged"])
        #expect(kinds[0]["title"] as? String == "Redundant")
        let redundant = try #require((kinds[0]["findings"] as? [[String: Any]])?.first)
        #expect((redundant["rule"] as? [String: Any])?["id"] as? String == RulesSample.id("0008").uuidString)
        #expect(redundant["otherRule"] as? String == RulesSample.id("0002").uuidString)
        #expect(redundant["why"] as? String == "Covered by: Allow Mail to connect to mail.example.net")
        let changed = try #require((kinds[1]["findings"] as? [[String: Any]])?.first)
        #expect((changed["rule"] as? [String: Any])?["id"] as? String == RulesSample.id("000A").uuidString)
        #expect((changed["current"] as? [String: Any])?["path"] as? String == "/Users/Shared/bin/sync-tool")
        let ended = try RulesSample.object(await RulesSample.run("rules clean-up --kind ended --json", sample))
        let endedFinding = try #require(((ended["kinds"] as? [[String: Any]])?.first?["findings"] as? [[String: Any]])?.first)
        #expect(endedFinding["ended"] is String)
    }

    @Test("Clean Up's buttons: delete (asking first), turn off, accept changed code, check signatures; nothing to do is said")
    func tidy() async throws {
        let sample = SampleChannel()
        let asked = await RulesSample.run("rules clean-up --kind redundant --delete", sample)
        #expect(asked.status == 2)
        #expect(asked.error.contains("Delete the rule “Allow Mail to connect to mail.example.net”?"))
        let dryDelete = await RulesSample.run("rules clean-up --kind redundant --delete --dry-run", sample)
        #expect(dryDelete.output == "Would delete the rule “Allow Mail to connect to mail.example.net” (5a3b1e00). Nothing changed: this was a dry run.\n")
        let deleted = await RulesSample.run("rules clean-up --kind redundant --delete --yes", sample)
        #expect(deleted.output == "Deleted the rule “Allow Mail to connect to mail.example.net” (5a3b1e00).\n")
        #expect(RulesSample.rule("0008", in: sample) == nil)
        #expect(RulesSample.rule("0002", in: sample) != nil)
        #expect(await RulesSample.run("rules clean-up --kind redundant --delete --yes", sample).output == "Nothing to do: there are no redundant rules.\n")

        let accepted = await RulesSample.run("rules clean-up --accept-changes", sample)
        #expect(accepted.output == "Accepted the changed code: the rule “Allow sync-tool to connect to 203.0.113.7 on port 8443” (5a3b1e00) applies "
            + "to the apps as they’re signed now.\n")
        #expect(RulesSample.rule("000A", in: sample)?.process == .program(ProgramMatch(identity: SampleTraffic.syncTool)))
        #expect(await RulesSample.run("rules clean-up --accept-changes", sample).output == "Nothing to do: there are no code changed rules.\n")

        let dryCheck = await RulesSample.run("rules clean-up --check-signatures --dry-run", sample)
        #expect(dryCheck.output == "Would make the rule “Allow PuggleDocs to connect to api.pugglesoft.com” (5a3b1e00) check the app’s signature. "
            + "Nothing changed: this was a dry run.\n")
        #expect(RulesSample.rule("0009", in: sample)?.process.program?.checksIdentity == false)
        #expect(await RulesSample.run("rules clean-up --check-signatures", sample).status == 0)
        #expect(RulesSample.rule("0009", in: sample)?.process.program?.checksIdentity == true)

        let off = try RulesSample.object(await RulesSample.run("rules clean-up --kind unused --turn-off --json", sample))
        #expect(off["changed"] as? Bool == true)
        #expect(off["message"] as? String == "Turned off the rule “Allow PuggleDocs to connect to api.pugglesoft.com” (5a3b1e00).")
        #expect(RulesSample.rule("0009", in: sample)?.isEnabled == false)
        #expect(await RulesSample.run("rules clean-up --kind unused --turn-off", sample).output == "The rule is already off.\n")
        #expect(await RulesSample.run("rules clean-up --normal-priority", sample).output == "Nothing to do: there are no priority rules.\n")
    }

    @Test("--rule picks some of the rules listed; what to do needs the kinds it's for")
    func refused() async throws {
        let sample = SampleChannel()
        let one = await RulesSample.run("rules clean-up --kind unused --turn-off --rule 5a3b1e00-0009", sample)
        #expect(one.output == "Turned off the rule “Allow PuggleDocs to connect to api.pugglesoft.com” (5a3b1e00).\n")
        #expect(RulesSample.rule("0008", in: sample)?.isEnabled == true)
        await RulesSample.refusals([
            ("rules clean-up --turn-off", 2, "Say which rules to turn off with --kind: never-decides or unused."),
            ("rules clean-up --kind ended --delete", 2, "--delete is for redundant, never-decides, unused and gone rules, not ended ones. Keep ended "
                + "rules with “guarddog rules restore”, or forget them with “guarddog rules forget”."),
            ("rules clean-up --kind unused --accept-changes", 2, "--accept-changes is for code-changed rules, not unused ones."),
            ("rules clean-up --rule 5a3b1e00-0008", 2, "--rule names the rules to tidy: say what to do with them too, such as --delete."),
            ("rules clean-up --kind sideways", 2, "sideways"),
            ("rules clean-up --kind unused --delete --turn-off", 2, "Give only one of"),
            ("rules clean-up --unused-for soon", 2, "soon"),
            ("rules clean-up --kind unused --turn-off --rule 5a3b1e00-0001", 1, "“Allow Safari to connect to any server” (5a3b1e00) isn’t among the "
                + "rules listed: run “guarddog rules clean-up --kind unused” to see them."),
        ], sample)
    }
}

struct ToolRulesEndedTests {
    @Test("rules ended lists the temporary rules that ended; restore keeps them forever; forget takes them off, asking first")
    func ended() async throws {
        let sample = SampleChannel()
        let list = await RulesSample.run("rules ended", sample)
        let lines = list.output.split(separator: "\n").map(String.init)
        #expect(lines.count == 4)
        #expect(lines[0].hasPrefix("ID        Action  Rule"))
        #expect(lines[1].contains("Allow Safari to connect to cdn.example.net") && lines[1].hasSuffix("2 hours ago"))
        #expect(lines[2].contains("downloads.example.org") && lines[2].hasSuffix("1 day 2 hours ago"))
        #expect(lines[3] == "Keep one forever: guarddog rules restore <rule>. Forget one: guarddog rules forget <rule>.")
        let json = try RulesSample.object(await RulesSample.run("rules ended --json", sample))
        let items = try #require(json["rules"] as? [[String: Any]])
        #expect(items.count == 2)
        #expect((items[0]["rule"] as? [String: Any])?["id"] as? String == RulesSample.id("00E1").uuidString)
        #expect(items[0]["ended"] is String)

        let dry = await RulesSample.run("rules restore --all --dry-run", sample)
        #expect(dry.output == "Would keep 2 rules forever. Nothing changed: this was a dry run.\n")
        #expect(RulesSample.rule("00E1", in: sample) == nil)
        let kept = await RulesSample.run("rules restore 5a3b1e00-00e1", sample)
        #expect(kept.output == "Kept the rule “Allow Safari to connect to cdn.example.net” (5a3b1e00): it lasts forever now.\n")
        #expect(RulesSample.rule("00E1", in: sample)?.lifetime == .forever)

        let asked = await RulesSample.run("rules forget --all", sample)
        #expect(asked.status == 2)
        #expect(asked.error.contains("Forget the ended rule “Allow Terminal via curl to connect to downloads.example.org”?"))
        let dryForget = await RulesSample.run("rules forget --all --dry-run", sample)
        #expect(dryForget.output.hasPrefix("Would forget the ended rule “Allow Terminal via curl to connect to downloads.example.org” (5a3b1e00)."))
        let forgot = await RulesSample.run("rules forget --all --yes", sample)
        #expect(forgot.output == "Forgot the ended rule “Allow Terminal via curl to connect to downloads.example.org” (5a3b1e00): it’s off the list.\n")
        let empty = "No ended rules. Temporary rules that end are listed here for a while.\n"
        #expect(await RulesSample.run("rules ended", sample).output == empty)
        #expect(await RulesSample.run("rules restore --all", sample).output == empty)
        #expect(try RulesSample.object(await RulesSample.run("rules ended --json", sample))["rules"] as? [Any] != nil)
        await RulesSample.refusals([
            ("rules restore", 2, "Say which ended rules to keep, or --all: guarddog rules ended lists them."),
            ("rules forget 5a3b1e00-00e1 --all", 2, "Give the rules to forget or --all, not both."),
            ("rules restore 5a3b1e00-00e1", 1, "There’s no ended rule “5a3b1e00-00e1”. Run “guarddog rules ended” to see them and their IDs."),
        ], sample)
    }

    @Test("forgetting several asks about them all at once; --json says which")
    func forgetSeveral() async throws {
        let sample = SampleChannel()
        let asked = await RulesSample.run("rules forget --all", sample, console: MemoryConsole(terminal: true, lines: ["yes"]))
        #expect(asked.error == "Forget 2 ended rules? [y/N] ")
        #expect(asked.output == "Forgot 2 ended rules: they’re off the list.\n")
        let other = SampleChannel()
        let json = try RulesSample.object(await RulesSample.run("rules restore --all --json", other))
        #expect(json["changed"] as? Bool == true)
        #expect(Set(RulesSample.ids(json)) == Set([RulesSample.id("00E1").uuidString, RulesSample.id("00E2").uuidString]))
    }
}

// MARK: - Rule files and the app groups

struct ToolRulesFilesTests {
    @Test("rules export writes your own rules: GuardDog's format to the output, or a file in the format its name says")
    func export() async throws {
        let sample = SampleChannel()
        let folder = ToolHarness.folder()
        let all = await RulesSample.run("rules export", sample)
        #expect(all.status == 0, "\(all.error)")
        let file = try RuleFile.read(all.data, now: sample.now)
        #expect(file.rules.count == 11)
        #expect(file.name == "GuardDog Rules")

        let shared = folder.appendingPathComponent("mine.lsrules").path
        let written = await RulesSample.run("rules export \(shared)", sample)
        #expect(written.output.hasPrefix("Exported 8 rules to \(shared).\nLeft out 3 rules the format has no place for:\n"))
        #expect(written.output.contains("\n  Allow Terminal via curl to connect to 203.0.113.0/24: it’s temporary.\n"))
        #expect(written.output.contains("\n  Deny Safari to connect to video.example.org: it’s in a profile, which the format doesn’t have.\n"))
        #expect(try RuleFile.read(Data(contentsOf: URL(fileURLWithPath: shared)), now: sample.now).rules.count == 8)

        let json = try RulesSample.object(await RulesSample.run("rules export \(folder.path)/work.guarddogrules --group \"Work Tools\" --json", sample))
        #expect(json["exported"] as? Int == 1)
        #expect(json["format"] as? String == "guarddog")
        #expect(json["name"] as? String == "Work Tools")
        #expect((json["skipped"] as? [String])?.isEmpty == true)

        let one = await RulesSample.run("rules export --rule 5a3b1e00-0001 --format lsrules", sample)
        let object = try JSONSerialization.jsonObject(with: one.data) as? [String: Any]
        #expect(object?["name"] as? String == "Safari")
        #expect((object?["rules"] as? [[String: Any]])?.first?["process"] as? String == "/Applications/Safari.app/Contents/MacOS/Safari")
        #expect(one.error.isEmpty)
        let note = await RulesSample.run("rules export --format lsrules --name Mine", sample)
        #expect(note.error.hasPrefix("Left out 3 rules the format has no place for:"))
        let named = try JSONSerialization.jsonObject(with: note.data) as? [String: Any]
        #expect(named?["name"] as? String == "Mine")

        await RulesSample.refusals([
            ("rules export --rule 5a3b1e00-00c1 --format lsrules", 1, "None of the rules can be written in the .lsrules format: it has no place for them."),
            ("rules export --group Nope", 1, "There’s no rule group “Nope”."),
            ("rules export --group \"Work Tools\" --rule 5a3b1e00-0001", 2, "Give only one of --group and --rule."),
            ("rules export --name \"\"", 2, "Give the rules a name with --name, or leave it out."),
            ("rules export \(folder.path)/missing/x.lsrules", 1, "can’t be written"),
        ], sample)
    }

    @Test("rules import puts a file's rules in a new group named after it, or where it's told, merging as it's told")
    func importing() async throws {
        let sample = SampleChannel()
        let folder = ToolHarness.folder()
        let file = folder.appendingPathComponent("team.guarddogrules").path
        #expect(await RulesSample.run("rules export \(file) --group \"Work Tools\" --name \"Team Rules\"", sample).status == 0)
        let dry = await RulesSample.run("rules import \(file) --dry-run", sample)
        #expect(dry.output.hasPrefix("Would add 1 rule to the new group “Team Rules”"))
        #expect(dry.output.hasSuffix("Nothing changed: this was a dry run.\n"))
        #expect(sample.library.groups.count == 4)
        let run = await RulesSample.run("rules import \(file)", sample)
        #expect(run.output == "Added 1 rule to the new group “Team Rules”:\n  Allow Terminal via curl to connect to pugglesoft.com on TCP port 443\n")
        let group = try #require(sample.library.groups.first { $0.name == "Team Rules" })
        #expect(sample.rules.filter { $0.groupID == group.id }.count == 1)
        #expect(await RulesSample.run("rules import \(file) --group \"Work Tools\"", sample).output
            == "Nothing to import: “Work Tools” has every rule in the file already.\n")
        let replace = await RulesSample.run("rules import \(file) --group \"Work Tools\" --merge replace --dry-run", sample)
        #expect(replace.output == "Would add 1 rule to “Work Tools” and delete 1. Nothing changed: this was a dry run.\n")
        let json = try RulesSample.object(await RulesSample.run("rules import \(file) --no-group --merge prefer-imported --json", sample))
        #expect(json["changed"] as? Bool == true)
        #expect(json["message"] as? String == "Added 1 rule in no group.")
        #expect((json["added"] as? [[String: Any]])?.count == 1)
        #expect(json["group"] == nil)
        let profiled = try RulesSample.object(await RulesSample.run("rules import \(file) --name Presented --profile Presenting --json", sample))
        let made = try #require(profiled["group"] as? [String: Any])
        #expect(made["name"] as? String == "Presented")
        #expect(made["isNew"] as? Bool == true)
        #expect(sample.rules.contains { $0.groupID.map { $0.uuidString } == made["id"] as? String && $0.profileID == SampleTraffic.presentingID })
    }

    @Test("from the input, with a name; a file that can't be read or isn't a rule file; --merge only where rules are already")
    func importRefused() async throws {
        let sample = SampleChannel()
        let folder = ToolHarness.folder()
        let piped = Data(#"{"rules":[{"process":"/Applications/Safari.app/Contents/MacOS/Safari","remote-hosts":"example.net","action":"deny"}]}"#.utf8)
        let unnamed = await RulesSample.run("rules import -", sample, console: MemoryConsole(input: piped))
        #expect(unnamed.status == 2)
        #expect(unnamed.error.contains("Give the new group a name, with --name: rules from the input have no file name to name it after."))
        let named = await RulesSample.run("rules import - --name Piped", sample, console: MemoryConsole(input: piped))
        #expect(named.output == "Added 1 rule to the new group “Piped”:\n  Deny Safari to connect to example.net\n")
        let subscribed = await RulesSample.run("rules import - --group \"Example Team Rules\"", sample, console: MemoryConsole(input: piped))
        #expect(subscribed.status == 1)
        #expect(subscribed.error.contains("“Example Team Rules” is a subscribed group"))
        try Data("not a rule file".utf8).write(to: folder.appendingPathComponent("junk.lsrules"))
        await RulesSample.refusals([
            ("rules import \(folder.path)/missing.lsrules", 1, "missing.lsrules can’t be read"),
            ("rules import \(folder.path)/junk.lsrules", 1, "junk.lsrules can’t be imported. The file isn’t a rule file"),
            ("rules import \(folder.path)/junk.lsrules --merge keep", 2, "--merge is for rules put where there are rules already: with --group or --no-group."),
            ("rules import \(folder.path)/junk.lsrules --no-group --merge replace", 2, "--merge replace is for a group"),
            ("rules import \(folder.path)/junk.lsrules --name A --group \"Work Tools\"", 2, "Give only one of --name and --group."),
            ("rules import", 2, "<file>"),
        ], sample)
        #expect(sample.library.groups.count == 5)
    }

    @Test("rules update-app-groups gives the apps installed since setup their rules, making a group when one is named")
    func appGroups() async throws {
        let sample = SampleChannel()
        let none = await RulesSample.run("rules update-app-groups", sample)
        #expect(none.status == 1)
        #expect(none.error.contains(CommandLineTool.noAppGroups))
        let dry = await RulesSample.run("rules update-app-groups --apple-apps --dry-run", sample)
        #expect(dry.output == "Would add 3 rules to “Apple Apps”, a new group. Nothing changed: this was a dry run.\n")
        #expect(sample.library.groups.count == 4)
        let made = await RulesSample.run("rules update-app-groups -a -t", sample)
        #expect(made.output == "Added 3 rules to “Apple Apps”, a new group.\nAdded 1 rule to “Third Party Apps”, a new group.\n")
        let apple = try #require(sample.library.groups.first { $0.name == "Apple Apps" })
        #expect(sample.rules.filter { $0.groupID == apple.id }.count == 3)
        let again = try RulesSample.object(await RulesSample.run("rules update-app-groups --json", sample))
        #expect(again["changed"] as? Bool == false)
        #expect((again["groups"] as? [[String: Any]])?.count == 2)
        let json = try RulesSample.object(await RulesSample.run("rules update-app-groups --third-party-apps --json", SampleChannel()))
        let group = try #require((json["groups"] as? [[String: Any]])?.first)
        #expect(group["kind"] as? String == "thirdParty")
        #expect(group["madeGroup"] as? Bool == true)
        #expect(((group["added"] as? [[String: Any]])?.first?["process"] as? [String: Any])?["title"] as? String == "PuggleDocs")
    }
}

// MARK: - Checking a connection

struct ToolRulesCheckTests {
    @Test("rules check says what the filter would do and which rule decides, with the rules that match")
    func rules() async throws {
        let sample = SampleChannel()
        let safari = await RulesSample.run("rules check Safari www.example.com", sample)
        #expect(safari.status == 0, "\(safari.error)")
        #expect(safari.output.hasPrefix("Allowed: the rule “Allow Safari to connect to any server” (5a3b1e00) decides.\n\nThe rule that matches:\n"))
        #expect(safari.output.contains("\n▸  5a3b1e00  Allow   Allow Safari to connect to any server  Forever\n"))
        let curl = await RulesSample.run("rules check Terminal example.com:80 --via curl", sample)
        #expect(curl.output.hasPrefix("Denied: the rule “Deny Terminal via curl to connect to example.com” (5a3b1e00) decides."))
        let terminal = await RulesSample.run("rules check Terminal example.com:80", sample)
        #expect(terminal.output.hasPrefix("Asks: no rule decides it"))
        let mail = await RulesSample.run("rules check Mail mail.example.net", sample)
        #expect(mail.output.contains("The rules that match, the one consulted first at the top:"))
        let json = try RulesSample.object(await RulesSample.run("rules check Mail mail.example.net --json", sample))
        #expect(json["decision"] as? String == "allow")
        #expect(json["reason"] as? String == "rule")
        #expect(json["message"] as? String == "Allowed: the rule “Allow Mail to connect to mail.example.net” (5a3b1e00) decides.")
        #expect(Set(RulesSample.ids(json, key: "matching")) == Set([RulesSample.id("0002").uuidString, RulesSample.id("0008").uuidString]))
        #expect((json["rule"] as? [String: Any])?["id"] as? String == RulesSample.ids(json, key: "matching").first)
        let connection = try #require(json["connection"] as? [String: Any])
        #expect((connection["app"] as? [String: Any])?["name"] as? String == "Mail")
        #expect(connection["host"] as? String == "mail.example.net")
        #expect(connection["port"] as? Int == 443)
        #expect(connection["protocol"] as? String == "tcp")
        #expect(connection["direction"] as? String == "outgoing")
        #expect(json["mode"] as? String == "ask")
        #expect(json["fallback"] == nil)
        // Nothing is changed, and no name looked up.
        #expect(sample.rules.count == 18)
    }

    @Test("a blocklist entry, an address no rule names, an incoming connection, macOS's name resolver")
    func others() async throws {
        let sample = SampleChannel()
        let listed = await RulesSample.run("rules check Safari ads.example.net", sample)
        #expect(listed.output.hasPrefix("Denied: the blocklist entry “ads.example.net”, in “Example Ad Servers”, decides.\n"))
        #expect(listed.output.hasSuffix("\nThe blocklist entry decides first: it’s more specific than the rule that matches.\n"))
        let json = try RulesSample.object(await RulesSample.run("rules check Safari ads.example.net --json", sample))
        #expect(json["reason"] as? String == "blocklist")
        #expect(json["decision"] as? String == "deny")
        #expect(json["rule"] == nil)
        let blocklist = try #require(json["blocklist"] as? [String: Any])
        #expect(blocklist["entry"] as? String == "ads.example.net")
        #expect((blocklist["lists"] as? [[String: Any]])?.first?["id"] as? String == SampleTraffic.adListID.uuidString)
        // The filter finds the entry: a million entries aren't read here to find one.
        #expect(sample.requests.contains { if case .blocklistMatch = $0 { true } else { false } })
        #expect(!sample.requests.contains { if case .blocklistEntries = $0 { true } else { false } })
        // A filter from before it was asked that: its entries are read and filed here, as they were.
        let older = SampleChannel()
        older.refusing = { if case .blocklistMatch = $0 { true } else { false } }
        let olderJSON = try RulesSample.object(await RulesSample.run("rules check Safari ads.example.net --json", older))
        #expect((olderJSON["blocklist"] as? [String: Any])?["entry"] as? String == "ads.example.net")
        #expect(older.requests.contains { if case .blocklistEntries = $0 { true } else { false } })
        let asks = await RulesSample.run("rules check Mail 203.0.113.7:993", sample)
        #expect(asks.output == "Asks: no rule decides it, so an alert would ask whether to allow it. If no one can answer, it’s allowed and listed for "
            + "review.\n\nNo rule matches it.\n")
        let asksJSON = try RulesSample.object(await RulesSample.run("rules check Mail 203.0.113.7:993 --json", sample))
        #expect(asksJSON["decision"] as? String == "ask")
        #expect(asksJSON["fallback"] as? String == "allow")
        #expect((asksJSON["connection"] as? [String: Any])?["address"] as? String == "203.0.113.7")
        #expect((asksJSON["connection"] as? [String: Any])?["port"] as? Int == 993)
        let resolver = await RulesSample.run("rules check /usr/sbin/mDNSResponder 192.0.2.53:53 --protocol udp --run-by macos", sample)
        #expect(resolver.output.hasPrefix("Allowed: lookups by macOS’s name resolver are never held up, or every app’s names would fail.\n"))
        let incoming = try RulesSample.object(await RulesSample.run("rules check Terminal 192.0.2.50:22 --direction incoming --json", sample))
        #expect((incoming["connection"] as? [String: Any])?["direction"] as? String == "incoming")
        #expect((incoming["connection"] as? [String: Any])?["port"] as? Int == 22)
        let ping = try RulesSample.object(await RulesSample.run("rules check Mail www.example.com --protocol icmp --json", sample))
        #expect((ping["connection"] as? [String: Any])?["port"] == nil)
    }

    @Test("a silent mode, a profile that's on, the filter off, an Ask rule, and an app whose code changed")
    func settings() async throws {
        let silent = SampleChannel(mode: .denySilently)
        let denied = await RulesSample.run("rules check Mail www.example.com", silent)
        #expect(denied.output.hasPrefix("Denied: no rule decides it, and GuardDog is set to Deny Silently, so it’s denied without asking and the rule "
                                        + "made for it listed under To Review.\n"))
        let presenting = SampleChannel()
        presenting.answer(.activateProfile(SampleTraffic.presentingID))
        let video = await RulesSample.run("rules check Safari video.example.org", presenting)
        #expect(video.output.hasPrefix("Denied: the rule “Deny Safari to connect to video.example.org” (5a3b1e00) decides."))
        let quiet = await RulesSample.run("rules check Mail www.example.com", presenting)
        #expect(quiet.output.hasPrefix("Denied: no rule decides it, and GuardDog is set to Deny Silently in the profile “Presenting”"))
        let off = SampleChannel()
        off.change { $0.filterSwitch = .off }
        let offJSON = try RulesSample.object(await RulesSample.run("rules check Safari ads.example.net --json", off))
        #expect(offJSON["reason"] as? String == "filterOff")
        #expect(offJSON["decision"] as? String == "allow")
        #expect(offJSON["blocklist"] == nil)
        let ask = SampleChannel()
        #expect(await RulesSample.run("rules add ask Mail --host www.example.com", ask).status == 0)
        let asking = try RulesSample.object(await RulesSample.run("rules check Mail www.example.com --json", ask))
        #expect(asking["reason"] as? String == "askRule")
        #expect((asking["message"] as? String)?.contains("says to ask, so an alert would ask whether to allow it.") == true)
        let before = Rule(process: .program(ProgramMatch(identity: SampleTraffic.syncToolBefore)), remote: .addresses(["203.0.113.7"]),
                          action: .allow, origin: .user, created: Date())
        let changed = SampleChannel(rules: [before])
        let code = await ToolHarness.run("rules check sync-tool 203.0.113.7:8443", sample: changed, apps: [SampleTraffic.syncTool])
        #expect(code.output.hasPrefix("Asks: sync-tool’s code is no longer signed the way it was when its rules were made (it was ad hoc signature), "
                                      + "so they don’t apply and an alert would ask what to do."))
        let codeJSON = try RulesSample.object(await ToolHarness.run("rules check sync-tool 203.0.113.7:8443 --json", sample: changed,
                                                                     apps: [SampleTraffic.syncTool]))
        #expect(codeJSON["reason"] as? String == "codeChanged")
        #expect(codeJSON["decision"] as? String == "ask")
    }

    @Test("a server is a name or an address, with its port if given")
    func targets() throws {
        let named = try RulesCheckTarget("WWW.Example.com:8443")
        #expect(named.host == "www.example.com" && named.port == 8443 && named.address == nil)
        let v6 = try RulesCheckTarget("[2001:db8::1]:443")
        #expect(v6.address == "2001:db8::1" && v6.port == 443 && v6.host == nil)
        let bare = try RulesCheckTarget("2001:db8::1")
        #expect(bare.address == "2001:db8::1" && bare.port == nil)
        let v4 = try RulesCheckTarget("192.0.2.10:8080")
        #expect(v4.address == "192.0.2.10" && v4.port == 8080)
        #expect(throws: CommandLineError.self) { try RulesCheckTarget("example.com:0") }
        #expect(throws: CommandLineError.self) { try RulesCheckTarget("not a server") }
    }

    @Test("what can't be checked is refused: a broad process, a bad port, ICMP with a port, an app GuardDog doesn't know")
    func refused() async throws {
        await RulesSample.refusals([
            ("rules check any www.example.com", 2, "Name the app that would connect: “any” is for rules about many programs."),
            ("rules check Safari www.example.com:99999", 2, "“99999” isn’t a port: ports go from 1 to 65535."),
            ("rules check Safari www.example.com:443 --protocol icmp", 2, "ICMP has no ports: give the server without one."),
            ("rules check Safari \"not a server\"", 2, "“not a server” isn’t a server"),
            ("rules check Safari www.example.com --direction both", 2, "both"),
            ("rules check Nowhere www.example.com", 1, "GuardDog doesn’t know an app called “Nowhere”"),
            ("rules check Safari", 2, "<server>"),
        ], SampleChannel())
    }
}

// MARK: - Alerts

struct ToolRulesAlertsTests {
    @Test("alerts lists the connections waiting, numbered, and keeps the numbering; --json gives each in full")
    func list() async throws {
        let sample = SampleChannel()
        let folder = ToolHarness.folder()
        let alert = try #require(sample.alerts.first)
        let run = await RulesSample.run("alerts", sample, state: folder)
        #expect(run.status == 0, "\(run.error)")
        let lines = run.output.split(separator: "\n").map(String.init)
        #expect(lines.count == 3)
        #expect(lines[0].hasPrefix("#  ID        App        Direction  Server       Port"))
        #expect(lines[1].hasPrefix("1  \(ToolLookup.shortID(alert.id))  sync-tool  Outgoing   203.0.113.7  TCP port 8443 (https-alt)"))
        #expect(lines[1].hasSuffix("Ad hoc signature, No host name"))
        #expect(lines[2] == "Answer one: guarddog alerts answer <number> allow|deny.")
        #expect(FileManager.default.fileExists(atPath: folder.appendingPathComponent("alerts.json").path))
        let json = try RulesSample.object(await RulesSample.run("alerts list --json", sample, state: folder))
        let listed = try #require((json["alerts"] as? [[String: Any]])?.first)
        #expect(listed["number"] as? Int == 1)
        #expect(listed["id"] as? String == alert.id.uuidString)
        #expect((listed["app"] as? [String: Any])?["name"] as? String == "sync-tool")
        #expect((listed["app"] as? [String: Any])?["signer"] as? String == "adHoc")
        #expect(listed["address"] as? String == "203.0.113.7")
        #expect(listed["port"] as? Int == 8443)
        #expect(listed["protocol"] as? String == "tcp")
        #expect(listed["direction"] as? String == "outgoing")
        #expect(listed["connections"] as? Int == 2)
        #expect((listed["warnings"] as? [[String: Any]])?.compactMap { $0["kind"] as? String } == ["signature", "noHostname"])
        #expect(listed["presenter"] as? String == "app")
        #expect(listed["host"] == nil)

        #expect(await RulesSample.run("alerts answer 1 allow --for once", sample, state: folder).status == 0)
        #expect(await RulesSample.run("alerts", sample, state: folder).output == "No connections are waiting for an answer.\n")
        #expect((try RulesSample.object(await RulesSample.run("alerts --json", sample, state: folder))["alerts"] as? [Any])?.isEmpty == true)
    }

    @Test("without a folder to keep the numbering in, alerts are listed and answered by ID")
    func noFolder() async throws {
        let sample = SampleChannel()
        let alert = try #require(sample.alerts.first)
        let run = await RulesSample.run("alerts", sample)
        #expect(run.output.hasPrefix("ID        App"))
        #expect(run.output.hasSuffix("\nAnswer one by its ID: guarddog alerts answer <id> allow|deny (numbers aren’t kept here).\n"))
        let json = try RulesSample.object(await RulesSample.run("alerts --json", sample))
        let listed = try #require((json["alerts"] as? [[String: Any]])?.first)
        #expect(listed["number"] == nil)
        let number = await RulesSample.run("alerts answer 1 allow", sample)
        #expect(number.status == 2)
        #expect(number.error.contains("Answer the alert by its ID: this guarddog has no folder to remember how “guarddog alerts” numbered them."))
        let before = Set(sample.rules.map(\.id))
        let byID = await RulesSample.run("alerts answer \(ToolLookup.shortID(alert.id)) allow", sample)
        #expect(byID.output == "Allowed sync-tool to connect to 203.0.113.7, forever.\n")
        #expect(sample.alerts.isEmpty)
        let rule = try #require(sample.rules.first { !before.contains($0.id) })
        #expect(rule.remote == .addresses(["203.0.113.7"]) && rule.origin == .alert && rule.lifetime == .forever)
        #expect(rule.action == .allow)
        #expect(rule.process.program?.identity.path == "/Users/Shared/bin/sync-tool")
        #expect(rule.ports == .any)
    }

    @Test("alerts answer makes the rule the alert window would: scope, port, time, profile and notes as given")
    func answer() async throws {
        let sample = SampleChannel()
        let folder = ToolHarness.folder()
        let run = await RulesSample.run("alerts answer 1 deny --for 1h --scope host,port --note \"Not now\"", sample, state: folder)
        #expect(run.output == "Denied sync-tool to connect to 203.0.113.7 on TCP port 8443, for 1 hour, noting “Not now”.\n")
        let rule = try #require(sample.rules.first { $0.notes == "Not now" })
        #expect(rule.action == .deny)
        #expect(rule.remote == .addresses(["203.0.113.7"]))
        #expect(rule.ports == .single(8443) && rule.transport == .tcp)
        // The filter starts the hour when it makes the rule.
        let ends = try #require(rule.lifetime.endDate)
        #expect(abs(ends.timeIntervalSince(sample.now) - 3_600) < 5)
        #expect(sample.alerts.isEmpty)

        let presenting = SampleChannel()
        let profiled = await RulesSample.run("alerts answer 1 allow --profile Presenting --scope any", presenting, state: ToolHarness.folder())
        #expect(profiled.output == "Allowed sync-tool to connect to anywhere, forever, in Presenting.\n")
        #expect(presenting.rules.contains { $0.remote == .any && $0.profileID == SampleTraffic.presentingID && $0.origin == .alert })
    }

    @Test("once decides only the connections waiting; a dry run changes nothing; --json says the answer in full")
    func onceDryRunJSON() async throws {
        let sample = SampleChannel()
        let folder = ToolHarness.folder()
        let dry = await RulesSample.run("alerts answer 1 allow --dry-run", sample, state: folder)
        #expect(dry.output == "Would allow sync-tool to connect to 203.0.113.7, forever. Nothing changed: this was a dry run.\n")
        #expect(sample.alerts.count == 1)
        let json = try RulesSample.object(await RulesSample.run("alerts answer 1 allow --profile Presenting --dry-run --json", sample, state: folder))
        #expect(json["dryRun"] as? Bool == true)
        let would = try #require(json["wouldChange"] as? [String: Any])
        let answer = try #require(would["answer"] as? [String: Any])
        #expect(answer["action"] as? String == "allow")
        #expect(answer["lifetime"] as? String == "forever")
        #expect(answer["onlyPort"] as? Bool == false)
        #expect((answer["remote"] as? [String: Any])?["kind"] as? String == "address")
        #expect((answer["remote"] as? [String: Any])?["value"] as? String == "203.0.113.7")
        #expect((answer["profile"] as? [String: Any])?["id"] as? String == SampleTraffic.presentingID.uuidString)
        #expect(answer["identity"] == nil)
        #expect(would["message"] as? String == "Allowed sync-tool to connect to 203.0.113.7, forever, in Presenting.")
        #expect((would["alert"] as? [String: Any])?["id"] as? String == sample.alerts.first?.id.uuidString)
        let count = sample.rules.count
        let once = await RulesSample.run("alerts answer 1 allow --for once", sample, state: folder)
        #expect(once.output == "Allowed sync-tool to connect to 203.0.113.7, this once.\n")
        #expect(sample.rules.count == count)
        #expect(sample.alerts.isEmpty)
    }

    @Test("the older spelling, guarddog answer, still works, with its flags")
    func older() async throws {
        let sample = SampleChannel()
        let run = await RulesSample.run("answer 1 deny --until-quit --port", sample, state: ToolHarness.folder())
        #expect(run.output == "Denied sync-tool to connect to 203.0.113.7 on TCP port 8443, until sync-tool quits.\n")
        #expect(sample.rules.contains { $0.action == .deny && $0.remote == .addresses(["203.0.113.7"]) && $0.ports == .single(8443) })
        let once = SampleChannel()
        #expect(await RulesSample.run("answer 1 allow --once --any", once, state: ToolHarness.folder()).output
            == "Allowed sync-tool to connect to anywhere, this once.\n")
    }

    @Test("what the alert window doesn't offer is refused; an alert that isn't there is said")
    func refused() async throws {
        let sample = SampleChannel()
        await RulesSample.refusals([
            ("alerts answer 1 accept-change", 2, "sync-tool’s code hasn’t changed, so there’s no change to answer: answer allow or deny."),
            ("alerts answer 1 accept-change --for 1h", 2, "“accept-change” takes no options: it makes no rule of its own (not --for)."),
            ("alerts answer 1 allow --scope domain", 1, "There’s no domain to choose for 203.0.113.7: use --scope host or --scope any."),
            ("alerts answer 1 allow --scope any,host", 2, "--scope takes one of any, domain and host (with port if you like), not “any” and “host”."),
            ("alerts answer 1 allow --scope host --domain", 2, "Say what the answer covers with --scope alone: --scope domain,port, say."),
            ("alerts answer 1 allow --profile Presenting --every-profile", 2, "Give only one of --profile and --every-profile."),
            ("alerts answer 1 allow --for once --forever", 2, "Give only one of --for and --forever."),
            ("alerts answer 1 allow --for 2h", 2, "2h"),
            ("alerts answer 1 maybe", 2, "maybe"),
            ("alerts answer 1", 2, "<answer>"),
            ("alerts answer 2 allow", 2, "There’s no alert 2: there’s 1."),
            ("alerts answer 0 allow", 2, "Alerts are numbered from 1, as “guarddog alerts” lists them."),
            ("alerts answer nope allow", 1, "There’s no alert “nope”: it may have been answered. Run “guarddog alerts” to see the connections waiting."),
            ("alerts answer 1 allow --profile Nope", 1, "There’s no profile “Nope”."),
        ], sample, state: ToolHarness.folder())
        #expect(sample.alerts.count == 1)
    }

    @Test("a number names the alert listed, even when another came first since; one answered since is said")
    func numbering() async throws {
        let older = RulesAlerts.alert(host: "old.example.net", seen: ToolHarness.now.addingTimeInterval(-60))
        let newer = RulesAlerts.alert(host: "new.example.net", seen: ToolHarness.now.addingTimeInterval(-30))
        let filter = RulesAlertFilter([newer, older])
        let folder = ToolHarness.folder()
        let listed = await ToolHarness.run("alerts", channel: filter.channel, state: folder)
        let lines = listed.output.split(separator: "\n").map(String.init)
        #expect(lines[1].hasPrefix("1  \(ToolLookup.shortID(older.id))  sync-tool"))
        #expect(lines[2].hasPrefix("2  \(ToolLookup.shortID(newer.id))  sync-tool"))
        // One that came meanwhile is listed first now, but 2 still names the one listed second.
        let earliest = RulesAlerts.alert(host: "first.example.net", seen: ToolHarness.now.addingTimeInterval(-90))
        filter.alerts = [earliest, older, newer]
        let run = await ToolHarness.run("alerts answer 2 deny --for once", channel: filter.channel, state: folder)
        #expect(run.status == 0, "\(run.error)")
        #expect(run.output == "Denied sync-tool to connect to example.net (the domain), this once.\n")
        #expect(filter.answers.map(\.alertID) == [newer.id])
        let gone = await ToolHarness.run("alerts answer 2 deny", channel: filter.channel, state: folder)
        #expect(gone.status == 1)
        #expect(gone.error.contains("Alert 2 has been answered, or has gone. Run “guarddog alerts” again."))
        let beyond = await ToolHarness.run("alerts answer 3 deny", channel: filter.channel, state: folder)
        #expect(beyond.status == 2)
        #expect(beyond.error.contains("There’s no alert 3: “guarddog alerts” listed 2 alerts."))
        // A listing an hour old no longer counts: the alerts are numbered as they are.
        let later = await ToolHarness.run("alerts answer 1 allow --for once", channel: filter.channel, now: ToolHarness.now.addingTimeInterval(3_601),
                                          state: folder)
        #expect(later.status == 0, "\(later.error)")
        #expect(filter.answers.last?.alertID == earliest.id)
        // The answer reached the filter as the window sends it: the domain, as Settings ▸ Alerts starts it.
        #expect(filter.answers.first?.remote == AlertRemoteScope.domain("example.net"))
    }

    @Test("for an app whose code changed: accept-change, turn-off-check and deny-any, as its alert offers them")
    func codeChanged() async throws {
        let changed = RulesAlerts.alert(warnings: [.codeChanged(previous: SampleTraffic.syncToolBefore), .signature(.adHoc)])
        let filter = RulesAlertFilter([changed])
        let folder = ToolHarness.folder()
        let listed = await ToolHarness.run("alerts", channel: filter.channel, state: folder)
        #expect(listed.output.contains("Code changed, Ad hoc signature"))
        #expect(listed.output.hasSuffix("\nFor an app whose code changed, the answer can be accept-change, turn-off-check or deny-any.\n"))
        let json = try RulesSample.object(await ToolHarness.run("alerts --json", channel: filter.channel, state: folder))
        let warning = try #require(((json["alerts"] as? [[String: Any]])?.first?["warnings"] as? [[String: Any]])?.first)
        #expect(warning["kind"] as? String == "codeChanged")
        #expect(warning["serious"] as? Bool == true)
        let dry = await ToolHarness.run("alerts answer 1 accept-change --dry-run", channel: filter.channel, state: folder)
        #expect(dry.output == "Would accept sync-tool’s changed code. Nothing changed: this was a dry run.\n")
        #expect(filter.answers.isEmpty)
        let run = await ToolHarness.run("alerts answer 1 accept-change", channel: filter.channel, state: folder)
        #expect(run.output == "Accepted sync-tool’s changed code: its rules apply to it as it’s signed now.\n")
        #expect(filter.answers.first?.identity == IdentityChoice.acceptChange)
        #expect(filter.answers.first?.alertID == changed.id)
        let others: [(String, IdentityChoice, String)] = [
            ("turn-off-check", .turnOffCheck, "Turned off the signature check for sync-tool: its rules apply to whatever program is at /Users/Shared/bin/sync-tool.\n"),
            ("deny-any", .denyAny, "Denied every connection sync-tool makes: a rule above every other denies them, as its code changed.\n"),
        ]
        for (word, choice, message) in others {
            filter.alerts = [changed]
            let run = await ToolHarness.run("alerts answer \(changed.id.uuidString) \(word)", channel: filter.channel)
            #expect(run.output == message, "\(word)")
            #expect(filter.answers.last?.identity == choice, "\(word)")
        }
        filter.alerts = [changed]
        let identityJSON = try RulesSample.object(await ToolHarness.run("alerts answer \(changed.id.uuidString) deny-any --json", channel: filter.channel))
        #expect((identityJSON["answer"] as? [String: Any])?["identity"] as? String == "denyAny")
    }

    @Test("an alert decided meanwhile, by someone else, is said: exit status 1")
    func decided() async throws {
        let alert = RulesAlerts.alert(host: "www.example.com")
        let channel = ScriptedChannel { request in
            switch request {
            case .alerts: .alerts([alert])
            case .settings: .settings(FilterSettings(mode: .ask))
            case .library: .library(RuleLibrary())
            case .answer: .failure("That connection was already decided.")
            default: .failure("Not in this test.")
            }
        }
        let run = await ToolHarness.run("alerts answer \(alert.id.uuidString) allow", channel: channel)
        #expect(run.status == 1)
        #expect(run.error.contains("That connection was already decided."))
        let none = ScriptedChannel { request in
            if case .alerts = request { return .alerts([]) }
            return .failure("Not in this test.")
        }
        let empty = await ToolHarness.run("alerts answer 1 allow", channel: none, state: ToolHarness.folder())
        #expect(empty.status == 1)
        #expect(empty.error.contains("No connections are waiting for an answer."))
        #expect(await ToolHarness.run("alerts answer 3f2a91c0 allow", channel: none).error.contains("No connections are waiting for an answer."))
    }

    @Test("alerts follow shows the alerts waiting, then each new one once as it comes, until the connection ends")
    func follow() async throws {
        let first = RulesAlerts.alert(host: "first.example.net")
        let second = RulesAlerts.alert(host: "second.example.net", seen: ToolHarness.now.addingTimeInterval(5))
        let filter = RulesAlertFilter([first])
        filter.channel.deliver([.alerts([first, second])])
        filter.channel.deliver([.alerts([first, second])])
        filter.channel.end()
        let run = await ToolHarness.run("alerts follow", channel: filter.channel)
        #expect(run.status == 1)
        #expect(run.error.contains("Showing each connection that waits for an answer as it comes. Press Ctrl-C to stop."))
        #expect(run.error.contains("The connection to GuardDog’s network filter ended."))
        let lines = run.output.split(separator: "\n").map(String.init)
        #expect(lines == ["2025-12-06 05:46:40  \(ToolLookup.shortID(first.id))  sync-tool → first.example.net  TCP port 443 (https)",
                          "2025-12-06 05:46:45  \(ToolLookup.shortID(second.id))  sync-tool → second.example.net  TCP port 443 (https)"])
        #expect(filter.channel.requests.contains { if case .subscribe(true) = $0 { true } else { false } })
    }

    @Test("alerts follow --json writes an object a line; Ctrl-C ends it, exit status 0")
    func followJSON() async throws {
        let first = RulesAlerts.alert(host: "first.example.net", warnings: [.signature(.adHoc)])
        let filter = RulesAlertFilter([first])
        let run = await ToolHarness.run("alerts follow --json", channel: filter.channel, interrupts: RulesAlerts.controlC)
        #expect(run.status == 0, "\(run.error)")
        let lines = run.output.split(separator: "\n")
        #expect(lines.count == 1)
        let object = try #require(try JSONSerialization.jsonObject(with: Data(lines[0].utf8)) as? [String: Any])
        #expect(object["id"] as? String == first.id.uuidString)
        #expect(object["host"] as? String == "first.example.net")
        #expect(object["presenter"] as? String == "helper")
        #expect(object["number"] == nil)
        let sample = SampleChannel()
        let followed = await ToolHarness.run("alerts follow", sample: sample, interrupts: RulesAlerts.controlC)
        #expect(followed.status == 0, "\(followed.error)")
        #expect(followed.output.contains("sync-tool → 203.0.113.7  TCP port 8443 (https-alt)  (Ad hoc signature, No host name)"))
    }
}
