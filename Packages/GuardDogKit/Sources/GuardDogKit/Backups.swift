import Foundation

/// Everything the filter decides by, in one file: the rules (those of subscribed groups come again from their
/// addresses), the profiles, networks, groups and blocklists, and the settings.
public struct FilterBackup: Codable, Hashable, Sendable {
    public var format: String
    public var version: Int
    public var created: Date
    /// The version of GuardDog that made it.
    public var appVersion: String
    public var rules: [Rule]
    public var library: RuleLibrary
    public var settings: FilterSettings
    /// The files of the blocklists kept on this Mac, by list identifier: they can't be downloaded again.
    public var listFiles: [String: Data]?

    public static let formatName = "guarddog-backup"
    public static let fileExtension = "guarddogbackup"

    public init(created: Date, appVersion: String, rules: [Rule], library: RuleLibrary, settings: FilterSettings, listFiles: [String: Data]? = nil) {
        format = Self.formatName
        version = 1
        self.created = created
        self.appVersion = appVersion
        self.rules = rules
        self.library = library
        self.settings = settings
        self.listFiles = listFiles
    }

    public func encoded() throws -> Data { try RuleStore.encoder.encode(self) }

    public static func read(_ data: Data) throws -> FilterBackup {
        struct Header: Decodable { var format: String? }
        guard (try? RuleStore.decoder.decode(Header.self, from: data))?.format == formatName else { throw BackupError.notABackup }
        return try RuleStore.decoder.decode(FilterBackup.self, from: data)
    }

    /// The backup as it's restored: subscriptions are downloaded again, and the rules of subscribed groups come with
    /// them; the network the Mac is on is told again by the filter.
    public func prepared() -> FilterBackup {
        var backup = self
        let remote = Set(library.groups.filter(\.isRemote).map(\.id))
        backup.rules = rules.filter { $0.groupID.map { !remote.contains($0) } ?? true }
        for index in backup.library.groups.indices where backup.library.groups[index].isRemote {
            backup.library.groups[index].subscription?.lastChecked = nil
            backup.library.groups[index].subscription?.lastUpdated = nil
        }
        for index in backup.library.blocklists.indices {
            backup.library.blocklists[index].subscription?.lastChecked = nil
            backup.library.blocklists[index].subscription?.lastUpdated = nil
        }
        backup.library.currentNetworkID = nil
        return backup
    }
}

public enum BackupError: Error, LocalizedError, Equatable {
    case notABackup
    case noSuchBackup
    case needsAdministrator

    public var errorDescription: String? {
        switch self {
        case .notABackup: "The file isn’t a GuardDog backup."
        case .noSuchBackup: "That backup isn’t there any more."
        case .needsAdministrator: "Restoring a backup needs an administrator’s name and password."
        }
    }
}

/// A backup the filter made by itself.
public struct BackupInfo: Codable, Hashable, Sendable, Identifiable {
    /// The file's name ("GuardDog 2026-12-08.guarddogbackup").
    public var name: String
    public var created: Date
    public var size: Int

    public init(name: String, created: Date, size: Int) {
        self.name = name
        self.created = created
        self.size = size
    }

    public var id: String { name }

    /// Whether it holds what was in place just before the last restore.
    public var isBeforeRestore: Bool { name == BackupStore.beforeRestoreName }
}

/// The filter's own backups, one a day, the last seven kept, and what was in place before the last restore.
public struct BackupStore: Sendable {
    public let directory: URL
    public static let kept = 7
    /// What was in place before the last restore, so a restore can be undone; the next restore replaces it.
    public static let beforeRestoreName = "GuardDog Before Restore.\(FilterBackup.fileExtension)"

    public init(directory: URL) {
        self.directory = directory
    }

    private static func day(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter.string(from: date)
    }

    /// The backups there are, newest first.
    public func list() -> [BackupInfo] {
        let manager = FileManager.default
        let files = (try? manager.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.fileSizeKey, .creationDateKey])) ?? []
        return files.filter { $0.pathExtension == FilterBackup.fileExtension }.map { url in
            let values = try? url.resourceValues(forKeys: [.fileSizeKey, .creationDateKey])
            return BackupInfo(name: url.lastPathComponent, created: values?.creationDate ?? .distantPast, size: values?.fileSize ?? 0)
        }.sorted { $0.name > $1.name }
    }

    /// Whether there's a backup of the day `now` falls on.
    public func hasBackup(on now: Date) -> Bool {
        FileManager.default.fileExists(atPath: directory.appendingPathComponent(name(for: now)).path)
    }

    func name(for date: Date) -> String { "GuardDog \(Self.day(date)).\(FilterBackup.fileExtension)" }

    /// Writes the day's backup (again, when there is one), and lets go of all but the newest seven.
    public func write(_ backup: FilterBackup, now: Date) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try backup.encoded().write(to: directory.appendingPathComponent(name(for: now)), options: [.atomic])
        for old in list().filter({ !$0.isBeforeRestore }).dropFirst(Self.kept) {
            try? FileManager.default.removeItem(at: directory.appendingPathComponent(old.name))
        }
    }

    /// Keeps what's in place before a restore replaces it; it doesn't count among the seven.
    public func writeBeforeRestore(_ backup: FilterBackup) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try backup.encoded().write(to: directory.appendingPathComponent(Self.beforeRestoreName), options: [.atomic])
    }

    public func read(_ name: String) throws -> FilterBackup {
        // Only a backup's own name: nothing outside the folder.
        guard !name.contains("/"), name.hasSuffix("." + FilterBackup.fileExtension) else { throw BackupError.noSuchBackup }
        let url = directory.appendingPathComponent(name)
        guard let data = try? Data(contentsOf: url) else { throw BackupError.noSuchBackup }
        return try FilterBackup.read(data)
    }
}
