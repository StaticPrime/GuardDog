import Foundation
import Security
import Testing
@testable import GuardDogKit

/// What the filter and its clients send each other comes out as it went in.
struct XPCCodecTests {
    static let status = FilterStatus(version: "1.0.0", build: "3", startedAt: Date(timeIntervalSince1970: 1_700_000_000),
                                     connectionsSeen: 12, connectionsOpen: 3, identity: .failing("no access"), isSandboxed: true)

    @Test("requests, answers and events round-trip")
    func roundTrips() throws {
        let flow = Fixtures.flow(app: Fixtures.terminal, via: Fixtures.curl, host: "example.com", address: "2001:db8::1")
        let traffic = FlowTraffic(id: flow.id, received: 1_234_567_890_123, sent: 42, at: Date(timeIntervalSince1970: 1_700_000_100))
        let requests: [FilterRequest] = [.status, .snapshot, .setReportRate(.medium), .subscribe(true)]
        for request in requests {
            #expect(try XPCCodec.decode(FilterRequest.self, from: XPCCodec.encode(request)) == request)
        }
        let responses: [FilterResponse] = [.status(Self.status), .snapshot([FlowRecord(facts: flow, traffic: traffic, closed: nil)]), .ok, .failure("why")]
        for response in responses {
            #expect(try XPCCodec.decode(FilterResponse.self, from: XPCCodec.encode(response)) == response)
        }
        let events: [FilterEvent] = [.opened(flow, .watching), .traffic(traffic), .closed(traffic), .status(Self.status)]
        #expect(try XPCCodec.decode([FilterEvent].self, from: XPCCodec.encode(events)) == events)
        let hello = ClientHello(role: .app, version: "1.0.0 (3)", userID: 501)
        #expect(try XPCCodec.decode(ClientHello.self, from: XPCCodec.encode(hello)) == hello)
    }

    @Test("data that isn't a message is refused, not misread")
    func refusesGarbage() {
        #expect(throws: (any Error).self) { try XPCCodec.decode(FilterRequest.self, from: Data("nonsense".utf8)) }
        #expect(throws: (any Error).self) { try XPCCodec.decode(FilterRequest.self, from: XPCCodec.encode(FilterResponse.ok)) }
    }

    @Test("a big batch stays small enough to send every second")
    func batchSize() {
        let events = (0..<1_000).map { _ in FilterEvent.traffic(FlowTraffic(id: UUID(), received: 1_000, sent: 1_000, at: Date())) }
        #expect(XPCCodec.encode(events).count < 200_000)
    }
}

/// The parts of GuardDog find each other and hold each other to GuardDog's signature.
struct GuardDogBundlesTests {
    @Test("the filter's service name is read from the filter inside the app")
    func machServiceName() throws {
        let app = FileManager.default.temporaryDirectory.appendingPathComponent("GuardDog-\(UUID().uuidString).app")
        defer { try? FileManager.default.removeItem(at: app) }
        let contents = GuardDogBundles.filterBundleURL(inApp: app).appendingPathComponent("Contents")
        try FileManager.default.createDirectory(at: contents, withIntermediateDirectories: true)
        #expect(GuardDogBundles.machServiceName(inApp: app) == nil)
        let info: [String: Any] = [
            "CFBundleShortVersionString": "1.2.0", "CFBundleVersion": "7",
            "NetworkExtension": ["NEMachServiceName": "ABCDE12345.com.pugglesoft.GuardDog.filter.7"],
        ]
        try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0).write(to: contents.appendingPathComponent("Info.plist"))
        #expect(GuardDogBundles.machServiceName(inApp: app) == "ABCDE12345.com.pugglesoft.GuardDog.filter.7")
        #expect(GuardDogBundles.filterVersion(inApp: app)?.short == "1.2.0")
        #expect(GuardDogBundles.filterBundleURL(inApp: app).lastPathComponent == "com.pugglesoft.GuardDog.Filter.systemextension")
    }

    @Test("both requirements are ones the Security framework accepts, and name only GuardDog's parts")
    func requirements() {
        for text in [GuardDogBundles.clientRequirement(team: "ABCDE12345"), GuardDogBundles.filterRequirement(team: "ABCDE12345")] {
            var requirement: SecRequirement?
            #expect(SecRequirementCreateWithString(text as CFString, [], &requirement) == errSecSuccess, "\(text)")
            #expect(text.contains("leaf[subject.OU] = \"ABCDE12345\""))
        }
        let client = GuardDogBundles.clientRequirement(team: "ABCDE12345")
        #expect(client.contains("com.pugglesoft.GuardDog\"") && client.contains("com.pugglesoft.GuardDog.Helper") && client.contains("com.pugglesoft.GuardDog.cli"))
        #expect(client.contains("\"com.pugglesoft.GuardDog.Widgets\""))
        #expect(!client.contains("Filter"))
    }

    @Test("team identifiers are ten capitals and digits")
    func teamIDs() {
        #expect(GuardDogBundles.isTeamID("PNQZ3UU9R9"))
        for text in ["", "pnqz3uu9r9", "PNQZ3UU9R", "PNQZ3UU9R9X", "PNQZ\"UU9R9"] {
            #expect(!GuardDogBundles.isTeamID(text), "\(text)")
        }
    }
}
