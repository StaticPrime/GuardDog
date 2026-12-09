import Foundation
import Testing
@testable import GuardDogKit

/// What a capture covers, who may ask for it, and how the bytes come back.
struct PacketCaptureTests {
    typealias F = RuleFixtures
    static let person: UInt32 = 501

    @Test("a program is matched by its signature, its executable or its app: catches a capture that misses the program's helpers")
    func programs() {
        let safari = CaptureProgram(F.safari)
        #expect(safari.key == F.safari.key && safari.path == "/Applications/Safari.app")
        #expect(safari.matches(F.safari))
        // Another executable inside the same app.
        let helper = ProcessIdentity(signingID: "com.apple.Safari.helper", teamID: nil, signer: .apple,
                                     path: "/Applications/Safari.app/Contents/XPCServices/Helper.xpc/Contents/MacOS/Helper", cdhash: nil)
        #expect(safari.matches(helper))
        #expect(!safari.matches(F.mail) && !safari.matches(.unknown))
        #expect(CaptureProgram(.unknown).key == nil && CaptureProgram(.unknown).path == nil)
        #expect(!CaptureProgram(.unknown).matches(.unknown))
        // By path alone (a program not seen yet).
        #expect(CaptureProgram(key: nil, path: "/usr/bin/curl").matches(F.curl))
    }

    @Test("a program is found by the name GuardDog shows, its executable's or its app's: catches names that never match")
    func names() {
        let seen = [F.safari, F.mail, F.curl, F.safari, .unknown]
        #expect(CaptureProgram.named("safari", among: seen) == [F.safari])
        #expect(CaptureProgram.named("Safari.app", among: seen) == [F.safari])
        #expect(CaptureProgram.named(" curl ", among: seen) == [F.curl])
        #expect(CaptureProgram.named("Messages", among: seen).isEmpty)
    }

    @Test("a target covers the program's connections, or with a process given, only those it makes: catches via ignored")
    func targets() {
        let safari = CaptureTarget(F.safari)
        #expect(safari.name == "Safari" && safari.via == nil)
        #expect(safari.matches(F.flow(app: F.safari, via: F.webKit)))
        #expect(!safari.matches(F.flow(app: F.mail)))
        // curl, run from Terminal: the process that made the connection is curl.
        let curl = CaptureTarget(F.curl)
        #expect(curl.matches(F.flow(app: F.terminal, via: F.curl)))
        let terminalCurl = CaptureTarget(F.terminal, via: F.curl)
        #expect(terminalCurl.name == "Terminal via curl")
        #expect(terminalCurl.matches(F.flow(app: F.terminal, via: F.curl)))
        #expect(!terminalCurl.matches(F.flow(app: F.terminal)))
        #expect(!terminalCurl.matches(F.flow(app: F.safari, via: F.curl)))
        // TCP and UDP to somewhere known, nothing else.
        #expect(CaptureTarget.isCapturable(F.flow(transport: .udp)))
        #expect(!CaptureTarget.isCapturable(F.flow(transport: .icmp)))
    }

    @Test("one's own programs freely; others' and macOS's own only with an administrator: catches captures of other people")
    func policy() {
        #expect(CapturePolicy.covers(user: Self.person, requester: Self.person, includesOthers: false))
        #expect(!CapturePolicy.covers(user: 0, requester: Self.person, includesOthers: false))
        #expect(!CapturePolicy.covers(user: 502, requester: Self.person, includesOthers: false))
        #expect(!CapturePolicy.covers(user: nil, requester: Self.person, includesOthers: false))
        #expect(CapturePolicy.covers(user: 0, requester: Self.person, includesOthers: true))
        #expect(CapturePolicy.covers(user: 502, requester: 0, includesOthers: false))

        let own = CaptureRequest(target: CaptureTarget(F.safari))
        let others = CaptureRequest(target: CaptureTarget(F.softwareUpdate), includesOthers: true)
        #expect(!CapturePolicy.needsAdministrator(own, requester: Self.person))
        #expect(CapturePolicy.needsAdministrator(others, requester: Self.person))
        #expect(!CapturePolicy.needsAdministrator(others, requester: 0))

        // Seen as someone else, or not seen yet and one of macOS's programs outside an app.
        #expect(CapturePolicy.reachesOthers(F.safari, users: [Self.person, 0], person: Self.person))
        #expect(!CapturePolicy.reachesOthers(F.safari, users: [Self.person], person: Self.person))
        #expect(!CapturePolicy.reachesOthers(F.safari, users: [], person: Self.person))
        #expect(CapturePolicy.reachesOthers(F.softwareUpdate, users: [], person: Self.person))
        #expect(!CapturePolicy.reachesOthers(nil, users: [], person: Self.person))
        #expect(CapturePolicy.prompt.hasPrefix("GuardDog wants to record the network traffic"))
    }

    @Test("how a capture is going, in words: catches odd plurals")
    func summary() {
        #expect(CaptureText.summary(connections: 0, bytes: 0) == "no connections yet")
        #expect(CaptureText.summary(connections: 1, bytes: 312) == "1 connection, 312 bytes")
        #expect(CaptureText.summary(connections: 12, bytes: 1_200_000) == "12 connections, 1.2 MB")
    }

