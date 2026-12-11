import Foundation

/// Where the filter keeps its rules and settings: `rules.json` and `settings.json` in its own folder, each written in
/// one piece so a crash never leaves half a file. A file that can't be read is kept aside, never overwritten.
public struct RuleStore: Sendable {
    public let directory: URL

    /// What a store held.
    public struct Contents: Sendable {
        public var rules: [Rule]
        public var settings: FilterSettings
        public var library: RuleLibrary
        public var ended: [EndedRule]
        public var entryUse: [String: BlocklistEntryUse]
        /// nil when none was kept yet (by a GuardDog from before lists' use was).
        public var listUse: [BlocklistUse]?
        /// Whether there were no rules kept yet: the first time the filter runs.
        public var isNew: Bool
        /// What went wrong reading, for the log.
        public var problems: [String]
    }

    public init(directory: URL) {
        self.directory = directory
    }

    var rulesURL: URL { directory.appendingPathComponent("rules.json") }
    var settingsURL: URL { directory.appendingPathComponent("settings.json") }
    var libraryURL: URL { directory.appendingPathComponent("library.json") }
    var endedURL: URL { directory.appendingPathComponent("ended-rules.json") }
    var entryUseURL: URL { directory.appendingPathComponent("blocklist-use.json") }
    var listUseURL: URL { directory.appendingPathComponent("blocklist-totals.json") }
    /// Subscriptions' downloads, by the blocklist's or group's identifier, read again when the filter starts.
    public var subscriptionsDirectory: URL { directory.appendingPathComponent("subscriptions", isDirectory: true) }
    /// The filter's own daily backups.
    public var backupsDirectory: URL { directory.appendingPathComponent("backups", isDirectory: true) }

    private struct RulesFile: Codable {
        var version: Int
        var rules: [Rule]
    }

    private static let version = 1

    public func load() -> Contents {
        var problems: [String] = []
        var rules: [Rule] = []
        var settings = FilterSettings()
        let manager = FileManager.default
        let isNew = !manager.fileExists(atPath: rulesURL.path)
        if !isNew {
            do {
                rules = try Self.decoder.decode(RulesFile.self, from: Data(contentsOf: rulesURL)).rules
            } catch {
                problems.append("The rules couldn’t be read (\(error.localizedDescription)); they were kept aside.")
                setAside(rulesURL)
            }
        }
        if manager.fileExists(atPath: settingsURL.path) {
            do {
                settings = try Self.decoder.decode(FilterSettings.self, from: Data(contentsOf: settingsURL))
            } catch {
                problems.append("The settings couldn’t be read (\(error.localizedDescription)); they were kept aside.")
                setAside(settingsURL)
            }
        }
        var library = RuleLibrary()
        if manager.fileExists(atPath: libraryURL.path) {
            do {
                library = try Self.decoder.decode(RuleLibrary.self, from: Data(contentsOf: libraryURL))
            } catch {
                problems.append("The profiles, groups and blocklists couldn’t be read (\(error.localizedDescription)); they were kept aside.")
                setAside(libraryURL)
            }
        }
        // What's only worth keeping: lost, it starts again.
        let ended = (try? Self.decoder.decode([EndedRule].self, from: Data(contentsOf: endedURL))) ?? []
        let entryUse = (try? Self.decoder.decode([String: BlocklistEntryUse].self, from: Data(contentsOf: entryUseURL))) ?? [:]
        let listUse = try? Self.decoder.decode([BlocklistUse].self, from: Data(contentsOf: listUseURL))
        return Contents(rules: rules, settings: settings, library: library, ended: ended, entryUse: entryUse, listUse: listUse, isNew: isNew,
                        problems: problems)
    }

    public func save(rules: [Rule]) throws {
        try write(Self.encoder.encode(RulesFile(version: Self.version, rules: rules)), to: rulesURL)
    }

    public func save(settings: FilterSettings) throws {
        try write(Self.encoder.encode(settings), to: settingsURL)
    }

    public func save(library: RuleLibrary) throws {
        try write(Self.encoder.encode(library), to: libraryURL)
    }

    public func save(ended: [EndedRule]) throws {
        try write(Self.encoder.encode(ended), to: endedURL)
    }

    public func save(entryUse: [String: BlocklistEntryUse]) throws {
        try write(Self.encoder.encode(entryUse), to: entryUseURL)
    }

    public func save(listUse: [BlocklistUse]) throws {
        try write(Self.encoder.encode(listUse), to: listUseURL)
    }

    /// Keeps a subscription's download, to read again when the filter starts.
    public func saveSubscription(_ id: UUID, data: Data) throws {
        try FileManager.default.createDirectory(at: subscriptionsDirectory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try data.write(to: subscriptionsDirectory.appendingPathComponent(id.uuidString), options: [.atomic])
    }

    public func subscriptionData(_ id: UUID) -> Data? {
        try? Data(contentsOf: subscriptionsDirectory.appendingPathComponent(id.uuidString))
    }

    /// Deletes the downloads of subscriptions there are no more of.
    public func removeSubscriptions(except kept: Set<UUID>) {
        let files = (try? FileManager.default.contentsOfDirectory(at: subscriptionsDirectory, includingPropertiesForKeys: nil)) ?? []
        for file in files where UUID(uuidString: file.lastPathComponent).map({ !kept.contains($0) }) ?? true {
            try? FileManager.default.removeItem(at: file)
        }
    }

    private func write(_ data: Data, to url: URL) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try data.write(to: url, options: [.atomic])
    }

