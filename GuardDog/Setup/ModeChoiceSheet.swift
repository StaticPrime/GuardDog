import AppKit
import GuardDogKit
import SwiftUI

/// What the first run starts with: the mode, the groups that come with GuardDog, rules for the apps already on the Mac,
/// and a blocklist of advertising and tracking servers.
struct SetupChoices: Equatable {
    var mode: FilterMode = .allowSilently
    var macOSServices = true
    var iCloudServices = true
    var appleApps = true
    var thirdPartyApps = false
    var blocksAds = false

    /// The blocklist "Block ads and trackers" subscribes to: few mistakes, for a start.
    static let adsListID = "hagezi-multi-light"
}

/// Asked once, the first time the network filter runs: what GuardDog does with connections no rule covers, and what it
/// starts with. Allowing silently for a few days is recommended, so the rules fill in from what the Mac really does
/// before GuardDog asks; rules for the apps already on the Mac keep the first alerts to new apps.
@MainActor
enum ModeChoiceSheet {
    private(set) static weak var current: NSWindow?

    static func show(over window: NSWindow, state: FilterState, actions: RuleActions, isSample: Bool = false) {
        let closer = SheetCloser()
        let host = NSHostingController(rootView: ModeChoiceView(closer: closer, start: { choices in
            actions.run("GuardDog couldn’t be set up.") {
                try await apply(choices, state: state, actions: actions, apps: isSample ? sampleApps : nil)
            }
        }, importInstead: { [weak window] in
            // Another firewall's backup brings its mode and groups. Not imported, how GuardDog should start is still
            // to be chosen.
            actions.importFromAnotherFirewall { imported in
                guard !imported, let window, !state.settings.hasChosenMode else { return }
                show(over: window, state: state, actions: actions, isSample: isSample)
            }
        }))
        host.sizingOptions = .preferredContentSize
        let sheet = NSWindow(contentViewController: host)
        sheet.title = "How should GuardDog start?"
        sheet.styleMask = [.titled]
        sheet.identifier = NSUserInterfaceItemIdentifier("GuardDogModeChoice")
        closer.window = sheet
        current = sheet
        window.beginSheet(sheet)
    }

    /// The sample's apps, in place of the Mac's own in a sample run.
    static var sampleApps: [ProcessIdentity] { SampleTraffic.apps.filter { $0.appPath != nil } }

    /// Puts the choices in place. `apps`: the apps on the Mac, looked for when nil.
    static func apply(_ choices: SetupChoices, state: FilterState, actions: RuleActions, apps: [ProcessIdentity]? = nil) async throws {
        try await state.change { $0.mode = choices.mode; $0.hasChosenMode = true }
        for (id, on) in [(FactoryGroups.macOSServicesID, choices.macOSServices), (FactoryGroups.iCloudServicesID, choices.iCloudServices)] {
            guard var group = state.library.group(id), group.isEnabled != on else { continue }
            group.isEnabled = on
            try await state.save(group)
        }
        let kinds = [(InstalledApps.Kind.apple, choices.appleApps), (.thirdParty, choices.thirdPartyApps)].filter { $0.1 }.map { $0.0 }
        if !kinds.isEmpty {
            let found: [ProcessIdentity]
            if let apps { found = apps } else { found = await Task.detached(priority: .userInitiated) { InstalledApps.scan() }.value }
            for kind in kinds {
                let changes = InstalledApps.changes(kind, apps: found, existing: state.rules, library: state.library)
                if !changes.isEmpty { try await state.change(changes) }
            }
        }
        if choices.blocksAds, let entry = RuleActions.catalog.first(where: { $0.id == SetupChoices.adsListID }) {
            try await actions.add([entry])
        }
    }
}

private struct ModeChoiceView: View {
    let closer: SheetCloser
    let start: (SetupChoices) -> Void
    let importInstead: () -> Void
    @State private var choices = SetupChoices()

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("How should GuardDog start?")
                .font(.gd(17, .bold))
                .foregroundStyle(Theme.textPrimary)
            Text("GuardDog’s network filter is running. Choose what it does with a connection none of your rules covers. You can change this at any time in the Filter menu.")
                .font(.gd(12.5))
                .foregroundStyle(Theme.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
            VStack(spacing: 8) {
                ForEach(FilterMode.allCases, id: \.self) { option in
                    ModeOption(mode: option, recommended: option == .allowSilently, isChosen: choices.mode == option) { choices.mode = option }
                }
            }
            Text("Start with")
                .font(.gd(13, .semibold))
                .foregroundStyle(Theme.textPrimary)
                .padding(.top, 4)
            VStack(alignment: .leading, spacing: 8) {
                StartOption(title: "macOS Services", detail: "macOS’s background services may connect, but not the general-purpose tools a script could use.",
                            isOn: $choices.macOSServices)
                StartOption(title: "iCloud Services", detail: "macOS’s background services may reach iCloud, so syncing goes on with the first group off.",
                            isOn: $choices.iCloudServices)
                StartOption(title: "Apple Apps", detail: "A rule for each of Apple’s apps on this Mac (Safari, Mail, Music…) lets it connect anywhere.",
                            isOn: $choices.appleApps)
                StartOption(title: "Third Party Apps", detail: "A rule for each app you have now lets it connect anywhere. Apps you install later still ask.",
                            isOn: $choices.thirdPartyApps)
                StartOption(title: "Block Ads and Trackers", detail: "Subscribes to a blocklist of advertising and tracking servers, downloaded now and kept up to date.",
                            isOn: $choices.blocksAds)
            }
            Text("Each is a group in Rules, to turn off or change at any time.")
                .font(.gd(11.5))
                .foregroundStyle(Theme.textSecondary)
            HStack {
                Button("Import from Another Firewall…") {
                    closer.close()
                    importInstead()
                }
                .help("Bring in the rules, blocklists and settings of a backup another firewall made, in place of these choices.")
                Spacer()
                Button("Start") {
                    start(choices)
                    closer.close()
                }
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 480)
    }
}

private struct StartOption: View {
    let title: String
    let detail: String
    @Binding var isOn: Bool

    var body: some View {
        Toggle(isOn: $isOn) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.gd(12.5, .semibold)).foregroundStyle(Theme.textPrimary)
                Text(detail).font(.gd(11.5)).foregroundStyle(Theme.textSecondary).fixedSize(horizontal: false, vertical: true)
            }
        }
        .toggleStyle(.checkbox)
        .accessibilityHint(detail)
    }
}

private struct ModeOption: View {
    let mode: FilterMode
    let recommended: Bool
    let isChosen: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: isChosen ? "largecircle.fill.circle" : "circle")
                    .font(.system(size: 15))
                    .foregroundStyle(isChosen ? Theme.accent : Theme.textTertiary)
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Text(mode.title).font(.gd(13, .semibold)).foregroundStyle(Theme.textPrimary)
                        if recommended {
                            Text("Recommended for the first days")
                                .font(.gd(10.5, .semibold))
                                .foregroundStyle(Theme.accentText)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 1)
                                .background(Capsule().fill(Theme.accent.opacity(Theme.badgeTint)))
                        }
                    }
                    Text(mode.explanation)
                        .font(.gd(11.5))
                        .foregroundStyle(Theme.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
            }
            .padding(10)
            .contentShape(Rectangle())
            .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(isChosen ? Theme.selection.opacity(0.5) : Theme.surface))
            .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).strokeBorder(isChosen ? Theme.accent : Theme.divider))
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isChosen ? .isSelected : [])
    }
}
