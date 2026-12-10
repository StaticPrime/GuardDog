import AppKit
import GuardDogKit
import os

/// Help ▸ Uninstall GuardDog…: what GuardDog added to macOS comes out (GuardDog Helper's launch agent, the network
/// filter and DNS proxy settings, the system extension) and, if the person asks, the rules, settings and history. It's
/// the only way to stop GuardDog Helper. Deleting the app alone would leave the filter and the helper behind. GuardDog
/// can't move itself to the Trash from its sandbox, so the Finder shows it for the person to.
@MainActor
struct Uninstaller {
    let app: AppModel
    /// Takes GuardDog Helper's launch agent out of macOS, asking for an administrator's password. Sample runs have none
    /// to take out, so they skip it, unless the self-test stands in for it.
    let removeHelper: (@MainActor () async throws -> Void)?
    private let log = Logger(subsystem: "com.pugglesoft.GuardDog", category: "Setup")

    init(app: AppModel, removeHelper: (@MainActor () async throws -> Void)? = nil) {
        self.app = app
        if let removeHelper {
            self.removeHelper = removeHelper
        } else if app.isSample {
            self.removeHelper = nil
        } else {
            self.removeHelper = { try await HelperAgentRemover.remove() }
        }
    }

    /// What uninstalling came to.
    struct Outcome: Equatable {
        /// What couldn't be removed, one sentence each.
        var problems: [String] = []
        /// macOS finishes removing the filter when the Mac restarts.
        var needsRestart = false
        var erased = false
    }

    /// Asks first, with a choice to delete the rules, settings and history too.
    func confirm(in window: NSWindow?) {
        let alert = NSAlert()
        alert.messageText = "Uninstall GuardDog?"
        alert.informativeText = "GuardDog removes GuardDog Helper, its network filter and its DNS proxy from macOS. macOS asks for an administrator’s password to remove GuardDog Helper and the filter. Then the Finder shows GuardDog for you to move it to the Trash."
        alert.showsSuppressionButton = true
        alert.suppressionButton?.title = "Also delete GuardDog’s rules, settings and history"
        alert.suppressionButton?.state = .off
        alert.addButton(withTitle: "Uninstall")
        alert.addButton(withTitle: "Cancel")
        alert.buttons.first?.hasDestructiveAction = true
        let done: (NSApplication.ModalResponse) -> Void = { response in
            guard response == .alertFirstButtonReturn else { return }
            let erasing = alert.suppressionButton?.state == .on
            Task {
                guard let outcome = await run(erasing: erasing) else { return }
                finish(outcome, in: window)
            }
        }
        if let window { alert.beginSheetModal(for: window, completionHandler: done) } else { done(alert.runModal()) }
    }

    /// Removes it all, step by step, going on past what fails. Nil when the person closed an administrator dialog before
    /// anything was removed: the one for deleting the rules, or the one for removing GuardDog Helper when the rules were
    /// kept. Closed once the rules are deleted, the helper's goes on, and the outcome says the helper is still installed.
    func run(erasing: Bool) async -> Outcome? {
        var outcome = Outcome()
        if erasing {
            do {
                try await app.state.perform(.erase)
                outcome.erased = true
            } catch is AdminAuthorization.Canceled {
                return nil
            } catch {
                outcome.problems.append("The rules, settings and history weren’t deleted: \(error.localizedDescription)")
            }
        }
        if let removeHelper {
            do {
                try await removeHelper()
            } catch is CancellationError {
                // Nothing was removed yet: nothing more is. With the rules already deleted, uninstalling goes on, so the
                // person is told what happened, and the helper is named as still installed.
                guard outcome.erased else { return nil }
                outcome.problems.append("GuardDog Helper is still installed: the administrator’s password wasn’t given.")
            } catch {
                outcome.problems.append("GuardDog Helper is still installed: \(error.localizedDescription)")
            }
            app.helper.refresh()
        }
        do {
            try await app.dnsProxy.remove()
        } catch {
            outcome.problems.append("The DNS proxy wasn’t removed: \(error.localizedDescription)")
        }
        do {
            outcome.needsRestart = try await app.setup.uninstall() == .needsRestart
        } catch {
            outcome.problems.append("The network filter wasn’t removed: \(error.localizedDescription) Remove it in System Settings ▸ General ▸ Login Items & Extensions ▸ Network Extensions.")
        }
        log.info("Uninstalled, with \(outcome.problems.count) problems\(outcome.erased ? ", data deleted" : "", privacy: .public)")
        return outcome
    }

    /// Says how it went, then shows GuardDog in the Finder and quits.
    private func finish(_ outcome: Outcome, in window: NSWindow?) {
        let alert = NSAlert()
        var lines: [String] = []
        if outcome.problems.isEmpty {
            alert.messageText = "GuardDog is almost gone"
            lines.append("To finish, move GuardDog to the Trash. The Finder shows it when you click Show in Finder.")
        } else {
            alert.alertStyle = .warning
            alert.messageText = "Some of GuardDog couldn’t be removed"
            lines += outcome.problems
        }
        lines.append(outcome.needsRestart
            ? "Restart your Mac to finish removing the network filter."
            : "macOS may keep the network filter running until you restart your Mac, but it no longer decides about connections.")
        lines.append(outcome.erased
            ? "The rules, settings and history are deleted."
            : "The rules, settings and history are kept, in case you install GuardDog again.")
        alert.informativeText = lines.joined(separator: "\n\n")
        alert.addButton(withTitle: "Show in Finder")
        alert.addButton(withTitle: "Quit")
        let done: (NSApplication.ModalResponse) -> Void = { response in
            if response == .alertFirstButtonReturn { NSWorkspace.shared.activateFileViewerSelecting([Bundle.main.bundleURL]) }
            // Sample runs stay open: nothing was really removed.
            if !app.isSample { NSApp.terminate(nil) }
        }
        if let window, window.isVisible { alert.beginSheetModal(for: window, completionHandler: done) } else { done(alert.runModal()) }
    }
}
