import AppKit
import GuardDogKit
import Observation
import SwiftUI

/// What HealthyPaws says about the programs someone chose "Scan with HealthyPaws" for: a small floating window, filled
/// in as the answers come.
@MainActor
enum HealthyPawsPanel {
    private static var panel: NSPanel?
    private static let checks = HealthyPawsChecks()

    static func check(_ programs: [ProcessIdentity]) {
        if panel?.isVisible != true { checks.clear() }
        checks.add(programs)
        show()
    }

    private static func show() {
        if let panel, panel.isVisible {
            panel.orderFrontRegardless()
            return
        }
        let closer = SheetCloser()
        let host = NSHostingController(rootView: HealthyPawsChecksView(checks: checks, closer: closer).floatingGlass())
        host.sizingOptions = .preferredContentSize
        let panel = KeyablePanel(contentViewController: host)
        panel.title = "HealthyPaws"
        panel.styleMask = [.titled, .closable, .nonactivatingPanel]
        panel.wearGlass()
        panel.level = .floating
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.identifier = NSUserInterfaceItemIdentifier("GuardDogHealthyPawsChecks")
        panel.isReleasedWhenClosed = false
        closer.window = panel
        if let screen = NSScreen.main?.visibleFrame {
            panel.setFrameTopLeftPoint(NSPoint(x: screen.maxX - panel.frame.width - 16, y: screen.maxY - 16))
        }
        panel.orderFrontRegardless()
        Self.panel = panel
    }
}

/// "Scan with HealthyPaws" in a SwiftUI menu about these programs; nothing unless GuardDog and HealthyPaws work together
/// and one of them can be checked.
struct HealthyPawsScanButton: View {
    let programs: [ProcessIdentity]
    /// What to do first: GuardDog Helper's panel closes.
    var before: () -> Void = {}

    var body: some View {
        let programs = HealthyPaws.checkable(programs)
        if HealthyPaws.isOn, !programs.isEmpty {
            Button(HealthyPaws.scanTitle) {
                before()
                HealthyPawsPanel.check(programs)
            }
        }
    }
}

/// The programs being checked, one after another, and what came of each.
@Observable
@MainActor
final class HealthyPawsChecks {
    struct Item: Identifiable {
        /// The path asked about.
        let id: String
        let name: String
        var verdict: LinkVerdict?
        /// Why there's no verdict.
        var failure: String?

        var isWaiting: Bool { verdict == nil && failure == nil }
    }

    private(set) var items: [Item] = []
    @ObservationIgnored private var isChecking = false

    func clear() {
        items.removeAll { !$0.isWaiting }
    }

    func add(_ programs: [ProcessIdentity]) {
        for program in programs {
            let path = program.checkPath
            items.removeAll { $0.id == path && !$0.isWaiting }
            if !items.contains(where: { $0.id == path }) { items.append(Item(id: path, name: program.displayName)) }
        }
        guard !isChecking else { return }
        isChecking = true
        Task {
            let client = HealthyPawsClient(team: HealthyPaws.team)
            while let path = items.first(where: \.isWaiting)?.id {
                var verdict: LinkVerdict?
                var failure: String?
                do {
                    verdict = try await client.report(ReportRequest(path: path, evidence: [], caller: .guardDog))
                } catch {
                    failure = error.localizedDescription
                }
                guard let index = items.firstIndex(where: { $0.id == path }) else { continue }
                items[index].verdict = verdict
                items[index].failure = failure
            }
            isChecking = false
        }
    }
}

private struct HealthyPawsChecksView: View {
    let checks: HealthyPawsChecks
    let closer: SheetCloser

    private var found: Bool {
        checks.items.contains { $0.verdict?.result == .threat || $0.verdict?.result == .suspicious }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    ForEach(checks.items) { row($0) }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(height: min(280, CGFloat(checks.items.count) * 42))
            HStack {
                if found {
                    Button("Open HealthyPaws") {
                        if let url = HealthyPaws.appURL {
                            NSWorkspace.shared.openApplication(at: url, configuration: .init())
                        }
                    }
                }
                Spacer()
                Button("Close") { closer.close() }
                    .keyboardShortcut(.cancelAction)
            }
        }
        .padding(16)
        .frame(width: 380)
    }

    private func row(_ item: HealthyPawsChecks.Item) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Group {
                if item.isWaiting {
                    ProgressView().controlSize(.small)
                } else {
                    Image(systemName: symbol(item)).font(.system(size: 17)).foregroundStyle(color(item))
                }
            }
            .frame(width: 22)
            .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(item.name).font(.gd(12.5, .semibold)).foregroundStyle(Theme.textPrimary).lineLimit(1)
                Text(words(item)).font(.gd(11.5)).foregroundStyle(Theme.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .accessibilityElement(children: .combine)
    }

    private func symbol(_ item: HealthyPawsChecks.Item) -> String {
        switch item.verdict?.result {
        case .clean: "checkmark.shield.fill"
        case .suspicious: "exclamationmark.triangle.fill"
        case .threat: "xmark.shield.fill"
        case .failed, nil: "questionmark.circle"
        }
    }

    private func color(_ item: HealthyPawsChecks.Item) -> Color {
        switch item.verdict?.result {
        case .clean: Theme.success
        case .suspicious: Theme.warning
        case .threat: Theme.danger
        case .failed, nil: Theme.textSecondary
        }
    }

    private func words(_ item: HealthyPawsChecks.Item) -> String {
        if let failure = item.failure { return failure }
        guard let verdict = item.verdict else { return "HealthyPaws is checking it…" }
        let names = Set(verdict.threats.map(\.name)).sorted().joined(separator: ", ")
        return switch verdict.result {
        case .clean: "HealthyPaws found nothing."
        case .suspicious: "Looks suspicious: \(names). HealthyPaws has the details."
        case .threat: "Threat found: \(names). HealthyPaws has the details."
        case .failed: verdict.error ?? "HealthyPaws couldn’t check it."
        }
    }
}
