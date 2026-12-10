#if DEBUG
import AppKit
import GuardDogKit
import PuggleUpdate

/// The self-test's checks of `guarddog://update`, GuardDog Helper's Update…: GuardDog comes forward and, in a sample run,
/// installs nothing. Without a feed it says there's nothing to install; with one (`-UpdateFeedURL`), it checks first when
/// it hasn't found the newer version yet, shows it in the banner, and says a sample run doesn't install it.
extension SelfTest {
    static func checkUpdateLink(_ delegate: AppDelegate, _ app: AppModel, _ controller: MainWindowController) async {
        let updates = UpdateController.shared
        let url = URL(string: "guarddog://update")!
        check("guarddog://update is a place GuardDog Helper can open GuardDog at", AppLink(url: url)?.appDestination == .update)
        guard let window = controller.window else { return }
        // A dry run would act an installation out: not in the self-test.
        guard !UserDefaults.standard.bool(forKey: "UpdateDryRun") else { return }
        let hasFeed = if case .updatesItself = updates.capability { true } else { false }
        let expected = hasFeed ? "A sample run doesn’t install updates" : "There’s no update to install"

        updates.banner.clear()
        delegate.application(NSApp, open: [url])
        let told = await waitFor(8) { window.attachedSheet != nil }
        let said = window.attachedSheet.map(texts) ?? []
        check(hasFeed ? "guarddog://update before GuardDog found the newer version checks first, shows it, and in a sample run installs nothing"
                      : "guarddog://update in a sample run installs nothing, and says there’s nothing to install",
              told && !updates.isUpdating && said.contains(expected) && (updates.banner.visibleUpdate != nil) == hasFeed,
              said.joined(separator: " | "))
        check("…with GuardDog’s window in front of it", window.isVisible)
        await endSheet(window)

        // The newer version in the banner already (without a feed, as if GuardDog Helper's find were there): still nothing.
        if !hasFeed {
            updates.banner.show(AvailableUpdate(version: AppVersion("9.9.9")!, source: .github(package: URL(string: "https://github.com/")!, size: 1,
                                                                                               sha256: String(repeating: "0", count: 64))))
        }
        delegate.application(NSApp, open: [url])
        let toldAgain = await waitFor(3) { window.attachedSheet != nil }
        let saidAgain = window.attachedSheet.map(texts) ?? []
        check("…nor with the newer version in the banner, which stays",
              toldAgain && !updates.isUpdating && saidAgain.contains(expected) && updates.banner.visibleUpdate != nil, saidAgain.joined(separator: " | "))
        await endSheet(window)
        updates.banner.clear()
    }

    /// GuardDog ▸ Check for Updates…, right under About GuardDog: without a feed it says this copy can't check; with one
    /// (`-UpdateFeedURL`), it says what it found, and asks about a newer version, which the banner shows too.
    static func checkCheckForUpdates(_ controller: MainWindowController) async {
        let items = NSApp.mainMenu?.items.first?.submenu?.items ?? []
        let titles = items.map(\.title)
        let about = titles.firstIndex(of: "About GuardDog")
        check("GuardDog ▸ Check for Updates… sits right under About GuardDog",
              about != nil && titles.firstIndex(of: "Check for Updates…") == about.map { $0 + 1 }, titles.joined(separator: ", "))
        check("…and is GuardDog's own command", items.first { $0.title == "Check for Updates…" }?.action == #selector(AppDelegate.checkForUpdates(_:)))
        guard let window = controller.window, !UserDefaults.standard.bool(forKey: "UpdateDryRun") else { return }
        let updates = UpdateController.shared
        let hasFeed = if case .updatesItself = updates.capability { true } else { false }
        updates.banner.clear()
        updates.checkForUpdates(in: window)
        let told = await waitFor(8) { window.attachedSheet != nil }
        let said = window.attachedSheet.map(texts) ?? []
        let words = said.joined(separator: " | ")
        if hasFeed {
            let found = words.contains("is available")
            check("Check for Updates… says what it found, and asks about a newer version shown in the banner",
                  told && (words.contains("is up to date") || words.contains("couldn’t check") || found)
                      && (updates.banner.visibleUpdate != nil) == found && !updates.isUpdating, words)
        } else {
            check("Check for Updates… in a copy that doesn't update itself says so, on GuardDog's window",
                  told && said.contains("GuardDog can’t check for updates") && !updates.isUpdating, words)
        }
        await endSheet(window)
        check("…and Not Now (or OK) installs nothing", !updates.isUpdating)
        updates.banner.clear()
    }

    /// The words in a window, as its text fields show them.
    private static func texts(_ window: NSWindow) -> [String] {
        func collect(_ view: NSView) -> [String] {
            let own = (view as? NSTextField).map { [$0.stringValue] } ?? []
            return own + view.subviews.flatMap(collect)
        }
        return window.contentView.map(collect) ?? []
    }

    private static func endSheet(_ window: NSWindow) async {
        if let sheet = window.attachedSheet { window.endSheet(sheet) }
        _ = await waitFor(2) { window.attachedSheet == nil }
    }
}
#endif
