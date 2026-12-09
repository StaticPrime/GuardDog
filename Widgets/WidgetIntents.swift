import AppIntents
import Foundation
import GuardDogKit
import WidgetKit

/// GuardDog's modes, for the widgets' buttons.
enum ModeChoice: String, AppEnum {
    case ask, allowSilently, denySilently

    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Mode"
    static let caseDisplayRepresentations: [ModeChoice: DisplayRepresentation] = [
        .ask: "Ask",
        .allowSilently: "Allow Silently",
        .denySilently: "Deny Silently",
    ]

    init(_ mode: FilterMode) {
        self = ModeChoice(rawValue: mode.rawValue) ?? .ask
    }

    var mode: FilterMode { FilterMode(rawValue: rawValue) ?? .ask }
}

/// After a widget changed the filter: every widget and control looks again.
private func reloadEverything() {
    WidgetCenter.shared.reloadAllTimelines()
    if #available(macOS 26.0, *) { ControlCenter.shared.reloadAllControls() }
}

/// A profile that sets the mode has the last word on it: a widget says so, rather than change the mode underneath it.
private func checkProfileLeavesMode() async throws {
    guard case let .summary(summary) = try await WidgetFilterClient.send(.summary) else { throw WidgetFilterError.unexpected }
    if summary.profileSetsMode {
        let profile = summary.profileName.map { "The profile “\($0)”" } ?? "The profile that’s on"
        throw WidgetFilterError.failed("\(profile) sets GuardDog’s mode. Open GuardDog to choose another profile.")
    }
}

/// The Status widget's Turn Off and Turn On.
struct SwitchFilterIntent: AppIntent {
    static let title: LocalizedStringResource = "Turn GuardDog’s Filter Off or On"
    static let description = IntentDescription("Turns GuardDog’s network filter off, so every connection is allowed, or on again.")
    /// Only for the widget's button: Shortcuts has no use for it without the widget.
    static let isDiscoverable = false

    @Parameter(title: "On")
    var on: Bool

    init() {}

    init(on: Bool) {
        self.on = on
    }

    func perform() async throws -> some IntentResult {
        let on = on
        try await WidgetFilterClient.changeSettings { $0.filterSwitch = on ? .on : .off }
        reloadEverything()
        return .result()
    }
}

/// The Status widget's mode buttons.
struct SetModeIntent: AppIntent {
    static let title: LocalizedStringResource = "Set GuardDog’s Mode"
    static let description = IntentDescription("Chooses what GuardDog does with a connection no rule covers: ask, or allow or deny it silently.")
    static let isDiscoverable = false

    @Parameter(title: "Mode")
    var mode: ModeChoice

    init() {}

    init(mode: FilterMode) {
        self.mode = ModeChoice(mode)
    }

    func perform() async throws -> some IntentResult {
        let mode = mode.mode
        try await checkProfileLeavesMode()
        try await WidgetFilterClient.changeSettings {
            $0.mode = mode
            $0.hasChosenMode = true
        }
        reloadEverything()
        return .result()
    }
}

/// Control Center's GuardDog Filter switch.
struct SetFilterIntent: SetValueIntent {
    static let title: LocalizedStringResource = "Turn GuardDog’s Filter Off or On"
    static let isDiscoverable = false

    @Parameter(title: "On")
    var value: Bool

    init() {}

    func perform() async throws -> some IntentResult {
        let on = value
        try await WidgetFilterClient.changeSettings { $0.filterSwitch = on ? .on : .off }
        reloadEverything()
        return .result()
    }
}

/// Control Center's Silent Mode switch: on allows connections no rule covers without asking (unless GuardDog already
/// denies them silently); off asks about them again.
struct SetSilentModeIntent: SetValueIntent {
    static let title: LocalizedStringResource = "Turn GuardDog’s Silent Mode On or Off"
    static let isDiscoverable = false

    @Parameter(title: "Silent")
    var value: Bool

    init() {}

    func perform() async throws -> some IntentResult {
        let silent = value
        try await checkProfileLeavesMode()
        try await WidgetFilterClient.changeSettings { settings in
            if silent {
                if settings.mode == .ask { settings.mode = .allowSilently }
            } else {
                settings.mode = .ask
            }
            settings.hasChosenMode = true
        }
        reloadEverything()
        return .result()
    }
}
