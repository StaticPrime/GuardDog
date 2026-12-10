import AppKit
import GuardDogKit
import os

/// GuardDog Helper's update check. GuardDog Helper asks GitHub whether there's a newer version of GuardDog as it starts,
/// which is when you log in, then a day after GitHub last answered, and on waking when that day went by while the Mac
/// slept (`UpdateSchedule`). A newer version shows at the top of the panel, and GuardDog's app, if it's open, is told so
/// it shows its banner. A day's check also asks whether to install it, one question at a time; Not Now leaves it to the
/// next day's check. Check for Updates…, in the panel's menu, checks at once: it asks about a new version, and otherwise
/// says GuardDog is up to date, or that GitHub didn't answer. Installing is the app's work: Update opens it at
/// `guarddog://update`.
///
/// A copy from the App Store, or one not signed by its developer, doesn't check. Debug builds, sample runs included,
/// check only the feed given with `-UpdateFeedURL <url>`; `-UpdateInterval <seconds>` makes the day that long,
/// `-UpdateDailyCheck YES` makes every check a day's, so the first one asks, and `-GDCheckForUpdates YES` checks as
/// Check for Updates… does.
@Observable
@MainActor
final class HelperUpdates: NSObject {
    /// Where the check reads `update.json`, and the hosts its installer may come from.
    struct Feed {
        let manifest: URL
        let trustedHosts: Set<String>
    }

    /// What GitHub said.
    enum Answer: Equatable {
        case newer(String)
        case upToDate
        case unanswered(String)
    }

    /// The newer version the last check found, shown at the top of the panel.
    private(set) var available: String?
    /// Whether Check for Updates… is waiting for GitHub's answer: the menu says it's checking.
    private(set) var isCheckingNow = false
    /// The question about installing it, while it's open.
    @ObservationIgnored private(set) var prompt: NSAlert?
    /// What Check for Updates… found when there's nothing to install (up to date, or no answer), while it's shown.
    @ObservationIgnored private(set) var notice: NSAlert?
    /// Opens GuardDog's app at `guarddog://update`. Set by GuardDog Helper.
    @ObservationIgnored var onInstall: (() -> Void)?

    @ObservationIgnored private let feed: Feed?
    @ObservationIgnored private var schedule: UpdateSchedule
    @ObservationIgnored private var timer: Timer?
    @ObservationIgnored private var isChecking = false
    @ObservationIgnored private var started = false
    @ObservationIgnored private let log = Logger(subsystem: GuardDogBundles.helperIdentifier, category: "Updates")

