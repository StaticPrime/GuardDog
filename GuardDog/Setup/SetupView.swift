import SwiftUI

/// What the window shows until GuardDog's network filter is running: where setting it up stands, what to do next, and
/// the button that does it.
struct SetupView: View {
    let setup: FilterSetup

    var body: some View {
        GeometryReader { geometry in
            ScrollView {
                content
                    .frame(maxWidth: .infinity, minHeight: geometry.size.height)
            }
        }
        .background(Theme.canvas)
    }

    /// Centered in the window when it fits; scrolled when the window is too short for it.
    private var content: some View {
        VStack(spacing: 18) {
            Image("AboutLogo")
                .resizable()
                .interpolation(.high)
                .frame(width: 132, height: 132)
                .accessibilityHidden(true)
            VStack(spacing: 8) {
                Text(heading)
                    .font(.gd(20, .semibold))
                    .foregroundStyle(Theme.textPrimary)
                    .multilineTextAlignment(.center)
                Text(message)
                    .font(.gd(13))
                    .foregroundStyle(Theme.textSecondary)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 460)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if isBusy { ProgressView().controlSize(.small) }
            buttons
            steps
                .padding(.top, 6)
        }
        .padding(36)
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

    private var message: String {
        switch setup.state {
        case .checking, .installing, .connecting, .running:
            return "This takes a moment."
        case .notInApplications:
            return "macOS runs GuardDog’s network filter only from the Applications folder. Quit GuardDog, move it to Applications, and open it again."
        case .notInstalled:
            return "GuardDog sees every connection through a network filter that macOS runs apart from the app. Installing it takes a moment. macOS then asks you twice: to allow the filter in System Settings, and to let GuardDog filter network content."
        case .awaitingApproval:
            if #available(macOS 15, *) {
                return "In System Settings, open General ▸ Login Items & Extensions, click ⓘ next to Network Extensions, and turn on GuardDog. GuardDog carries on as soon as you do."
            }
            return "In System Settings, open Privacy & Security and click Allow under the message about GuardDog. GuardDog carries on as soon as you do."
        case .needsRestart:
            return "macOS finishes installing the network filter when your Mac restarts."
        case .filterOff:
            return "The network filter is installed but turned off, so GuardDog can’t see connections. Turning it on asks you to let GuardDog filter network content."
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

    @ViewBuilder private var buttons: some View {
        HStack(spacing: 10) {
            switch setup.state {
            case .notInApplications:
                Button("Show GuardDog in Finder") { NSWorkspace.shared.activateFileViewerSelecting([Bundle.main.bundleURL]) }
                    .controlSize(.large)
            case .notInstalled:
                Button("Install Network Filter") { setup.install() }
                    .controlSize(.large)
                    .keyboardShortcut(.defaultAction)
            case .awaitingApproval:
                Button("Open System Settings") { setup.openSystemSettings() }
                    .controlSize(.large)
                    .keyboardShortcut(.defaultAction)
            case .filterOff:
                Button("Turn On Filter") { setup.turnOnFilter() }
                    .controlSize(.large)
                    .keyboardShortcut(.defaultAction)
            case .failed:
                Button("Try Again") { setup.retry() }
                    .controlSize(.large)
                    .keyboardShortcut(.defaultAction)
                Button("Reinstall Filter") { setup.reinstall() }
                    .controlSize(.large)
            default:
                EmptyView()
            }
        }
    }

    /// The three things setting up takes, ticked off as they're done.
    private var steps: some View {
        VStack(alignment: .leading, spacing: 9) {
            step(1, "Install the network filter", done: stepsDone >= 1)
            step(2, "Allow it in System Settings", done: stepsDone >= 2)
            step(3, "Let GuardDog filter network content", done: stepsDone >= 3)
        }
        .padding(16)
        .frame(width: 360, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Theme.surface))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Theme.divider))
    }

    private var stepsDone: Int {
        switch setup.state {
        case .checking, .notInApplications, .notInstalled, .installing, .failed: 0
        case .awaitingApproval: 1
        case .needsRestart, .filterOff: 2
        case .connecting, .running: 3
        }
    }

    private func step(_ number: Int, _ title: String, done: Bool) -> some View {
        HStack(spacing: 10) {
            ZStack {
                Circle().fill(done ? Theme.success : Theme.accentFill)
                if done {
                    Image(systemName: "checkmark").font(.system(size: 10, weight: .bold)).foregroundStyle(Theme.surface)
                } else {
                    Text("\(number)").font(.gd(11, .bold)).foregroundStyle(Theme.onAccent)
                }
            }
            .frame(width: 20, height: 20)
            .accessibilityHidden(true)
            Text(title)
                .font(.gd(12.5))
                .foregroundStyle(done ? Theme.textSecondary : Theme.textPrimary)
        }
        .accessibilityElement(children: .combine)
        .accessibilityValue(done ? "Done" : "To do")
    }
}
