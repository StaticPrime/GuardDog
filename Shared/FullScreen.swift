import AppKit

/// Whether the app in front is full screen (a film, a presentation, a game): alerts can then wait for the fallback
/// rather than cover it, if the person asked for that (Settings ▸ Alerts).
enum FullScreen {
    /// Whether the app in front has a window that covers a whole display, menu bar and all.
    static func isAppInFront() -> Bool {
        guard let front = NSWorkspace.shared.frontmostApplication, front.processIdentifier != getpid() else { return false }
        // Window bounds and owners can be read without screen-recording permission; names and contents aren't needed.
        guard let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] else {
            return false
        }
        let displays = NSScreen.screens.compactMap { screen -> CGRect? in
            (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber).map { CGDisplayBounds($0.uint32Value) }
        }
        return windows.contains { window in
            guard (window[kCGWindowOwnerPID as String] as? pid_t) == front.processIdentifier,
                  (window[kCGWindowLayer as String] as? Int) == 0,
                  let boundsDictionary = window[kCGWindowBounds as String] as? NSDictionary,
                  let bounds = CGRect(dictionaryRepresentation: boundsDictionary) else { return false }
            return displays.contains { $0 == bounds }
        }
    }
}
