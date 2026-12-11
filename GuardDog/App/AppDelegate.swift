import AppKit
import GuardDogKit
import ServiceManagement

final class AppDelegate: NSObject, NSApplicationDelegate {
    private(set) var app: AppModel!
    /// Where a `guarddog://` link asked to go before the window could open.
    private var pendingLink: AppLink?

    func applicationWillFinishLaunching(_ notification: Notification) {
        UserDefaults.standard.register(defaults: ["NSFullScreenMenuItemEverywhere": false])
        app = makeAppModel()
        NSApp.mainMenu = MenuBuilder.makeMainMenu()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        #if DEBUG
        if UserDefaults.standard.bool(forKey: "GDDark") { NSApp.appearance = NSAppearance(named: .darkAqua) }
        if UserDefaults.standard.bool(forKey: "GDLight") { NSApp.appearance = NSAppearance(named: .aqua) }
        #endif
        // The splash screen and the update check come first; the window waits for them (see UpdateController), so an
        // update that restarts GuardDog as it opens doesn't cut anything off as it starts.
        let updates = UpdateController.shared
        updates.onLaunch = { [weak self] in self?.finishOpening() }
        updates.start()
        stopOpeningAtLogin()
    }

    /// GuardDog's app never opens by itself when you log in: if it was ever added to the apps that open at login, it's
    /// taken back out. (Its network filter runs without it; sample runs leave the Mac's login items alone.)
    private func stopOpeningAtLogin() {
        #if DEBUG
        if DebugLaunchOptions.usesSampleData { return }
        #endif
        Task.detached(priority: .utility) {
            let service = SMAppService.mainApp
            guard service.status == .enabled || service.status == .requiresApproval else { return }
            try? await service.unregister()
        }
    }

    /// What opening GuardDog does once the splash screen is gone: its window, and where its network filter stands.
    private func finishOpening() {
        app.showMainWindow()
        if let link = pendingLink {
            pendingLink = nil
            app.open(link)
        }
        var reinstall = false
        #if DEBUG
        reinstall = DebugLaunchOptions.reinstallsFilter
        #endif
        app.setup.start(reinstall: reinstall)
        HealthyPaws.announceOpening()
        #if DEBUG
        DebugLaunchOptions.runIfRequested(self)
        SelfTest.runIfRequested(self)
        #endif
    }

    /// The network filter, or (in debug runs that ask for it) the sample traffic.
    private func makeAppModel() -> AppModel {
        #if DEBUG
        if DebugLaunchOptions.usesSampleData { return DebugLaunchOptions.makeSampleAppModel() }
        #endif
        return AppModel.live(settings: AppSettings(defaults: .standard))
    }

    // MARK: Windows

    /// Window ▸ GuardDog (and the Dock icon): the main window comes forward.
    @objc func showMainWindow(_ sender: Any?) {
        // Not while GuardDog is still opening (or updating as it opens): the window opens once it has.
        guard UpdateController.shared.hasLaunched else { return }
        app.showMainWindow()
    }

    /// `guarddog://monitor`, `rules`, `review` or `settings`: GuardDog Helper's buttons and alerts open the window there,
    /// and its panel at a time, an app, a host or a blocklist entry (see `AppLink`). `guarddog://update` installs the newer
    /// version GuardDog Helper found. Links that come while GuardDog is still opening wait until it has.
    func application(_ application: NSApplication, open urls: [URL]) {
        for url in urls {
            guard let link = AppLink(url: url), link.appDestination != nil else { continue }
            if UpdateController.shared.hasLaunched {
                app.open(link)
            } else {
                pendingLink = link
                if link.appDestination == .update { UpdateController.shared.installRequestedWhileOpening() }
            }
        }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !flag { showMainWindow(nil) }
        return true
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    func applicationSupportsSecureRestorableState(_ app: NSApplication) -> Bool { true }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        // Never while macOS's installer is changing GuardDog (see UpdateController).
        UpdateController.shared.isInstalling ? .terminateCancel : .terminateNow
    }

    @objc func showAboutWindow(_ sender: Any?) { AboutWindowController.show() }

    /// GuardDog ▸ Check for Updates…: what it finds shows on GuardDog's window.
    @objc func checkForUpdates(_ sender: Any?) {
        UpdateController.shared.checkForUpdates(in: NSApp.keyWindow ?? app.mainWindow?.window)
    }

    @objc func showSettings(_ sender: Any?) { SettingsWindowController.show(app) }

    /// Help ▸ Uninstall GuardDog….
    @objc func uninstallGuardDog(_ sender: Any?) {
        Uninstaller(app: app).confirm(in: NSApp.keyWindow ?? app.mainWindow?.window)
    }
}
