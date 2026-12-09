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
        settings?.close()
        check("the install command links the tool from inside GuardDog", SecuritySettingsPane.installCommand.contains("Contents/Helpers/guarddog")
              && SecuritySettingsPane.installCommand.hasSuffix("/usr/local/bin/guarddog"))

        check("macOS's own programs come with a note on what they're for, from inside GuardDog",
              ProcessNotes.count >= 150 && ProcessNotes.note(for: SampleTraffic.mDNSResponder) != nil && ProcessNotes.note(for: SampleTraffic.syncTool) == nil)

        let help = NSApp.mainMenu?.items.first { $0.submenu?.title == "Help" }?.submenu
        let uninstall = help?.items.first { $0.action == #selector(AppDelegate.uninstallGuardDog(_:)) }
        check("Help ▸ Uninstall GuardDog… is there, without a key equivalent", uninstall?.title == "Uninstall GuardDog…" && uninstall?.keyEquivalent == "")
    }

    /// Last of all: it takes the sample filter away.
    static func checkUninstall(_ app: AppModel) async {
        let administrator = StandInAdministrator()
        administrator.install(on: app.state)
        await app.state.lockNow()
        let outcome = await Uninstaller(app: app).run(erasing: true)
        check("uninstalling deletes the rules with an administrator's say-so", outcome?.erased == true && administrator.asked == [ChangeKind.erasing.prompt],
              administrator.asked.joined(separator: " | "))
        check("uninstalling removes everything it should", outcome?.problems.isEmpty == true, outcome?.problems.joined(separator: " ") ?? "canceled")
        check("the network filter is gone and not reconnected", app.setup.state == .notInstalled && app.setup.link == nil)
        check("GuardDog Helper no longer opens at login", app.helper.status == .off && !app.settings.helperAtLogin)
        check("the DNS proxy is out of macOS's settings", app.dnsProxy.standing == .off)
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
