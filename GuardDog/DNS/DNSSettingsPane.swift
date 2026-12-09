import AppKit
import GuardDogKit
import SwiftUI

/// Settings ▸ DNS: GuardDog's DNS proxy on or off, the servers it asks (and a test of each), what happens when they
/// don't answer, DNS-level blocking, and the domains left to the network's own servers.
struct DNSSettingsPane: View {
    let app: AppModel
    @State private var choosing = false
    @State private var tests: [DNSServer: TestState] = [:]
    @State private var newException = ""

    private var state: FilterState { app.state }
    private var settings: DNSSettings { state.settings.dns }
    private var standing: DNSProxyStanding { app.dnsProxy.standing }

    enum TestState: Equatable {
        case running
        case done(DNSTestResult)
    }

    var body: some View {
        Form {
            proxySection
            serversSection
            Section {
                Toggle("Answer names on a blocklist “no such domain”", isOn: change(\.blocksListedNames))
            } header: {
                Text("Blocking")
            } footer: {
                Text("Apps learn at once that a listed name doesn’t exist, rather than trying to connect and being denied. A rule that allows an app to reach the name still decides first.")
                    .font(.gd(11.5)).foregroundStyle(.secondary)
            }
            exceptionsSection
        }
        .formStyle(.grouped)
        .frame(width: 520)
        .disabled(!state.isLoaded || standing == .unsupported)
        .onAppear {
            app.dns.watch()
            #if DEBUG
            // `-GDSettings dns -GDOpen dnsCatalog` shows the server catalog, for snapshots.
            if UserDefaults.standard.string(forKey: "GDOpen") == "dnsCatalog" { choosing = true }
            #endif
        }
        .onDisappear { app.dns.unwatch() }
        .sheet(isPresented: $choosing) {
            DNSCatalogSheet(catalog: app.dns.catalog, exclude: settings.servers.compactMap(\.catalogID)) { server in
                choosing = false
                guard let server else { return }
                app.changeDNS { $0.servers = Array(($0.servers + [server]).prefix(DNSSettings.maximumServers)) }
            }
        }
    }

    private var proxySection: some View {
        Section {
            Toggle("Answer DNS lookups with GuardDog", isOn: Binding(get: { settings.isOn }, set: { app.setDNS($0) }))
            LabeledContent("Status") {
                DNSStatusLabel(state: settings.isOn ? app.dns.report.state : .off)
            }
            if let problem = standing.problem, settings.isOn || standing == .unsupported {
                VStack(alignment: .leading, spacing: 6) {
                    Text(problem).font(.gd(11.5)).foregroundStyle(Theme.warning).fixedSize(horizontal: false, vertical: true)
                    if standing == .turnedOffElsewhere {
                        HStack {
                            Spacer()
                            Button("Turn On Again") { app.setDNS(true) }
                        }
                    }
                }
            }
        } header: {
            Text("DNS proxy")
        } footer: {
            Text("GuardDog’s network filter answers every app’s DNS lookups, and notes which app looked up which name, so connections show the names apps asked for. It can send the lookups encrypted to servers you choose. macOS asks the first time it’s turned on.")
                .font(.gd(11.5)).foregroundStyle(.secondary)
        }
    }

    private var serversSection: some View {
        Section {
            if settings.servers.isEmpty {
                Text("None: lookups go to the network’s own DNS servers, unencrypted.")
                    .foregroundStyle(Theme.textSecondary)
            }
            ForEach(Array(settings.servers.enumerated()), id: \.element) { index, server in
                serverRow(server, index: index)
            }
            if settings.servers.count < DNSSettings.maximumServers {
                HStack {
                    Spacer()
                    Button(settings.servers.isEmpty ? "Choose a Server…" : "Add a Second Server…") { choosing = true }
                }
            }
            Picker("When they don’t answer", selection: change(\.whenUnreachable)) {
                ForEach(DNSUnreachable.allCases, id: \.self) { Text($0.title).tag($0) }
            }
            .disabled(settings.servers.isEmpty)
        } header: {
            Text("Servers")
        } footer: {
            Text("GuardDog asks the first choice. If it hasn’t answered after 0.2 seconds, it asks the second too and takes the first answer. A server that fails three times in a row is asked last for a minute. Local names, a VPN’s domains and the exceptions below always go to the network’s own servers.")
                .font(.gd(11.5)).foregroundStyle(.secondary)
        }
    }