    @Test("the messages carry capture requests and batches whole: catches a message XPC can't send")
    func messages() throws {
        let request = CaptureRequest(target: CaptureTarget(F.terminal, via: F.curl), includesOthers: true)
        let decoded = try XPCCodec.decode(FilterRequest.self, from: XPCCodec.encode(FilterRequest.startCapture(request)))
        #expect(decoded == .startCapture(request))
        let chunk = CaptureChunk(flowID: UUID(), direction: .received, bytes: Data([0, 1, 2]), time: F.t0, flow: CapturedFlow(F.flow()),
                                 isEnd: true, skipped: 9)
        let batch = CaptureBatch(captureID: request.id, chunks: [chunk], ended: true)
        let events = try XPCCodec.decode([FilterEvent].self, from: XPCCodec.encode([FilterEvent.capture(batch)]))
        #expect(events == [.capture(batch)])
        #expect(batch.byteCount == 3)
    }

    @Test("a recording takes its own capture's batches until the one that ends it: catches packets after the end")
    func recording() throws {
        let id = UUID()
        var recording = CaptureRecording(captureID: id)
        let flowID = UUID()
        var data = recording.header
        data += recording.take(CaptureBatch(captureID: UUID(), chunks: [
            CaptureChunk(flowID: UUID(), direction: .sent, bytes: Data("other".utf8), time: F.t0, flow: CapturedFlow(F.flow())),
        ]))
        #expect(recording.connectionCount == 0)
        data += recording.take(CaptureBatch(captureID: id, chunks: [
            CaptureChunk(flowID: flowID, direction: .sent, bytes: Data("hello".utf8), time: F.t0, flow: CapturedFlow(F.flow())),
        ]))
        #expect(recording.summary == "1 connection, 5 bytes" && !recording.hasEnded)
        data += recording.take(CaptureBatch(captureID: id, chunks: [], ended: true), now: F.t0.addingTimeInterval(1))
        #expect(recording.hasEnded)
        #expect(recording.take(CaptureBatch(captureID: id, chunks: [
            CaptureChunk(flowID: flowID, direction: .sent, bytes: Data("late".utf8), time: F.t0),
        ])).isEmpty)
        #expect(recording.finish().isEmpty)
        let packets = try PcapFile.read(data).packets
        // The handshake, the bytes, then the FINs the end wrote.
        #expect(packets.count == 7 && packets.last?.isACK == true && packets[4].isFIN)
    }

    @Test("the sample's captures: a request and an answer for each new allowed connection, then its traffic: catches samples that capture everything")
    func samples() throws {
        var captures = SampleCaptures()
        let request = CaptureRequest(target: CaptureTarget(F.safari))
        captures.start(request, at: F.t0)
        let allowed = F.flow(app: F.safari, via: F.webKit, user: nil)
        let udp = F.flow(app: F.safari, via: F.webKit, address: "2001:db8::20", transport: .udp, user: nil)
        let denied = F.flow(app: F.safari, via: F.webKit, host: "ads.example.net", user: nil)
        let mail = F.flow(app: F.mail, user: nil)
        let opened = captures.batches(for: [.opened(allowed, FlowVerdict(.allowed, .rule)), .opened(udp, .watching),
                                            .opened(denied, FlowVerdict(.denied, .blocklist)), .opened(mail, .watching)],
                                      person: Self.person, now: F.t0)
        #expect(opened.count == 1 && opened[0].captureID == request.id)
        let chunks = opened[0].chunks
        #expect(chunks.count == 4 && Set(chunks.map(\.flowID)) == [allowed.id, udp.id])
        #expect(String(decoding: chunks[0].bytes, as: UTF8.self).hasPrefix("GET / HTTP/1.1\r\nHost: www.example.com\r\n"))
        #expect(String(decoding: chunks[1].bytes, as: UTF8.self).hasPrefix("HTTP/1.1 200 OK"))
        #expect(chunks[0].flow != nil && chunks[1].flow == nil)

        // Traffic: as much as the sample reports, at most 48 KiB a second; then it closes.
        let traffic = FlowTraffic(id: allowed.id, received: 1_000_000, sent: 300, at: F.t0.addingTimeInterval(1))
        let more = captures.batches(for: [.traffic(traffic)], person: Self.person, now: F.t0)
        #expect(more.first?.chunks.map(\.bytes.count) == [300 - chunks[0].bytes.count, 48 * 1_024])
        let closed = captures.batches(for: [.closed(FlowTraffic(id: allowed.id, received: 1_000_000, sent: 300, at: F.t0.addingTimeInterval(2)))],
                                      person: Self.person, now: F.t0)
        #expect(closed.first?.chunks.last?.isEnd == true)

        // Stopping: the batch that ends it, then nothing.
        #expect(captures.stop(request.id) == CaptureBatch(captureID: request.id, chunks: [], ended: true))
        #expect(captures.stop(request.id) == nil && captures.isEmpty)
        #expect(captures.batches(for: [.opened(F.flow(app: F.safari, user: nil), .watching)], person: Self.person, now: F.t0).isEmpty)
    }

    @Test("the sample's macOS programs run as root: captured only for an administrator: catches the policy skipped in the sample")
    func sampleUsers() {
        let system = F.flow(app: F.softwareUpdate, host: "swscan.apple.com", user: nil)
        #expect(SampleCaptures.userID(of: system, person: Self.person) == 0)
        #expect(SampleCaptures.userID(of: F.flow(user: nil), person: Self.person) == Self.person)
        #expect(SampleCaptures.userID(of: F.flow(user: 502), person: Self.person) == 502)

        var captures = SampleCaptures()
        captures.start(CaptureRequest(target: CaptureTarget(F.softwareUpdate)), at: F.t0)
        #expect(captures.batches(for: [.opened(system, .watching)], person: Self.person, now: F.t0).isEmpty)
        var everyone = SampleCaptures()
        everyone.start(CaptureRequest(target: CaptureTarget(F.softwareUpdate), includesOthers: true), at: F.t0)
        #expect(everyone.batches(for: [.opened(system, .watching)], person: Self.person, now: F.t0).count == 1)
    }
}
