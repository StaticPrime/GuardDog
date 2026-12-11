import Foundation
import Testing
@testable import GuardDogKit

/// The Monitor sums up every connection it holds by host and by app once a second, on the main thread: with the ledger
/// full, that has to stay a small part of a second.
struct LedgerBenchmarkTests {
    @Test("summing up 20,000 connections by host and app, as the Monitor does each second, stays well under 120 ms (the median of five)")
    func sumUp() {
        let programs = (0..<60).map { n in
            n % 4 == 0
                ? ProcessIdentity(signingID: "com.apple.service\(n)", teamID: nil, signer: .apple, path: "/usr/libexec/service\(n)", cdhash: nil)
                : ProcessIdentity(signingID: "com.example.app\(n)", teamID: "TEAM\(n % 7)", signer: .developerID,
                                  path: "/Applications/Example App \(n).app/Contents/MacOS/Example App \(n)", cdhash: nil)
        }
        // A browser's connections are made by its networking process.
        let networking = ProcessIdentity(signingID: "com.apple.WebKit.Networking", teamID: nil, signer: .apple,
                                         path: "/System/Library/Frameworks/WebKit.framework/Versions/A/XPCServices/com.apple.WebKit.Networking.xpc/Contents/MacOS/com.apple.WebKit.Networking",
                                         cdhash: nil)
        var ledger = TrafficLedger()
        let start = Date(timeIntervalSince1970: 1_000)
        for index in 0..<20_000 {
            let flow = Fixtures.flow(app: programs[index % programs.count], via: index % 5 == 1 ? networking : nil, host: "host\(index % 3_000).example.com",
                                     address: "192.0.2.\(index % 250)", started: start.addingTimeInterval(Double(index) / 10))
            ledger.apply(.opened(flow, .watching))
        }

        var times: [Double] = []
        var apps: [AppSummary] = []
        for _ in 0..<5 {
            let clock = ContinuousClock()
            let took = clock.measure {
                apps = AppSummary.build(ledger.hosts(), identities: ledger.identities, order: .name)
            }
            times.append(Double(took.components.attoseconds) / 1e15 + Double(took.components.seconds) * 1_000)
        }
        let median = times.sorted()[2]
        print(String(format: "Summing up 20,000 connections: median %.1f ms", median))
        #expect(apps.count == programs.count && apps.reduce(0) { $0 + $1.hosts.count } == 3_000)
        #expect(median < 120)
    }
}
