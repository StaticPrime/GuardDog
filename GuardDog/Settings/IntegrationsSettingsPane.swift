import AppKit
import GuardDogKit
import SwiftUI

/// Settings ▸ Integrations: working with HealthyPaws, PuggleSoft's malware scanner. There's one switch for the pair:
/// turned off here, it's off in HealthyPaws too.
struct IntegrationsSettings: View {
    let app: AppModel
    @State private var isOn = HealthyPaws.isOn
    @State private var reach = Reach.checking

    /// Whether HealthyPaws answered when it was last asked.
    private enum Reach { case checking, answered, silent }

    private var isInstalled: Bool { HealthyPaws.isInstalled }

    /// Whether any blocklist is on that has programs sent by themselves.
    private var hasThreatList: Bool {
        !ThreatLists.ids(of: app.state.library.blocklists, catalog: RuleActions.catalog).isEmpty
    }

    var body: some View {
        Form {
            Section {
                if !isInstalled {
                    Text("HealthyPaws, PuggleSoft’s free malware scanner, isn’t installed on this Mac.")
                        .foregroundStyle(Theme.textSecondary)
                } else if reach == .silent, !isOn {
                    Text("HealthyPaws didn’t answer. Open it once, or update it to a version that works with GuardDog.")
                        .foregroundStyle(Theme.textSecondary)
                } else {
                    Toggle("Work with HealthyPaws", isOn: Binding(get: { isOn }, set: set))
                    if reach == .silent {
                        Text("HealthyPaws didn’t answer just now. It hears this the next time the two are in touch.")
                            .font(.gd(11.5)).foregroundStyle(Theme.warning)
                    }
                }
            } header: {
                Text("HealthyPaws")
            } footer: {
                Text("GuardDog sends HealthyPaws a program to check when it’s stopped from reaching a place on a malware, phishing, scam or threat-address blocklist, and any program you choose Scan with HealthyPaws for. HealthyPaws can ask what a program has been doing, and have it cut off from the internet if you say so. Turning this off turns it off in HealthyPaws too. None of it leaves your Mac.")
                    .font(.gd(11.5))
                    .foregroundStyle(.secondary)
            }
            if isOn, isInstalled, app.state.isLoaded, !hasThreatList {
                Section {
                    Text("None of those blocklists is on, so nothing is sent by itself. You can still choose Scan with HealthyPaws.")
                        .font(.gd(11.5)).foregroundStyle(Theme.warning)
                    Button("Show Blocklists") { AppDestination.open(.blocklists) }
                }
            }
        }
        .formStyle(.grouped)
        .frame(width: 520)
        .task { await ask() }
        .onReceive(DistributedNotificationCenter.default().publisher(for: HealthyPaws.consentChanged)
            .receive(on: DispatchQueue.main)) { _ in isOn = HealthyPaws.isOn }
    }

    private func ask() async {
        isOn = HealthyPaws.isOn
        guard isInstalled else { return }
        reach = await HealthyPaws.sync() == nil ? .silent : .answered
        isOn = HealthyPaws.isOn
    }

    private func set(_ on: Bool) {
        isOn = on
        Task {
            await HealthyPaws.answer(on)
            isOn = HealthyPaws.isOn
        }
    }
}
