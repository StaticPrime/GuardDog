import GuardDogKit
import SwiftUI

/// Words and colors for the DNS proxy's state.
enum DNSText {
    static func color(_ state: DNSState?) -> Color? {
        switch state {
        case .active: Theme.allowed
        case .idle: Theme.shield
        case .degraded: Theme.warning
        case .failing: Theme.danger
        case .off, nil: nil
        }
    }

    static func outcome(_ outcome: DNSOutcome) -> String {
        switch outcome {
        case let .answered(addresses): addresses.isEmpty ? "Answered" : addresses.joined(separator: ", ")
        case .noSuchName: "No such domain"
        case let .blocked(entry): "Blocked (\(entry))"
        case let .failed(reason): reason
        }
    }

    static func outcomeColor(_ outcome: DNSOutcome) -> Color {
        switch outcome {
        case .answered: Theme.textPrimary
        case .noSuchName: Theme.textSecondary
        case .blocked: Theme.denied
        case .failed: Theme.warning
        }
    }

    static func milliseconds(_ value: Double?) -> String {
        guard let value else { return "–" }
        return value < 10 ? String(format: "%.1f ms", value) : "\(Int(value.rounded())) ms"
    }

    static func percent(_ value: Double?) -> String {
        guard let value else { return "–" }
        return value.formatted(.percent.precision(.fractionLength(value >= 0.995 && value < 1 ? 1 : 0)))
    }

    /// A lookup's status in the log: its light.
    static func color(_ status: DNSLookupStatus) -> Color {
        switch status {
        case .answered: Theme.allowed
        case .noSuchName: Theme.textTertiary
        case .blocked: Theme.denied
        case .serverError: Theme.warning
        case .failed: Theme.danger
        }
    }

    /// A server's status: its light.
    static func color(_ status: DNSServerStatus) -> Color? {
        switch status {
        case .unused: nil
        case .answering: Theme.allowed
        case .failing: Theme.warning
        case .setAside: Theme.danger
        }
    }

    /// How long ago, briefly: "now", "12 s ago", "3 min ago", "2 h ago", "4 d ago"; "–" for never.
    static func ago(_ date: Date?, now: Date = Date()) -> String {
        guard let date else { return "–" }
        let seconds = max(0, Int(now.timeIntervalSince(date)))
        switch seconds {
        case ..<2: return "now"
        case ..<60: return "\(seconds) s ago"
        case ..<3_600: return "\(seconds / 60) min ago"
        case ..<86_400: return "\(seconds / 3_600) h ago"
        default: return "\(seconds / 86_400) d ago"
        }
    }
}
