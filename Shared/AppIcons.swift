import AppKit
import GuardDogKit

/// The icons of the programs that make connections: an app's own icon, a generic one for programs outside any app.
/// Each is looked up once.
@MainActor
enum AppIcons {
    private static var cache: [String: NSImage] = [:]

    static func icon(for identity: ProcessIdentity) -> NSImage {
        let path = identity.appPath ?? identity.path
        if let cached = cache[path] { return cached }
        let image: NSImage
        if path.isEmpty {
            image = NSImage(systemSymbolName: "questionmark.app.dashed", accessibilityDescription: "Unknown program") ?? NSImage()
        } else if identity.appPath != nil, FileManager.default.fileExists(atPath: path) {
            image = NSWorkspace.shared.icon(forFile: path)
        } else if identity.appPath != nil {
            image = NSWorkspace.shared.icon(for: .applicationBundle)
        } else {
            image = NSWorkspace.shared.icon(for: .unixExecutable)
        }
        cache[path] = image
        return image
    }

    private static var symbols: [String: NSImage] = [:]

    /// A symbol's image, made once: the same image each time, so a list that shows it again needn't draw it again.
    static func symbol(_ name: String) -> NSImage? {
        if let cached = symbols[name] { return cached }
        let image = NSImage(systemSymbolName: name, accessibilityDescription: nil)
        symbols[name] = image
        return image
    }
}
