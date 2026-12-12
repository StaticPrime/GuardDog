import Foundation
import Testing
@testable import GuardDogKit

// `guarddog profiles`, `networks`, `groups` and `blocklists`, run against the sample filter (two profiles, two networks,
// a group of one's own and a subscribed one, two blocklists) as typed, and against a scripted one for what the sample
// can't show.

/// The line of a listing a name is on.
private func row(_ output: String, _ name: String) -> String? {
    output.split(separator: "\n").map(String.init).first { $0.contains(name) }
}

/// What guarddog asked the filter to change: every request but those that only ask.
private func changes(_ sample: SampleChannel) -> [FilterRequest] {
    sample.requests.filter { request in
        switch request {
        case .status, .library, .rules, .settings, .alerts, .blocklistEntries, .blocklistTotals, .blocklistMatch, .subscribe: false
        default: true
        }
    }
}

/// A dry run's JSON.
private struct DryRun<Value: Decodable>: Decodable {
    var dryRun: Bool
    var wouldChange: Value
}

/// Ctrl-C, pressed at once.
private let pressedAtOnce: @Sendable () -> AsyncStream<Void> = { AsyncStream { $0.yield(()); $0.finish() } }

/// A value tests and a scripted filter share.
private final class Shared<Value: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: Value

    init(_ value: Value) { stored = value }

    var value: Value {
        get { lock.withLock { stored } }
        set { lock.withLock { stored = newValue } }
    }
}

/// A filter that knows nothing: no profiles, networks, groups or blocklists.
private func emptyFilter() -> ScriptedChannel {
    ScriptedChannel { request in
        switch request {
        case .library: .library(RuleLibrary())
        case .rules: .rules([])
        case .settings: .settings(FilterSettings())
        case .blocklistEntries: .blocklistEntries(BlocklistEntryPage(entries: [], total: 0))
        default: .failure("Nothing to change in an empty filter.")
        }
    }
}

// MARK: - Profiles

