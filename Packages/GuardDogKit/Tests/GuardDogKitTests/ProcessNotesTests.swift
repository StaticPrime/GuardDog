import Foundation
import Testing
@testable import GuardDogKit

/// The sentence GuardDog shows about a program of Apple’s: given only to the program it describes, and written the
/// way the app’s other text is.
struct ProcessNotesTests {
    static func apple(_ path: String, _ signingID: String?) -> ProcessIdentity {
        ProcessIdentity(signingID: signingID, teamID: nil, signer: .apple, path: path, cdhash: "01")
    }

    static let xcode = ProcessIdentity(signingID: "com.apple.dt.Xcode", teamID: "59GAB85EFG", signer: .appStore,
                                       path: "/Applications/Xcode.app/Contents/MacOS/Xcode", cdhash: "02", bundleID: "com.apple.dt.Xcode")

    /// Every key in the tables, and its note.
    static var entries: [(key: String, note: String)] {
        ProcessNotes.byPath.map { ($0.key, $0.value) } + ProcessNotes.bySigningID.map { ($0.key, $0.value) }
            + ProcessNotes.byAppStoreApp.map { ($0.key, $0.value.note) }
    }

    /// The words in a note, without possessives: “Apple’s” is “Apple”.
    static func words(_ note: String) -> [String] {
        note.replacingOccurrences(of: "’s", with: "").split { !($0.isLetter || $0.isNumber || $0 == "-") }.map(String.init)
    }

    /// Every name the notes use: Apple’s, a standard’s, or a plain word. A note naming anything else, such as another
    /// firewall, fails until its name is looked at and added here.
    static let vettedNames = Set("""
        Account Activation AirDrop AirPlay AirPort AirTags Analytics App Apple AppleScript Ask Automator Bonjour Book
        Browsing Buy C Caching Calendar Calling Capsule Center Cloud CloudKit Command Compute Contact Content Continuity
        Control Desktop DNS Documents Drive Enhanced Events Exchange FaceTime Family File Find Finder Git Handoff Home
        HomeKit Hotspot HTTPS iCloud iMessage Instant Intelligence Internet iPads iPhone iPhones IPv6 JavaScript Kerberos
        Key Korn Library Line List Location Lock Login Look LPD Mac Machine macOS Macs Mail Management Maps MDM Messages
        Music My News Pay PC Perl Photos Podcasts Printer Private Python Reading Receiver Relay Remote Ruby Safari Safe
        Screen Search Services Sharing Siri SMB SNMP Spoken Spotlight SSH Store Swift Sync TFTP Time Tips Tools TV TVs Up
        Verification Visual VoiceOver Wallet Weather WebKit WHOIS Wi-Fi Wikipedia Windows Xcode
        """.split(whereSeparator: \.isWhitespace).map(String.init))

