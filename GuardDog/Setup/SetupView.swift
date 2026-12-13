import SwiftUI

/// What the window shows until GuardDog's network filter is running, on the page's backdrop as TidyPaws' and
/// HealthyPaws' landing pages are: the pug on its disc, the step in big rounded type with a line under it, the three
/// steps setting up takes, and the paw button that takes the next one.
struct SetupView: View {
    let setup: FilterSetup

    var body: some View {
        GeometryReader { geometry in
            ScrollView {
                content
                    .frame(maxWidth: .infinity, minHeight: geometry.size.height)
            }
            .scrollBounceBehavior(.basedOnSize)
        }
        .onBackdrop()
    }

    /// The pug beside the words, as big as fits; over them in a narrow window. Centered in the window when it fits,
    /// scrolled when the window is too short for it.
    private var content: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 56) {
                PugDisc(size: 270, busy: isBusy)
                words
            }
            HStack(spacing: 36) {
                PugDisc(size: 200, busy: isBusy)
                words
            }
            HStack(spacing: 28) {
                PugDisc(size: 150, busy: isBusy)
                words
            }
            VStack(alignment: .leading, spacing: 28) {
                PugDisc(size: 160, busy: isBusy)
                words
            }
        }
        .padding(.horizontal, 36)
        .padding(.vertical, 28)
    }

    private var words: some View {
        VStack(alignment: .leading, spacing: 24) {
            VStack(alignment: .leading, spacing: 10) {
                Text(heading)
                    .font(.system(size: 38, weight: .bold, design: .rounded))
                    .foregroundStyle(Theme.onBackdrop)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityAddTraits(.isHeader)
                if let message {
                    Text(message)
                        .font(.title3)
                        .foregroundStyle(Theme.onBackdropSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .textSelection(.enabled)
                }
            }
            if showsSteps { steps }
            buttons
        }
        .frame(maxWidth: 430, alignment: .leading)
        .animation(.easeInOut(duration: 0.2), value: setup.state)
    }

    private var heading: String {
        switch setup.state {
        case .checking: "Checking GuardDog’s network filter…"
        case .notInApplications: "Move GuardDog to Applications"
        case .notInstalled: "Install GuardDog’s network filter"
        case .installing: "Installing the network filter…"
        case .awaitingApproval: "Allow GuardDog’s network filter"
        case .needsRestart: "Restart your Mac to finish"
        case .filterOff: "Turn on GuardDog’s network filter"
        case .connecting: "Connecting to the network filter…"
        case .running: "GuardDog is watching"
        case .failed: "GuardDog’s network filter isn’t working"
        }
    }

    /// The one line under the step: what to do, or what went wrong. None while GuardDog is busy: the step says it.
    private var message: String? {
        switch setup.state {
        case .checking, .installing, .connecting, .running:
            return nil
        case .notInApplications:
            return "Quit GuardDog, move it to Applications, and open it again."
        case .notInstalled:
            return "GuardDog sees every connection through a network filter."
        case .awaitingApproval:
            if #available(macOS 15, *) {
                return "In System Settings, open General ▸ Login Items & Extensions, click ⓘ next to Network Extensions, and turn on GuardDog."
            }
            return "In System Settings, open Privacy & Security and click Allow under the message about GuardDog."
        case .needsRestart:
            return "macOS finishes installing the network filter when your Mac restarts."
        case .filterOff:
            return "It’s installed but turned off, so GuardDog can’t see connections."
        case let .failed(reason):
            return reason
        }
    }

    private var isBusy: Bool {
        switch setup.state {
        case .checking, .installing, .connecting: true
        default: false
        }
    }

    /// The paw button for the next step, and a frosted one beside it for the other way out.
    @ViewBuilder private var buttons: some View {
        switch setup.state {
        case .notInApplications:
            PawButton("Show GuardDog in Finder") { NSWorkspace.shared.activateFileViewerSelecting([Bundle.main.bundleURL]) }
        case .notInstalled:
            PawButton("Install Network Filter") { setup.install() }
                .keyboardShortcut(.defaultAction)
        case .awaitingApproval:
            PawButton("Open System Settings") { setup.openSystemSettings() }
                .keyboardShortcut(.defaultAction)
        case .filterOff:
            PawButton("Turn On Filter") { setup.turnOnFilter() }
                .keyboardShortcut(.defaultAction)
        case .failed:
            HStack(spacing: 12) {
                PawButton("Try Again") { setup.retry() }
                    .keyboardShortcut(.defaultAction)
                PawButton("Reinstall Filter", symbol: "arrow.clockwise", look: .frosted) { setup.reinstall() }
            }
        default:
            EmptyView()
        }
    }

    /// The three things setting up takes: those done ticked off in green, the next in GuardDog's orange, the rest to
    /// come.
    private var steps: some View {
        VStack(alignment: .leading, spacing: 10) {
            step(1, "Install the network filter", symbol: "arrow.down.to.line")
            step(2, "Allow it in System Settings", symbol: "gearshape.fill")
            step(3, "Let GuardDog filter network content", symbol: "shield.lefthalf.filled")
        }
    }

    /// The steps show while setting up goes ahead: not while GuardDog checks, nor when it's in the wrong folder or failed.
    private var showsSteps: Bool {
        switch setup.state {
        case .notInstalled, .installing, .awaitingApproval, .needsRestart, .filterOff, .connecting: true
        default: false
        }
    }

    private var stepsDone: Int {
        switch setup.state {
        case .checking, .notInApplications, .notInstalled, .installing, .failed: 0
        case .awaitingApproval: 1
        case .needsRestart, .filterOff: 2
        case .connecting, .running: 3
        }
    }

    private func step(_ number: Int, _ title: String, symbol: String) -> some View {
        let done = stepsDone >= number
        let next = stepsDone + 1 == number
        return HStack(spacing: 12) {
            IconTile(symbol: done ? "checkmark" : symbol, palette: done ? .green : next ? .orange : .slate, size: 28)
            Text(title)
                .font(.headline)
                .foregroundStyle(done ? Theme.onBackdropSecondary : Theme.onBackdrop)
        }
        .accessibilityElement(children: .combine)
        .accessibilityValue(done ? "Done" : "To do")
    }
}