@Suite("guarddog profiles")
struct ToolLibraryProfileTests {
    @Test("profiles lists them as the Profiles page does: the one that's on, modes, rules and networks")
    func list() async throws {
        let sample = SampleChannel()
        let run = await ToolHarness.run("profiles", sample: sample)
        #expect(run.status == 0)
        let presenting = try #require(row(run.output, "Presenting"))
        #expect(presenting.hasPrefix("off"))
        #expect(presenting.contains("Deny Silently"))
        let wifi = try #require(row(run.output, "Public Wi-Fi"))
        #expect(wifi.contains("As set"))
        #expect(wifi.contains("Corner Café"))
        #expect(await ToolHarness.run("profiles list", sample: sample).output == run.output)

        let json = try await ToolHarness.run("profiles list --json", sample: sample).decoded(LibraryProfileList.self)
        #expect(json.activeProfileID == nil)
        #expect(json.profiles.map(\.name) == ["Presenting", "Public Wi-Fi"])
        #expect(json.profiles.map(\.mode) == ["deny", "as-set"])
        #expect(json.profiles.map(\.ruleCount) == [1, 0])
        #expect(json.profiles[1].turnedOnBy == [LibraryNetworkRef(id: SampleTraffic.cafeNetwork, name: "Corner Café")])
        #expect(json.profiles.allSatisfy { $0.rules == nil })

        _ = await ToolHarness.run("profiles use Presenting", sample: sample)
        let on = await ToolHarness.run("profiles", sample: sample)
        #expect(row(on.output, "Presenting")?.hasPrefix("on ") == true)
        #expect(try await ToolHarness.run("profiles --json", sample: sample).decoded(LibraryProfileList.self).activeProfileID
                == SampleTraffic.presentingID)
        let refused = await ToolHarness.run("profiles list --dry-run", sample: sample)
        #expect(refused.status == 2)
    }

    @Test("profiles show gives a profile's mode, notes, networks and rules")
    func show() async throws {
        let sample = SampleChannel()
        let run = await ToolHarness.run("profiles show Presenting", sample: sample)
        #expect(run.status == 0)
        #expect(run.output.contains("Mode          Deny Silently while it’s on"))
        #expect(run.output.contains("Notes         Nothing new gets out while the screen is shared."))
        #expect(run.output.contains("Turned on by  No network"))
        #expect(run.output.contains("Its 1 rule, which applies only while it’s on:"))
        #expect(run.output.contains("Deny Safari to connect to video.example.org"))

        let json = try await ToolHarness.run("profiles show presenting --json", sample: sample).decoded(LibraryProfileItem.self)
        #expect(json.id == SampleTraffic.presentingID)
        #expect(json.rules?.map(\.sentence) == ["Deny Safari to connect to video.example.org"])
        #expect(json.rules?.first?.action == "deny")
        #expect(json.rules?.first?.profileID == SampleTraffic.presentingID)

        let wifi = await ToolHarness.run("profiles show 'public wi-fi'", sample: sample)
        #expect(wifi.output.contains("Mode          As set for GuardDog"))
        #expect(wifi.output.contains("Turned on by  Corner Café"))
        #expect(wifi.output.contains("It has no rules of its own yet: while it’s on, only the rules for every profile apply."))

        let byID = await ToolHarness.run("profiles show 5a3b1e00-0102-4000-8000-000000000102", sample: sample)
        #expect(byID.output.contains("Profile       Public Wi-Fi"))
        let missing = await ToolHarness.run("profiles show Nope", sample: sample)
        #expect(missing.status == 1)
        #expect(missing.error.contains("There’s no profile “Nope”. There’s “Presenting” and “Public Wi-Fi”."))
    }

    @Test("profiles use turns one on, or every one off, and says what applies then")
    func use() async throws {
        let sample = SampleChannel()
        let on = await ToolHarness.run("profiles use Presenting", sample: sample)
        #expect(on.status == 0)
        #expect(on.output == "Presenting is on now: its rules apply, and the mode is Deny Silently while it’s on.\n")
        #expect(sample.settings.activeProfileID == SampleTraffic.presentingID)
        #expect(await ToolHarness.run("profiles use presenting", sample: sample).output == "Presenting is already on.\n")

        let off = try await ToolHarness.run("profiles use none --json", sample: sample).decoded(LibraryProfileSwitch.self)
        #expect(off.changed == true)
        #expect(off.activeProfile == nil)
        #expect(sample.settings.activeProfileID == nil)
        #expect(await ToolHarness.run("profiles use off", sample: sample).output == "Every profile is already off.\n")

        // A name in pieces is one name.
        let wifi = await ToolHarness.run("profiles use Public Wi-Fi", sample: sample)
        #expect(wifi.output == "Public Wi-Fi is on now: its rules apply, along with the rules for every profile.\n")
        #expect(sample.settings.activeProfileID == SampleTraffic.publicWiFiID)
        let json = try await ToolHarness.run("profiles use Presenting --json", sample: sample).decoded(LibraryProfileSwitch.self)
        #expect(json.activeProfile?.name == "Presenting")
        #expect(json.activeProfile?.isOn == true)

        let missing = await ToolHarness.run("profiles use Nope", sample: sample)
        #expect(missing.status == 1)
        #expect(sample.settings.activeProfileID == SampleTraffic.presentingID)
    }

    @Test("profiles use --dry-run says what would change, and changes nothing")
    func useDryRun() async throws {
        let sample = SampleChannel()
        let run = await ToolHarness.run("profiles use Presenting --dry-run", sample: sample)
        #expect(run.status == 0)
        #expect(run.output == "Would turn Presenting on. Nothing changed: this was a dry run.\n")
        let json = try await ToolHarness.run("profiles use Presenting --dry-run --json", sample: sample)
            .decoded(DryRun<LibraryProfileSwitch>.self)
        #expect(json.dryRun)
        #expect(json.wouldChange.activeProfile?.id == SampleTraffic.presentingID)
        #expect(sample.settings.activeProfileID == nil)
        #expect(changes(sample).isEmpty)
    }

    @Test("the old profile command still shows, lists, and turns profiles on and off")
    func legacy() async throws {
        let sample = SampleChannel()
        #expect(await ToolHarness.run("profile", sample: sample).output == "No profile is on.\n")
        #expect(try await ToolHarness.run("profile --json", sample: sample).decoded(LibraryProfileSwitch.self).activeProfile == nil)
        let turnedOn = await ToolHarness.run("profile Presenting", sample: sample)
        #expect(turnedOn.status == 0)
        #expect(sample.settings.activeProfileID == SampleTraffic.presentingID)
        #expect(await ToolHarness.run("profile", sample: sample).output == "Presenting is on.\n")
        #expect(try await ToolHarness.run("profile --json", sample: sample).decoded(LibraryProfileSwitch.self).activeProfile?.name
                == "Presenting")
        _ = await ToolHarness.run("profile off", sample: sample)
        #expect(sample.settings.activeProfileID == nil)
        _ = await ToolHarness.run("profile Public Wi-Fi", sample: sample)
        #expect(sample.settings.activeProfileID == SampleTraffic.publicWiFiID)
        _ = await ToolHarness.run("profile none", sample: sample)
        #expect(sample.settings.activeProfileID == nil)
        let list = await ToolHarness.run("profile list", sample: sample)
        #expect(list.output == (await ToolHarness.run("profiles list", sample: sample)).output)
        #expect(await ToolHarness.run("profile --dry-run", sample: sample).status == 2)
        let dry = await ToolHarness.run("profile Presenting --dry-run", sample: sample)
        #expect(dry.output.hasPrefix("Would turn Presenting on."))
        #expect(sample.settings.activeProfileID == nil)
        // Not listed among the commands: profiles is.
        #expect(!ToolHelp.overview(width: 100, style: TextStyle(isOn: false)).contains("Show the profile that’s on"))
    }

    @Test("profiles add makes a profile, with a mode and notes, and turns it on with --use")
    func add() async throws {
        let sample = SampleChannel()
        let run = await ToolHarness.run("profiles add Travel --mode deny --notes 'On the road.' --use", sample: sample)
        #expect(run.status == 0)
        #expect(run.output == "Added the profile “Travel”, which sets the mode to Deny Silently while it’s on. It’s on now.\n")
        let travel = try #require(sample.library.profiles.first { $0.name == "Travel" })
        #expect(travel.mode == .denySilently)
        #expect(travel.notes == "On the road.")
        #expect(sample.settings.activeProfileID == travel.id)

        let quiet = await ToolHarness.run("profiles add Quiet", sample: sample)
        #expect(quiet.output == "Added the profile “Quiet”. Turn it on with “guarddog profiles use Quiet”.\n")
        #expect(sample.library.profiles.first { $0.name == "Quiet" }?.mode == nil)
        let json = try await ToolHarness.run("profiles add 'Late Night' --mode allow --json", sample: sample).decoded(LibraryProfileChange.self)
        #expect(json.changed)
        #expect(json.profile.mode == "allow")
        #expect(json.profile.isOn == false)

        let taken = await ToolHarness.run("profiles add presenting", sample: sample)
        #expect(taken.status == 1)
        #expect(taken.error.contains("There’s a profile named “presenting” already"))
        let unnamed = await ToolHarness.run("profiles add ''", sample: sample)
        #expect(unnamed.status == 2)
        let badMode = await ToolHarness.run("profiles add Odd --mode sometimes", sample: sample)
        #expect(badMode.status == 2)

        let before = sample.library
        let dry = await ToolHarness.run("profiles add Ghost --dry-run", sample: sample)
        #expect(dry.output == "Would add the profile “Ghost”. Nothing changed: this was a dry run.\n")
        #expect(sample.library == before)
    }

    @Test("profiles edit and rename change a profile, and say what changed")
    func edit() async throws {
        let sample = SampleChannel()
        let none = await ToolHarness.run("profiles edit Presenting", sample: sample)
        #expect(none.status == 2)
        #expect(none.error.contains("Say what to change: --name, --mode or --notes."))

        let keep = await ToolHarness.run("profiles edit Presenting --mode as-set --notes ''", sample: sample)
        #expect(keep.output == "Changed “Presenting”: it keeps the mode set for GuardDog and it has no notes now.\n")
        #expect(sample.library.profile(SampleTraffic.presentingID)?.mode == nil)
        #expect(sample.library.profile(SampleTraffic.presentingID)?.notes == "")
        #expect(await ToolHarness.run("profiles edit Presenting --mode as-set", sample: sample).output
                == "Nothing to change: “Presenting” is already so.\n")

        _ = await ToolHarness.run("profiles use Presenting", sample: sample)
        let allow = await ToolHarness.run("profiles edit Presenting --mode allow", sample: sample)
        #expect(allow.output == "Changed “Presenting”: the mode is Allow Silently while it’s on. It’s on, so the mode is Allow Silently now.\n")
        #expect(sample.library.profile(SampleTraffic.presentingID)?.mode == .allowSilently)

        let dry = try await ToolHarness.run("profiles edit Presenting --name Demo --dry-run --json", sample: sample)
            .decoded(DryRun<LibraryProfileChange>.self)
        #expect(dry.wouldChange.profile.name == "Demo")
        #expect(sample.library.profile(SampleTraffic.presentingID)?.name == "Presenting")

        let taken = await ToolHarness.run("profiles rename Presenting 'Public Wi-Fi'", sample: sample)
        #expect(taken.status == 1)
        #expect(taken.error.contains("There’s a profile named “Public Wi-Fi” already"))
        let renamed = await ToolHarness.run("profiles rename Presenting Demo", sample: sample)
        #expect(renamed.output == "Changed “Presenting”: it’s named “Demo” now.\n")
        #expect(sample.library.profile(SampleTraffic.presentingID)?.name == "Demo")
    }

    @Test("profiles delete asks first, and deletes the profile's rules, as the app does")
    func delete() async throws {
        let sample = SampleChannel()
        let piped = await ToolHarness.run("profiles delete Presenting", sample: sample)
        #expect(piped.status == 2)
        #expect(piped.error.contains("Delete the profile “Presenting” and its 1 rule? Nothing changed: run the command again with --yes"))
        #expect(sample.library.profile(SampleTraffic.presentingID) != nil)

        let dry = await ToolHarness.run("profiles delete Presenting --dry-run", sample: sample)
        #expect(dry.output == "Would delete the profile “Presenting” and its 1 rule. Nothing changed: this was a dry run.\n")
        #expect(changes(sample).isEmpty)

        let no = await ToolHarness.run("profiles delete Presenting", sample: sample, console: MemoryConsole(terminal: true, lines: ["n"]))
        #expect(no.status == 1)
        #expect(no.error.contains("Nothing changed."))
        #expect(sample.library.profile(SampleTraffic.presentingID) != nil)

        let yes = await ToolHarness.run("profiles delete Presenting", sample: sample, console: MemoryConsole(terminal: true, lines: ["y"]))
        #expect(yes.status == 0)
        #expect(yes.output == "Deleted the profile “Presenting” and its 1 rule.\n")
        #expect(sample.library.profile(SampleTraffic.presentingID) == nil)
        #expect(!sample.rules.contains { $0.profileID == SampleTraffic.presentingID })
    }

    @Test("deleting a profile says what becomes of the networks, and the setting, that turned it on")
    func deleteSaysWhatChanges() async throws {
        let sample = SampleChannel()
        _ = await ToolHarness.run("networks unknown --profile 'Public Wi-Fi'", sample: sample)
        _ = await ToolHarness.run("profiles use 'Public Wi-Fi'", sample: sample)
        let run = await ToolHarness.run("profiles delete 'Public Wi-Fi' --yes", sample: sample)
        #expect(run.status == 0)
        #expect(run.output == "Deleted the profile “Public Wi-Fi”. No profile is on now. “Corner Café” does nothing now when the Mac joins it. "
                + "On a network GuardDog hasn’t seen, GuardDog does nothing now.\n")
        #expect(sample.library.networks.first { $0.id == SampleTraffic.cafeNetwork }?.action == .nothing)
        #expect(sample.settings.unknownNetwork == .nothing)
        #expect(sample.settings.activeProfileID == nil)

        let json = try await ToolHarness.run("profiles delete Presenting --yes --json", sample: sample)
            .decoded(ToolCommands.ProfilesDelete.Deleted.self)
        #expect(json.deleted.name == "Presenting")
        #expect(json.deleted.ruleCount == 1)
        #expect(sample.library.profiles.isEmpty)
        #expect(await ToolHarness.run("profiles", sample: sample).output
                == "There are no profiles. Make one with “guarddog profiles add <name>”.\n")
    }

    @Test("Settings ▸ Security's lock asks an administrator before profiles change or switch")
    func locked() async throws {
        let sample = SampleChannel()
        sample.change { $0.security.locksRules = true }
        let added = await ToolHarness.run("profiles add Travel", sample: sample)
        #expect(added.status == 0)
        #expect(sample.administratorAsked == 1)

        let switching = SampleChannel()
        switching.change { $0.security.locksSwitching = true }
        _ = await ToolHarness.run("profiles use Presenting", sample: switching)
        #expect(switching.administratorAsked == 1)
        #expect(switching.settings.activeProfileID == SampleTraffic.presentingID)

        let refused = SampleChannel(administratorSaysYes: false)
        refused.change { $0.security.locksSwitching = true }
        let run = await ToolHarness.run("profile Presenting", sample: refused)
        #expect(run.status == 2)
        #expect(run.error.contains("No administrator’s authorization was given, so nothing changed."))
        #expect(refused.settings.activeProfileID == nil)
        let rules = SampleChannel(administratorSaysYes: false)
        rules.change { $0.security.locksRules = true }
        #expect(await ToolHarness.run("profiles delete Presenting --yes", sample: rules).status == 2)
        #expect(rules.library.profile(SampleTraffic.presentingID) != nil)
    }
}

// MARK: - Networks

