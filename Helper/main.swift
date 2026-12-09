import AppKit
import GuardDogKit

// GuardDog Helper: GuardDog's shield in the menu bar, its panel, and the connection alerts, started at login. It has no
// Dock icon and never opens GuardDog's window by itself.
let application = NSApplication.shared
#if DEBUG
// Sample runs keep their preferences apart from the person's real ones.
if HelperDebug.usesSampleData { HelperPreferences.sampleDefaults = HelperDebug.sampleDefaults }
#endif
let helper = HelperDelegate()
application.delegate = helper
application.setActivationPolicy(.accessory)
application.run()
