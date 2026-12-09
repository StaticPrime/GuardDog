import AppKit
import GuardDogKit
import SwiftUI

/// Settings ▸ Advanced: which new rules wait to be looked at, and which networks count as the local network.
struct AdvancedSettings: View {
    let app: AppModel
    private var settings: FilterSettingsBindings { FilterSettingsBindings(app: app) }
    @State private var newNetwork = ""
    @State private var problem: String?

    var body: some View {
        Form {
            Section {
                Toggle("Rules made by answering alerts", isOn: settings[\.advanced.marksNewRulesForReview])
                Toggle("Rules a subscribed group adds when it’s updated", isOn: settings[\.advanced.marksSubscribedRulesForReview])
            } header: {
                Text("List Under To Review")
            } footer: {
                Text("Rules waiting to be looked at are listed under To Review, with a blue dot, until you approve them. They work all the same meanwhile. Rules made silently, or when no one could answer, are always listed there.")
                    .font(.gd(11.5))
                    .foregroundStyle(.secondary)
            }
            Section {
                let networks = app.state.settings.advanced.extraLocalNetworks
                if networks.isEmpty {
                    Text("Only the private ranges count: 10.0.0.0/8, 172.16.0.0/12, 192.168.0.0/16, 100.64.0.0/10, link-local addresses and IPv6’s unique local addresses.")
                        .font(.gd(11.5))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                ForEach(networks, id: \.self) { network in
                    HStack {
                        Text(network).font(.code(12))
                        Spacer()
                        Button {
                            change { $0.removeAll { $0 == network } }
                        } label: {
                            Image(systemName: "minus.circle")
                        }
                        .buttonStyle(.borderless)
                        .help("Remove \(network)")
                        .accessibilityLabel("Remove \(network)")
                    }
                }
                HStack {
                    TextField("Network", text: $newNetwork, prompt: Text("192.0.2.0/24 or 2001:db8::/32"))
                        .labelsHidden()
                        .font(.code(12))
                        .onSubmit(add)
                    Button("Add", action: add)
                        .disabled(newNetwork.trimmingCharacters(in: .whitespaces).isEmpty)
                }
                if let problem {
                    Text(problem).font(.gd(11.5)).foregroundStyle(Theme.danger)
                }
            } header: {
                Text("Also the Local Network")
            } footer: {
                Text("Addresses in these networks count as the local network, for rules about it and for the Monitor’s local-network switch: a VPN’s addresses, or a company’s own. Write an address, a range (192.0.2.10-192.0.2.20) or a network (192.0.2.0/24).")
                    .font(.gd(11.5))
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .frame(width: 520)
        .disabled(!app.state.isLoaded)
    }

    private func add() {
        let entry = newNetwork.trimmingCharacters(in: .whitespaces)
        guard !entry.isEmpty else { return }
        guard AddressPattern(entry) != nil else {
            problem = "“\(entry)” isn’t an address, a range or a network."
            return
        }
        problem = nil
        newNetwork = ""
        change { if !$0.contains(entry) { $0.append(entry) } }
    }

    private func change(_ edit: @escaping (inout [String]) -> Void) {
        let app = app
        app.actions.run("The setting couldn’t be changed.") {
            try await app.state.change { edit(&$0.advanced.extraLocalNetworks) }
        }
    }
}
