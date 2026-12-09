import AppKit
import GuardDogKit
import os

/// Help ▸ Uninstall GuardDog…: what GuardDog added to macOS comes out (the network filter and DNS proxy settings, the
/// system extension, GuardDog Helper at login) and, if the person asks, the rules, settings and history. Deleting the
/// app alone would leave the filter behind. GuardDog can't move itself to the Trash from its sandbox, so the Finder
/// shows it for the person to.
@MainActor
struct Uninstaller {
    let app: AppModel
    private let log = Logger(subsystem: "com.pugglesoft.GuardDog", category: "Setup")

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
        alert.informativeText = "GuardDog removes its network filter and DNS proxy from macOS, and GuardDog Helper stops opening at login. macOS asks for an administrator’s password to remove the filter. Then the Finder shows GuardDog for you to move it to the Trash."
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

    /// Removes it all, step by step, going on past what fails. Nil when the person closed the administrator dialog for
    /// deleting the rules: then nothing was removed.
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
        app.setHelperAtLogin(false)
        if app.helper.status == .on || app.helper.status == .needsApproval {
            outcome.problems.append("GuardDog Helper is still set to open at login. Turn it off in System Settings ▸ General ▸ Login Items & Extensions.")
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
