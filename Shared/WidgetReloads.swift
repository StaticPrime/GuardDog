import Foundation
import WidgetKit

/// Asks macOS to draw GuardDog's widgets again (and, on macOS 26 and later, its Control Center controls) when what they
/// show changes here: the filter's switch, its mode or the profile that's on. Asked at most every few seconds; changes
/// in between are caught by one more ask at the end. Widgets look again every few minutes by themselves, too.
@MainActor
enum WidgetReloads {
    static let interval: TimeInterval = 5
    private static var last = Date.distantPast
    private static var pending = false

    static func request() {
        guard !pending else { return }
        let wait = last.addingTimeInterval(interval).timeIntervalSinceNow
        guard wait > 0 else { return reload() }
        pending = true
        DispatchQueue.main.asyncAfter(deadline: .now() + wait) {
            MainActor.assumeIsolated {
                pending = false
                reload()
            }
        }
    }

    private static func reload() {
        last = Date()
        WidgetCenter.shared.reloadAllTimelines()
        if #available(macOS 26, *) { ControlCenter.shared.reloadAllControls() }
    }
}