    /// Keeps a file that couldn't be read under another name ("rules damaged 2026-12-08 10.15.00.json").
    private func setAside(_ url: URL) {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd HH.mm.ss"
        let name = url.deletingPathExtension().lastPathComponent + " damaged " + formatter.string(from: Date()) + ".json"
        try? FileManager.default.moveItem(at: url, to: directory.appendingPathComponent(name))
    }

    static let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        return encoder
    }()

    static let decoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }()
}

/// The rules that come with GuardDog. They're listed with the others, and can be turned off.
public enum FactoryRules {
    public static let macOSServicesID = UUID(uuidString: "6775A7D0-0001-4000-8000-000000000001")!
    public static let macOSLocalIncomingID = UUID(uuidString: "6775A7D0-0002-4000-8000-000000000002")!
    public static let updateCheckID = UUID(uuidString: "6775A7D0-0003-4000-8000-000000000003")!
    public static let iCloudID = UUID(uuidString: "6775A7D0-0004-4000-8000-000000000004")!
    public static let helperUpdateCheckID = UUID(uuidString: "6775A7D0-0005-4000-8000-000000000005")!

    /// iCloud's servers: mail, contacts, calendars, photos, iCloud Drive, Keychain and the apps that keep their data in
    /// iCloud, as Apple lists them for networks that limit where Macs may connect.
    public static let iCloudDomains = ["icloud.com", "icloud.com.cn", "icloud-content.com", "apple-cloudkit.com",
                                       "apple-livephotoskit.com", "apzones.com", "icloud.apple.com", "iwork.apple.com", "me.com"]

    /// GuardDog's app, as signed by `teamID`.
    public static func guardDog(teamID: String?) -> ProcessIdentity {
        ProcessIdentity(signingID: GuardDogBundles.appIdentifier, teamID: teamID, signer: .developerID,
                        path: "/Applications/GuardDog.app/Contents/MacOS/GuardDog", cdhash: nil, bundleID: GuardDogBundles.appIdentifier)
    }

    /// GuardDog Helper, inside GuardDog's app, as signed by `teamID`.
    public static func guardDogHelper(teamID: String?) -> ProcessIdentity {
        ProcessIdentity(signingID: GuardDogBundles.helperIdentifier, teamID: teamID, signer: .developerID,
                        path: "/Applications/GuardDog.app/Contents/Library/LoginItems/GuardDog Helper.app/Contents/MacOS/GuardDog Helper",
                        cdhash: nil, bundleID: GuardDogBundles.helperIdentifier)
    }

    /// The servers GuardDog's update check reaches: GitHub, where its releases are, and where GitHub keeps their files.
    static let updateDomains = ["github.com", "githubusercontent.com"]

    /// macOS's background services may connect anywhere; on the local network, they may be reached too (AirDrop, screen
    /// sharing and the like). They may reach iCloud, in a group of its own, so iCloud keeps working with the first group
    /// off. GuardDog and GuardDog Helper may check GitHub for a new version of GuardDog.
    public static func all(teamID: String?, now: Date = Date()) -> [Rule] {
        [
            Rule(id: macOSServicesID, process: .macOSServices, direction: .outgoing, action: .allow, origin: .factory,
                 name: "macOS services", created: now, groupID: FactoryGroups.macOSServicesID),
            Rule(id: macOSLocalIncomingID, process: .macOSServices, direction: .incoming, remote: .localNetwork, action: .allow,
                 origin: .factory, name: "macOS services on the local network", created: now, groupID: FactoryGroups.macOSServicesID),
            Rule(id: iCloudID, process: .macOSServices, direction: .outgoing, remote: .domains(iCloudDomains), action: .allow,
                 origin: .factory, name: "iCloud", created: now, groupID: FactoryGroups.iCloudServicesID),
            Rule(id: updateCheckID, process: .program(ProgramMatch(identity: guardDog(teamID: teamID))), direction: .outgoing,
                 remote: .domains(updateDomains), ports: .single(443), transport: .tcp, action: .allow,
                 origin: .factory, name: "GuardDog’s update check", created: now),
            helperUpdateCheck(teamID: teamID, now: now),
        ]
    }

    /// GuardDog Helper may check GitHub for a new version of GuardDog, as it starts and once a day.
    static func helperUpdateCheck(teamID: String?, isEnabled: Bool = true, now: Date) -> Rule {
        Rule(id: helperUpdateCheckID, process: .program(ProgramMatch(identity: guardDogHelper(teamID: teamID))), direction: .outgoing,
             remote: .domains(updateDomains), ports: .single(443), transport: .tcp, action: .allow, isEnabled: isEnabled,
             origin: .factory, name: "GuardDog Helper’s update check", created: now)
    }

    /// The rules that came with a newer GuardDog than the one that made `rules`, which join them: GuardDog Helper's update
    /// check joins a set that has GuardDog's own and not this one, signed by the same team and on or off as GuardDog's
    /// is. A new set gets every factory rule from the start (GuardDog's first run gives it them), so nothing joins it.
    static func rulesJoining(_ rules: [Rule], now: Date) -> [Rule] {
        guard !rules.contains(where: { $0.id == helperUpdateCheckID }),
              let app = rules.first(where: { $0.id == updateCheckID && $0.origin == .factory }) else { return [] }
        return [helperUpdateCheck(teamID: app.process.program?.identity.teamID, isEnabled: app.isEnabled, now: now)]
    }
}