@Suite("guarddog networks")
struct ToolLibraryNetworkTests {
    @Test("networks lists them as Settings ▸ Profiles & Networks does, with the one the Mac is on")
    func list() async throws {
        let sample = SampleChannel()
        let run = await ToolHarness.run("networks", sample: sample)
        #expect(run.status == 0)
        #expect(run.output.hasPrefix("Now on: Home\nOn a network GuardDog hasn’t seen: Ask what to do\n"))
        let home = try #require(row(run.output, "Puggle Home"))
        #expect(home.hasPrefix("*"))
        #expect(home.contains("a4:2b:b0:12:34:56"))
        #expect(home.contains("Turn profiles off"))
        let cafe = try #require(row(run.output, "Cafe Guest"))
        #expect(cafe.contains("Turn on Public Wi-Fi"))
        #expect(cafe.contains("2 days ago"))
        #expect(run.output.hasSuffix("* The Mac is on it now.\n"))

        let json = try await ToolHarness.run("networks list --json", sample: sample).decoded(LibraryNetworkList.self)
        #expect(json.currentNetworkID == SampleTraffic.homeNetwork)
        #expect(json.unknownNetwork == LibraryJoinItem(action: "ask", title: "Ask what to do"))
        #expect(json.networks.map(\.name) == ["Home", "Corner Café"])
        #expect(json.networks[0].isCurrent)
        #expect(json.networks[0].whenJoined.action == "profilesOff")
        #expect(json.networks[1].whenJoined == LibraryJoinItem(action: "profile", profileID: SampleTraffic.publicWiFiID, profileName: "Public Wi-Fi",
                                                                 title: "Turn on Public Wi-Fi"))
        #expect(json.networks[1].wifiName == "Cafe Guest")
    }

    @Test("networks set chooses what joining one does, and does it now on the network the Mac is on")
    func set() async throws {
        let sample = SampleChannel()
        let run = await ToolHarness.run("networks set Home --profile Presenting", sample: sample)
        #expect(run.status == 0)
        #expect(run.output == "Joining “Home” now turns on Presenting. The Mac is on it, so Presenting is on now.\n")
        #expect(sample.library.networks.first { $0.id == SampleTraffic.homeNetwork }?.action == .activate(SampleTraffic.presentingID))
        #expect(sample.settings.activeProfileID == SampleTraffic.presentingID)

        let cafe = await ToolHarness.run("networks set 'Corner Café' --profiles-off", sample: sample)
        #expect(cafe.output == "Joining “Corner Café” now turns every profile off.\n")
        #expect(sample.library.networks.first { $0.id == SampleTraffic.cafeNetwork }?.action == .activate(nil))
        // By Wi-Fi name, and by router.
        _ = await ToolHarness.run("networks set 'Cafe Guest' --nothing", sample: sample)
        #expect(sample.library.networks.first { $0.id == SampleTraffic.cafeNetwork }?.action == .nothing)
        let json = try await ToolHarness.run("networks set f0:9f:c2:aa:bb:cc --profile 'Public Wi-Fi' --json", sample: sample)
            .decoded(LibraryNetworkChange.self)
        #expect(json.changed)
        #expect(json.network.whenJoined.profileID == SampleTraffic.publicWiFiID)
        let again = await ToolHarness.run("networks set 'Corner Café' --profile 'Public Wi-Fi'", sample: sample)
        #expect(again.output.hasPrefix("Joining “Corner Café” already turns on Public Wi-Fi."))
    }

    @Test("networks set needs one choice, a network GuardDog knows, and a profile that's there")
    func setErrors() async throws {
        let sample = SampleChannel()
        let none = await ToolHarness.run("networks set Home", sample: sample)
        #expect(none.status == 2)
        #expect(none.error.contains("Say what joining it does: --profile <profile>, --profiles-off or --nothing."))
        #expect(await ToolHarness.run("networks set Home --nothing --profiles-off", sample: sample).status == 2)
        let unknown = await ToolHarness.run("networks set Nowhere --nothing", sample: sample)
        #expect(unknown.status == 1)
        #expect(unknown.error.contains("There’s no network “Nowhere”. There’s “Home” and “Corner Café”."))
        #expect(await ToolHarness.run("networks set Home --profile Nope", sample: sample).status == 1)
        let dry = await ToolHarness.run("networks set Home --nothing --dry-run", sample: sample)
        #expect(dry.output == "Would set what joining “Home” does to “Do nothing”. Nothing changed: this was a dry run.\n")
        let now = await ToolHarness.run("networks set Home --profile Presenting --dry-run", sample: sample)
        #expect(now.output == "Would set what joining “Home” does to “Turn on Presenting”, and do it now, as the Mac is on it. "
                + "Nothing changed: this was a dry run.\n")
        #expect(changes(sample).isEmpty)
    }

    @Test("networks unknown shows and sets what happens on a network GuardDog hasn't seen")
    func unknown() async throws {
        let sample = SampleChannel()
        #expect(await ToolHarness.run("networks unknown", sample: sample).output
                == "When the Mac joins a network GuardDog hasn’t seen, an alert asks what to call it and what joining it does.\n")
        let nothing = await ToolHarness.run("networks unknown --nothing", sample: sample)
        #expect(nothing.output == "When the Mac joins a network GuardDog hasn’t seen, GuardDog does nothing.\n")
        #expect(sample.settings.unknownNetwork == .nothing)
        _ = await ToolHarness.run("networks unknown --profile Presenting", sample: sample)
        #expect(sample.settings.unknownNetwork == .activate(SampleTraffic.presentingID))
        _ = await ToolHarness.run("networks unknown --profiles-off", sample: sample)
        #expect(sample.settings.unknownNetwork == .activate(nil))
        _ = await ToolHarness.run("networks unknown --ask", sample: sample)
        #expect(sample.settings.unknownNetwork == .ask)
        #expect(await ToolHarness.run("networks unknown --ask", sample: sample).output.hasPrefix("That’s already so."))

        let json = try await ToolHarness.run("networks unknown --json", sample: sample).decoded(ToolCommands.NetworksUnknown.State.self)
        #expect(json.unknownNetwork.action == "ask")
        let dry = await ToolHarness.run("networks unknown --nothing --dry-run", sample: sample)
        #expect(dry.output == "Would set what happens on a network GuardDog hasn’t seen to “Do nothing”. Nothing changed: this was a dry run.\n")
        #expect(sample.settings.unknownNetwork == .ask)
        #expect(await ToolHarness.run("networks unknown --ask --nothing", sample: sample).status == 2)
    }

    @Test("networks rename and forget change what GuardDog knows; forget asks first")
    func renameAndForget() async throws {
        let sample = SampleChannel()
        let taken = await ToolHarness.run("networks rename Home 'Corner Café'", sample: sample)
        #expect(taken.status == 1)
        #expect(taken.error.contains("There’s a network named “Corner Café” already"))
        #expect(await ToolHarness.run("networks rename Home House", sample: sample).output == "Renamed “Home” to “House”.\n")
        #expect(sample.library.networks.first { $0.id == SampleTraffic.homeNetwork }?.name == "House")
        #expect(await ToolHarness.run("networks rename a4:2b:b0:12:34:56 Home", sample: sample).output == "Renamed “House” to “Home”.\n")

        let piped = await ToolHarness.run("networks forget 'Corner Café'", sample: sample)
        #expect(piped.status == 2)
        #expect(piped.error.contains("Forget “Corner Café”?"))
        let dry = await ToolHarness.run("networks forget 'Corner Café' --dry-run", sample: sample)
        #expect(dry.output == "Would forget “Corner Café”. Nothing changed: this was a dry run.\n")
        #expect(sample.library.networks.count == 2)
        // A name in pieces is one name.
        let forgot = await ToolHarness.run("networks forget Corner Café --yes", sample: sample)
        #expect(forgot.output == "Forgot “Corner Café”. When the Mac joins it again, GuardDog treats it as a network it hasn’t seen.\n")
        #expect(sample.library.networks.map(\.id) == [SampleTraffic.homeNetwork])
        let json = try await ToolHarness.run("networks forget Home --yes --json", sample: sample).decoded(ToolCommands.NetworksForget.Forgotten.self)
        #expect(json.forgotten.map(\.name) == ["Home"])
        #expect(sample.library.networks.isEmpty)
    }

    @Test("Settings ▸ Security's lock on settings asks an administrator before networks change")
    func locked() async throws {
        let sample = SampleChannel()
        sample.change { $0.security.locksSettings = true }
        _ = await ToolHarness.run("networks set Home --nothing", sample: sample)
        #expect(sample.administratorAsked == 1)
        #expect(sample.library.networks.first { $0.id == SampleTraffic.homeNetwork }?.action == .nothing)

        let refused = SampleChannel(administratorSaysYes: false)
        refused.change { $0.security.locksSettings = true }
        let run = await ToolHarness.run("networks rename Home House", sample: refused)
        #expect(run.status == 2)
        #expect(refused.administratorAsked == 1)
        #expect(refused.library.networks.first { $0.id == SampleTraffic.homeNetwork }?.name == "Home")
        #expect(await ToolHarness.run("networks unknown --nothing", sample: refused).status == 2)
        #expect(refused.settings.unknownNetwork == .ask)
        #expect(await ToolHarness.run("networks forget Home --yes", sample: refused).status == 2)
        #expect(refused.library.networks.count == 2)
    }
}

// MARK: - Rule groups

@Suite("guarddog groups")
struct ToolLibraryGroupTests {
    @Test("groups lists GuardDog's, one's own and subscribed groups, as the Rule Groups page does")
    func list() async throws {
        let sample = SampleChannel()
        let run = await ToolHarness.run("groups", sample: sample)
        #expect(run.status == 0)
        #expect(row(run.output, "macOS Services")?.contains("Comes with GuardDog") == true)
        #expect(row(run.output, "Work Tools")?.contains("Your group") == true)
        let team = try #require(row(run.output, "Example Team Rules"))
        #expect(team.contains("Subscribed: rules.example.com"))
        #expect(team.contains("1 hour ago"))

        let json = try await ToolHarness.run("groups list --json", sample: sample).decoded(LibraryGroupList.self)
        #expect(json.groups.map(\.kind) == ["factory", "factory", "local", "subscribed"])
        let subscribed = try #require(json.groups.last)
        #expect(subscribed.id == SampleTraffic.teamGroupID)
        #expect(subscribed.ruleCount == 2)
        #expect(subscribed.entryCount == 2)
        #expect(subscribed.subscription?.url == SampleTraffic.teamRulesURL)
        #expect(subscribed.subscription?.every == "daily")
        #expect(subscribed.ignoresAllowRules == false)
        #expect(json.groups[2].subscription == nil)
    }

