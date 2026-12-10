import Foundation
import PuggleUpdate

/// GuardDog's update installer service also takes GuardDog Helper's launch agent out of macOS when GuardDog is
/// uninstalled. The agent is in /Library/LaunchAgents, which only root can change and the app's sandbox can't reach.
/// `UpdateInstalling` is the same in every PuggleSoft app, so GuardDog's service exports this protocol, which includes
/// it: updates work as they do in the other apps. Both the service and the app compile this file.
@objc nonisolated protocol HelperAgentRemoving: UpdateInstalling {
    /// Removes GuardDog Helper's launch agent from /Library/LaunchAgents and stops the helper for everyone logged in,
    /// and removes the guarddog command's link from /usr/local/bin when it leads into the app, with an administrator's
    /// permission (macOS asks for the password, with `prompt` under its own words). Asks nothing and replies at once
    /// when neither is installed. Replies with an `UpdateInstallError` code (`cancelled` when the person closed the
    /// password dialog) and what went wrong.
    func removeHelperAgent(prompt: String, reply: @escaping @Sendable (_ error: Int, _ message: String?) -> Void)
}

nonisolated enum HelperAgentRemovingService {
    /// The interface the service exports and the app uses to remove the launch agent. The app's update code uses
    /// `UpdateInstallerService.installingInterface`, which this one includes.
    static var interface: NSXPCInterface { NSXPCInterface(with: HelperAgentRemoving.self) }
}
