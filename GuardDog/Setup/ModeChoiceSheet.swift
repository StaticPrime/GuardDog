import AppKit
import GuardDogKit
import SwiftUI

/// Asked once, the first time the network filter runs: what GuardDog does with connections no rule covers. Allowing
/// silently for a few days is recommended, so the rules fill in from what the Mac really does before GuardDog asks.
@MainActor
enum ModeChoiceSheet {
    private(set) static weak var current: NSWindow?

    static func show(over window: NSWindow, state: FilterState, actions: RuleActions) {
        let closer = SheetCloser()
        let host = NSHostingController(rootView: ModeChoiceView(closer: closer) { mode in
            actions.run("The mode couldn’t be set.") {
                try await state.change { $0.mode = mode; $0.hasChosenMode = true }
            }
        })
        host.sizingOptions = .preferredContentSize
        let sheet = NSWindow(contentViewController: host)
        sheet.title = "How should GuardDog start?"
        sheet.styleMask = [.titled]
        sheet.identifier = NSUserInterfaceItemIdentifier("GuardDogModeChoice")
        closer.window = sheet
        current = sheet
        window.beginSheet(sheet)
    }
}

private struct ModeChoiceView: View {
    let closer: SheetCloser
    let choose: (FilterMode) -> Void
    @State private var mode: FilterMode = .allowSilently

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
                    ModeOption(mode: option, recommended: option == .allowSilently, isChosen: mode == option) { mode = option }
                }
            }
            HStack {
                Spacer()
                Button("Start") {
                    choose(mode)
                    closer.close()
                }
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 480)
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
