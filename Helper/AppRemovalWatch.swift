import Foundation
import os

/// Watches GuardDog's app, which GuardDog Helper is inside, so the helper goes once the app does: moved to the Trash or
/// deleted, GuardDog takes its helper, and the shield in the menu bar, with it. The launch agent then doesn't open the
/// helper again: it keeps the helper open only while the helper is at its place in /Applications. An installer putting a
/// new version where the app was isn't taken for that: the helper waits a little for the new copy to appear, then watches
/// it instead. Neither is moving the app to another folder, where the helper watches it all the same.
/// Not isolated to the main actor, unlike the rest of the helper: it works on its own queue.
nonisolated final class AppRemovalWatch: @unchecked Sendable {
    /// The app a helper is inside: `Something.app/Contents/Library/LoginItems/Something Helper.app`.
    static func enclosingApp(of helper: URL = Bundle.main.bundleURL) -> URL {
        helper.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    }

    /// Whether something is in a Trash: the person's own, or one on another disk.
    static func isInTrash(_ url: URL) -> Bool {
        url.standardizedFileURL.pathComponents.contains { $0 == ".Trash" || $0 == ".Trashes" }
    }

    /// How long the helper waits for a new copy where the app was, before taking the app as deleted.
    static let replacementWait: Duration = .seconds(30)

    private let bundleIdentifier: String
    private let gone: @MainActor () -> Void
    private let queue = DispatchQueue(label: "AppRemovalWatch")
    private let log = Logger(subsystem: Bundle.main.bundleIdentifier ?? "AppRemovalWatch", category: "AppRemovalWatch")
    /// Where the app is, as far as the watch knows. Read and changed only on `queue`.
    private var app: URL
    private var source: DispatchSourceFileSystemObject?
    private var done = false

    /// Calls `gone` once, on the main actor, when the app at `app` is in a Trash or deleted. `bundleIdentifier` is the
    /// app's, which tells a new version put in its place from something else.
    init(app: URL, bundleIdentifier: String, gone: @escaping @MainActor () -> Void) {
        self.app = app.standardizedFileURL
        self.bundleIdentifier = bundleIdentifier
        self.gone = gone
    }

    func start() {
        queue.async { [self] in
            if Self.isInTrash(app) { finish("is in the Trash") } else { watch() }
        }
    }

    private func watch() {
        source?.cancel()
        source = nil
        let descriptor = open(app.path, O_EVTONLY)
        guard descriptor >= 0 else {
            // Nothing to watch where the app should be: it was deleted before the helper started, or is being replaced.
            waitForReplacement()
            return
        }
        let source = DispatchSource.makeFileSystemObjectSource(fileDescriptor: descriptor, eventMask: [.delete, .rename, .revoke], queue: queue)
        source.setEventHandler { [weak self] in self?.check(descriptor) }
        source.setCancelHandler { close(descriptor) }
        self.source = source
        source.resume()
    }

    /// Something happened to the app's folder: it was moved, deleted, or put back.
    private func check(_ descriptor: Int32) {
        guard !done else { return }
        let now = Self.path(of: descriptor).map { URL(fileURLWithPath: $0).standardizedFileURL }
        if let now, Self.isInTrash(now) {
            finish("was moved to the Trash")
            return
        }
        if let now, now.path != app.path, !Self.isDeleted(descriptor), FileManager.default.fileExists(atPath: now.path) {
            log.info("The app moved to \(now.path, privacy: .public): watching it there")
            app = now
            watch()
            return
        }
        if !Self.isDeleted(descriptor), let now, now.path == app.path {
            // Renamed and put back, or a change that leaves it where it was.
            return
        }
        waitForReplacement()
    }

    /// The app's folder is gone from where it was: an installer may be putting a new version there, so the helper waits
    /// for it before taking the app as deleted.
    private func waitForReplacement() {
        source?.cancel()
        source = nil
        poll(until: ContinuousClock.now + Self.replacementWait)
    }

    private func poll(until deadline: ContinuousClock.Instant) {
        guard !done else { return }
        if Self.isApp(at: app, identifier: bundleIdentifier) {
            log.info("A copy of the app is back at \(self.app.path, privacy: .public): watching it")
            watch()
        } else if ContinuousClock.now >= deadline {
            finish("was deleted")
        } else {
            queue.asyncAfter(deadline: .now() + 1) { [self] in poll(until: deadline) }
        }
    }

    private func finish(_ what: String) {
        guard !done else { return }
        done = true
        source?.cancel()
        source = nil
        log.info("The app \(what, privacy: .public): the helper quits")
        let gone = gone
        DispatchQueue.main.async { MainActor.assumeIsolated { gone() } }
    }

    /// Where an open folder is now, or nil when macOS can't say.
    private static func path(of descriptor: Int32) -> String? {
        var buffer = [CChar](repeating: 0, count: Int(MAXPATHLEN))
        guard fcntl(descriptor, F_GETPATH, &buffer) != -1 else { return nil }
        let bytes = buffer.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }
        return String(decoding: bytes, as: UTF8.self)
    }

    /// Whether an open folder was deleted: no name leads to it any more.
    private static func isDeleted(_ descriptor: Int32) -> Bool {
        var info = stat()
        guard fstat(descriptor, &info) == 0 else { return true }
        return info.st_nlink == 0
    }

    /// Whether there's an app with this bundle identifier at `url`. Read from its Info.plist each time: `Bundle` would
    /// remember the copy that was there before.
    private static func isApp(at url: URL, identifier: String) -> Bool {
        let info = NSDictionary(contentsOf: url.appendingPathComponent("Contents/Info.plist"))
        return info?["CFBundleIdentifier"] as? String == identifier
    }
}
