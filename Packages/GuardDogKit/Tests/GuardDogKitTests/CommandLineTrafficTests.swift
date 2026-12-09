import Foundation
import Testing
@testable import GuardDogKit

/// `guarddog syslog`, `traffic --follow`, `capture` and `rules update-app-groups`.
struct CommandLineTrafficTests {
    typealias F = RuleFixtures
    typealias P = CommandLineToolParsingTests
    static let utc = TimeZone(identifier: "UTC")!

    // MARK: syslog

    @Test("syslog: the last 10 minutes unless told, or new messages as they come: catches --last and --stream together")
    func systemLog() throws {
        #expect(try P.parse("syslog") == .syslog(.init()))
        #expect(try P.parse("syslog --last 1h") == .syslog(.init(last: "1h")))
        #expect(try P.parse("syslog --last 30S") == .syslog(.init(last: "30s")))
        #expect(try P.parse("syslog --stream") == .syslog(.init(stream: true)))
        #expect(try P.parse("syslog -f") == .syslog(.init(stream: true)))
        #expect(P.error("syslog --stream --last 1h")?.message == "“syslog --stream” shows new messages as they come: it doesn’t take --last.")
        #expect(P.error("syslog --last")?.kind == .misuse)
        #expect(P.error("syslog --last 5x")?.message == "--last takes a time such as 30s, 10m, 1h or 1d, not “5x”.")
        #expect(P.error("syslog --last 0m")?.kind == .misuse)
        #expect(P.error("syslog --all")?.kind == .misuse)
    }

    @Test("syslog asks macOS's log for GuardDog's subsystems only: catches a predicate that shows every process's messages")
    func systemLogArguments() {
        let predicate = "subsystem BEGINSWITH \"com.pugglesoft.GuardDog\""
        #expect(CommandLineTool.systemLogPredicate == predicate)
        #expect(CommandLineTool.systemLogArguments(.init()) == ["show", "--last", "10m", "--info", "--debug", "--style", "compact", "--predicate", predicate])
        #expect(CommandLineTool.systemLogArguments(.init(stream: true)) == ["stream", "--level", "debug", "--style", "compact", "--predicate", predicate])
    }

    // MARK: traffic --follow

    @Test("traffic --follow, with or without --csv, and nothing else: catches dates taken that would be ignored")
    func followArguments() throws {
        #expect(try P.parse("traffic --follow") == .trafficFollow)
        #expect(try P.parse("traffic -f --csv") == .trafficFollow)
        #expect(P.error("traffic --follow --from 2025-12-01")?.kind == .misuse)
    }

    @Test("a line of CSV for each connection as it closes, or as it's denied: catches connections written twice or never")
    func following() {
        var follower = CommandLineTool.TrafficFollower()
        let open = F.flow()
        follower.seed([FlowRecord(facts: open, traffic: FlowTraffic(id: open.id, received: 0, sent: 0, at: F.t0), closed: nil,
                                  verdict: FlowVerdict(.allowed, .rule))])
        let mail = F.flow(app: F.mail, host: "imap.mail.example.net", port: 993)
        let denied = F.flow(app: F.curl, host: "ads.example.net")
        let later = F.flow(app: F.terminal, via: F.curl, host: "example.com")
        var lines = follower.lines(for: [.opened(mail, .watching), .opened(denied, FlowVerdict(.denied, .blocklist)),
                                         .opened(later, .waiting)], now: F.t0, timeZone: Self.utc)
        #expect(lines == ["2023-11-14 22:13:20,2023-11-14 22:13:20,curl,ads.example.net,192.0.2.10,443,TCP,outgoing,denied,0,0"])
        lines = follower.lines(for: [.closed(FlowTraffic(id: open.id, received: 2_000, sent: 300, at: F.t0.addingTimeInterval(5))),
                                     .closed(FlowTraffic(id: mail.id, received: 10, sent: 20, at: F.t0.addingTimeInterval(6))),
                                     .verdict(later.id, FlowVerdict(.denied, .answered)),
                                     .closed(FlowTraffic(id: UUID(), received: 1, sent: 1, at: F.t0))],
                                 now: F.t0.addingTimeInterval(7), timeZone: Self.utc)
        #expect(lines == ["2023-11-14 22:13:20,2023-11-14 22:13:25,Safari,www.example.com,192.0.2.10,443,TCP,outgoing,allowed,300,2000",
                          "2023-11-14 22:13:20,2023-11-14 22:13:26,Mail,imap.mail.example.net,192.0.2.10,993,TCP,outgoing,allowed,20,10",
                          "2023-11-14 22:13:20,2023-11-14 22:13:27,Terminal,example.com,192.0.2.10,443,TCP,outgoing,denied,0,0"])
        // Each once.
        #expect(follower.lines(for: [.closed(FlowTraffic(id: open.id, received: 1, sent: 1, at: F.t0))], timeZone: Self.utc).isEmpty)
        #expect(CommandLineTool.followColumns.joined(separator: ",") == "started,closed,app,host,address,port,protocol,direction,verdict,sent,received")
    }

    @Test("CSV fields are quoted when they need it; no port for ICMP: catches a comma in a name breaking the columns")
    func followQuoting() {
        let odd = ProcessIdentity(signingID: "com.example.odd", teamID: "ABCDE12345", signer: .developerID, path: "/Applications/Odd, Inc.app/Contents/MacOS/Odd",
                                  cdhash: nil, bundleID: "com.example.odd")
        var facts = F.flow(app: odd, host: nil, transport: .icmp)
        facts.remote = NetworkEndpoint(address: "192.0.2.1", port: 0)
        let line = CommandLineTool.followLine(facts, verdict: .watching, closed: F.t0, sent: 0, received: 64, timeZone: Self.utc)
        #expect(line.contains(",192.0.2.1,,ICMP,"))
        #expect(line.split(separator: ",", omittingEmptySubsequences: false).count >= 11)
    }

    // MARK: capture

    @Test("capture <app> <file>, with --via, --for and --all-users anywhere: catches the file taken for the app")
    func captureArguments() throws {
        #expect(try P.parse("capture Safari safari.pcap") == .capture(.init(program: "Safari", file: "safari.pcap")))
        #expect(try P.parse("capture --for 10m Terminal --via curl --all-users t.pcap")
            == .capture(.init(program: "Terminal", via: "curl", duration: 600, allUsers: true, file: "t.pcap")))
        let output = try P.parse("capture /usr/bin/curl -")
        #expect(output == .capture(.init(program: "/usr/bin/curl", file: "-")))
        if case let .capture(command) = output { #expect(command.writesToOutput) }
        #expect(try CommandLineTool.parse(["capture", "Activity Monitor", "am.pcap"]) == .capture(.init(program: "Activity Monitor", file: "am.pcap")))
        #expect(P.error("capture")?.message == "Name the app and the file: guarddog capture <app> <file.pcap>.")
        #expect(P.error("capture Safari")?.message == "Name the file to write: guarddog capture Safari <file.pcap> (or - for the output).")
        #expect(P.error("capture Activity Monitor am.pcap")?.message
            == "“capture” takes an app and a file. Put a name with spaces in quotes: guarddog capture \"Activity Monitor\" am.pcap.")
        #expect(P.error("capture Safari s.pcap --for 2d")?.kind == .misuse)
        #expect(P.error("capture Safari s.pcap --for")?.kind == .misuse)
        #expect(P.error("capture Safari s.pcap --via")?.kind == .misuse)
        #expect(P.error("capture Safari s.pcap --promiscuous")?.message == "“capture” doesn’t take “--promiscuous”.")
    }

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
