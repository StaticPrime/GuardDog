import Foundation
import Testing
@testable import GuardDogKit

/// What `guarddog syslog`, `traffic --follow`, `capture` and `rules update-app-groups` share.
struct CommandLineTrafficTests {
    typealias F = RuleFixtures
    static let utc = TimeZone(identifier: "UTC")!

    // MARK: syslog

    @Test("syslog asks macOS's log for GuardDog's subsystems only: catches a predicate that shows every process's messages")
    func systemLog() {
        #expect(CommandLineTool.systemLogPredicate == "subsystem BEGINSWITH \"com.pugglesoft.GuardDog\"")
        #expect(CommandLineTool.systemLogSpan == "10m")
        for span in ["30s", "10m", "1h", "7d"] { #expect(CommandLineTool.isLogSpan(span), "\(span)") }
        for span in ["", "0m", "5x", "1.5h", "m", "٣m"] { #expect(!CommandLineTool.isLogSpan(span), "\(span)") }
    }

    // MARK: traffic --follow

    @Test("CSV fields are quoted when they need it; no port for ICMP: catches a comma in a name breaking the columns")
    func followQuoting() {
        let odd = ProcessIdentity(signingID: "com.example.odd", teamID: "ABCDE12345", signer: .developerID, path: "/Applications/Odd, Inc.app/Contents/MacOS/Odd",
                                  cdhash: nil, bundleID: "com.example.odd")
        var facts = F.flow(app: odd, host: nil, transport: .icmp)
        facts.remote = NetworkEndpoint(address: "192.0.2.1", port: 0)
        let line = CommandLineTool.followLine(facts, verdict: .watching, closed: F.t0, sent: 0, received: 64, timeZone: Self.utc)
        #expect(line.contains(",192.0.2.1,,ICMP,"))
        #expect(line.split(separator: ",", omittingEmptySubsequences: false).count >= 11)
        #expect(CommandLineTool.followColumns.joined(separator: ",") == "started,closed,app,host,address,port,protocol,direction,verdict,sent,received")
    }

    // MARK: capture

    @Test("the program named, among those seen: by any of its names, and never a guess between two: catches the wrong app captured")
    func capturePrograms() throws {
        let seen = [F.safari, F.mail, F.curl, F.terminal]
        #expect(try CommandLineTool.captureProgram(named: "SAFARI", among: seen) == F.safari)
        #expect(try CommandLineTool.captureProgram(named: "Terminal.app", among: seen) == F.terminal)
        #expect(try CommandLineTool.captureProgram(named: "Music", among: seen) == nil)
        let otherCurl = ProcessIdentity(signingID: "curl", teamID: nil, signer: .adHoc, path: "/opt/homebrew/bin/curl", cdhash: "beef")
        let twice = CommandLineOrganizingTests.error { try CommandLineTool.captureProgram(named: "curl", among: seen + [otherCurl]) as Any }
        #expect(twice?.message == "More than one program is named “curl”: /opt/homebrew/bin/curl and /usr/bin/curl. Give the path of the one to capture.")
    }

    @Test("what capture says as it starts and ends: catches a capture that ends without saying where its file is")
    func captureTexts() {
        let safari = CaptureTarget(F.safari)
        #expect(CommandLineTool.captureStartText(safari, file: "safari.pcap", duration: nil, includesOthers: false)
            == "Capturing the traffic of Safari’s new connections into safari.pcap, until Ctrl-C.")
        #expect(CommandLineTool.captureStartText(CaptureTarget(F.softwareUpdate), file: "-", duration: 600, includesOthers: true)
            == "Capturing the traffic of softwareupdated’s new connections (whoever runs it) to the output, for 10 minutes, or until Ctrl-C.")
        #expect(CommandLineTool.captureEndText(safari, connections: 12, bytes: 1_200_000, file: "safari.pcap")
            == "Captured 12 connections, 1.2 MB of Safari’s traffic into safari.pcap.")
        #expect(CommandLineTool.captureEndText(safari, connections: 1, bytes: 312, file: "-") == "Captured 1 connection, 312 bytes of Safari’s traffic.")
        #expect(CommandLineTool.captureEndText(safari, connections: 0, bytes: 0, file: "safari.pcap")
            == "Safari made no new connections the rules let through, so safari.pcap has none.")
        #expect(CommandLineTool.possessive("Messages") == "Messages’")
    }

    // MARK: rules update-app-groups

    static let pages = ProcessIdentity(signingID: "com.apple.iWork.Pages", teamID: "74J34U3R6X", signer: .appStore,
                                       path: "/Applications/Pages.app/Contents/MacOS/Pages", cdhash: "a1", bundleID: "com.apple.iWork.Pages")
    static let editor = ProcessIdentity(signingID: "com.example.editor", teamID: "ABCDE12345", signer: .developerID,
                                        path: "/Applications/Editor.app/Contents/MacOS/Editor", cdhash: "b2", bundleID: "com.example.editor")
    static let viewer = ProcessIdentity(signingID: "com.example.viewer", teamID: "ABCDE12345", signer: .developerID,
                                        path: "/Applications/Viewer.app/Contents/MacOS/Viewer", cdhash: "c3", bundleID: "com.example.viewer")

    @Test("update-app-groups: the groups there are, or the ones named (made if missing); a rule only for apps without one: catches rules added twice")
    func appGroups() throws {
        let apple = InstalledApps.Kind.apple, thirdParty = InstalledApps.Kind.thirdParty
        let none = RuleLibrary()
        #expect(CommandLineTool.appGroupKinds(named: [], library: none).isEmpty)
        #expect(CommandLineTool.appGroupKinds(named: [thirdParty], library: none) == [thirdParty])
        let group = RuleGroup(id: thirdParty.groupID, name: "My Apps")
        let library = RuleLibrary(groups: [group])
        #expect(CommandLineTool.appGroupKinds(named: [], library: library) == [thirdParty])

        // Third Party Apps is there (renamed) and has a rule for Editor; Apple Apps is made for Pages and Safari.
        let existing = [Rule(process: .program(ProgramMatch(identity: Self.editor)), action: .allow, origin: .installedApps, groupID: thirdParty.groupID)]
        let apps = [F.safari, Self.pages, Self.editor, Self.viewer]
        let updates = CommandLineTool.appGroupUpdates([apple, thirdParty], apps: apps, existing: existing, library: library, now: F.t0)
        #expect(updates.map(\.name) == ["Apple Apps", "My Apps"])
        #expect(updates[0].makesGroup && !updates[1].makesGroup)
        #expect(Set(updates[0].changes.add.compactMap { $0.process.program?.identity }) == [F.safari, Self.pages])
        #expect(updates[1].changes.add.compactMap { $0.process.program?.identity } == [Self.viewer])
        let combined = CommandLineTool.combined(updates)
        #expect(combined.groups.map(\.id) == [apple.groupID] && combined.add.count == 3)
        #expect(CommandLineTool.appGroupsText(updates) == "Added 2 rules to “Apple Apps”, a new group.\nAdded 1 rule to “My Apps”.")

        // Again, with everything added: nothing to add, and nothing to send.
        let again = CommandLineTool.appGroupUpdates([thirdParty], apps: apps, existing: existing + updates[1].changes.add, library: library)
        #expect(CommandLineTool.combined(again).isEmpty)
        #expect(CommandLineTool.appGroupsText(again) == "Nothing to add to “My Apps”.")
        #expect(CommandLineTool.noAppGroups.hasPrefix("There’s no “Apple Apps” or “Third Party Apps” group to bring up to date."))
    }
}
