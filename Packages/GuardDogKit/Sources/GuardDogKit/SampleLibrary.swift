import Foundation

// The sample's profiles, networks, groups and blocklists, and what its subscriptions "download": made up, at addresses
// set aside for examples.
extension SampleTraffic {
    public static let presentingID = UUID(uuidString: "5A3B1E00-0101-4000-8000-000000000101")!
    public static let publicWiFiID = UUID(uuidString: "5A3B1E00-0102-4000-8000-000000000102")!
    public static let workGroupID = UUID(uuidString: "5A3B1E00-0201-4000-8000-000000000201")!
    public static let teamGroupID = UUID(uuidString: "5A3B1E00-0202-4000-8000-000000000202")!
    public static let adListID = UUID(uuidString: "5A3B1E00-0301-4000-8000-000000000301")!
    public static let threatListID = UUID(uuidString: "5A3B1E00-0302-4000-8000-000000000302")!
    public static let homeNetwork = "a4:2b:b0:12:34:56"
    public static let cafeNetwork = "f0:9f:c2:aa:bb:cc"

    public static let adListURL = URL(string: "https://lists.example.net/ad-servers.txt")!
    public static let threatListURL = URL(string: "https://lists.example.net/threats.netset")!
    public static let teamRulesURL = URL(string: "https://rules.example.com/team.lsrules")!
    public static let trackerListURL = URL(string: "https://lists.example.net/trackers.txt")!

    /// A backup another firewall made, for trying out importing one: made up, with a rule for each kind of thing that
    /// comes over and a few that don't.
    public static let otherFirewallBackup = Data("""
    {
      "bundleVersion": 7000,
      "factoryRuleSetVersion": 100,
      "globalDefaults": { "activeSilentMode": 1, "networkFilterEnabled": 1 },
      "groups": {
        "aaaaac": { "type": "builtinMacOSServices", "isActive": true },
        "aaaaad": { "type": "builtinICloudServices", "isActive": true },
        "blk001": { "type": "loadedFromURL", "factoryName": "Example Ad Servers", "isActive": true,
                    "loadFromURL": "https://lists.example.net/ad-servers.txt", "updateInterval": 86400, "wasBlocklistOnLastUpdate": true },
        "blk002": { "type": "loadedFromURL", "factoryName": "Example Trackers", "isActive": true,
                    "loadFromURL": "https://lists.example.net/trackers.txt", "updateInterval": 86400, "wasBlocklistOnLastUpdate": true },
        "loc001": { "type": "local", "name": "Studio Apps", "isActive": true }
      },
      "profiles": { "prf001": { "name": "Travel" } },
      "disabledHostNamesInLists": [ "beacon.example.net" ],
      "users": [
        { "uid": 501, "shortName": "sample",
          "defaults": { "markNewRulesAsUnapproved": 1, "allowRuleAndProfileEditing": 1, "allowGlobalEditing": 1, "allowProfileSwitching": 1,
                        "allowSettingsEditing": 1, "allowGUIScripting": 0, "confirmAutomatically": 0, "menuBarExtraIsShown": 1,
                        "monitorAndAgentShowLocalnetTraffic": 1 } }
      ],
      "rules": [
        { "action": "allow", "origin": "factory", "owner": "system", "process": "identifier.APPLE/com.apple.configd", "remote": "any" },
        { "action": "suggestion", "origin": "expiredTemporary", "uid": 501, "process": "identifier.APPLE/com.apple.Safari",
          "remote-domains": "cdn.example.net" },
        { "action": "deny", "origin": "ruleImport", "group": "blk001", "remote-list": { "domainNames": [ "ads.example.net" ] } },
        { "action": "allow", "origin": "alert", "uid": 501, "approved": false, "process": "identifier.APPLE/com.apple.Safari",
          "remote-domains": "news.example.com" },
        { "action": "deny", "origin": "frontend", "uid": 501, "process": "/usr/bin/curl", "remote-hosts": "telemetry.example.org",
          "notes": "Nothing about how it’s used." },
        { "action": "allow", "origin": "frontend", "uid": 501, "group": "loc001",
          "process": "/Applications/Example Editor.app/Contents/MacOS/Example Editor", "remote-domains": "assets.example.com",
          "ports": "443", "protocol": "tcp" },
        { "action": "deny", "origin": "frontend", "uid": 501, "profile": "Travel", "process": "identifier.APPLE/com.apple.Music", "remote": "any" },
        { "action": "allow", "origin": "frontend", "uid": 501, "process": "/usr/sbin/tcpdump", "remote": "bpf" }
      ]
    }
    """.utf8)

