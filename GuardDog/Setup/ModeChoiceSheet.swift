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

/// The question, on the setup's deep backdrop as the rest of the setup is: the pug, the question in big rounded type,
/// the three modes as cards to choose from, what to start with as tick boxes, and Start.
private struct ModeChoiceView: View {
    let closer: SheetCloser
    let start: (SetupChoices) -> Void
    let importInstead: () -> Void
    @State private var choices = SetupChoices()

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack(spacing: 20) {
                PugDisc(size: 96)
                VStack(alignment: .leading, spacing: 6) {
                    Text("How should GuardDog start?")
                        .font(.system(size: 28, weight: .bold, design: .rounded))
                        .foregroundStyle(Theme.onBackdrop)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityAddTraits(.isHeader)
                    Text("Choose what GuardDog does with a connection none of your rules covers.")
                        .foregroundStyle(Theme.onBackdropSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            VStack(spacing: 8) {
                ForEach(FilterMode.allCases, id: \.self) { option in
                    ModeOption(mode: option, recommended: option == .allowSilently, isChosen: choices.mode == option) { choices.mode = option }
                }
            }
            VStack(alignment: .leading, spacing: 10) {
                Text("Start with")
                    .font(.headline)
                    .foregroundStyle(Theme.onBackdrop)
                    .accessibilityAddTraits(.isHeader)
                // Two to a row, each saying what it does when the pointer rests on it.
                Grid(alignment: .leading, horizontalSpacing: 24, verticalSpacing: 12) {
                    GridRow {
                        StartOption(title: "macOS Services", detail: "macOS’s background services may connect, but not the general-purpose tools a script could use.",
                                    isOn: $choices.macOSServices)
                        StartOption(title: "iCloud Services", detail: "macOS’s background services may reach iCloud, so syncing goes on with the first group off.",
                                    isOn: $choices.iCloudServices)
                    }
                    GridRow {
                        StartOption(title: "Apple Apps", detail: "A rule for each of Apple’s apps on this Mac (Safari, Mail, Music…) lets it connect anywhere.",
                                    isOn: $choices.appleApps)
                        StartOption(title: "Third Party Apps", detail: "A rule for each app you have now lets it connect anywhere. Apps you install later still ask.",
                                    isOn: $choices.thirdPartyApps)
                    }
                    GridRow {
                        StartOption(title: "Block Ads and Trackers", detail: "Subscribes to a blocklist of advertising and tracking servers, downloaded now and kept up to date.",
                                    isOn: $choices.blocksAds)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(16)
                .backdropCard(radius: 16)
            }
            HStack {
                Button("Import from Another Firewall…") {
                    closer.close()
                    importInstead()
                }
                .buttonStyle(PillButtonStyle(compact: true))
                .help("Bring in the rules, blocklists and settings of a backup another firewall made, in place of these choices.")
                Spacer()
                PawButton("Start") {
                    start(choices)
                    closer.close()
                }
                .keyboardShortcut(.defaultAction)
            }
            .padding(.top, 2)
        }
        .padding(24)
        .frame(width: 540)
        .background { SceneBackdrop(.monitor) }
        .onBackdrop()
    }
}

/// Something to start with: an orange tick box and its name, which ticks it too, saying what it does when the pointer
/// rests on it.
private struct StartOption: View {
    let title: String
    let detail: String
    @Binding var isOn: Bool

    var body: some View {
        HStack(spacing: 10) {
            Toggle(title, isOn: $isOn)
                .toggleStyle(TickBoxStyle())
                .accessibilityHint(detail)
            Text(title)
                .font(.body.weight(.semibold))
                .foregroundStyle(Theme.onBackdrop)
                .fixedSize()
                .contentShape(Rectangle())
                .onTapGesture { isOn.toggle() }
                // The tick box says it all to VoiceOver, with these words as its name.
                .accessibilityHidden(true)
        }
        .help(detail)
    }
}

/// A mode to choose, as a card: its tile, its name and what it does, ringed in white when it's the one chosen.
private struct ModeOption: View {
    let mode: FilterMode
    let recommended: Bool
    let isChosen: Bool
    let action: () -> Void

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 14, style: .continuous)
        Button(action: action) {
            HStack(alignment: .top, spacing: 12) {
                IconTile(symbol: symbol, palette: palette, size: 30)
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 8) {
                        Text(mode.title).font(.body.weight(.semibold)).foregroundStyle(Theme.onBackdrop)
                        if recommended {
                            // Dark words on a white capsule, as the sidebar's To Review badge: 17:1.
                            Text("Recommended for the first days")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(Theme.pawInk)
                                .padding(.horizontal, 7)
                                .padding(.vertical, 2)
                                .background(Capsule().fill(.white))
                        }
                    }
                    Text(mode.explanation)
                        .font(.callout)
                        .foregroundStyle(Theme.onBackdropSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
                Image(systemName: isChosen ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundStyle(isChosen ? Theme.onBackdrop : Theme.onBackdropSecondary)
                    .accessibilityHidden(true)
            }
            .padding(12)
            .contentShape(shape)
            // The chosen card is a little lighter (white words at 0.88 still read at 4.6:1 or better on it) and ringed.
            .background(shape.fill(.white.opacity(isChosen ? 0.12 : 0.06)))
            .overlay(shape.strokeBorder(.white.opacity(isChosen ? 0.85 : 0.16), lineWidth: isChosen ? 1.5 : 1))
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isChosen ? .isSelected : [])
    }

    private var symbol: String {
        switch mode {
        case .ask: "questionmark"
        case .allowSilently: "checkmark"
        case .denySilently: "xmark"
        }
    }

    private var palette: TilePalette {
        switch mode {
        case .ask: .orange
        case .allowSilently: .green
        case .denySilently: .coral
        }
    }
}
