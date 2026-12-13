import AppKit
import GuardDogKit

// GuardDog Helper: GuardDog's shield in the menu bar, its panel, and the connection alerts. GuardDog's installer puts its
// launch agent in /Library/LaunchAgents, so macOS opens it for everyone who logs in and opens it again whenever it quits;
// only uninstalling GuardDog removes it. It has no Dock icon and no Quit, and never opens GuardDog's window by itself.
#if DEBUG
let isSampleRun = HelperDebug.usesSampleData
#else
let isSampleRun = false
#endif
// A helper inside a GuardDog in the Trash quits at once, successfully: GuardDog is being uninstalled. While GuardDog is
// in the Trash, launchd doesn't open the helper again (see AppRemovalWatch).
if !isSampleRun, AppRemovalWatch.isInTrash(Bundle.main.bundleURL) { exit(0) }
// Sample runs and self-checks run beside the person's own helper, however they were opened.
if !isSampleRun { HelperCopy.claim() }
let application = NSApplication.shared
#if DEBUG
// Sample runs keep their preferences apart from the person's real ones.
if HelperDebug.usesSampleData { HelperPreferences.sampleDefaults = HelperDebug.sampleDefaults }
#endif
let helper = HelperDelegate()
application.delegate = helper
application.setActivationPolicy(.accessory)
application.run()

/// Which copy of GuardDog Helper runs: the launch agent's, one for each person logged in.
enum HelperCopy {
    /// Posted by the launch agent's copy as it starts, so a copy opened some other way gives way to it.
    static let agentStarted = Notification.Name("com.pugglesoft.GuardDog.HelperAgentStarted")

    /// Quits at once where another copy should run instead: under the launch agent versions before 1.0.2 registered (its
    /// registration is taken back as GuardDog opens, and quitting successfully keeps launchd from opening it again), or
    /// when opened some other way (by GuardDog, where the launch agent isn't installed) while another copy runs already.
    /// The launch agent's own copy always stays: launchd would only open it again.
    static func claim() {
        let service = ProcessInfo.processInfo.environment["XPC_SERVICE_NAME"]
        if service == GuardDogBundles.legacyHelperAgentLabel { exit(0) }
        if service == GuardDogBundles.helperAgentLabel {
            DistributedNotificationCenter.default().postNotificationName(agentStarted, object: nil, userInfo: nil, deliverImmediately: true)
            return
        }
        let me = ProcessInfo.processInfo.processIdentifier
        let others = NSRunningApplication.runningApplications(withBundleIdentifier: GuardDogBundles.helperIdentifier)
            .filter { $0.processIdentifier != me && !$0.isTerminated }
        if !others.isEmpty { exit(0) }
        // The launch agent's copy starts later (GuardDog was installed meanwhile): this one gives way to it.
        DistributedNotificationCenter.default().addObserver(forName: agentStarted, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { NSApp.terminate(nil) }
        }
    }
}