    /// A session that keeps nothing (no cache, no cookies), and waits a while for the network: at login, and on waking,
    /// the Mac may not be on one yet.
    @ObservationIgnored private lazy var session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.requestCachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        configuration.httpCookieStorage = nil
        configuration.urlCache = nil
        configuration.waitsForConnectivity = true
        configuration.timeoutIntervalForRequest = 30
        configuration.timeoutIntervalForResource = 5 * 60
        return URLSession(configuration: configuration)
    }()

    override init() {
        var schedule = UpdateSchedule()
        #if DEBUG
        let interval = HelperDebug.defaults.double(forKey: "UpdateInterval")
        if interval > 0 { schedule = UpdateSchedule(interval: interval) }
        #endif
        self.schedule = schedule
        feed = Self.findFeed()
        super.init()
    }

    /// GuardDog's app: the one GuardDog Helper is inside.
    private static var app: URL { FilterConnection.appBundleURL }

    /// The version of GuardDog installed, read afresh each time, as an update may have replaced it since GuardDog Helper
    /// started. Where the sandbox can't read GuardDog's app (a build outside the Applications folder), GuardDog Helper's
    /// own version, which is built with it.
    static var installedVersion: String? {
        let info = NSDictionary(contentsOf: app.appendingPathComponent("Contents/Info.plist"))
        return info?["CFBundleShortVersionString"] as? String ?? Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
    }

    private static func findFeed() -> Feed? {
        let log = Logger(subsystem: GuardDogBundles.helperIdentifier, category: "Updates")
        #if DEBUG
        guard let feed = HelperDebug.defaults.string(forKey: "UpdateFeedURL").flatMap(URL.init(string:)), let host = feed.host() else {
            log.info("Copies built for debugging check for updates only with -UpdateFeedURL")
            return nil
        }
        return Feed(manifest: feed, trustedHosts: [host.lowercased(), "github.com"])
        #else
        let app = Self.app
        guard app.pathExtension == "app" else {
            log.info("GuardDog Helper isn’t inside GuardDog’s app, so it doesn’t check for updates")
            return nil
        }
        if FileManager.default.fileExists(atPath: app.appendingPathComponent("Contents/_MASReceipt/receipt").path) {
            log.info("The App Store keeps this copy up to date")
            return nil
        }
        guard let team = CodeIdentityResolver.ownTeamID, GuardDogBundles.isTeamID(team) else {
            log.info("This copy wasn’t signed by its developer, so it doesn’t check for updates")
            return nil
        }
        let info = NSDictionary(contentsOf: app.appendingPathComponent("Contents/Info.plist"))
        guard let feed = (info?["PuggleUpdateURL"] as? String).flatMap(URL.init(string:)) else {
            log.info("This copy doesn’t know where its updates come from")
            return nil
        }
        return Feed(manifest: feed, trustedHosts: ["github.com"])
        #endif
    }

    /// Whether this copy checks for updates at all.
    var checks: Bool { feed != nil }

    // MARK: Checking

    /// The check as GuardDog Helper starts, and the ones after it.
    func start() {
        guard !started, feed != nil else { return }
        started = true
        // Timers stand still while the Mac sleeps: waking makes up for a day that went by meanwhile.
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.woke() }
        }
        check()
    }

    private func woke() {
        if schedule.isDue(at: Date()) { check() } else { scheduleNext() }
    }

    /// Check for Updates…, in the panel's menu: a check now, whose answer is always told. A check on its way already
    /// (the day's, say) gives its answer as this one's.
    func checkNow() {
        guard feed != nil else { return }
        isCheckingNow = true
        // A question or a word from an earlier check makes way for this one's.
        closeNotice()
        if !isChecking { check() }
    }

    private func check() {
        guard let feed, !isChecking else { return }
        guard let installed = Self.installedVersion else {
            log.error("GuardDog’s version couldn’t be read, so there’s nothing to compare a release with")
            if isCheckingNow { checked(.unanswered("no installed version"), kind: .manual) }
            return
        }
        isChecking = true
        timer?.invalidate()
        let session = session
        Task {
            let answer = await Self.ask(session, feed: feed, installed: installed)
            isChecking = false
            // Check for Updates… asked while this check was on its way: its answer is told.
            var kind = isCheckingNow ? .manual : schedule.kind
            #if DEBUG
            if HelperDebug.defaults.bool(forKey: "UpdateDailyCheck"), kind != .manual { kind = .daily }
            #endif
            checked(answer, kind: kind)
        }
    }

    nonisolated private static func ask(_ session: URLSession, feed: Feed, installed: String) async -> Answer {
        do {
            let (data, response) = try await session.data(from: feed.manifest)
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            guard status == 200 else { return .unanswered("HTTP \(status)") }
            let newer = try UpdateCheck.newerVersion(in: data, over: installed, trustedHosts: feed.trustedHosts)
            return newer.map(Answer.newer) ?? .upToDate
        } catch {
            return .unanswered(String(describing: error))
        }
    }

    /// What a check of `kind` found: the panel shows a newer version (or none), GuardDog's app is told, and a day's check
    /// asks whether to install it. Then the next check is set.
    func checked(_ answer: Answer, kind: UpdateSchedule.Kind) {
        let now = Date()
        if kind == .manual { isCheckingNow = false }
        switch answer {
        case let .unanswered(reason):
            log.info("No update information: \(reason, privacy: .public)")
            schedule.failed(at: now)
            if kind == .manual { tell("GuardDog couldn’t check for a new version", "GitHub didn’t answer just now. Try again in a little while.") }
        case .upToDate:
            log.info("GuardDog is up to date")
            schedule.answered(at: now)
            available = nil
            // Updated meanwhile (from GuardDog's banner, say): a question still open is put away.
            closePrompt()
            if kind == .manual {
                let version = Self.installedVersion.map { ", \($0)" } ?? ""
                tell("GuardDog is up to date", "You have the newest version\(version).")
            }
        case let .newer(version):
            log.info("GuardDog \(version, privacy: .public) is available")
            schedule.answered(at: now)
            available = version
            // GuardDog's app, if it's open, checks too and shows its banner. (Not for answers the self-check makes up.)
            if feed != nil {
                DistributedNotificationCenter.default().postNotificationName(UpdateSchedule.foundNotification, object: nil, userInfo: nil,
                                                                             deliverImmediately: true)
            }
            if UpdateSchedule.response(to: kind, found: true, isAsking: prompt != nil) == .ask {
                if let prompt, prompt.messageText == Self.question(version) { present(prompt.window) } else { closePrompt(); ask(version) }
            }
        }
        if started { scheduleNext() }
    }

    private func scheduleNext() {
        timer?.invalidate()
        let next = schedule.nextCheck ?? Date()
        let timer = Timer(fire: next, interval: 0, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.check() }
        }
        timer.tolerance = min(60, schedule.interval / 10)
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    // MARK: Asking

    /// Asks whether to install `version`, in front of every app. The question doesn't stop GuardDog Helper: connection
    /// alerts still show, and can be answered, while it waits for an answer.
    private func ask(_ version: String) {
        guard prompt == nil else { return }
        let alert = NSAlert()
        alert.messageText = Self.question(version)
        let installed = Self.installedVersion.map { "You have GuardDog \($0). " } ?? ""
        alert.informativeText = installed + "GuardDog keeps your Mac’s connections in check, so it’s worth keeping it up to date. "
            + "macOS asks for your password to install the new version."
        alert.icon = NSWorkspace.shared.icon(forFile: Self.app.path)
        let update = alert.addButton(withTitle: "Update")
        update.target = self
        update.action = #selector(promptUpdate(_:))
        let later = alert.addButton(withTitle: "Not Now")
        later.keyEquivalent = "\u{1b}"
        later.target = self
        later.action = #selector(promptNotNow(_:))
        prompt = alert
        present(alert)
    }

    private static func question(_ version: String) -> String { "GuardDog \(version) is available" }

    /// Says what Check for Updates… found when there's nothing to install, with OK.
    private func tell(_ message: String, _ detail: String) {
        closeNotice()
        let alert = NSAlert()
        alert.messageText = message
        alert.informativeText = detail
        alert.icon = NSWorkspace.shared.icon(forFile: Self.app.path)
        let ok = alert.addButton(withTitle: "OK")
        ok.target = self
        ok.action = #selector(noticeOK(_:))
        notice = alert
        present(alert)
    }

    /// Shows a question or a word in front of every app. It doesn't stop GuardDog Helper: connection alerts still show,
    /// and can be answered, while it waits.
    private func present(_ alert: NSAlert) {
        alert.layout()
        let window = alert.window
        // GuardDog Helper has no Dock icon to bring it back by: it stays in front, on every Space.
        window.level = .floating
        window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        window.hidesOnDeactivate = false
        window.isReleasedWhenClosed = false
        window.center()
        present(window)
        #if DEBUG
        HelperDebug.snapshotPromptIfRequested(window)
        #endif
    }

    private func present(_ window: NSWindow) {
        var takesFocus = true
        #if DEBUG
        // Sample runs leave the person's work in front of them: it shows without taking the keyboard.
        takesFocus = !HelperDebug.usesSampleData
        #endif
        if takesFocus {
            NSApp.activate()
            window.makeKeyAndOrderFront(nil)
        }
        window.orderFrontRegardless()
    }

    @objc private func noticeOK(_ sender: Any?) {
        closeNotice()
    }

    private func closeNotice() {
        notice?.window.orderOut(nil)
        notice = nil
    }

    @objc private func promptUpdate(_ sender: Any?) {
        closePrompt()
        install()
    }

    @objc private func promptNotNow(_ sender: Any?) {
        log.info("Not now: asked again at the next day’s check")
        closePrompt()
    }

    private func closePrompt() {
        prompt?.window.orderOut(nil)
        prompt = nil
    }

    /// Update, in the question or the panel: GuardDog's app opens and installs the new version.
    func install() {
        closePrompt()
        onInstall?()
    }

    #if DEBUG
    /// The question's buttons, for the self-check: Update or Not Now.
    func answerPrompt(update: Bool) {
        if update { promptUpdate(nil) } else { promptNotNow(nil) }
    }

    /// The word's OK, for the self-check.
    func dismissNotice() {
        noticeOK(nil)
    }

    /// Check for Updates… as clicked while there's no update information to read (sample runs): the answer comes as
    /// `checked(_:kind: .manual)` brings it.
    func beginCheckingNow() {
        isCheckingNow = true
        closeNotice()
    }
    #endif
}

#if DEBUG
extension HelperDebug {
    /// `-GDSnapshotPrompt <file name>`: the update question drawn to a PNG in the temporary folder as it opens (printed too,
    /// with `-GDSnapshotPrint YES`), then GuardDog Helper quits.
    static func snapshotPromptIfRequested(_ window: NSWindow) {
        guard let name = defaults.string(forKey: "GDSnapshotPrompt") else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
            guard let view = window.contentView?.superview ?? window.contentView else { return }
            view.layoutSubtreeIfNeeded()
            write(view, to: name)
        }
    }
}
#endif
