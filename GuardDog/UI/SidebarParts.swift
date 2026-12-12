import GuardDogKit
import SwiftUI

/// GuardDog's name at the top of the sidebar, big and rounded, as large as fits.
struct SidebarTitle: View {
    var body: some View {
        Text("GuardDog")
            .font(.system(size: 40, weight: .bold, design: .rounded))
            .foregroundStyle(Theme.onBackdrop)
            .lineLimit(1)
            .minimumScaleFactor(0.5)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
            .accessibilityAddTraits(.isHeader)
            .ignoresSafeArea()
    }
}

/// The menus at the sidebar's foot: what the filter does (the modes and its switch), and the profile that's on.
enum SidebarMenu {
    case mode, profile
}

/// The sidebar's foot: what the filter is doing as a pill that opens the modes and the filter's switch, and the
/// profile that's on as a pill that opens the profiles, on a frosted card. On the rail, a frosted button for each.
struct SidebarFoot: View {
    let setup: FilterSetup
    let state: FilterState
    /// The rail's foot: the two buttons alone.
    let compact: Bool
    /// Opens a menu by the pill, given in the foot's own coordinates (from its top left).
    let open: (SidebarMenu, CGRect) -> Void
    @State private var frames: [SidebarMenu: CGRect] = [:]

    nonisolated static let space = "SidebarFoot"

    var body: some View {
        // A filter off for a while says so until the moment it's on again.
        let schedule: [Date] = if case let .offUntil(end) = state.settings.filterSwitch { [end.addingTimeInterval(0.5)] } else { [] }
        TimelineView(.explicit(schedule)) { _ in
            Group {
                if compact {
                    VStack(spacing: 8) {
                        railButton(.mode)
                        railButton(.profile)
                    }
                    .padding(.vertical, 10)
                    .frame(maxWidth: .infinity)
                } else {
                    VStack(spacing: 8) {
                        pill(.mode)
                        pill(.profile)
                    }
                    .padding(10)
                    .backdropCard(radius: 16)
                    .padding(10)
                }
            }
        }
        .coordinateSpace(.named(Self.space))
        .onBackdrop()
        .ignoresSafeArea()
    }

    private func pill(_ menu: SidebarMenu) -> some View {
        Button { open(menu, frames[menu] ?? .zero) } label: {
            HStack(spacing: 8) {
                switch menu {
                case .mode:
                    // A symbol beside the word, in the state's colour: 3:1 or better on the pill.
                    Circle().fill(FilterStateWords.color(setup, state)).frame(width: 8, height: 8)
                case .profile:
                    Image(systemName: SidebarSymbols.profile).font(.system(size: 12, weight: .semibold))
                }
                Text(title(menu))
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
                    .truncationMode(.tail)
                Spacer(minLength: 4)
                Image(systemName: "chevron.up.chevron.down").font(.system(size: 10, weight: .semibold))
            }
            .frame(maxWidth: .infinity)
        }
        .buttonStyle(PillButtonStyle(compact: true))
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(Self.space)) } action: { frames[menu] = $0 }
        .help(help(menu))
        .accessibilityLabel(spoken(menu))
    }

    private func railButton(_ menu: SidebarMenu) -> some View {
        FrostedIconButton(symbol: menu == .mode ? FilterStateWords.symbol(setup, state) : SidebarSymbols.profile,
                          label: spoken(menu), help: "\(spoken(menu))\n\(help(menu))") {
            open(menu, frames[menu] ?? .zero)
        }
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(Self.space)) } action: { frames[menu] = $0 }
    }

    private func title(_ menu: SidebarMenu) -> String {
        switch menu {
        case .mode: FilterStateWords.word(setup, state)
        case .profile: state.activeProfile?.name ?? "No Profile"
        }
    }

    private func spoken(_ menu: SidebarMenu) -> String {
        switch menu {
        case .mode: "Filter: \(title(.mode))"
        case .profile: "Profile: \(title(.profile))"
        }
    }

    private func help(_ menu: SidebarMenu) -> String {
        switch menu {
        case .mode: "What GuardDog does with connections no rule covers, and the filter switch"
        case .profile: "The profile that’s on: its rules apply, along with the rules for every profile"
        }
    }
}

/// What the filter is doing, in the sidebar's words: Asking, Allowing Silently, Denying Silently or Off (with a
/// profile's mode, when it sets one), and while it's being set up, where that stands, in words short enough for the
/// pill (the setup itself says more).
enum FilterStateWords {
    static func word(_ setup: FilterSetup, _ state: FilterState) -> String {
        guard setup.state.isRunning, state.isLoaded else { return setupWord(setup.state) }
        guard state.settings.filterSwitch.isOn(at: Date()) else { return "Off" }
        return switch state.mode {
        case .ask: "Asking"
        case .allowSilently: "Allowing Silently"
        case .denySilently: "Denying Silently"
        }
    }

    private static func setupWord(_ step: FilterSetupState) -> String {
        switch step {
        case .checking: "Checking…"
        case .notInApplications: "Not in Applications"
        case .notInstalled: "Not Installed"
        case .installing: "Installing…"
        case .awaitingApproval: "Needs Your Approval"
        case .needsRestart: "Restart Needed"
        case .filterOff: "Filter Off"
        case .connecting, .running: "Connecting…"
        case .failed: "Not Working"
        }
    }

    /// The dot beside the words, on the dark sidebar: green while asking, amber while deciding silently or waiting on
    /// a step of the setup, red while off or broken.
    static func color(_ setup: FilterSetup, _ state: FilterState) -> Color {
        switch setup.state {
        case .running:
            guard state.isLoaded else { return Theme.onBackdropGood }
            if !state.settings.filterSwitch.isOn(at: Date()) { return Theme.onBackdropAlarm }
            return state.mode == .ask ? Theme.onBackdropGood : Theme.onBackdropCaution
        case .failed, .filterOff, .notInApplications: return Theme.onBackdropAlarm
        case .awaitingApproval, .notInstalled, .needsRestart: return Theme.onBackdropCaution
        case .checking, .installing, .connecting: return Theme.onBackdropSecondary
        }
    }

    /// The rail's symbol for it.
    static func symbol(_ setup: FilterSetup, _ state: FilterState) -> String {
        guard setup.state.isRunning, state.isLoaded else { return "shield" }
        guard state.settings.filterSwitch.isOn(at: Date()) else { return "shield.slash" }
        return state.mode == .ask ? "shield.lefthalf.filled" : "shield"
    }
}