    @Test("groups show says what a group is, how it updates, and lists its rules")
    func show() async throws {
        let sample = SampleChannel()
        let team = await ToolHarness.run("groups show 'Example Team Rules'", sample: sample)
        #expect(team.status == 0)
        #expect(team.output.contains("Kind         Subscribed, every day"))
        #expect(team.output.contains("Address      https://rules.example.com/team.lsrules"))
        #expect(team.output.contains("Denies       2 names and addresses, as a blocklist"))
        #expect(team.output.contains("Allow rules  Kept"))
        #expect(team.output.contains("About        Rules the example team shares."))
        #expect(team.output.contains("Deny any process to connect to telemetry.example.org"))

        let work = await ToolHarness.run("groups show 'work tools'", sample: sample)
        #expect(work.output.contains("Kind   Your group"))
        #expect(work.output.contains("Its 1 rule:"))
        #expect(work.output.contains("Allow Terminal via curl to connect to pugglesoft.com on TCP port 443"))
        let factory = await ToolHarness.run("groups show 'macOS Services'", sample: sample)
        #expect(factory.output.contains("Comes with GuardDog: its rules can be turned off, not changed"))

        let json = try await ToolHarness.run("groups show 'Work Tools' --json", sample: sample).decoded(LibraryGroupItem.self)
        #expect(json.rules?.count == 1)
        #expect(json.rules?.first?.groupID == SampleTraffic.workGroupID)
        #expect(await ToolHarness.run("groups show Nope", sample: sample).status == 1)
    }

    @Test("groups add makes a group of one's own")
    func add() async throws {
        let sample = SampleChannel()
        let run = await ToolHarness.run("groups add 'Travel Tools' --notes 'For trips.'", sample: sample)
        #expect(run.output == "Added the group “Travel Tools”. It has no rules yet.\n")
        let group = try #require(sample.library.groups.first { $0.name == "Travel Tools" })
        #expect(group.kind == .local)
        #expect(group.notes == "For trips.")
        let taken = await ToolHarness.run("groups add 'work tools'", sample: sample)
        #expect(taken.status == 1)
        #expect(taken.error.contains("There’s a group named “work tools” already"))
        #expect(await ToolHarness.run("groups add ' '", sample: sample).status == 2)
        let before = sample.library
        let dry = try await ToolHarness.run("groups add Ghost --dry-run --json", sample: sample).decoded(DryRun<LibraryGroupChange>.self)
        #expect(dry.wouldChange.group.name == "Ghost")
        #expect(sample.library == before)
    }

    @Test("groups subscribe subscribes to a rule file at an https address, which the filter downloads at once")
    func subscribe() async throws {
        let sample = SampleChannel()
        let run = await ToolHarness.run("groups subscribe https://example.com/more.lsrules --every weekly --ignore-allow-rules", sample: sample)
        #expect(run.status == 0)
        #expect(run.output == "Subscribed to “more”, downloaded every week. GuardDog’s network filter downloads it now: "
                + "“guarddog groups show more” says how it went.\n")
        let group = try #require(sample.library.groups.first { $0.name == "more" })
        #expect(group.kind == .remote)
        #expect(group.subscription?.interval == .weekly)
        #expect(group.ignoresAllowRules)
        // The sample can't reach example.com: the download failed, and says so.
        let shown = await ToolHarness.run("groups show more", sample: sample)
        #expect(shown.output.contains("Couldn’t update just now: A server with that name couldn’t be found."))
        #expect(shown.output.contains("It hasn’t been downloaded yet."))
        let listed = await ToolHarness.run("groups", sample: sample)
        #expect(row(listed.output, "Subscribed: example.com")?.contains("Failed") == true)
        #expect(listed.output.contains("“more” couldn’t be updated: A server with that name couldn’t be found."))

        let again = try await ToolHarness.run("groups subscribe https://rules.example.com/team.lsrules --json", sample: sample)
            .decoded(LibraryGroupChange.self)
        #expect(!again.changed)
        #expect(again.group.id == SampleTraffic.teamGroupID)
        let named = await ToolHarness.run("groups subscribe https://example.com/x.lsrules --name 'Shared Rules' --dry-run", sample: sample)
        #expect(named.output == "Would subscribe to “Shared Rules” at https://example.com/x.lsrules. Nothing changed: this was a dry run.\n")
        #expect(!sample.library.groups.contains { $0.name == "Shared Rules" })

        let http = await ToolHarness.run("groups subscribe http://example.com/x.lsrules", sample: sample)
        #expect(http.status == 2)
        #expect(http.error.contains("GuardDog downloads only from https addresses, not “http://example.com/x.lsrules”."))
        #expect(await ToolHarness.run("groups subscribe example", sample: sample).status == 2)
    }

    @Test("groups enable and disable turn groups on and off, as the old command did, names in pieces or not")
    func enableDisable() async throws {
        let sample = SampleChannel()
        #expect(await ToolHarness.run("groups disable Work Tools", sample: sample).output == "Work Tools is off now.\n")
        #expect(sample.library.group(SampleTraffic.workGroupID)?.isEnabled == false)
        #expect(await ToolHarness.run("groups disable 'Work Tools'", sample: sample).output == "Work Tools is already off.\n")
        let json = try await ToolHarness.run("groups enable 'Work Tools' 'Example Team Rules' --json", sample: sample)
            .decoded(LibraryGroupToggle.self)
        #expect(json.changed == [SampleTraffic.workGroupID])
        #expect(json.groups.allSatisfy { $0.isEnabled })
        #expect(sample.library.group(SampleTraffic.workGroupID)?.isEnabled == true)

        _ = await ToolHarness.run("groups off 'macOS Services'", sample: sample)
        #expect(sample.library.groups.first { $0.name == "macOS Services" }?.isEnabled == false)
        _ = await ToolHarness.run("groups on 'macOS Services'", sample: sample)
        #expect(sample.library.groups.first { $0.name == "macOS Services" }?.isEnabled == true)

        let dry = await ToolHarness.run("groups disable 'Example Team Rules' --dry-run", sample: sample)
        #expect(dry.output == "Would turn “Example Team Rules” off. Nothing changed: this was a dry run.\n")
        #expect(sample.library.group(SampleTraffic.teamGroupID)?.isEnabled == true)
        #expect(await ToolHarness.run("groups enable Nope", sample: sample).status == 1)
    }

    @Test("groups update downloads subscribed groups now, waits, and says how each went")
    func update() async throws {
        let sample = SampleChannel()
        let run = await ToolHarness.run("groups update", sample: sample)
        #expect(run.status == 0)
        #expect(run.output == "Updated Example Team Rules: 2 rules and 2 entries.\n")
        #expect(run.error == "Downloading 1 list…\n")
        #expect(sample.requests.contains { if case let .updateSubscriptions(ids) = $0 { ids == [SampleTraffic.teamGroupID] } else { false } })

        let json = try await ToolHarness.run("groups update Example Team Rules --json", sample: sample).decoded(LibraryUpdateReport.self)
        #expect(json.results.map(\.result) == ["updated"])
        #expect(json.results.first?.kind == "group")
        #expect(json.results.first?.rules == 2)

        let local = await ToolHarness.run("groups update 'Work Tools'", sample: sample)
        #expect(local.status == 1)
        #expect(local.error.contains("“Work Tools” isn’t subscribed to, so there’s nothing to download"))
        let dry = await ToolHarness.run("groups update --dry-run", sample: sample)
        #expect(dry.output == "Would download “Example Team Rules” now. Nothing changed: this was a dry run.\n")

        _ = await ToolHarness.run("groups subscribe https://example.com/more.lsrules", sample: sample)
        let failed = await ToolHarness.run("groups update more", sample: sample)
        #expect(failed.status == 1)
        #expect(failed.output == "more couldn’t be updated: A server with that name couldn’t be found.\n")
        #expect(failed.error.hasSuffix("Not every list was updated.\n"))
        _ = await ToolHarness.run("groups disable 'Example Team Rules'", sample: sample)
        let off = await ToolHarness.run("groups update 'Example Team Rules'", sample: sample)
        #expect(off.status == 1)
        #expect(off.error.contains("Example Team Rules is off, so it isn’t downloaded."))
    }

    @Test("groups edit and rename change a group as the app's editor does")
    func edit() async throws {
        let sample = SampleChannel()
        let ignore = await ToolHarness.run("groups edit 'Example Team Rules' --every weekly --ignore-allow-rules", sample: sample)
        #expect(ignore.status == 0)
        #expect(ignore.output.hasPrefix("Changed “Example Team Rules”: "))
        let team = try #require(sample.library.group(SampleTraffic.teamGroupID))
        #expect(team.subscription?.interval == .weekly)
        #expect(team.ignoresAllowRules)

        #expect(await ToolHarness.run("groups edit 'Work Tools' --url https://example.com/x", sample: sample).status == 2)
        #expect(await ToolHarness.run("groups edit 'Work Tools'", sample: sample).status == 2)
        #expect(await ToolHarness.run("groups edit 'Example Team Rules' --keep-allow-rules --ignore-allow-rules", sample: sample).status == 2)
        let factory = await ToolHarness.run("groups edit 'macOS Services' --name Mine", sample: sample)
        #expect(factory.status == 1)
        #expect(factory.error.contains("“macOS Services” comes with GuardDog, so it keeps its name."))
        #expect(await ToolHarness.run("groups rename 'iCloud Services' Mine", sample: sample).status == 1)

        let notes = await ToolHarness.run("groups edit 'Work Tools' --notes 'New notes.'", sample: sample)
        #expect(notes.status == 0)
        #expect(sample.library.group(SampleTraffic.workGroupID)?.notes == "New notes.")
        let taken = await ToolHarness.run("groups rename 'Work Tools' 'Example Team Rules'", sample: sample)
        #expect(taken.status == 1)
        let renamed = await ToolHarness.run("groups rename 'Work Tools' Scripts", sample: sample)
        #expect(renamed.output == "Changed “Work Tools”: it’s named “Scripts” now.\n")
        #expect(sample.library.group(SampleTraffic.workGroupID)?.name == "Scripts")
        let dry = await ToolHarness.run("groups rename Scripts Tools --dry-run", sample: sample)
        #expect(dry.output.hasPrefix("Would change “Scripts”: it’s named “Tools” now."))
        #expect(sample.library.group(SampleTraffic.workGroupID)?.name == "Scripts")
    }

    @Test("groups delete asks first, deletes the group's rules, and leaves GuardDog's own groups")
    func delete() async throws {
        let sample = SampleChannel()
        let piped = await ToolHarness.run("groups delete 'Work Tools'", sample: sample)
        #expect(piped.status == 2)
        #expect(piped.error.contains("Delete the group “Work Tools” and its 1 rule?"))
        let factory = await ToolHarness.run("groups delete 'macOS Services' --yes", sample: sample)
        #expect(factory.status == 1)
        #expect(factory.error.contains("comes with GuardDog, so it can be turned off but not deleted"))

        let no = await ToolHarness.run("groups delete 'Work Tools'", sample: sample, console: MemoryConsole(terminal: true, lines: ["n"]))
        #expect(no.status == 1)
        #expect(sample.library.group(SampleTraffic.workGroupID) != nil)
        let yes = await ToolHarness.run("groups delete 'Work Tools'", sample: sample, console: MemoryConsole(terminal: true, lines: ["y"]))
        #expect(yes.output == "Deleted the group “Work Tools” and its 1 rule.\n")
        #expect(sample.library.group(SampleTraffic.workGroupID) == nil)
        #expect(!sample.rules.contains { $0.groupID == SampleTraffic.workGroupID })

        let dry = await ToolHarness.run("groups delete 'Example Team Rules' --dry-run", sample: sample)
        #expect(dry.output.hasPrefix("Would delete the group “Example Team Rules” and its 2 rules."))
        let json = try await ToolHarness.run("groups delete 'Example Team Rules' --yes --json", sample: sample)
            .decoded(ToolCommands.GroupsDelete.Deleted.self)
        #expect(json.deleted.id == SampleTraffic.teamGroupID)
        #expect(sample.library.group(SampleTraffic.teamGroupID) == nil)
    }

    @Test("Settings ▸ Security's lock asks an administrator before groups change, not before they're downloaded")
    func locked() async throws {
        let sample = SampleChannel()
        sample.change { $0.security.locksRules = true }
        _ = await ToolHarness.run("groups disable 'Work Tools'", sample: sample)
        #expect(sample.administratorAsked == 1)
        #expect(sample.library.group(SampleTraffic.workGroupID)?.isEnabled == false)

        let refused = SampleChannel(administratorSaysYes: false)
        refused.change { $0.security.locksRules = true }
        #expect(await ToolHarness.run("groups add Travel", sample: refused).status == 2)
        #expect(!refused.library.groups.contains { $0.name == "Travel" })
        #expect(await ToolHarness.run("groups delete 'Work Tools' --yes", sample: refused).status == 2)
        #expect(refused.library.group(SampleTraffic.workGroupID) != nil)
        // Downloading again changes no rule of one's own: no administrator is asked.
        let update = await ToolHarness.run("groups update", sample: refused)
        #expect(update.status == 0)
        #expect(refused.administratorAsked == 2)
    }
}

