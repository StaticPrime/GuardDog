import Foundation
import Testing
@testable import GuardDogKit

/// Developers' explanations of their apps' connections, read from the app.
struct InternetAccessPolicyTests {
    typealias F = RuleFixtures

    static let plist = """
    <?xml version="1.0" encoding="UTF-8"?>
    <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
    <plist version="1.0">
    <dict>
        <key>ApplicationDescription</key><string>Keeps your notes in sync.</string>
        <key>DeveloperName</key><string>Example Software</string>
        <key>Website</key><string>https://www.example.com/notes</string>
        <key>Connections</key>
        <array>
            <dict>
                <key>IsIncoming</key><false/>
                <key>Host</key><string>sync.example.com</string>
                <key>NetworkProtocol</key><string>TCP</string>
                <key>Port</key><string>443</string>
                <key>Purpose</key><string>Sends and fetches your notes.</string>
                <key>DenyConsequences</key><string>Your notes stop syncing.</string>
            </dict>
            <dict>
                <key>IsIncoming</key><false/>
                <key>Host</key><string>*.example.com</string>
                <key>Purpose</key><string>Checks for updates.</string>
            </dict>
            <dict>
                <key>Host</key><string>nothing-said.example.net</string>
            </dict>
        </array>
        <key>Services</key>
        <array>
            <dict>
                <key>IsIncoming</key><true/>
                <key>Name</key><string>_notes._tcp</string>
                <key>Port</key><integer>7000</integer>
                <key>NetworkProtocol</key><string>TCP</string>
                <key>Purpose</key><string>Other Macs nearby send notes here.</string>
            </dict>
        </array>
    </dict>
    </plist>
    """

    @Test("a property list policy: the app, its developer, and each connection and service with why and what denying does")
    func readsPropertyList() throws {
        let policy = try #require(InternetAccessPolicy(data: Data(Self.plist.utf8)))
        #expect(policy.applicationDescription == "Keeps your notes in sync." && policy.developerName == "Example Software")
        #expect(policy.website == URL(string: "https://www.example.com/notes"))
        #expect(policy.connections.count == 3, "an entry that says nothing is left out")
        let sync = try #require(policy.connections.first)
        #expect(sync.host == "sync.example.com" && sync.transport == .tcp && sync.ports == PortSet(parsing: "443"))
        #expect(sync.denyConsequences == "Your notes stop syncing." && !sync.isIncoming)
        let service = try #require(policy.connections.last)
        #expect(service.isIncoming && service.host == "_notes._tcp" && service.ports == PortSet(parsing: "7000"))
    }

    @Test("a JSON policy, with keys in any case, reads the same")
    func readsJSON() throws {
        let json = """
        {"applicationdescription": "A browser.", "CONNECTIONS": [{"host": "api.example.org", "port": "80, 443", "purpose": "Pages."}]}
        """
        let policy = try #require(InternetAccessPolicy(data: Data(json.utf8)))
        #expect(policy.applicationDescription == "A browser.")
        #expect(policy.connections.first?.ports == PortSet(parsing: "80, 443"))
        #expect(InternetAccessPolicy(data: Data("not a policy".utf8)) == nil)
        #expect(InternetAccessPolicy(data: Data("{}".utf8)) == nil, "a policy that says nothing is no policy")
        #expect(InternetAccessPolicy(dictionary: ["Website": "javascript:alert(1)", "DeveloperName": "X"])?.website == nil,
                "only web addresses are links")
    }

    @Test("the entry for a connection: its direction, server or domain, port and protocol, a named server before any: catches a warning shown for the wrong connection")
    func matching() throws {
        let policy = try #require(InternetAccessPolicy(data: Data(Self.plist.utf8)))
        #expect(policy.connection(for: F.flow(host: "sync.example.com"))?.purpose == "Sends and fetches your notes.")
        #expect(policy.connection(for: F.flow(host: "sync.example.com", port: 80))?.purpose == "Checks for updates.",
                "another port falls to the domain's entry")
        #expect(policy.connection(for: F.flow(host: "cdn.example.com"))?.purpose == "Checks for updates.")
        #expect(policy.connection(for: F.flow(host: "example.org")) == nil)
        #expect(policy.connection(for: F.flow(host: "sync.example.com", port: 7000, direction: .incoming))?.isIncoming == true)
        #expect(policy.connection(for: F.flow(host: "sync.example.com", transport: .udp))?.purpose == "Checks for updates.")
    }

    @Test("a policy is read from the app's Resources, else from its Info.plist; an app without one has none")
    func loading() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("IAP-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let app = folder.appendingPathComponent("Notes.app", isDirectory: true)
        let resources = app.appendingPathComponent("Contents/Resources", isDirectory: true)
        try FileManager.default.createDirectory(at: resources, withIntermediateDirectories: true)
        #expect(InternetAccessPolicy.load(appAt: app) == nil)
        let info: [String: Any] = ["CFBundleName": "Notes", InternetAccessPolicy.infoKey: ["DeveloperName": "From Info"]]
        try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0)
            .write(to: app.appendingPathComponent("Contents/Info.plist"))
        #expect(InternetAccessPolicy.load(appAt: app)?.developerName == "From Info")
        try Data(Self.plist.utf8).write(to: resources.appendingPathComponent("InternetAccessPolicy.plist"))
        #expect(InternetAccessPolicy.load(appAt: app)?.developerName == "Example Software", "the file comes first")
    }

    @Test("macOS's updaters are known by Apple's signature, not by name alone")
    func updaters() {
        let updater = ProcessIdentity(signingID: "com.apple.softwareupdated", teamID: nil, signer: .apple,
                                      path: "/System/Library/PrivateFrameworks/SoftwareUpdate.framework/Resources/softwareupdated", cdhash: "1")
        #expect(ProcessNotes.isMacOSUpdater(updater))
        let impostor = ProcessIdentity(signingID: "com.apple.softwareupdated", teamID: "ABCDE12345", signer: .developerID,
                                       path: "/tmp/softwareupdated", cdhash: "2")
        #expect(!ProcessNotes.isMacOSUpdater(impostor))
        #expect(!ProcessNotes.isMacOSUpdater(F.safari))
    }

    @Test("alert choices and the GUI-scripting setting keep their defaults when read from an older version")
    func settingsDefaults() throws {
        let decoded = try JSONDecoder().decode(FilterSettings.self, from: Data("{}".utf8))
        #expect(!decoded.alertPreselectsPort && decoded.alertPreselectsActiveProfile)
        #expect(!decoded.security.allowsGUIScripting && !decoded.security.locksGlobalRules)
        #expect(decoded.advanced == AdvancedSettings())
        var changed = FilterSettings()
        changed.alertPreselectsPort = true
        changed.security.allowsGUIScripting = true
        changed.advanced.extraLocalNetworks = ["10.200.0.0/16"]
        #expect(try JSONDecoder().decode(FilterSettings.self, from: JSONEncoder().encode(changed)) == changed)
        #expect(AlertLifetime.oneMinute.duration == 60 && AlertLifetime.oneMinute.title(appName: "Safari") == "For 1 Minute")
    }
}
