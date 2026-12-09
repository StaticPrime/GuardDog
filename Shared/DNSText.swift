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
}