// MARK: - Blocklists

@Suite("guarddog blocklists")
struct ToolLibraryBlocklistTests {
    @Test("blocklists lists them as the Blocklists page does, with the entries on and off and what each denied")
    func list() async throws {
        let sample = SampleChannel()
        let run = await ToolHarness.run("blocklists", sample: sample)
        #expect(run.status == 0)
        let ads = try #require(row(run.output, "Example Ad Servers"))
        #expect(ads.hasPrefix("on"))
        #expect(ads.contains("Domain list"))
        #expect(ads.contains("1 hour ago"))
        #expect(ads.contains("    5       6               6  "), "entries, denied, and denied by this list only")
        #expect(row(run.output, "Example Threat Addresses")?.contains("Addresses and networks") == true)
        #expect(run.output.hasSuffix("8 entries from the lists that are on. They’ve denied 6 connections in all, the last just now. 1 entry "
                                     + "is turned off: “guarddog blocklists entries --off” lists it.\n"))

        let json = try await ToolHarness.run("blocklists list --json", sample: sample).decoded(LibraryBlocklistList.self)
        #expect(json.blocklists.map(\.name) == ["Example Ad Servers", "Example Threat Addresses"])
        #expect(json.blocklists.map(\.format) == ["domains", "addresses"])
        #expect(json.blocklists.map(\.entryCount) == [5, 3])
        #expect(json.blocklists[0].subscription?.url == SampleTraffic.adListURL)
        #expect(json.blocklists[1].subscription?.every == "hourly")
        #expect(json.entriesOn == 8)
        #expect(json.entriesTurnedOff == 1)
        #expect(json.denied == 6 && json.lastDenied != nil)
        #expect(json.blocklists.map(\.denied) == [6, 0] && json.blocklists.map(\.deniedAlone) == [6, 0])
        #expect(json.blocklists[0].lastDenied != nil && json.blocklists[1].lastDenied == nil)

        // A filter that doesn't count them: no columns, and nothing said.
        let older = await ToolHarness.run("blocklists list", channel: ScriptedChannel { request in
            switch request {
            case .library: .library(RuleLibrary(blocklists: [Blocklist(name: "Mine", subscription: nil, entryCount: 2)]))
            default: .failure("Unknown request.")
            }
        })
        #expect(older.status == 0)
        #expect(!older.output.contains("Denied") && !older.output.contains("denied"))
    }

    @Test("blocklists show gives a list's address, form, entries and updates, and where a catalog list comes from")
    func show() async throws {
        let sample = SampleChannel()
        let run = await ToolHarness.run("blocklists show 'Example Ad Servers'", sample: sample)
        #expect(run.output.contains("Address    https://lists.example.net/ad-servers.txt"))
        #expect(run.output.contains("Format     Domain list"))
        #expect(run.output.contains("Entries    5"))
        #expect(run.output.contains("Updates    Every day"))
        #expect(run.output.contains("(1 hour ago)"))
        #expect(run.output.contains("Denied     6 connections, 6 no other list named; the last just now"))
        let json = try await ToolHarness.run("blocklists show 5a3b1e00-0302-4000-8000-000000000302 --json", sample: sample)
            .decoded(LibraryBlocklistItem.self)
        #expect(json.name == "Example Threat Addresses")
        #expect(json.catalogID == nil)
        #expect(json.denied == 0 && json.deniedAlone == 0 && json.lastDenied == nil)

        _ = await ToolHarness.run("blocklists add spamhaus-drop", sample: sample)
        let drop = await ToolHarness.run("blocklists show 'Spamhaus DROP'", sample: sample)
        #expect(drop.output.contains("From       GuardDog’s catalog (Threat Addresses): by The Spamhaus Project"))
        #expect(drop.output.contains("Couldn’t update just now: A server with that name couldn’t be found."))
        #expect(await ToolHarness.run("blocklists show Nope", sample: sample).status == 1)
    }

    @Test("blocklists catalog lists the lists that come with GuardDog, by category, as the Add Lists sheet does")
    func catalog() async throws {
        let sample = SampleChannel()
        let run = await ToolHarness.run("blocklists catalog", sample: sample)
        #expect(run.status == 0)
        for category in ["Ads & Tracking", "Malware & Phishing", "Scams", "Threat Addresses"] { #expect(run.output.contains(category + "\n")) }
        #expect(run.output.contains("  Spamhaus DROP  spamhaus-drop\n"))
        #expect(run.output.contains("By The Spamhaus Project · about 1,800 entries · Addresses and networks"))

        let threat = await ToolHarness.run("blocklists catalog --category threat", sample: sample)
        #expect(threat.output.hasPrefix("Threat Addresses\n"))
        #expect(!threat.output.contains("Ads & Tracking"))
        let json = try await ToolHarness.run("blocklists catalog --category 'Malware & Phishing' --json", sample: sample)
            .decoded(LibraryCatalogList.self)
        #expect(json.categories == ["Malware & Phishing"])
        #expect(json.lists.map(\.id) == ["hagezi-tif", "phishing-army"])
        #expect(json.lists.allSatisfy { !$0.isAdded && $0.url.scheme == "https" })

        _ = await ToolHarness.run("blocklists add phishing-army", sample: sample)
        let added = try await ToolHarness.run("blocklists catalog --json", sample: sample).decoded(LibraryCatalogList.self)
        let phishing = try #require(added.lists.first { $0.id == "phishing-army" })
        #expect(phishing.isAdded)
        #expect(phishing.blocklistID == sample.library.blocklists.first { $0.catalogID == "phishing-army" }?.id)
        #expect(await ToolHarness.run("blocklists catalog", sample: sample).output.contains("  Phishing Army  phishing-army  added\n"))

        let wrong = await ToolHarness.run("blocklists catalog --category nope", sample: sample)
        #expect(wrong.status == 2)
        #expect(wrong.error.contains("There’s no category “nope”: the catalog’s are “Ads & Tracking”, “Malware & Phishing”, “Scams” and "
                                     + "“Threat Addresses”."))
    }

    @Test("without GuardDog.app's catalog, blocklists catalog says where it is, and lists are still added by address")
    func catalogMissing() async throws {
        let sample = SampleChannel()
        let console = MemoryConsole()
        let environment = ToolEnvironment(console: console, connect: { sample }, now: { sample.now }, timeZone: ToolHarness.utc, resources: nil)
        #expect(await GuardDogTool.run(["blocklists", "catalog"], environment: environment) == 1)
        #expect(console.error.contains("GuardDog’s blocklist catalog comes inside GuardDog.app"))
        #expect(await GuardDogTool.run(["blocklists", "add", "phishing-army"], environment: environment) == 1)
        #expect(await GuardDogTool.run(["blocklists", "add", "https://example.com/hosts.txt"], environment: environment) == 0)
        #expect(sample.library.blocklists.contains { $0.subscription?.url.absoluteString == "https://example.com/hosts.txt" })
    }

    @Test("blocklists add adds catalog lists by name or ID, and others by address")
    func add() async throws {
        let sample = SampleChannel()
        let run = await ToolHarness.run("blocklists add 'OISD Small' phishing-army --every weekly", sample: sample)
        #expect(run.status == 0)
        #expect(run.output == "Added 2 blocklists: “OISD Small” and “Phishing Army”. GuardDog’s network filter downloads them now: "
                + "“guarddog blocklists” shows how it went.\n")
        let oisd = try #require(sample.library.blocklists.first { $0.catalogID == "oisd-small" })
        #expect(oisd.name == "OISD Small")
        #expect(oisd.subscription?.interval == .weekly)
        #expect(oisd.format == .domains)
        // A name in pieces is one name; a list added already is left as it is.
        let again = try await ToolHarness.run("blocklists add OISD Small --json", sample: sample).decoded(LibraryBlocklistAdded.self)
        #expect(again.added.isEmpty)
        #expect(again.alreadyAdded.map(\.id) == [oisd.id])
        #expect(await ToolHarness.run("blocklists add 'Example Ad Servers'", sample: sample).output == "“Example Ad Servers” is added already.\n")
        #expect(await ToolHarness.run("blocklists add https://lists.example.net/ad-servers.txt", sample: sample).output
                == "“Example Ad Servers” is added already.\n")

        let own = await ToolHarness.run("blocklists add https://example.com/hosts.txt --name Mine --format hosts --every hourly", sample: sample)
        #expect(own.output.hasPrefix("Added “Mine”."))
        let mine = try #require(sample.library.blocklists.first { $0.name == "Mine" })
        #expect(mine.format == .hosts)
        #expect(mine.catalogID == nil)
        #expect(mine.subscription?.interval == .hourly)
        let unnamed = try await ToolHarness.run("blocklists add https://example.com/lists/ads.txt --json", sample: sample)
            .decoded(LibraryBlocklistAdded.self)
        #expect(unnamed.added.map(\.name) == ["ads"])
        #expect(unnamed.added.first?.format == "automatic")
    }

    @Test("blocklists add says which catalog list was meant, and refuses what can't be added")
    func addErrors() async throws {
        let sample = SampleChannel()
        let ambiguous = await ToolHarness.run("blocklists add oisd", sample: sample)
        #expect(ambiguous.status == 1)
        #expect(ambiguous.error.contains("“oisd” could be “OISD Small” or “OISD Big”: say which."))
        let unknown = await ToolHarness.run("blocklists add nope", sample: sample)
        #expect(unknown.status == 1)
        #expect(unknown.error.contains("There’s no list “nope” in GuardDog’s catalog"))
        #expect(await ToolHarness.run("blocklists add http://example.com/hosts.txt", sample: sample).status == 2)
        #expect(await ToolHarness.run("blocklists add oisd-small phishing-army --name Two", sample: sample).status == 2)
        let taken = await ToolHarness.run("blocklists add https://example.com/x.txt --name 'Example Ad Servers'", sample: sample)
        #expect(taken.status == 1)
        #expect(taken.error.contains("There’s a blocklist named “Example Ad Servers” already"))

        let before = sample.library
        let dry = await ToolHarness.run("blocklists add 'OISD Small' https://example.com/hosts.txt --dry-run", sample: sample)
        #expect(dry.output == "Would add “OISD Small” and “hosts”. Nothing changed: this was a dry run.\n")
        #expect(sample.library == before)
        #expect(changes(sample).isEmpty)
    }

    @Test("blocklists enable and disable turn lists on and off, as the old command did")
    func enableDisable() async throws {
        let sample = SampleChannel()
        #expect(await ToolHarness.run("blocklists disable Example Ad Servers", sample: sample).output == "Example Ad Servers is off now.\n")
        #expect(sample.library.blocklist(SampleTraffic.adListID)?.isEnabled == false)
        #expect(await ToolHarness.run("blocklists off 'Example Ad Servers'", sample: sample).output == "Example Ad Servers is already off.\n")
        let json = try await ToolHarness.run("blocklists enable 'Example Ad Servers' 'Example Threat Addresses' --json", sample: sample)
            .decoded(LibraryBlocklistToggle.self)
        #expect(json.changed == [SampleTraffic.adListID])
        #expect(sample.library.blocklist(SampleTraffic.adListID)?.isEnabled == true)
        _ = await ToolHarness.run("blocklists off 'Example Threat Addresses'", sample: sample)
        _ = await ToolHarness.run("blocklists on 'Example Threat Addresses'", sample: sample)
        #expect(sample.library.blocklist(SampleTraffic.threatListID)?.isEnabled == true)
        let dry = await ToolHarness.run("blocklists disable 'Example Threat Addresses' --dry-run", sample: sample)
        #expect(dry.output == "Would turn “Example Threat Addresses” off. Nothing changed: this was a dry run.\n")
        #expect(sample.library.blocklist(SampleTraffic.threatListID)?.isEnabled == true)
    }

    @Test("blocklists update downloads every list and subscribed group, or those named, and says how each went")
    func update() async throws {
        let sample = SampleChannel()
        let run = await ToolHarness.run("blocklists update", sample: sample)
        #expect(run.status == 0)
        #expect(run.output == "Updated Example Ad Servers: 5 entries.\nUpdated Example Threat Addresses: 3 entries.\n"
                + "Updated Example Team Rules: 2 rules and 2 entries.\n")
        #expect(run.error == "Downloading 3 lists…\n")
        #expect(sample.requests.contains { if case let .updateSubscriptions(ids) = $0 { ids.isEmpty } else { false } })

        let one = try await ToolHarness.run("blocklists update 'Example Ad Servers' --json", sample: sample).decoded(LibraryUpdateReport.self)
        #expect(one.results.map(\.name) == ["Example Ad Servers"])
        #expect(one.results.first?.result == "updated")
        #expect(one.results.first?.entries == 5)
        #expect(sample.requests.contains { if case let .updateSubscriptions(ids) = $0 { ids == [SampleTraffic.adListID] } else { false } })
        // A subscribed group by name, its name in pieces, as before.
        #expect(await ToolHarness.run("blocklists update Example Team Rules", sample: sample).output
                == "Updated Example Team Rules: 2 rules and 2 entries.\n")

        let dry = await ToolHarness.run("blocklists update --dry-run", sample: sample)
        #expect(dry.output == "Would download “Example Ad Servers”, “Example Threat Addresses” and “Example Team Rules” now. "
                + "Nothing changed: this was a dry run.\n")
    }

    @Test("blocklists update fails when a list can't be downloaded, or is off")
    func updateFails() async throws {
        let sample = SampleChannel()
        _ = await ToolHarness.run("blocklists add https://example.com/hosts.txt", sample: sample)
        let run = await ToolHarness.run("blocklists update", sample: sample)
        #expect(run.status == 1)
        #expect(run.output.contains("hosts couldn’t be updated: A server with that name couldn’t be found.\n"))
        #expect(run.output.contains("Updated Example Ad Servers: 5 entries.\n"))
        #expect(run.error.hasSuffix("Not every list was updated.\n"))
        let json = try await ToolHarness.run("blocklists update hosts --json", sample: sample).decoded(LibraryUpdateReport.self)
        #expect(json.results.first?.result == "failed")
        #expect(json.results.first?.error == "A server with that name couldn’t be found.")

        _ = await ToolHarness.run("blocklists disable 'Example Ad Servers'", sample: sample)
        let off = await ToolHarness.run("blocklists update 'Example Ad Servers'", sample: sample)
        #expect(off.status == 1)
        #expect(off.error == "Example Ad Servers is off, so it isn’t downloaded.\nNothing was downloaded: it’s off.\n")
        #expect(await ToolHarness.run("blocklists update Nope", sample: sample).status == 1)
    }

    @Test("blocklists edit and rename change a list as the Edit Blocklist sheet does")
    func edit() async throws {
        let sample = SampleChannel()
        let weekly = await ToolHarness.run("blocklists edit 'Example Ad Servers' --every weekly", sample: sample)
        #expect(weekly.output == "Changed “Example Ad Servers”: it’s updated every week.\n")
        #expect(sample.library.blocklist(SampleTraffic.adListID)?.subscription?.interval == .weekly)
        let moved = await ToolHarness.run("blocklists edit 'Example Ad Servers' --url https://lists.example.net/other.txt", sample: sample)
        #expect(moved.output == "Changed “Example Ad Servers”: it comes from https://lists.example.net/other.txt now. "
                + "GuardDog’s network filter downloads it again now.\n")
        #expect(sample.library.blocklist(SampleTraffic.adListID)?.subscription?.lastError != nil)
        #expect(await ToolHarness.run("blocklists edit 'Example Ad Servers'", sample: sample).status == 2)
        #expect(await ToolHarness.run("blocklists edit 'Example Ad Servers' --every weekly", sample: sample).output
                == "Nothing to change: “Example Ad Servers” is already so.\n")

        _ = await ToolHarness.run("blocklists add stevenblack-unified", sample: sample)
        let catalog = await ToolHarness.run("blocklists edit 'StevenBlack Unified Hosts' --format domains", sample: sample)
        #expect(catalog.status == 2)
        #expect(catalog.error.contains("comes from GuardDog’s catalog, so it keeps its address and form."))

        let renamed = await ToolHarness.run("blocklists rename 'Example Ad Servers' Ads", sample: sample)
        #expect(renamed.output == "Changed “Example Ad Servers”: it’s named “Ads” now.\n")
        #expect(sample.library.blocklist(SampleTraffic.adListID)?.name == "Ads")
        #expect(await ToolHarness.run("blocklists rename Ads 'Example Threat Addresses'", sample: sample).status == 1)
        let dry = try await ToolHarness.run("blocklists edit Ads --format hosts --dry-run --json", sample: sample)
            .decoded(DryRun<LibraryBlocklistChange>.self)
        #expect(dry.wouldChange.blocklist.format == "hosts")
        #expect(sample.library.blocklist(SampleTraffic.adListID)?.format == .domains)
    }

    @Test("blocklists remove asks first, as the Remove… sheet does")
    func remove() async throws {
        let sample = SampleChannel()
        let piped = await ToolHarness.run("blocklists remove 'Example Ad Servers'", sample: sample)
        #expect(piped.status == 2)
        #expect(piped.error.contains("Remove “Example Ad Servers”? GuardDog stops using the list and stops updating it."))
        let dry = await ToolHarness.run("blocklists remove 'Example Ad Servers' --dry-run", sample: sample)
        #expect(dry.output == "Would remove “Example Ad Servers”. Nothing changed: this was a dry run.\n")
        #expect(sample.library.blocklists.count == 2)
        let yes = await ToolHarness.run("blocklists remove 'Example Ad Servers'", sample: sample, console: MemoryConsole(terminal: true, lines: ["y"]))
        #expect(yes.output == "Removed “Example Ad Servers”. You can add it again later.\n")
        #expect(sample.library.blocklist(SampleTraffic.adListID) == nil)
        let json = try await ToolHarness.run("blocklists delete 'Example Threat Addresses' --yes --json", sample: sample)
            .decoded(ToolCommands.BlocklistsRemove.Removed.self)
        #expect(json.removed.id == SampleTraffic.threatListID)
        #expect(sample.library.blocklists.isEmpty)
        #expect(await ToolHarness.run("blocklists", sample: sample).output.hasPrefix("There are no blocklists."))
    }

    @Test("blocklists entries lists entries of every list that's on, or one list's, searched, as a list's page does")
    func entries() async throws {
        let sample = SampleChannel()
        let run = await ToolHarness.run("blocklists entries", sample: sample)
        #expect(run.status == 0)
        let ads = try #require(row(run.output, "ads.example.net"))
        #expect(ads.contains("The domain"))
        #expect(ads.contains("Example Ad Servers"))
        #expect(row(run.output, "metrics.example.org")?.hasPrefix("off") == true)
        #expect(row(run.output, "telemetry.example.org")?.contains("This name") == true)
        #expect(row(run.output, "192.0.2.240/28")?.contains("Addresses") == true)
        #expect(run.output.hasSuffix("10 entries.\n"))

        let json = try await ToolHarness.run("blocklists entries --json", sample: sample).decoded(LibraryEntryPage.self)
        #expect(json.total == 10)
        let metrics = try #require(json.entries.first { $0.entry == "metrics.example.org" })
        #expect(!metrics.isEnabled)
        #expect(metrics.kind == "domain")
        #expect(metrics.lists.map(\.id) == [SampleTraffic.adListID])
        #expect(json.entries.first { $0.entry == "crash-reports.example.com" }?.lists.map(\.name) == ["Example Team Rules"])

        let off = await ToolHarness.run("blocklists entries --off", sample: sample)
        #expect(off.output.contains("metrics.example.org"))
        #expect(off.output.hasSuffix("1 entry.\n"))
        let threats = try await ToolHarness.run("blocklists entries 'Example Threat Addresses' --json", sample: sample).decoded(LibraryEntryPage.self)
        #expect(threats.entries.map(\.entry).sorted() == ["192.0.2.240/28", "2001:db8:bad::/48", "203.0.113.200/29"])
        let searched = await ToolHarness.run("blocklists entries --search example.org --limit 2", sample: sample)
        #expect(searched.output.hasSuffix("2 of 3 entries: --limit lists more.\n"))
        #expect(await ToolHarness.run("blocklists entries --search nothing-like-it", sample: sample).output == "No entries match.\n")
        #expect(await ToolHarness.run("blocklists entries --limit 0", sample: sample).status == 2)
        #expect(await ToolHarness.run("blocklists entries Nope", sample: sample).status == 1)
    }

    @Test("blocklists entries says when a list isn't downloaded yet, and reads the entries of a list that's off")
    func entriesOfOneList() async throws {
        let sample = SampleChannel()
        _ = await ToolHarness.run("blocklists add 'OISD Small'", sample: sample)
        #expect(await ToolHarness.run("blocklists entries 'OISD Small'", sample: sample).output
                == "“OISD Small” isn’t downloaded yet: A server with that name couldn’t be found.\n")
        _ = await ToolHarness.run("blocklists disable 'Example Ad Servers'", sample: sample)
        let off = try await ToolHarness.run("blocklists entries 'Example Ad Servers' --json", sample: sample).decoded(LibraryEntryPage.self)
        #expect(off.total == 5)
        #expect(off.entries.allSatisfy { $0.lists.map(\.isEnabled) == [false] })
        let all = try await ToolHarness.run("blocklists entries --json", sample: sample).decoded(LibraryEntryPage.self)
        #expect(!all.entries.contains { $0.entry == "ads.example.net" })
        // The entry turned off is in a list that's off now.
        #expect(await ToolHarness.run("blocklists entries --off", sample: sample).output
                == "No entry of a list that’s on is turned off. The entry turned off is in lists that are off, or in no list now.\n")
    }

    @Test("blocklists entries disable and enable turn entries off and on again, in every list that has them")
    func turnEntries() async throws {
        let sample = SampleChannel()
        let off = await ToolHarness.run("blocklists entries disable ADS.example.net. ads.example.net", sample: sample)
        #expect(off.status == 0)
        #expect(off.output == "Turned ads.example.net off, in every list that has it.\n")
        #expect(sample.library.disabledEntries == ["metrics.example.org", "ads.example.net"])
        #expect(sample.requests.contains { if case let .setEntriesEnabled(entries, on) = $0 { entries == ["ads.example.net"] && !on } else { false } })
        #expect(await ToolHarness.run("blocklists entries off metrics.example.org", sample: sample).output == "metrics.example.org is already off.\n")

        let on = try await ToolHarness.run("blocklists entries enable metrics.example.org ads.example.net --json", sample: sample)
            .decoded(LibraryEntryChange.self)
        #expect(on.enabled)
        #expect(on.changed == ["metrics.example.org", "ads.example.net"])
        #expect(sample.library.disabledEntries.isEmpty)
        _ = await ToolHarness.run("blocklists entries off 192.0.2.240/28", sample: sample)
        #expect(sample.library.disabledEntries == ["192.0.2.240/28"])
        _ = await ToolHarness.run("blocklists entries on 192.0.2.240/28", sample: sample)
        #expect(sample.library.disabledEntries.isEmpty)

        let dry = await ToolHarness.run("blocklists entries disable pixel.example.org --dry-run", sample: sample)
        #expect(dry.output == "Would turn pixel.example.org off, in every list that has it. Nothing changed: this was a dry run.\n")
        #expect(sample.library.disabledEntries.isEmpty)
    }

    @Test("an entry no list has can't be turned off; the one that covers it is named instead")
    func turnEntriesErrors() async throws {
        let sample = SampleChannel()
        let covered = await ToolHarness.run("blocklists entries disable www.ads.example.net", sample: sample)
        #expect(covered.status == 1)
        #expect(covered.error.contains("No blocklist has the entry www.ads.example.net, but ads.example.net covers it: turn that one off "
                                       + "instead, with “guarddog blocklists entries disable ads.example.net”. Nothing changed."))
        let none = await ToolHarness.run("blocklists entries enable nothing.example.com", sample: sample)
        #expect(none.status == 1)
        #expect(none.error.contains("No blocklist has the entry nothing.example.com, so there’s nothing to turn on"))
        // Nothing is changed when any entry is wrong.
        #expect(await ToolHarness.run("blocklists entries disable pixel.example.org nothing.example.com", sample: sample).status == 1)
        #expect(sample.library.disabledEntries == ["metrics.example.org"])
    }

    @Test("blocklists check says which lists block a host or an address, as the filter would choose")
    func check() async throws {
        let sample = SampleChannel()
        let run = await ToolHarness.run("blocklists check ads.example.net www.tracker.example.net 192.0.2.241 2001:db8:bad::1 "
                                        + "crash-reports.example.com metrics.example.org example.com", sample: sample)
        #expect(run.status == 0)
        #expect(run.output == """
            ads.example.net is blocked by “Example Ad Servers”, which lists it.
            www.tracker.example.net is blocked by “Example Ad Servers”, which lists the domain tracker.example.net.
            192.0.2.241 is blocked by “Example Threat Addresses”, which lists 192.0.2.240/28.
            2001:db8:bad::1 is blocked by “Example Threat Addresses”, which lists 2001:db8:bad::/48.
            crash-reports.example.com is blocked by “Example Team Rules”, which lists it.
            metrics.example.org isn’t blocked: “Example Ad Servers” lists it, but that entry is turned off (“guarddog blocklists entries enable \
            metrics.example.org” turns it on again).
            No blocklist lists example.com.

            """)

        let json = try await ToolHarness.run("blocklists check 192.0.2.241 metrics.example.org --json", sample: sample).decoded(LibraryCheckReport.self)
        #expect(json.checks[0].blocked)
        #expect(json.checks[0].entry == "192.0.2.240/28")
        #expect(json.checks[0].kind == "address")
        #expect(json.checks[0].lists.map(\.id) == [SampleTraffic.threatListID])
        #expect(!json.checks[1].blocked)
        #expect(json.checks[1].entry == nil)
        #expect(json.checks[1].listedBy.map(\.entry) == ["metrics.example.org"])
        #expect(json.checks[1].listedBy.first?.isEnabled == false)

        _ = await ToolHarness.run("blocklists disable 'Example Ad Servers'", sample: sample)
        #expect(await ToolHarness.run("blocklists check ads.example.net", sample: sample).output
                == "ads.example.net isn’t blocked: only “Example Ad Servers” lists it, and it’s off.\n")
        let wrong = await ToolHarness.run("blocklists check nothing", sample: sample)
        #expect(wrong.status == 2)
        #expect(wrong.error.contains("“nothing” isn’t a host name or an address"))
    }

    @Test("Settings ▸ Security's lock asks an administrator before lists or entries change, not before they're downloaded")
    func locked() async throws {
        let sample = SampleChannel()
        sample.change { $0.security.locksRules = true }
        _ = await ToolHarness.run("blocklists entries disable ads.example.net", sample: sample)
        #expect(sample.administratorAsked == 1)
        #expect(sample.library.disabledEntries.contains("ads.example.net"))

        let refused = SampleChannel(administratorSaysYes: false)
        refused.change { $0.security.locksRules = true }
        let run = await ToolHarness.run("blocklists add phishing-army", sample: refused)
        #expect(run.status == 2)
        #expect(run.error.contains("No administrator’s authorization was given, so nothing changed."))
        #expect(refused.library.blocklists.count == 2)
        #expect(await ToolHarness.run("blocklists disable 'Example Ad Servers'", sample: refused).status == 2)
        #expect(refused.library.blocklist(SampleTraffic.adListID)?.isEnabled == true)
        #expect(await ToolHarness.run("blocklists remove 'Example Ad Servers' --yes", sample: refused).status == 2)
        #expect(await ToolHarness.run("blocklists entries enable metrics.example.org", sample: refused).status == 2)
        #expect(refused.library.disabledEntries == ["metrics.example.org"])
        #expect(await ToolHarness.run("blocklists update", sample: refused).status == 0)
        #expect(refused.administratorAsked == 4)
    }
}

// MARK: - What the sample can't show

@Suite("guarddog profiles, networks, groups and blocklists, scripted")
struct ToolLibraryScriptedTests {
    @Test("with nothing set up, each listing says how to begin")
    func empty() async throws {
        let channel = emptyFilter()
        #expect(await ToolHarness.run("profiles", channel: channel).output == "There are no profiles. Make one with “guarddog profiles add <name>”.\n")
        let networks = await ToolHarness.run("networks", channel: channel)
        #expect(networks.output.contains("Now on: a network GuardDog can’t tell apart (no router, or a VPN)"))
        #expect(networks.output.contains("GuardDog doesn’t know any networks yet"))
        #expect(await ToolHarness.run("groups", channel: channel).output.hasPrefix("There are no rule groups."))
        #expect(await ToolHarness.run("blocklists", channel: channel).output.hasPrefix("There are no blocklists."))
        #expect(await ToolHarness.run("blocklists update", channel: channel).output == "There are no blocklists or subscribed rule groups to update.\n")
        #expect(await ToolHarness.run("groups update", channel: channel).output.hasPrefix("There are no subscribed rule groups to update."))
        #expect(await ToolHarness.run("blocklists entries", channel: channel).output == "No blocklist is on.\n")
        #expect(await ToolHarness.run("blocklists check ads.example.net", channel: channel).output
                == "ads.example.net isn’t blocked: there are no blocklists. Add one with “guarddog blocklists add”.\n")
        #expect(channel.requests.allSatisfy { if case .updateSubscriptions = $0 { false } else { true } })
    }

    @Test("blocklists update stops waiting at Ctrl-C, and says which lists are still downloading")
    func stillDownloading() async throws {
        // Lists the filter never gets round to.
        let library = SampleTraffic.library(now: ToolHarness.now)
        let channel = ScriptedChannel { request in
            switch request {
            case .library: .library(library)
            case .rules: .rules([])
            case .updateSubscriptions: .ok
            default: .failure("Not in this test.")
            }
        }
        let run = await ToolHarness.run("blocklists update 'Example Ad Servers'", channel: channel, interrupts: pressedAtOnce)
        #expect(run.status == 1)
        #expect(run.output == "Example Ad Servers is still downloading: “guarddog blocklists” shows how it went.\n")
        #expect(run.error.hasSuffix("Not every list was updated.\n"))
        let json = try await ToolHarness.run("groups update --json", channel: channel, interrupts: pressedAtOnce).decoded(LibraryUpdateReport.self)
        #expect(json.results.map(\.result) == ["downloading"])
    }

    @Test("a list deleted while it downloads is said to be")
    func deletedWhileDownloading() async throws {
        let library = SampleTraffic.library(now: ToolHarness.now)
        let asked = Shared(false)
        let channel = ScriptedChannel { request in
            switch request {
            case .library:
                var now = library
                if asked.value { now.blocklists.removeAll { $0.id == SampleTraffic.adListID } }
                return .library(now)
            case .rules: return .rules([])
            case .updateSubscriptions:
                asked.value = true
                return .ok
            default: return .failure("Not in this test.")
            }
        }
        let run = await ToolHarness.run("blocklists update 'Example Ad Servers'", channel: channel, interrupts: pressedAtOnce)
        #expect(run.status == 1)
        #expect(run.output == "Example Ad Servers was deleted while it downloaded.\n")
    }

    @Test("the filter's own refusals come through as failures")
    func refused() async throws {
        let library = SampleTraffic.library(now: ToolHarness.now)
        let channel = ScriptedChannel { request in
            switch request {
            case .library: .library(library)
            case .rules: .rules([])
            case .settings: .settings(FilterSettings())
            case .saveBlocklist: .failure("GuardDog takes 64 blocklists and subscribed rule groups at most.")
            case .blocklistEntries: .blocklistEntries(BlocklistEntryPage(entries: [], total: 0))
            default: .failure("Not in this test.")
            }
        }
        let run = await ToolHarness.run("blocklists add https://example.com/hosts.txt", channel: channel)
        #expect(run.status == 1)
        #expect(run.error.contains("GuardDog takes 64 blocklists and subscribed rule groups at most."))
        // An entry the filter doesn't list can't be turned off.
        #expect(await ToolHarness.run("blocklists entries disable ads.example.net", channel: channel).status == 1)
    }

    @Test("entries are read a page at a time, up to the limit asked for")
    func pages() async throws {
        let source = SampleTraffic.adListID
        let all = (0..<12_000).map { BlocklistEntry(text: "host\($0).example.net", kind: .domain, sources: [source]) }
        let library = SampleTraffic.library(now: ToolHarness.now)
        let channel = ScriptedChannel { request in
            switch request {
            case .library: return .library(library)
            case let .blocklistEntries(query):
                let page = all.dropFirst(query.offset).prefix(min(query.limit, 5_000))
                return .blocklistEntries(BlocklistEntryPage(entries: Array(page), total: all.count))
            default: return .failure("Not in this test.")
            }
        }
        let json = try await ToolHarness.run("blocklists entries --limit 11000 --json", channel: channel).decoded(LibraryEntryPage.self)
        #expect(json.total == 12_000)
        #expect(json.entries.count == 11_000)
        #expect(json.entries.last?.entry == "host10999.example.net")
        let queries = channel.requests.compactMap { if case let .blocklistEntries(query) = $0 { query } else { nil } }
        #expect(queries.map(\.offset) == [0, 5_000, 10_000])
        #expect(queries.map(\.limit) == [5_000, 5_000, 1_000])
        let text = await ToolHarness.run("blocklists entries", channel: channel)
        #expect(text.output.hasSuffix("100 of 12,000 entries: --limit lists more, --search finds some.\n"))
    }
}
