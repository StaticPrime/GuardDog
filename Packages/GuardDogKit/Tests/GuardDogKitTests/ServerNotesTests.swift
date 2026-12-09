import Foundation
import Testing
@testable import GuardDogKit

/// The notes about well-known servers.
struct ServerNotesTests {
    @Test("a note covers the names under its domain, the most specific domain first: catches Apple's general note hiding its push service")
    func lookups() throws {
        let push = try #require(ServerNotes.note(for: "courier.push.apple.com"))
        #expect(push == ServerNotes.applePush.note && push.ifDenied?.contains("Notifications") == true)
        #expect(ServerNotes.note(for: "ocsp2.apple.com") == ServerNotes.appleCertificates.note)
        #expect(ServerNotes.note(for: "www.apple.com") == ServerNotes.apple.note)
        #expect(ServerNotes.note(for: "R3.O.LENCR.ORG.") == ServerNotes.certificates.note, "names are compared normalized")
        #expect(ServerNotes.note(for: "a1234.dscb.akamaiedge.net") == ServerNotes.contentDelivery.note)
        #expect(ServerNotes.note(for: "api-js.mixpanel.com") == ServerNotes.analytics.note)
        #expect(ServerNotes.note(for: "events.data.microsoft.com") == ServerNotes.telemetry.note)
        #expect(ServerNotes.note(for: "login.microsoft.com") == ServerNotes.softwareMaker.note)
        #expect(ServerNotes.note(for: "gateway.icloud.com") == ServerNotes.iCloud.note)
        #expect(ServerNotes.note(for: "mask.icloud.com") == ServerNotes.privateRelay.note)
        for host in ["example.com", "notapple.com", "apple.com.example.net", "", "localhost", "192.0.2.10"] {
            #expect(ServerNotes.note(for: host) == nil, "\(host)")
        }
    }

    @Test("every domain is a plain lower-case name, listed once: catches a note that could never be found, or two that fight")
    func domains() {
        var seen: [String: Int] = [:]
        for (_, domains) in ServerNotes.table {
            for domain in domains { seen[domain, default: 0] += 1 }
        }
        #expect(seen.filter { $0.value > 1 }.isEmpty, "\(seen.filter { $0.value > 1 }.keys.sorted())")
        let allowed = Set("abcdefghijklmnopqrstuvwxyz0123456789.-")
        for domain in seen.keys {
            #expect(domain == HostName.normalized(domain) && domain.allSatisfy(allowed.contains) && domain.contains("."), "\(domain)")
            #expect(!domain.hasPrefix(".") && !domain.hasSuffix(".") && !domain.contains(".."), "\(domain)")
        }
        #expect(ServerNotes.count == seen.count && ServerNotes.count > 250)
    }

    @Test("notes are sentences, and say what denying does in their own words")
    func sentences() {
        for (kind, _) in ServerNotes.table {
            // Sentences start with a capital, or with a name written in lower case (macOS, iCloud).
            let start = kind.about.first?.isUppercase == true || kind.about.hasPrefix("macOS") || kind.about.hasPrefix("iCloud")
            #expect(kind.about.hasSuffix(".") && start, "\(kind.about)")
            if let denied = kind.ifDenied { #expect(denied.hasSuffix(".") && denied != kind.about, "\(denied)") }
        }
    }
}
