import AppKit

/// Search the Web: the words go to the search engine chosen in Safari's settings, through macOS's own “Search With”
/// service, and only when someone asks. GuardDog itself looks nothing up.
@MainActor
enum WebSearch {
    /// The name of macOS's service, as Safari offers it.
    static let service = "Search With %WebSearchProvider@"

    static func search(_ text: String) {
        let words = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !words.isEmpty else { return }
        let pasteboard = NSPasteboard(name: NSPasteboard.Name("com.pugglesoft.GuardDog.WebSearch"))
        pasteboard.clearContents()
        pasteboard.setString(words, forType: .string)
        let searched = NSPerformService(service, pasteboard)
        pasteboard.releaseGlobally()
        guard !searched else { return }
        // The service is turned off (System Settings ▸ Keyboard ▸ Keyboard Shortcuts ▸ Services): the words go on the
        // clipboard instead.
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(words, forType: .string)
        let alert = NSAlert()
        alert.messageText = "GuardDog couldn’t start a web search"
        alert.informativeText = "macOS’s “Search With” service is turned off. “\(words)” is copied, ready to paste into your browser’s search field."
        alert.runModal()
    }
}