    private func serverRow(_ server: DNSServer, index: Int) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                Image(systemName: server.transport.isEncrypted ? "lock.fill" : "lock.open")
                    .foregroundStyle(server.transport.isEncrypted ? Theme.allowed : Theme.warning)
                    .accessibilityLabel(server.transport.isEncrypted ? "Encrypted" : "Unencrypted")
                VStack(alignment: .leading, spacing: 1) {
                    Text(server.title).lineLimit(1)
                    if let entry = app.dns.catalogEntry(server) {
                        Text("\(entry.operator) · \(entry.jurisdiction.name)").font(.gd(11)).foregroundStyle(Theme.textSecondary).lineLimit(1)
                    }
                    Text(address(server)).font(.gd(11)).foregroundStyle(Theme.textSecondary).lineLimit(1).truncationMode(.middle)
                        .textSelection(.enabled)
                }
                Spacer(minLength: 6)
                Text(index == 0 ? "First" : "Second").font(.gd(11)).foregroundStyle(Theme.textTertiary)
                Button("Test") { test(server) }
                    .disabled(tests[server] == .running)
                    .accessibilityLabel("Test \(server.name)")
                IconButton(symbol: "minus.circle", help: "Remove \(server.name)", size: 22, iconSize: 12) {
                    app.changeDNS { $0.servers.removeAll { $0 == server } }
                }
            }
            switch tests[server] {
            case .running:
                HStack(spacing: 6) {
                    ProgressView().controlSize(.small)
                    Text("Looking up example.com…").font(.gd(11)).foregroundStyle(Theme.textSecondary)
                }
            case let .done(result):
                Text(result.succeeded ? "Answered in \(DNSText.milliseconds(result.milliseconds)): example.com is \(result.addresses.joined(separator: ", "))."
                                      : result.message)
                    .font(.gd(11)).foregroundStyle(result.succeeded ? Theme.allowed : Theme.danger)
                    .fixedSize(horizontal: false, vertical: true)
            case nil:
                EmptyView()
            }
        }
    }

    private func address(_ server: DNSServer) -> String {
        if let url = server.url { return url.absoluteString }
        if let host = server.host { return "\(host), port \(server.effectivePort)" }
        return server.addresses.first.map { "\($0), port \(server.effectivePort)" } ?? ""
    }

    private func test(_ server: DNSServer) {
        tests[server] = .running
        Task {
            let result = await app.dns.test(server)
            tests[server] = .done(result)
        }
    }

    private var exceptionsSection: some View {
        Section {
            ForEach(settings.exceptions, id: \.self) { domain in
                HStack {
                    Text(domain)
                    Spacer()
                    IconButton(symbol: "minus.circle", help: "Remove \(domain)", size: 22, iconSize: 12) {
                        app.changeDNS { $0.exceptions.removeAll { $0 == domain } }
                    }
                }
            }
            HStack {
                TextField("Domain", text: $newException, prompt: Text("fritz.box"))
                    .labelsHidden()
                    .onSubmit(addException)
                Button("Add", action: addException)
                    .disabled(!HostName.isPlausible(Self.domain(newException)))
            }
        } header: {
            Text("Exceptions")
        } footer: {
            Text("Lookups for these domains, and the names under them, go to the network’s own DNS servers: a router’s or an office’s own names, or a captive Wi-Fi page.")
                .font(.gd(11.5)).foregroundStyle(.secondary)
        }
    }

    static func domain(_ text: String) -> String {
        text.trimmingCharacters(in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: "."))).lowercased()
    }

    private func addException() {
        let domain = Self.domain(newException)
        guard HostName.isPlausible(domain) else { return }
        newException = ""
        app.addDNSException(domain)
    }

    private func change<Value>(_ keyPath: WritableKeyPath<DNSSettings, Value>) -> Binding<Value> {
        Binding(get: { settings[keyPath: keyPath] }, set: { value in app.changeDNS { $0[keyPath: keyPath] = value } })
    }
}

/// Choosing a server: one of the well-known ones GuardDog offers (each with who runs it, where, and what it filters),
/// or one of your own.
struct DNSCatalogSheet: View {
    let catalog: [DNSCatalogEntry]
    /// Servers already chosen: not offered again.
    var exclude: [String] = []
    let done: (DNSServer?) -> Void

    enum Source: Hashable { case catalog, custom }

    @State private var source = Source.catalog
    @State private var chosenID: String?
    @State private var transport = DNSTransport.https
    @State private var customTransport = DNSTransport.https
    @State private var customName = ""
    @State private var customAddress = ""
    @State private var customAddresses = ""
    @State private var customPort = ""

