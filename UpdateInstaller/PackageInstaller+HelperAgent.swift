import Foundation
import PuggleUpdate

/// GuardDog's own part of the update installer service: removing GuardDog Helper's launch agent when GuardDog is
/// uninstalled (see `HelperAgentRemoving`).
extension PackageInstaller: HelperAgentRemoving {
    func removeHelperAgent(prompt: String, reply: @escaping @Sendable (Int, String?) -> Void) {
        // AppleScript runs on the main thread while the command waits for it, so this waits on a queue of its own.
        DispatchQueue.global(qos: .userInitiated).async {
            let (error, message) = HelperAgentRemoval.remove(prompt: prompt)
            reply(error.rawValue, message)
        }
    }
}

/// Removing GuardDog Helper's launch agent, and the guarddog command's link, as root, once macOS has asked for an
/// administrator's password. GuardDog's installer put both there (Installer/scripts/postinstall).
enum HelperAgentRemoval {
    /// The launch agent's label and file, and the label of the one versions before 1.0.2 registered from inside the app,
    /// as `GuardDogBundles` names them. The service doesn't link GuardDogKit, which would make it many times bigger for
    /// three names.
    static let label = "com.pugglesoft.GuardDog.HelperAgent"
    static let path = "/Library/LaunchAgents/com.pugglesoft.GuardDog.HelperAgent.plist"
    static let legacyLabel = "com.pugglesoft.GuardDog.Helper"
    /// The guarddog command: a link to the tool inside the app. Only a link into the app is GuardDog's to remove.
    static let commandLink = "/usr/local/bin/guarddog"
    static let app = "/Applications/GuardDog.app/"

    /// The command, for `/bin/sh -c` as root. The agent's file goes first, so nobody who logs in meanwhile gets the
    /// helper back. Then launchd stops the helper in the session of everyone logged in (each session's loginwindow runs
    /// as its user), and any helper an earlier version registered from inside the app; launchd answers an error for one
    /// that isn't there, which is fine. Then the guarddog command's link goes, if it leads into the app. The command
    /// fails only if the agent's file is still there.
    static var shellCommand: String {
        let file = PrivilegedInstall.shellQuoted(path)
        let labels = [label, legacyLabel].map(PrivilegedInstall.shellQuoted).joined(separator: " ")
        let link = PrivilegedInstall.shellQuoted(commandLink)
        return [
            "/bin/rm -f \(file)",
            #"for uid in $(/bin/ps -axo uid=,comm= | /usr/bin/awk '$1 != 0 && $2 ~ /\/loginwindow$/ { print $1 }' | /usr/bin/sort -un)"#
                + #"; do for label in \#(labels); do /bin/launchctl bootout "gui/$uid/$label" > /dev/null 2>&1; done; done"#,
            #"if [ -L \#(link) ]; then case "$(/usr/bin/readlink \#(link))" in \#(PrivilegedInstall.shellQuoted(app))*) /bin/rm -f \#(link) ;; esac; fi"#,
            "[ ! -e \(file) ]",
        ].joined(separator: "; ")
    }

    /// Whether the guarddog command is a link into the app.
    static var isCommandLinked: Bool {
        (try? FileManager.default.destinationOfSymbolicLink(atPath: commandLink))?.hasPrefix(app) ?? false
    }

    /// Removes the launch agent and the command's link, asking for an administrator's password with `prompt`. Asks
    /// nothing when neither is there and the agent isn't running in this session: there's nothing to remove.
    static func remove(prompt: String) -> (UpdateInstallError, String?) {
        let installed = FileManager.default.fileExists(atPath: path)
        let loaded = PackageInstaller.run("/bin/launchctl", ["print", "gui/\(getuid())/\(label)"]).status == 0
        guard installed || loaded || isCommandLinked else {
            log.info("Update installer: GuardDog Helper’s launch agent and the guarddog command aren’t installed, so there’s nothing to remove")
            return (.none, nil)
        }
        let prompt = prompt.replacingOccurrences(of: "\n", with: " ").replacingOccurrences(of: "\r", with: " ")
        let script = "do shell script \(PrivilegedInstall.appleScriptString(shellCommand)) with prompt "
            + "\(PrivilegedInstall.appleScriptString(prompt)) with administrator privileges"
        log.info("Update installer: asking for an administrator’s password to remove GuardDog Helper’s launch agent")
        let outcome = PackageInstaller.runAsAdministrator(script)
        log.info("Update installer: removing the launch agent ended with \(outcome.number.map(String.init) ?? "success", privacy: .public) \(outcome.message ?? "", privacy: .public)")
        switch outcome.number {
        case nil:
            return (.none, nil)
        case -128:
            return (.cancelled, nil)
        default:
            // AppleScript's own words would say the password was wrong, though no one was asked for it.
            guard SecuritySession.canShowDialogs else {
                return (.failed, "macOS couldn’t ask for an administrator’s password, so GuardDog Helper wasn’t removed.")
            }
            return (.failed, "GuardDog Helper couldn’t be removed." + (outcome.message.map { " \($0)" } ?? ""))
        }
    }
}
