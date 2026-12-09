import AppKit
import GuardDogKit

extension AppLink {
    /// A link to a place in GuardDog's app, with nothing more to show there.
    init(_ destination: AppDestination) {
        self.init(destination: destination.rawValue)
    }

    /// The place in the app the link opens, if the app has it.
    var appDestination: AppDestination? { AppDestination(rawValue: destination) }

    /// Opens GuardDog's app at the link, as `AppDestination.open` does: the copy GuardDog Helper is inside, when it's
    /// inside one.
    @MainActor func open() {
        let app = FilterConnection.appBundleURL
        if Bundle.main.bundleIdentifier == GuardDogBundles.helperIdentifier, app.pathExtension == "app" {
            let configuration = NSWorkspace.OpenConfiguration()
            configuration.activates = true
            NSWorkspace.shared.open([url], withApplicationAt: app, configuration: configuration)
        } else {
            NSWorkspace.shared.open(url)
        }
    }
}
