import AppKit
import GuardDogKit
import SwiftUI

/// The question GuardDog Helper asks, once, when HealthyPaws is on the Mac and no one has said whether the two should
/// work together. Closing it without choosing leaves it unanswered, to be asked again; no key answers it, so typing as it
/// appears can't.
@MainActor
enum HealthyPawsPrompt {
    private static var panel: NSPanel?

    static var isShown: Bool { panel?.isVisible == true }

    static func show() {
        guard !isShown else { return }
        let closer = SheetCloser()
        let host = NSHostingController(rootView: HealthyPawsQuestion(closer: closer).floatingGlass())
        host.sizingOptions = .preferredContentSize
        let panel = KeyablePanel(contentViewController: host)
        panel.title = "HealthyPaws"
        panel.styleMask = [.titled, .closable, .nonactivatingPanel]
        panel.wearGlass()
        panel.level = .floating
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.identifier = NSUserInterfaceItemIdentifier("GuardDogHealthyPawsQuestion")
        panel.isReleasedWhenClosed = false
        closer.window = panel
        if let screen = NSScreen.main?.visibleFrame {
            panel.setFrameTopLeftPoint(NSPoint(x: screen.maxX - panel.frame.width - 16, y: screen.maxY - 16))
        }
        panel.orderFrontRegardless()
        Self.panel = panel
    }

    static func close() {
        panel?.close()
        panel = nil
    }
}

private struct HealthyPawsQuestion: View {
    let closer: SheetCloser

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: "cross.case.fill")
                    .font(.system(size: 28))
                    .foregroundStyle(Theme.accent)
                    .frame(width: 44)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 4) {
                    Text("HealthyPaws is on this Mac. Should GuardDog work with it?")
                        .font(.gd(14, .semibold)).foregroundStyle(Theme.textPrimary)
                        .fixedSize(horizontal: false, vertical: true)
                    Text("""
                        A program stopped from reaching a malware, phishing or scam address is sent to HealthyPaws to be \
                        checked, and you can send any program yourself. HealthyPaws can ask what a program has been \
                        doing, and have it cut off if you say so. None of it leaves your Mac.
                        """)
                        .font(.gd(12)).foregroundStyle(Theme.textSecondary).fixedSize(horizontal: false, vertical: true)
                    Text("You can change this later in GuardDog’s Settings ▸ Integrations.")
                        .font(.gd(11.5)).foregroundStyle(Theme.textTertiary).fixedSize(horizontal: false, vertical: true)
                }
            }
            HStack {
                Spacer()
                Button("No Thanks") { answer(false) }
                Button("Turn On") { answer(true) }
                    .buttonStyle(.borderedProminent)
                    .tint(Theme.accentFill)
            }
        }
        .padding(16)
        .frame(width: 440)
    }

    private func answer(_ on: Bool) {
        closer.close()
        Task { await HealthyPaws.answer(on) }
    }
}