    private var offered: [DNSCatalogEntry] { catalog.filter { !exclude.contains($0.id) } }
    private var chosen: DNSCatalogEntry? { chosenID.flatMap { id in offered.first { $0.id == id } } }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Choose a DNS Server").font(.gd(15, .semibold))
            Picker("Source", selection: $source) {
                Text("Well-Known Servers").tag(Source.catalog)
                Text("Your Own").tag(Source.custom)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .fixedSize()
            if source == .catalog { catalogList } else { customForm }
            HStack {
                if source == .catalog, let url = chosen?.privacyPolicy {
                    Link("Privacy Policy", destination: url).font(.gd(12))
                }
                Spacer()
                Button("Cancel") { done(nil) }
                    .keyboardShortcut(.cancelAction)
                Button("Use Server") { done(server) }
                    .keyboardShortcut(.defaultAction)
                    .disabled(server == nil || server?.problem != nil)
            }
        }
        .padding(20)
        .frame(width: 600, height: 540)
    }

    private var catalogList: some View {
        VStack(alignment: .leading, spacing: 8) {
            List(offered, selection: $chosenID) { entry in
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Text(entry.name).font(.gd(13, .semibold))
                        Text(entry.filtering.title)
                            .font(.gd(10.5, .medium))
                            .padding(.horizontal, 6).padding(.vertical, 1)
                            .background(Capsule().fill(entry.filtering == .none ? Theme.hover : Theme.selection))
                            .foregroundStyle(entry.filtering == .none ? Theme.textSecondary : Theme.onSelection)
                        Spacer()
                        Text(entry.transports.map(\.shortTitle).joined(separator: " · "))
                            .font(.gd(11)).foregroundStyle(Theme.textTertiary)
                    }
                    Text("\(Countries.flag(entry.jurisdiction.code)) \(entry.operator) · \(entry.jurisdiction.name)")
                        .font(.gd(11.5)).foregroundStyle(Theme.textSecondary)
                    Text(entry.description).font(.gd(11.5)).foregroundStyle(Theme.textSecondary).lineLimit(2)
                }
                .padding(.vertical, 3)
                .tag(entry.id)
            }
            .listStyle(.bordered(alternatesRowBackgrounds: true))
            .accessibilityLabel("Well-known DNS servers")
            HStack {
                Picker("Connect with", selection: $transport) {
                    ForEach(chosen?.transports ?? [.https], id: \.self) { Text($0.title).tag($0) }
                }
                .fixedSize()
                .disabled(chosen == nil)
                Spacer()
            }
            Text("Each server is listed as a source of answers, with who runs it and the country whose laws it’s under. GuardDog sends it nothing but your lookups.")
                .font(.gd(11)).foregroundStyle(Theme.textTertiary).fixedSize(horizontal: false, vertical: true)
        }
        .onChange(of: chosenID) { _, _ in
            if let chosen, !chosen.transports.contains(transport) { transport = chosen.transports.first ?? .https }
        }
    }

    private var customForm: some View {
        Form {
            Picker("Protocol", selection: $customTransport) {
                ForEach(DNSTransport.allCases, id: \.self) { Text($0.title).tag($0) }
            }
            TextField("Name", text: $customName, prompt: Text("My server"))
            TextField(customTransport == .https ? "Address" : customTransport == .plain ? "Server" : "Host name",
                      text: $customAddress,
                      prompt: Text(customTransport == .https ? "https://dns.example.net/dns-query" : customTransport == .plain ? "192.0.2.53" : "dns.example.net"))
            if customTransport != .plain {
                TextField("IP addresses", text: $customAddresses, prompt: Text("Optional: saves looking the server up"))
            }
            TextField("Port", text: $customPort, prompt: Text("\(customTransport.defaultPort)"))
            if let problem = customServer?.problem, !customAddress.isEmpty {
                Text(problem).font(.gd(11.5)).foregroundStyle(Theme.danger)
            }
        }
        .formStyle(.grouped)
        .frame(maxHeight: .infinity, alignment: .top)
    }

    private var server: DNSServer? {
        switch source {
        case .catalog: chosen?.server(transport)
        case .custom: customServer
        }
    }

    private var customServer: DNSServer? {
        let address = customAddress.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !address.isEmpty else { return nil }
        var addresses = customAddresses.split(whereSeparator: { $0 == "," || $0 == " " }).map(String.init)
        let port = UInt16(customPort.trimmingCharacters(in: .whitespaces))
        let name = customName.trimmingCharacters(in: .whitespaces)
        switch customTransport {
        case .https:
            return DNSServer(name: name.isEmpty ? (URL(string: address)?.host ?? address) : name, transport: .https, url: URL(string: address),
                             addresses: addresses, port: port)
        case .plain:
            addresses = [address]
            return DNSServer(name: name.isEmpty ? address : name, transport: .plain, addresses: addresses, port: port)
        case .tls, .quic:
            return DNSServer(name: name.isEmpty ? address : name, transport: customTransport, host: address, addresses: addresses, port: port)
        }
    }
}
