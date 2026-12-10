#if DEBUG
import AppKit
import GuardDogKit

/// The self-test's checks of Settings ▸ Security and uninstalling: the administrator lock as the app meets it (asking,
/// unlocking, locking again, a closed dialog), and Help ▸ Uninstall GuardDog…, against the sample filter. A stand-in
/// takes the administrator dialog's place.
extension SelfTest {
    /// Counts the administrator dialogs, and answers them as an administrator would, or closes them.
    @MainActor
    final class StandInAdministrator {
        var asked: [String] = []
        var closes = false

        func install(on state: FilterState) {
            state.askAdministrator = { [self] prompt, body in
                asked.append(prompt)
                if closes { throw AdminAuthorization.Canceled() }
                try await body(Data("administrator".utf8))
            }
        }
    }

    static func checkSecurity(_ app: AppModel, _ controller: MainWindowController) async {
        let state = app.state
        let original = state.askAdministrator
        let administrator = StandInAdministrator()
        administrator.install(on: state)
        defer { state.askAdministrator = original }

        do {
            try await state.change { $0.security.locksRules = true }
            check("turning the lock on asks an administrator, saying why", administrator.asked == [ChangeKind.security.prompt], administrator.asked.joined(separator: " | "))
            check("the lock is on, and the administrator's say-so lasts a while", state.settings.security.locksRules && state.isUnlocked)
            let mode = state.settings.mode
            try await state.change { $0.mode = mode == .ask ? .allowSilently : .ask }
            try await state.change { $0.mode = mode }
            check("what isn't locked changes without asking", administrator.asked.count == 1)

            await state.lockNow()
            check("Lock Now locks at once", !state.isUnlocked && state.unlockedUntil == nil)
            let rule = Rule(process: .any, direction: .outgoing, remote: .hosts(["locked.example"]), action: .deny)
            try await state.add([rule])
            let added = await waitFor { state.rule(rule.id) != nil }
            check("a locked change asks an administrator, then goes through", administrator.asked.last == ChangeKind.rules.prompt
                  && administrator.asked.count == 2 && added)
            try await state.delete([rule.id])
            let deleted = await waitFor { state.rule(rule.id) == nil }
            check("while unlocked, the next locked change doesn't ask again", administrator.asked.count == 2 && deleted)

            await state.lockNow()
            administrator.closes = true
            var closed = false
            do { try await state.add([rule]) } catch is AdminAuthorization.Canceled { closed = true }
            check("closing the administrator dialog changes nothing", closed && state.rule(rule.id) == nil)
            check("a closed dialog has something to say if it's shown", !(AdminAuthorization.Canceled().errorDescription ?? "").isEmpty)
            administrator.closes = false

            let once = await state.refreshAccessValue()
            check("the filter says whether this client is unlocked", once == nil)
            try await state.change { $0.security = SecuritySettings() }
            check("turning the lock off needs an administrator too", administrator.asked.last == ChangeKind.security.prompt
                  && !state.settings.security.isLocking)
        } catch {
            check("the administrator lock works", false, error.localizedDescription)
        }

        SettingsWindowController.show(app, pane: .security)
        let settings = NSApp.windows.first { $0.identifier?.rawValue == "GuardDogSettings" }
        let tabs = settings?.contentViewController as? NSTabViewController
        check("Settings ▸ Security opens", settings?.isVisible == true && tabs?.tabViewItems[tabs?.selectedTabViewItemIndex ?? 0].label == "Security")
        await checkCommandLineSection(tabs?.tabViewItems[SettingsWindowController.Pane.security.rawValue].viewController?.view)
        settings?.close()
        check("the install command links the tool from inside GuardDog", SecuritySettingsPane.installCommand.contains("Contents/Helpers/guarddog")
              && SecuritySettingsPane.installCommand.hasSuffix("/usr/local/bin/guarddog"))

        check("macOS's own programs come with a note on what they're for, from inside GuardDog",
              ProcessNotes.count >= 150 && ProcessNotes.note(for: SampleTraffic.mDNSResponder) != nil && ProcessNotes.note(for: SampleTraffic.syncTool) == nil)

        let help = NSApp.mainMenu?.items.first { $0.submenu?.title == "Help" }?.submenu
        let uninstall = help?.items.first { $0.action == #selector(AppDelegate.uninstallGuardDog(_:)) }
        check("Help ▸ Uninstall GuardDog… is there, without a key equivalent", uninstall?.title == "Uninstall GuardDog…" && uninstall?.keyEquivalent == "")
    }

    /// Settings ▸ Security's Command Line section: the switch that lets the guarddog command make changes without
    /// asking, the footer saying it asks otherwise, and the line that puts it in place, shown only while
    /// /usr/local/bin/guarddog doesn't lead to this GuardDog's tool (a sample run's never does: it isn't in
    /// /Applications).
    static func checkCommandLineSection(_ pane: NSView?) async {
        let tool = "/Applications/GuardDog.app/Contents/Helpers/guarddog"
        check("the command's install line shows unless /usr/local/bin/guarddog leads to this GuardDog’s tool",
              SecuritySettingsPane.isLink(to: tool, destination: tool)
                  && SecuritySettingsPane.isLink(to: tool, destination: "../../../Applications/GuardDog.app/Contents/Helpers/guarddog")
                  && !SecuritySettingsPane.isLink(to: tool, destination: nil)
                  && !SecuritySettingsPane.isLink(to: tool, destination: "/Users/someone/Applications/GuardDog.app/Contents/Helpers/guarddog"))
        var info = stat()
        let isLink = lstat(SecuritySettingsPane.linkPath, &info) == 0 && (info.st_mode & S_IFMT) == S_IFLNK
        let destination = try? FileManager.default.destinationOfSymbolicLink(atPath: SecuritySettingsPane.linkPath)
        check("GuardDog can read where /usr/local/bin/guarddog leads, in its sandbox", !isLink || destination != nil,
              "a link: \(isLink), leads to \(destination ?? "nothing")")

        guard let pane else {
            check("Settings ▸ Security’s Command Line section shows", false)
            return
        }
        let heardAlready = asksLikeVoiceOver(true)
        defer { asksLikeVoiceOver(heardAlready) }
        let shown = await waitFor(3) {
            let texts = heardTexts(in: pane)
            let says = { (text: String) in texts.contains { $0.contains(text) } }
            return says(SecuritySettingsPane.commandLineToggle) && says(SecuritySettingsPane.commandLineFooter) && !says("Allow the guarddog command")
                && says(SecuritySettingsPane.installIntro) == !SecuritySettingsPane.isInstalled
        }
        check("Settings ▸ Security lets the guarddog command make changes without asking, says it asks otherwise, and offers the install line "
              + "while /usr/local/bin/guarddog doesn’t lead to this GuardDog", shown,
              heardTexts(in: pane).filter { $0.localizedCaseInsensitiveContains("guarddog") }.joined(separator: " | "))
    }

    /// Takes the place of removing GuardDog Helper's launch agent, which sample runs don't have: counts the times it's
    /// asked, keeps what the administrator stand-in had been asked by then, and fails as it's told to.
    @MainActor
    final class StandInRemover {
        let administrator: StandInAdministrator
        var asked: [[String]] = []
        var failure: (any Error)?

        init(administrator: StandInAdministrator) { self.administrator = administrator }

        func remove() async throws {
            asked.append(administrator.asked)
            if let failure { throw failure }
        }
    }

    /// Last of all: it takes the sample filter away, and GuardDog Helper's launch agent, as a stand-in acts it out.
    static func checkUninstall(_ app: AppModel) async {
        let administrator = StandInAdministrator()
        administrator.install(on: app.state)
        await app.state.lockNow()
        let remover = StandInRemover(administrator: administrator)
        check("sample runs leave GuardDog Helper’s launch agent alone", Uninstaller(app: app).removeHelper == nil)

        remover.failure = CancellationError()
        let closed = await Uninstaller(app: app, removeHelper: remover.remove).run(erasing: false)
        check("closing the password dialog for GuardDog Helper stops uninstalling: nothing more is removed",
              closed == nil && remover.asked.count == 1 && app.setup.link != nil, "\(remover.asked.count) asked")
        remover.failure = nil

        let outcome = await Uninstaller(app: app) {
            try await remover.remove()
            app.helper.pretend(.notInstalled)
        }.run(erasing: true)
        check("uninstalling deletes the rules with an administrator's say-so", outcome?.erased == true && administrator.asked == [ChangeKind.erasing.prompt],
              administrator.asked.joined(separator: " | "))
        check("uninstalling removes everything it should", outcome?.problems.isEmpty == true, outcome?.problems.joined(separator: " ") ?? "canceled")
        check("the network filter is gone and not reconnected", app.setup.state == .notInstalled && app.setup.link == nil)
        check("GuardDog Helper is removed, once the rules are deleted", remover.asked.count == 2 && remover.asked.last == [ChangeKind.erasing.prompt]
              && app.helper.status == .notInstalled, "\(remover.asked), \(app.helper.status)")
        check("the DNS proxy is out of macOS's settings", app.dnsProxy.standing == .off)

        remover.failure = HelperAgentRemover.Failure(errorDescription: "The self-test says no.")
        let failed = await Uninstaller(app: app, removeHelper: remover.remove).run(erasing: false)
        check("a GuardDog Helper that couldn’t be removed is named among the problems",
              failed?.problems.first == "GuardDog Helper is still installed: The self-test says no.", failed?.problems.joined(separator: " ") ?? "canceled")
    }

    /// Settings ▸ General's GuardDog Helper section, as each status shows it (the sample pretends each in turn): read only,
    /// with a warning while the helper isn't running as it should, the way to Login Items where it's switched back on, and
    /// the line saying only uninstalling GuardDog removes it. Menu Bar and Notifications say so while it isn't running.
    static func checkHelperRow(_ app: AppModel) async {
        let heardAlready = asksLikeVoiceOver(true)
        defer {
            app.helper.pretend(.running)
            asksLikeVoiceOver(heardAlready)
        }
        let button = "Open Login Items Settings"
        let warnings = HelperRegistration.Status.allCases.compactMap(\.warning)
        let paneView = { (pane: SettingsWindowController.Pane) -> NSView? in
            SettingsWindowController.show(app, pane: pane)
            let window = NSApp.windows.first { $0.identifier?.rawValue == "GuardDogSettings" }
            return (window?.contentViewController as? NSTabViewController)?.tabViewItems[pane.rawValue].viewController?.view
        }
        guard let general = paneView(.general) else {
            check("Settings ▸ General opens", false)
            return
        }
        for status in HelperRegistration.Status.allCases {
            app.helper.pretend(status)
            let shown = await waitFor(3) {
                let texts = heardTexts(in: general)
                let says = { (text: String) in texts.contains { $0.contains(text) } }
                return says(status.title) && says(HelperRegistration.explanation) && !says("Open GuardDog Helper at login")
                    && warnings.allSatisfy { says($0) == ($0 == status.warning) } && says(button) == status.offersLoginItems
            }
            let what = switch status {
            case .running: "and nothing to do"
            case .switchedOff: "a warning, and the way to switch it on again in Login Items"
            case .notRunning: "a note that macOS opens it again, and the way to Login Items"
            case .notInstalled: "a note to install GuardDog with its installer"
            }
            check("Settings ▸ General shows GuardDog Helper’s status, with no switch, and that only uninstalling removes it: \(status.title), \(what)",
                  shown, heardTexts(in: general).filter { !$0.isEmpty }.prefix(40).joined(separator: " | "))
        }

        let notes: [(SettingsWindowController.Pane, String)] = [
            (.menuBar, "GuardDog Helper isn’t running, so GuardDog isn’t in the menu bar"),
            (.notifications, "GuardDog Helper isn’t running, so sounds and notifications come only while GuardDog is open"),
        ]
        for (pane, note) in notes {
            guard let view = paneView(pane) else { continue }
            app.helper.pretend(.notRunning)
            let says = await waitFor(3) { heardTexts(in: view).contains { $0.contains(note) } }
            app.helper.pretend(.running)
            let quiet = await waitFor(3) { !heardTexts(in: view).contains { $0.contains(note) } }
            check("Settings ▸ \(pane.title) says when GuardDog Helper isn’t running, and not while it runs", says && quiet)
        }
        NSApp.windows.first { $0.identifier?.rawValue == "GuardDogSettings" }?.close()
    }
}

extension FilterState {
    /// Until when the filter says this client is unlocked, read fresh.
    func refreshAccessValue() async -> Date? {
        await refreshAccess()
        return unlockedUntil
    }
}
#endif
