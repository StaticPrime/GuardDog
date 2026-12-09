import Foundation
import NetworkExtension

// GuardDog's network filter: a system extension that macOS runs as root, apart from the app. macOS starts it when
// GuardDog's filter is turned on, and hands it every new connection (FilterDataProvider). GuardDog's app talks to it
// over XPC (FilterXPCListener).
autoreleasepool {
    NEProvider.startSystemExtensionMode()
}
FilterXPCListener.shared.start()
dispatchMain()
