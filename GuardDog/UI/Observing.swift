import Foundation
import Observation

/// Calls `changed` on the main thread every time something `read` reads changes, for as long as `owner` lives: how the
/// AppKit views follow the models SwiftUI follows on its own.
@MainActor
func follow<Owner: AnyObject & Sendable>(_ owner: Owner, read: @escaping @MainActor @Sendable (Owner) -> Void,
                                         changed: @escaping @MainActor @Sendable (Owner) -> Void) {
    withObservationTracking {
        read(owner)
    } onChange: { [weak owner] in
        DispatchQueue.main.async {
            MainActor.assumeIsolated {
                guard let owner else { return }
                changed(owner)
                follow(owner, read: read, changed: changed)
            }
        }
    }
}
