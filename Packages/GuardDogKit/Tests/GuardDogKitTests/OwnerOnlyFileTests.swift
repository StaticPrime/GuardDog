import Foundation
import Testing
@testable import GuardDogKit

/// The files GuardDog writes where a person chooses (captures, rule files, backups): their owner's alone from the
/// moment they exist, under the umask most Macs have, and when they're saved over a file anyone could read.
@Suite(.serialized) struct OwnerOnlyFileTests {
    /// A file's permissions (0o644), or nil when there's none.
    static func permissions(_ path: String) -> Int? {
        (try? FileManager.default.attributesOfItem(atPath: path)[.posixPermissions] as? NSNumber)?.map(\.intValue)
    }

    static func inode(_ path: String) -> Int? {
        (try? FileManager.default.attributesOfItem(atPath: path)[.systemFileNumber] as? NSNumber)?.map(\.intValue)
    }

    /// A file anyone can read, with something in it, as a person might choose to save over.
    static func readableByAnyone(_ path: String, _ text: String = "what was there") {
        FileManager.default.createFile(atPath: path, contents: Data(text.utf8), attributes: [.posixPermissions: 0o644])
    }

    /// Runs `body` under the umask most Macs have (022), which leaves a file made the usual way readable by everyone.
    static func underUsualUmask<Value>(_ body: () async throws -> Value) async rethrows -> Value {
        let before = umask(0o022)
        defer { umask(before) }
        return try await body()
    }

    @Test("a new file is its owner's alone before anything is written, where a file made the usual way is everyone's")
    func newFile() async throws {
        let folder = ToolHarness.folder()
        let file = folder.appendingPathComponent("Safari Traffic.pcap").path
        let usual = folder.appendingPathComponent("usual").path
        try await Self.underUsualUmask {
            let handle = try OwnerOnlyFile.create(atPath: file)
            #expect(Self.permissions(file) == 0o600)
            try handle.write(contentsOf: Data("pcap".utf8))
            try handle.close()
            FileManager.default.createFile(atPath: usual, contents: Data())
        }
        #expect(Self.permissions(file) == 0o600 && FileManager.default.contents(atPath: file) == Data("pcap".utf8))
        #expect(Self.permissions(usual) == 0o644, "the umask the test runs under leaves the usual way readable")
    }

    @Test("a file anyone could read, saved over, is made again: owner-only, without what it had, and not what someone who had it open reads")
    func savedOver() async throws {
        let file = ToolHarness.folder().appendingPathComponent("GuardDog Backup.guarddogbackup").path
        Self.readableByAnyone(file)
        let before = Self.inode(file)
        let reader = try #require(FileHandle(forReadingAtPath: file))
        defer { try? reader.close() }
        try await Self.underUsualUmask {
            let handle = try OwnerOnlyFile.create(atPath: file)
            #expect(Self.permissions(file) == 0o600 && FileManager.default.contents(atPath: file)?.isEmpty == true)
            try handle.close()
            try OwnerOnlyFile.write(Data("rules".utf8), to: URL(fileURLWithPath: file))
        }
        #expect(Self.permissions(file) == 0o600 && FileManager.default.contents(atPath: file) == Data("rules".utf8))
        #expect(Self.inode(file) != before)
        #expect(try reader.readToEnd() == Data("what was there".utf8), "the file it had open, not the new one")
    }

    @Test("in a folder where the file can't be made again, it's made owner-only where it is, then emptied")
    func inPlace() async throws {
        let folder = ToolHarness.folder()
        let file = folder.appendingPathComponent("capture.pcap").path
        Self.readableByAnyone(file)
        let before = Self.inode(file)
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: folder.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: folder.path) }
        try await Self.underUsualUmask { try OwnerOnlyFile.write(Data("new".utf8), to: URL(fileURLWithPath: file)) }
        #expect(Self.permissions(file) == 0o600 && FileManager.default.contents(atPath: file) == Data("new".utf8))
        #expect(Self.inode(file) == before)
    }

    @Test("a file that can't be written says why, as Foundation would; under sudo a file is for the person who ran it")
    func failuresAndOwners() throws {
        let missing = URL(fileURLWithPath: "/no/such/folder/x.pcap")
        let error = #expect(throws: CocoaError.self) { try OwnerOnlyFile.write(Data(), to: missing) }
        #expect(error?.code == .fileNoSuchFile && error?.localizedDescription == "The folder “folder” doesn’t exist.")
        #expect(throws: CocoaError.self) { _ = try OwnerOnlyFile.create(atPath: ToolHarness.folder().path) }

        typealias Owner = OwnerOnlyFile.Owner
        #expect(Owner.sudoer(userID: 0, variables: ["SUDO_UID": "501", "SUDO_GID": "20"]) == Owner(userID: 501, groupID: 20))
        #expect(Owner.sudoer(userID: 501, variables: ["SUDO_UID": "501", "SUDO_GID": "20"]) == nil, "only root gives files away")
        #expect(Owner.sudoer(userID: 0, variables: [:]) == nil, "root itself, not through sudo")
        #expect(Owner.sudoer(userID: 0, variables: ["SUDO_UID": "0", "SUDO_GID": "0"]) == nil)
    }

    @Test("guarddog's captures, backups and exported rules are their owner's alone, saved over a file anyone could read or not")
    func commandLineFiles() async throws {
        let folder = ToolHarness.folder()
        let capture = folder.appendingPathComponent("safari.pcap").path
        let fresh = folder.appendingPathComponent("fresh.pcap").path
        let backup = folder.appendingPathComponent("b.guarddogbackup").path
        let rules = folder.appendingPathComponent("rules.guarddogrules").path
        for path in [capture, backup, rules] { Self.readableByAnyone(path) }
        try await Self.underUsualUmask {
            for line in ["capture Safari --file '\(capture)' --for 0.2s", "capture Safari --file '\(fresh)' --for 0.2s", "backup '\(backup)'",
                         "rules export '\(rules)'"] {
                // A sample each: a capture takes the events of the sample it runs on.
                let run = await ToolHarness.run(line, sample: ToolSystem.sample())
                #expect(run.status == 0, "\(line): \(run.error)")
            }
        }
        for path in [capture, fresh, backup, rules] {
            #expect(Self.permissions(path) == 0o600, "\(path)")
            #expect(FileManager.default.contents(atPath: path)?.range(of: Data("what was there".utf8)) == nil, "\(path)")
        }
        #expect(try ToolSystem.packets(capture).isEmpty && (try? FilterBackup.read(Data(contentsOf: URL(fileURLWithPath: backup)))) != nil)
    }
}
