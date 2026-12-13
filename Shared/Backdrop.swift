import SwiftUI

// The deep backdrops GuardDog's pages, its menu bar panel and its alert sit on, the colours of what's drawn on them,
// and the colours of its paw buttons: the look GuardDog shares with TidyPaws and HealthyPaws. Every pair is measured:
// white words read at 7:1 or better on every page's own backdrop, and at 5.8:1 or better on a card on one; on the
// colours to choose from (BackdropColor) at 5.8:1 and 5:1 or better.

/// The deep gradient behind a page. Its colour is the one chosen in Settings ▸ General ▸ Background color; with
/// Rotating colors on, it goes by what the page is about.
enum Backdrop: CaseIterable {
    /// The connections (All Connections and each app's), and setting up the filter: the shield's deep blue.
    case monitor
    /// The DNS proxy: a deep teal.
    case dns
    /// All Rules: GuardDog's deep orange-brown.
    case rules
    /// To Review: a deep violet.
    case review
    /// Temporary: a deep blue-teal.
    case temporary
    /// Recent Changes: a deep slate.
    case recentChanges
    /// Denied: a deep berry.
    case denied
    /// Clean Up: a deep green.
    case cleanUp
    /// The rule groups: a deep indigo.
    case groups
    /// The blocklists: a deep brick.
    case blocklists
    /// The profiles: a deep plum.
    case profiles
    /// The networks: a deep sea blue.
    case networks

    /// Top to bottom.
    var colors: (top: Color, bottom: Color) {
        let choice = BackdropChoice.shared
        let pair = choice.rotating ? own : choice.color.pair
        return (Theme.hex(pair.0), Theme.hex(pair.1))
    }

    /// The page's own colours, for Rotating colors.
    private var own: (UInt32, UInt32) {
        switch self {
        case .monitor: (0x174A8C, 0x06142B)
        case .dns: (0x0F6452, 0x052620)
        case .rules: (0x7A3E12, 0x2B1205)
        case .review: (0x41307E, 0x140D2B)
        case .temporary: (0x0E5566, 0x06232B)
        case .recentChanges: (0x34485C, 0x101820)
        case .denied: (0x7A1E45, 0x290818)
        case .cleanUp: (0x2E5A2A, 0x0C1F0B)
        case .groups: (0x2F3F8F, 0x0C1233)
        case .blocklists: (0x6E2A22, 0x260A08)
        case .profiles: (0x55307A, 0x1C0C2B)
        case .networks: (0x0F4C6B, 0x051B28)
        }
    }
}

extension Theme {
    /// The light behind the pug: GuardDog's orange.
    static let glow = hex(0xFF9F43)

    /// Words on a backdrop, or on a card on one.
    static let onBackdrop = Color.white
    /// Quieter words on a backdrop: 5.8:1 or better on it, 4.9:1 or better on a card on it.
    static let onBackdropSecondary = Color.white.opacity(0.88)
    /// What cards on a backdrop are filled with.
    static let cardFill = Color.white.opacity(0.08)
    /// GuardDog's orange for words on any backdrop or a card on one (4.6:1 or better).
    static let onBackdropAccent = hex(0xFFE0BF)
    /// Something that needs attention, on any backdrop (5:1 or better), or on a card on any but the DNS page's
    /// (4.6:1 or better; 4.2:1 on DNS's, so there only for symbols).
    static let onBackdropCaution = hex(0xFFD48A)
    /// The symbol beside something denied or broken, on a backdrop or a card on it (3:1 or better). Never for words:
    /// they stay white.
    static let onBackdropAlarm = hex(0xFFA99E)
    /// The symbol beside something allowed, on a backdrop or a card on it (3:1 or better). Never for words.
    static let onBackdropGood = hex(0x9BE89A)

    /// What a white paw button's words are written in (17:1 on it), and its paw in GuardDog's orange (4.6:1).
    static let pawInk = hex(0x0B1A33)
    static let pawPrint = hex(0xC2530A)
    /// GuardDog's orange paw button, top to bottom: white words on it read at 4.6:1 or better.
    static let orangeButtonTop = hex(0xC2530A)
    static let orangeButtonBottom = hex(0x9A3F05)
    /// A green paw button, for Allow: white words on it read at 4.7:1 or better.
    static let greenButtonTop = hex(0x23861A)
    static let greenButtonBottom = hex(0x136609)
    /// A red paw button, for Deny: white words on it read at 5.6:1 or better.
    static let redButtonTop = hex(0xC8262A)
    static let redButtonBottom = hex(0x9E1A1D)

    /// What a tick box is filled with: the white tick reads at 4.6:1, and the box stands out at 3.3:1 or better from a
    /// light or a dark panel.
    static let tickFill = hex(0xC2530A)
}
