import Foundation

/// The files GuardDog writes where a person chooses, holding what their programs did or the rules about them: traffic
/// captures, rule files and backups. Each can be read and written by its owner alone (0600) from the moment it
/// exists, whatever the umask, so no one else signed in to the Mac can read it, even in a folder they can open.
///
/// A file already there is removed and made again, rather than written over: it would keep the permissions it had, and
/// anyone who had it open would read what's written next. Where it can't be removed (a folder someone else owns, with
/// the file still writable), it's made owner-only first, then emptied. A file that can't be made owner-only (one
/// someone else owns) isn't written at all.
public enum OwnerOnlyFile {
    /// Read and write for the file's owner; nothing for anyone else.
    public static let permissions: mode_t = 0o600

    /// Who a file belongs to, when it's given to someone other than the process writing it.
    public struct Owner: Equatable, Sendable {
        public var userID: uid_t
        public var groupID: gid_t

        public init(userID: uid_t, groupID: gid_t) {
            self.userID = userID
            self.groupID = groupID
        }

        /// The person who ran a command with sudo, from what sudo tells it, so the file is theirs to open; nil when the
        /// command isn't running as root for someone (`userID`: who it runs as).
        public static func sudoer(userID: uid_t, variables: [String: String]) -> Owner? {
            guard userID == 0, let user = variables["SUDO_UID"].flatMap(uid_t.init), user != 0,
                  let group = variables["SUDO_GID"].flatMap(gid_t.init) else { return nil }
            return Owner(userID: user, groupID: group)
        }
    }

    /// Opens the file at `path` to be written from its start, empty and owner-only. `owner`: who it's given to, when
    /// that's possible (only root can give a file away); else it belongs to whoever runs this.
    public static func create(atPath path: String, owner: Owner? = nil) throws -> FileHandle {
        let descriptor = try openEmpty(path)
        if let owner, geteuid() == 0, owner.userID != 0 {
            // Owner-only already, so giving it away shows it to no one else; if it can't be, it stays root's.
            _ = fchown(descriptor, owner.userID, owner.groupID)
        }
        return FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
    }

    /// Writes `data` as the whole of the file at `url`, owner-only. It's written whole in a folder macOS keeps for
    /// replacing files on the same volume, then put in the file's place in one step, as Foundation's atomic writes are:
    /// a write that fails halfway (a full disk) leaves the file that was there, a backup above all. Where it can't be put
    /// in place that way, it's written where it is.
    public static func write(_ data: Data, to url: URL, owner: Owner? = nil) throws {
        if let folder = try? FileManager.default.url(for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: url, create: true) {
            defer { try? FileManager.default.removeItem(at: folder) }
            let staged = folder.appendingPathComponent(url.lastPathComponent)
            let handle = try create(atPath: staged.path, owner: owner)
            do {
                try handle.write(contentsOf: data)
                try handle.synchronize()
                try handle.close()
            } catch {
                try? handle.close()
                throw error
            }
            if rename(staged.path, url.path) == 0 { return }
        }
        let handle = try create(atPath: url.path, owner: owner)
        defer { try? handle.close() }
        try handle.write(contentsOf: data)
    }

    /// A descriptor open for writing on an empty, owner-only file at `path`.
    private static func openEmpty(_ path: String) throws -> Int32 {
        let flags = O_WRONLY | O_CLOEXEC
        // A new file: made with no permissions for anyone else, which the umask can only take more from.
        var descriptor = open(path, flags | O_CREAT | O_EXCL, permissions)
        if descriptor < 0, errno == EEXIST {
            if unlink(path) == 0 || errno == ENOENT {
                // Made again; if something took its place meanwhile, it isn't used.
                descriptor = open(path, flags | O_CREAT | O_EXCL, permissions)
            } else {
                // Written over where it is: made owner-only below before it's emptied. Not through a link.
                descriptor = open(path, flags | O_NOFOLLOW)
            }
        }
        guard descriptor >= 0 else { throw error(errno, path: path) }
        // Exactly 0600 (a umask may have taken the owner's own permissions too), then empty.
        guard fchmod(descriptor, permissions) == 0, ftruncate(descriptor, 0) == 0 else {
            let code = errno
            close(descriptor)
            throw error(code, path: path)
        }
        return descriptor
    }

    /// What went wrong, as Foundation says it for a file that couldn't be saved.
    private static func error(_ code: Int32, path: String) -> CocoaError {
        let kind: CocoaError.Code = switch code {
        case ENOENT, ENOTDIR: .fileNoSuchFile
        case EACCES, EPERM: .fileWriteNoPermission
        case EROFS: .fileWriteVolumeReadOnly
        case ENOSPC, EDQUOT: .fileWriteOutOfSpace
        case EEXIST: .fileWriteFileExists
        default: .fileWriteUnknown
        }
        var info: [String: Any] = [NSFilePathErrorKey: path]
        if let posix = POSIXErrorCode(rawValue: code) { info[NSUnderlyingErrorKey] = POSIXError(posix) }
        if kind == .fileNoSuchFile {
            let folder = URL(fileURLWithPath: path).deletingLastPathComponent().lastPathComponent
            info[NSLocalizedDescriptionKey] = "The folder “\(folder)” doesn’t exist."
        }
        return CocoaError(kind, userInfo: info)
    }
}