    @Test("Apple’s programs at fixed paths have their note: catches a path mistyped or the table lost")
    func byPath() {
        #expect(ProcessNotes.note(for: SampleTraffic.mDNSResponder)
                == "macOS’s DNS resolver: it looks names up for every app, and answers Bonjour on the local network.")
        #expect(ProcessNotes.note(for: SampleTraffic.curl)?.contains("depends on") == true)
        #expect(ProcessNotes.note(for: SampleTraffic.sshd)?.contains("Remote Login") == true)
        #expect(ProcessNotes.note(for: Self.apple("/usr/libexec/nsurlsessiond", "com.apple.nsurlsessiond"))?.hasPrefix("Downloads and uploads") == true)
        let git = ProcessNotes.note(for: Self.apple("/usr/bin/git", "com.apple.dt.xcode_select.tool-shim-public"))
        let python = ProcessNotes.note(for: Self.apple("/usr/bin/python3", "com.apple.dt.xcode_select.tool-shim-public"))
        #expect(git != nil && python != nil && git != python, "Apple’s stand-ins share one identifier, so they’re told apart by path")
    }

    @Test("Apple’s apps and services by signing identifier, wherever they are: catches Safari missed on its own volume, or a service an update moved")
    func bySigningID() {
        #expect(ProcessNotes.note(for: SampleTraffic.safari)?.hasPrefix("Apple’s web browser") == true)
        let cryptexSafari = Self.apple("/System/Volumes/Preboot/Cryptexes/App/System/Applications/Safari.app/Contents/MacOS/Safari", "com.apple.Safari")
        #expect(ProcessNotes.note(for: cryptexSafari) == ProcessNotes.note(for: SampleTraffic.safari))
        #expect(ProcessNotes.note(for: SampleTraffic.webKitNetworking)?.hasPrefix("WebKit’s networking process") == true)
        #expect(ProcessNotes.note(for: SampleTraffic.mail)?.hasPrefix("Apple’s email app") == true)
        #expect(ProcessNotes.note(for: SampleTraffic.terminal) != nil)
        let movedUpdates = Self.apple("/System/Library/CoreServices/Software Update.app/Contents/Resources/softwareupdated", "com.apple.softwareupdated")
        #expect(ProcessNotes.note(for: SampleTraffic.softwareUpdate) != nil)
        #expect(ProcessNotes.note(for: movedUpdates) == ProcessNotes.note(for: SampleTraffic.softwareUpdate))
        #expect(ProcessNotes.note(for: Self.apple("/Library/Developer/CommandLineTools/usr/bin/git", "com.apple.git")) != nil)
    }

    @Test("the same path or identifier signed by anyone but Apple has no note: catches an impostor named curl, mDNSResponder or Safari")
    func impostors() {
        for signer in SignerKind.allCases where signer != .apple {
            for original in [SampleTraffic.curl, SampleTraffic.mDNSResponder, SampleTraffic.safari, SampleTraffic.webKitNetworking] {
                var impostor = original
                impostor.signer = signer
                impostor.teamID = signer.isTrusted || signer == .development ? "ABCDE12345" : nil
                #expect(ProcessNotes.note(for: impostor) == nil, "\(original.path) signed \(signer)")
            }
        }
        let lookalike = ProcessIdentity(signingID: "com.apple.mDNSResponder", teamID: nil, signer: .adHoc, path: "/Users/Shared/mDNSResponder", cdhash: "03")
        #expect(ProcessNotes.note(for: lookalike) == nil)
        let unsignedCurl = ProcessIdentity(signingID: nil, teamID: nil, signer: .unsigned, path: "/usr/bin/curl", cdhash: nil)
        #expect(ProcessNotes.note(for: unsignedCurl) == nil)
    }

    @Test("Xcode, from the App Store, only as Apple’s team signs it: catches another developer’s app claiming its identifier")
    func appStoreApp() {
        #expect(ProcessNotes.note(for: Self.xcode)?.hasPrefix("Apple’s app for building software") == true)
        var otherTeam = Self.xcode
        otherTeam.teamID = "ABCDE12345"
        #expect(ProcessNotes.note(for: otherTeam) == nil)
        for signer in SignerKind.allCases where signer != .appStore {
            var resigned = Self.xcode
            resigned.signer = signer
            #expect(ProcessNotes.note(for: resigned) == nil, "\(signer)")
        }
    }

    @Test("programs GuardDog doesn’t know have no note, Apple’s included: catches a note guessed from a name")
    func unknown() {
        #expect(ProcessNotes.note(for: SampleTraffic.guardDog) == nil)
        #expect(ProcessNotes.note(for: SampleTraffic.syncTool) == nil)
        #expect(ProcessNotes.note(for: .unknown) == nil)
        #expect(ProcessNotes.note(for: Self.apple("/usr/libexec/somethingnew", "com.apple.somethingnew")) == nil)
        #expect(ProcessNotes.note(for: Self.apple("/usr/local/bin/tool", nil)) == nil)
    }

    @Test("every note is one sentence of 140 characters at most, ending in a full stop, with typographic apostrophes: catches a note too long for the alert")
    func form() {
        for (key, note) in Self.entries {
            #expect(!note.isEmpty && note.count <= 140, "\(key): \(note.count) characters")
            #expect(note.last == ".", "\(key)")
            #expect(note.filter { ".!?".contains($0) } == ".", "\(key): one sentence, no abbreviations")
            #expect(!note.contains("'") && !note.contains("\""), "\(key): straight quotes")
            #expect(!note.contains("  ") && note == note.trimmingCharacters(in: .whitespaces), "\(key): spacing")
        }
    }

    @Test("each program is in the tables once, paths as paths and identifiers as identifiers: catches a key entered twice")
    func keys() {
        let keys = Self.entries.map(\.key)
        let repeated = Dictionary(grouping: keys, by: { $0 }).filter { $0.value.count > 1 }.keys.sorted()
        #expect(repeated.isEmpty, "\(repeated)")
        #expect(ProcessNotes.byPath.allSatisfy { $0.key.hasPrefix("/") && !$0.key.hasSuffix("/") })
        for (key, _) in ProcessNotes.bySigningID.map({ ($0.key, $0.value) }) + ProcessNotes.byAppStoreApp.map({ ($0.key, $0.value.note) }) {
            #expect(key.hasPrefix("com.apple.") && !key.contains("/") && !key.contains(" "), "\(key)")
        }
        #expect(ProcessNotes.byAppStoreApp.allSatisfy { $0.value.team.count == 10 })
    }

    @Test("GuardDog knows the programs that go online on a Mac, at least 120 of them")
    func count() {
        #expect(ProcessNotes.count >= 120)
        #expect(ProcessNotes.count == Self.entries.count)
    }

    @Test("notes name only Apple’s things and standards, never another firewall or the one company GuardDog leaves out: catches a product slipping into a note")
    func names() {
        for (key, note) in Self.entries {
            let lowered = note.lowercased()
            #expect(!lowered.contains("firewall"), "\(key)")
            #expect(!lowered.contains(CatalogTests.unwanted), "\(key)")
            let unvetted = Self.words(note).dropFirst().filter { $0.contains(where: \.isUppercase) && !Self.vettedNames.contains($0) }
            #expect(unvetted.isEmpty, "\(key): \(unvetted)")
        }
    }

    @Test("notes say what a program does, not whether it’s good: catches a verdict or an alarm")
    func noVerdicts() {
        // Lowercase only: “Safe Browsing” is Safari’s feature, not a verdict.
        let verdicts: Set<String> = ["safe", "unsafe", "harmless", "dangerous", "malicious", "suspicious", "malware", "spyware", "virus", "trusted", "untrusted"]
        for (key, note) in Self.entries {
            #expect(Set(Self.words(note)).isDisjoint(with: verdicts), "\(key)")
        }
    }
}