    /// Rules filed in the sample's profile and group, beside `rules(now:)`.
    public static func organizedRules(now: Date) -> [Rule] {
        let week = now.addingTimeInterval(-7 * 86_400)
        return [
            Rule(id: UUID(uuidString: "5A3B1E00-0006-4000-8000-000000000006")!, process: .program(ProgramMatch(identity: terminal, via: curl)),
                 remote: .domains(["pugglesoft.com"]), ports: .single(443), transport: .tcp, action: .allow, origin: .user, created: week,
                 lastUsed: week, useCount: 4, groupID: workGroupID),
            Rule(id: UUID(uuidString: "5A3B1E00-0007-4000-8000-000000000007")!, process: .program(ProgramMatch(identity: safari)),
                 remote: .domains(["video.example.org"]), action: .deny, notes: "No videos while presenting.", origin: .user, created: week,
                 profileID: presentingID),
            // For Clean Up: an older copy of Mail's rule (redundant, and unused for months)…
            Rule(id: UUID(uuidString: "5A3B1E00-0008-4000-8000-000000000008")!, process: .program(ProgramMatch(identity: mail)),
                 remote: .domains(["mail.example.net"]), action: .allow, origin: .alert, created: longAgo, lastUsed: longAgo, useCount: 12),
            // …a rule that doesn't check the app's signature, never used…
            Rule(id: UUID(uuidString: "5A3B1E00-0009-4000-8000-000000000009")!,
                 process: .program(ProgramMatch(identity: puggleDocs, checksIdentity: false)), remote: .hosts(["api.pugglesoft.com"]),
                 action: .allow, origin: .user, created: longAgo),
            // …and one for sync-tool as it was signed before it changed.
            Rule(id: UUID(uuidString: "5A3B1E00-000A-4000-8000-00000000000A")!, process: .program(ProgramMatch(identity: syncToolBefore)),
                 remote: .addresses(["203.0.113.7"]), ports: .single(8443), action: .allow, notes: "Backups to the cloud.", origin: .alert,
                 created: week, lastUsed: week, useCount: 40),
        ]
    }

    /// Four months ago.
    private static var longAgo: Date { Date().addingTimeInterval(-120 * 86_400) }

    /// sync-tool, as it was before its code changed.
    static let syncToolBefore = ProcessIdentity(signingID: "sync-tool", teamID: nil, signer: .adHoc, path: "/Users/Shared/bin/sync-tool",
                                                cdhash: "ad40b7")

    /// Temporary rules that ended lately.
    public static func endedRules(now: Date) -> [EndedRule] {
        let ended = now.addingTimeInterval(-2 * 3_600)
        return [
            EndedRule(rule: Rule(id: UUID(uuidString: "5A3B1E00-00E1-4000-8000-0000000000E1")!, process: .program(ProgramMatch(identity: safari)),
                                 remote: .domains(["cdn.example.net"]), action: .allow, lifetime: .until(ended), origin: .alert,
                                 created: ended.addingTimeInterval(-3_600)), ended: ended),
            EndedRule(rule: Rule(id: UUID(uuidString: "5A3B1E00-00E2-4000-8000-0000000000E2")!,
                                 process: .program(ProgramMatch(identity: terminal, via: curl)), remote: .hosts(["downloads.example.org"]),
                                 action: .allow, lifetime: .until(ended.addingTimeInterval(-86_400)), origin: .alert,
                                 created: ended.addingTimeInterval(-86_700)), ended: ended.addingTimeInterval(-86_400)),
        ]
    }

    public static func library(now: Date) -> RuleLibrary {
        let month = now.addingTimeInterval(-30 * 86_400)
        var library = RuleLibrary(
            profiles: [
                Profile(id: presentingID, name: "Presenting", mode: .denySilently, notes: "Nothing new gets out while the screen is shared.", created: month),
                Profile(id: publicWiFiID, name: "Public Wi-Fi", created: month),
            ],
            groups: [
                RuleGroup(id: workGroupID, name: "Work Tools", notes: "Scripts and tools for work.", created: month),
                RuleGroup(id: teamGroupID, name: "Example Team Rules", kind: .remote,
                          subscription: Subscription(url: teamRulesURL, interval: .daily), summary: "Rules the example team shares.", created: month),
            ],
            blocklists: [
                Blocklist(id: adListID, name: "Example Ad Servers", format: .domains, subscription: Subscription(url: adListURL), created: month),
                Blocklist(id: threatListID, name: "Example Threat Addresses", format: .addresses,
                          subscription: Subscription(url: threatListURL, interval: .hourly), created: month),
            ],
            networks: [
                KnownNetwork(id: homeNetwork, name: "Home", wifiName: "Puggle Home", action: .activate(nil), firstSeen: month, lastSeen: now),
                KnownNetwork(id: cafeNetwork, name: "Corner Café", wifiName: "Cafe Guest", action: .activate(publicWiFiID),
                             firstSeen: month, lastSeen: now.addingTimeInterval(-2 * 86_400)),
            ],
            disabledEntries: ["metrics.example.org"],
            currentNetworkID: homeNetwork)
        library.addFactoryGroups(now: month)
        return library
    }

    /// What the sample's subscriptions hold, as their addresses would give it; nil for any other address.
    public static func download(_ url: URL) -> Data? {
        switch url {
        case adListURL:
            Data("""
            # Example Ad Servers: made-up names for trying GuardDog out.
            ads.example.net
            tracker.example.net
            metrics.example.org
            adserver.example.com
            pixel.example.org
            """.utf8)
        case threatListURL:
            Data("""
            ; Example Threat Addresses
            192.0.2.240/28 ; standing in for a threat
            203.0.113.200/29
            10.0.0.0/8 ; a private network: left out
            2001:db8:bad::/48
            """.utf8)
        case trackerListURL:
            Data("""
            # Example Trackers: made-up names for trying GuardDog out.
            beacon.example.net
            collect.example.org
            """.utf8)
        case teamRulesURL:
            Data("""
            {
              "name": "Example Team Rules",
              "description": "Rules the example team shares.",
              "rules": [
                { "process": "/usr/bin/curl", "remote-domains": "example.org", "action": "allow", "notes": "Fetching from the team's site." },
                { "process": "any", "remote-hosts": ["telemetry.example.org"], "action": "deny" }
              ],
              "denied-remote-domains": ["crash-reports.example.com"]
            }
            """.utf8)
        default:
            nil
        }
    }
}
