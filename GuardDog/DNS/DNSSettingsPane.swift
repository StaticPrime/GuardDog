import AppKit
import GuardDogKit
import SwiftUI

/// Settings ▸ DNS: GuardDog's DNS proxy on or off (its status light opens its figures), the servers it asks (each tested
/// with a well-known name, a made-up one or one you type; your own with key pins and, for DNS over HTTPS, a sign-in),
/// what happens when they don't answer, DNS-level blocking, the exceptions (each to the network's servers or a server of
/// its own, in every profile or one), and the profiles in which lookups go unencrypted.
struct DNSSettingsPane: View {
    let app: AppModel
    @State private var choosing = false
    @State private var editingServer: ServerEdit?
    @State private var tests: [DNSServer: TestState] = [:]
    @State private var namingTest: NamingTest?
    @State private var editingException: ExceptionEdit?
    @State private var showingFigures = false
    #if DEBUG
    /// The popover's figures in a sheet, which snapshots draw.
    @State private var figuresForSnapshot = false
    #endif

    private var state: FilterState { app.state }
    private var settings: DNSSettings { state.settings.dns }
    private var standing: DNSProxyStanding { app.dnsProxy.standing }

    enum TestState: Equatable {
        /// Looking this name up.
        case running(String)
        /// What came back, and whether the name was made up (so "no such domain" is as it should be).
        case done(DNSTestResult, madeUp: Bool)
    }

    struct ServerEdit: Identifiable {
        let index: Int
        let server: DNSServer
        var id: Int { index }
    }

    struct NamingTest: Identifiable {
        let server: DNSServer
        let id = UUID()
    }

    struct ExceptionEdit: Identifiable {
        let exception: DNSException
        let isNew: Bool
        var id: UUID { exception.id }
    }

    var body: some View {
        ScrollViewReader { scroller in
            form
            #if DEBUG
                .onAppear { Self.showForSnapshot(scroller) }
            #endif
        }
    }

    private var form: some View {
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
            profilesSection
        }
        .formStyle(.grouped)
        .frame(width: 520)
        .disabled(!state.isLoaded || standing == .unsupported)
        .onAppear {
            app.dns.watch()
            #if DEBUG
            // `-GDSettings dns -GDOpen dnsCatalog|dnsServer|dnsException|dnsFigures` shows that sheet (the status light's figures in one), for snapshots.
            switch UserDefaults.standard.string(forKey: "GDOpen") {
            case "dnsCatalog": choosing = true
            case "dnsServer": editingServer = ServerEdit(index: settings.servers.count, server: Self.sampleCustomServer)
            case "dnsException": settings.exceptions.dropFirst().first.map { editingException = ExceptionEdit(exception: $0, isNew: false) }
            case "dnsFigures": figuresForSnapshot = true
            default: break
            }
            #endif
        }
        #if DEBUG
        .sheet(isPresented: $figuresForSnapshot) { DNSFiguresPopover(app: app) }
        #endif
        .onDisappear { app.dns.unwatch() }
        .sheet(isPresented: $choosing) {
            DNSCatalogSheet(catalog: app.dns.catalog, exclude: settings.servers.compactMap(\.catalogID)) { server in
                choosing = false
                guard let server else { return }
                app.changeDNS { $0.servers = Array(($0.servers + [server]).prefix(DNSSettings.maximumServers)) }
            }
        }
        .sheet(item: $editingServer) { edit in
            DNSCatalogSheet(catalog: app.dns.catalog, editing: edit.server) { server in
                editingServer = nil
                guard let server else { return }
                tests[edit.server] = nil
                app.changeDNS { dns in
                    // The server where it is now, whatever else changed meanwhile.
                    if let index = dns.servers.firstIndex(of: edit.server) { dns.servers[index] = server } else { dns.servers.append(server) }
                    dns.servers = Array(dns.servers.prefix(DNSSettings.maximumServers))
                }
            }
        }
        .sheet(item: $namingTest) { naming in
            DNSTestNameSheet(server: naming.server) { name in
                namingTest = nil
                if let name { test(naming.server, name: name, madeUp: false) }
            }
        }
        .sheet(item: $editingException) { edit in
            DNSExceptionSheet(exception: edit.exception, isNew: edit.isNew, profiles: state.library.profiles,
                              others: settings.exceptions.filter { $0.id != edit.exception.id }) { exception in
                editingException = nil
                guard let exception else { return }
                app.changeDNS { dns in
                    if let index = dns.exceptions.firstIndex(where: { $0.id == exception.id }) {
                        dns.exceptions[index] = exception
                    } else {
                        dns.exceptions.append(exception)
                    }
                }
            }
        }
    }

    #if DEBUG
    /// `-GDSettings dns -GDScrollTo exceptions|profiles` scrolls down to that section, for snapshots.
    private static func showForSnapshot(_ scroller: ScrollViewProxy) {
        guard let section = UserDefaults.standard.string(forKey: "GDScrollTo") else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { scroller.scrollTo(section, anchor: .top) }
    }

    /// A server of one's own with every advanced option, for snapshots of its sheet.
    static let sampleCustomServer = DNSServer(name: "Home resolver", transport: .https, url: URL(string: "https://dns.example.net/dns-query"),
                                              addresses: ["192.0.2.53"], pins: ["uApfxU+om+philGZaqh3nHpI7L8X09hsAUpE8gxmsZc="],
                                              username: "guarddog")
    #endif

    // MARK: The proxy

    private var proxySection: some View {
        Section {
            Toggle("Answer DNS lookups with GuardDog", isOn: Binding(get: { settings.isOn }, set: { app.setDNS($0) }))
            LabeledContent("Status") {
                Button { showingFigures.toggle() } label: {
                    HStack(spacing: 5) {
                        DNSStatusLabel(state: settings.isOn ? app.dns.report.state : .off)
                        Image(systemName: "chevron.down.circle").font(.system(size: 11)).foregroundStyle(Theme.textTertiary)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .pointingHand()
                .help("Show how DNS is doing: the figures, and each server’s")
                .accessibilityLabel("DNS status: \((settings.isOn ? app.dns.report.state : .off).title). Show the figures")
                .popover(isPresented: $showingFigures, arrowEdge: .bottom) { DNSFiguresPopover(app: app) }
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

    // MARK: Servers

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
            Text("GuardDog asks the first choice. If it hasn’t answered after 0.2 seconds, it asks the second too and takes the first answer. A server that fails three times in a row is asked last for a minute. Local names, a VPN’s domains and the exceptions below go to the network’s own servers (or an exception’s own).")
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
                    if let advanced = Self.advanced(server) {
                        Text(advanced).font(.gd(11)).foregroundStyle(Theme.textSecondary).lineLimit(1)
                    }
                }
                Spacer(minLength: 6)
                Text(index == 0 ? "First" : "Second").font(.gd(11)).foregroundStyle(Theme.textTertiary)
                Menu("Test") { testItems(server) } primaryAction: { test(server) }
                    .fixedSize()
                    .disabled(isTesting(server))
                    .help("Look example.com up through \(server.name); the arrow offers a made-up name, or one you type")
                    .accessibilityLabel("Test \(server.name)")
                if server.catalogID == nil {
                    IconButton(symbol: "pencil", help: "Edit \(server.name)", size: 22, iconSize: 12) {
                        editingServer = ServerEdit(index: index, server: server)
                    }
                }
                IconButton(symbol: "minus.circle", help: "Remove \(server.name)", size: 22, iconSize: 12) { remove(server) }
            }
            if let test = tests[server] { testLine(test) }
        }
        .contextMenu {
            testItems(server)
            Divider()
            if server.catalogID == nil {
                Button("Edit…") { editingServer = ServerEdit(index: index, server: server) }
            }
            Button("Remove") { remove(server) }
        }
    }

    @ViewBuilder private func testItems(_ server: DNSServer) -> some View {
        Button("Test with \(DNSTestName.wellKnown)") { test(server) }
        Button("Test with a Made-Up Name") { test(server, name: DNSTestName.random(), madeUp: true) }
        Button("Test with a Name…") { namingTest = NamingTest(server: server) }
    }

    private func testLine(_ state: TestState) -> some View {
        Group {
            switch state {
            case let .running(name):
                HStack(spacing: 6) {
                    ProgressView().controlSize(.small)
                    Text("Looking up \(name)…").font(.gd(11)).foregroundStyle(Theme.textSecondary)
                }
            case let .done(result, madeUp):
                Text(Self.describe(result, madeUp: madeUp))
                    .font(.gd(11)).foregroundStyle(result.succeeded ? Theme.allowed : Theme.danger)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    /// What a test found, in a sentence.
    static func describe(_ result: DNSTestResult, madeUp: Bool) -> String {
        let took = "Answered in \(DNSText.milliseconds(result.milliseconds))"
        guard result.succeeded else { return result.message }
        if result.noSuchName {
            return madeUp ? "\(took): \(result.name) doesn’t exist, as expected of a made-up name. No cache could have answered it, so the server looked it up."
                          : "\(took): the server says \(result.name) doesn’t exist."
        }
        if result.addresses.isEmpty { return "\(took): \(result.message)" }
        return "\(took): \(result.name) is \(result.addresses.joined(separator: ", "))."
    }

    /// A server's pins and sign-in, in words: "2 keys pinned · signs in as me".
    static func advanced(_ server: DNSServer) -> String? {
        var parts: [String] = []
        if !server.pins.isEmpty { parts.append(server.pins.count == 1 ? "1 key pinned" : "\(server.pins.count) keys pinned") }
        if server.signsIn { parts.append("\(parts.isEmpty ? "Signs" : "signs") in as \(server.username ?? "")") }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    private func address(_ server: DNSServer) -> String {
        if let url = server.url { return url.absoluteString }
        if let host = server.host { return "\(host), port \(server.effectivePort)" }
        return server.addresses.first.map { "\($0), port \(server.effectivePort)" } ?? ""
    }

    private func isTesting(_ server: DNSServer) -> Bool {
        if case .running = tests[server] { return true }
        return false
    }

    private func test(_ server: DNSServer, name: String = DNSTestName.wellKnown, madeUp: Bool = false) {
        tests[server] = .running(name)
        Task {
            let result = await app.dns.test(server, name: name == DNSTestName.wellKnown ? .wellKnown : .typed(name))
            tests[server] = .done(result, madeUp: madeUp)
        }
    }

    private func remove(_ server: DNSServer) {
        tests[server] = nil
        app.changeDNS { $0.servers.removeAll { $0 == server } }
    }

    // MARK: Exceptions

    private var exceptionsSection: some View {
        Section {
            if settings.exceptions.isEmpty {
                Text("None").foregroundStyle(Theme.textSecondary)
            }
            ForEach(settings.exceptions) { exception in
                exceptionRow(exception)
            }
            HStack {
                Spacer()
                Button("Add Exception…") { editingException = ExceptionEdit(exception: DNSException(domain: ""), isNew: true) }
            }
        } header: {
            Text("Exceptions").id("exceptions")
        } footer: {
            Text("Lookups for these domains, and the names under them, go unencrypted to the network’s own DNS servers, or to a server of the exception’s own: a router’s or an office’s names, or a captive Wi-Fi page. An exception can apply in one profile only.")
                .font(.gd(11.5)).foregroundStyle(.secondary)
        }
    }

    private func exceptionRow(_ exception: DNSException) -> some View {
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 1) {
                Text(exception.normalizedDomain).lineLimit(1).truncationMode(.middle)
                Text("\(DNSExceptionText.server(exception)) · \(DNSExceptionText.profile(exception, profiles: state.library.profiles))")
                    .font(.gd(11)).foregroundStyle(Theme.textSecondary).lineLimit(1)
            }
            Spacer()
            IconButton(symbol: "pencil", help: "Edit the exception for \(exception.normalizedDomain)", size: 22, iconSize: 12) {
                editingException = ExceptionEdit(exception: exception, isNew: false)
            }
            IconButton(symbol: "minus.circle", help: "Delete the exception for \(exception.normalizedDomain)", size: 22, iconSize: 12) {
                delete(exception)
            }
        }
        .contentShape(Rectangle())
        .contextMenu {
            Button("Edit…") { editingException = ExceptionEdit(exception: exception, isNew: false) }
            Button("Delete") { delete(exception) }
        }
        .accessibilityElement(children: .contain)
    }

    private func delete(_ exception: DNSException) {
        app.changeDNS { $0.exceptions.removeAll { $0.id == exception.id } }
    }

    static func domain(_ text: String) -> String {
        text.trimmingCharacters(in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: "."))).lowercased()
    }

    // MARK: Profiles

    private var profilesSection: some View {
        Section {
            let profiles = state.library.profiles
            if profiles.isEmpty {
                Text("No profiles yet: they’re made in Profiles & Networks.").foregroundStyle(Theme.textSecondary)
            }
            ForEach(profiles) { profile in
                Toggle(isOn: encrypts(profile.id)) {
                    VStack(alignment: .leading, spacing: 1) {
                        Text(profile.name)
                        if settings.unencryptedProfiles.contains(profile.id) {
                            Text("Lookups go to the network’s DNS, unencrypted").font(.gd(11)).foregroundStyle(Theme.warning)
                        }
                    }
                }
                .accessibilityLabel("Encrypt lookups in \(profile.name)")
            }
        } header: {
            Text("Encryption in profiles").id("profiles")
        } footer: {
            Text("While a profile with encryption off is on, lookups go to the network’s own DNS servers, unencrypted, as if no servers were chosen: for a network that wants its own asked, such as an office’s. Exceptions still apply.")
                .font(.gd(11.5)).foregroundStyle(.secondary)
        }
        .disabled(settings.servers.isEmpty)
    }

    private func encrypts(_ profile: UUID) -> Binding<Bool> {
        Binding(get: { !settings.unencryptedProfiles.contains(profile) }, set: { encrypts in
            app.changeDNS { dns in
                dns.unencryptedProfiles.removeAll { $0 == profile }
                if !encrypts { dns.unencryptedProfiles.append(profile) }
            }
        })
    }

    private func change<Value>(_ keyPath: WritableKeyPath<DNSSettings, Value>) -> Binding<Value> {
        Binding(get: { settings[keyPath: keyPath] }, set: { value in app.changeDNS { $0[keyPath: keyPath] = value } })
    }
}

/// The status light's popover: how DNS is doing, in figures.
struct DNSFiguresPopover: View {
    let app: AppModel

    var body: some View {
        let report = app.state.settings.dns.isOn ? app.dns.report : .off
        ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text("How DNS is doing").font(.gd(13, .semibold))
                    Spacer()
                    DNSStatusLabel(state: report.state)
                }
                DNSMetricsView(report: report, catalog: app.dns.catalogEntry, compact: true)
                HStack {
                    if let started = report.startedAt {
                        Text("Counted since the proxy started, \(started.formatted(.relative(presentation: .named)))")
                            .font(.gd(11)).foregroundStyle(Theme.textTertiary)
                    }
                    Spacer()
                    Button("Show DNS Page") { app.show(.dns) }
                }
            }
            .padding(14)
        }
        .scrollBounceBehavior(.basedOnSize)
        .frame(width: 430)
        .frame(minHeight: 220, maxHeight: 560)
        .onAppear { app.dns.watch() }
        .onDisappear { app.dns.unwatch() }
    }
}

/// Typing a name to test a server with.
struct DNSTestNameSheet: View {
    let server: DNSServer
    let done: (String?) -> Void
    @State private var name = ""

    private var ascii: String? { DNSTestName.ascii(name) }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Test \(server.title)").font(.gd(15, .semibold))
            Text("GuardDog looks the name up through this server, as it would for an app, and says what came back.")
                .font(.gd(12)).foregroundStyle(Theme.textSecondary).fixedSize(horizontal: false, vertical: true)
            TextField("Name", text: $name, prompt: Text("www.example.org"))
                .textFieldStyle(.roundedBorder)
                .onSubmit { if let ascii { done(ascii) } }
            if !name.trimmingCharacters(in: .whitespaces).isEmpty, ascii == nil {
                Text("That isn’t a name that can be looked up.").font(.gd(11.5)).foregroundStyle(Theme.danger)
            }
            HStack {
                Spacer()
                Button("Cancel") { done(nil) }.keyboardShortcut(.cancelAction)
                Button("Look Up") { done(ascii) }.keyboardShortcut(.defaultAction).disabled(ascii == nil)
            }
        }
        .padding(20)
        .frame(width: 400)
    }
}

/// Adding or changing an exception: its domain, where its lookups go (the network's DNS servers, or a server of its
/// own), and the profile it applies in.
struct DNSExceptionSheet: View {
    let isNew: Bool
    let profiles: [Profile]
    /// The other exceptions: one for the same domain, applying in the same profiles, isn't made twice.
    var others: [DNSException] = []
    let done: (DNSException?) -> Void
    private let original: DNSException

    @State private var domain: String
    @State private var ownServer: Bool
    @State private var server: String
    @State private var profileID: UUID?

    init(exception: DNSException, isNew: Bool, profiles: [Profile], others: [DNSException] = [], done: @escaping (DNSException?) -> Void) {
        original = exception
        self.isNew = isNew
        self.profiles = profiles
        self.others = others
        self.done = done
        _domain = State(initialValue: exception.domain)
        _ownServer = State(initialValue: exception.server != nil)
        _server = State(initialValue: exception.server ?? "")
        _profileID = State(initialValue: exception.profileID)
    }

    /// The exception as the sheet has it now.
    private var exception: DNSException {
        DNSException(id: original.id, domain: DNSSettingsPane.domain(domain),
                     server: ownServer ? server.trimmingCharacters(in: .whitespaces) : nil, profileID: profileID)
    }

    /// What's wrong with it, if anything: its own problem, or another exception for the same domain and profile.
    private var problem: String? {
        let exception = exception
        if let problem = exception.problem { return problem }
        if others.contains(where: { $0.normalizedDomain == exception.normalizedDomain && $0.profileID == exception.profileID }) {
            return "There’s already an exception for \(exception.normalizedDomain) \(exception.profileID == nil ? "in every profile" : "in that profile")."
        }
        return nil
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(isNew ? "Add an Exception" : "Edit the Exception").font(.gd(15, .semibold))
            Form {
                TextField("Domain", text: $domain, prompt: Text("corp.example.com"))
                Picker("Send lookups to", selection: $ownServer) {
                    Text("The network’s DNS servers").tag(false)
                    Text("A DNS server of its own").tag(true)
                }
                .pickerStyle(.radioGroup)
                if ownServer {
                    TextField("Server’s IP address", text: $server, prompt: Text("192.168.1.53"))
                }
                Picker("Applies in", selection: $profileID) {
                    Text("Every profile").tag(UUID?.none)
                    if !profiles.isEmpty { Divider() }
                    ForEach(profiles) { profile in Text(profile.name).tag(Optional(profile.id)) }
                    if let profileID, !profiles.contains(where: { $0.id == profileID }) {
                        Text("A deleted profile").tag(Optional(profileID))
                    }
                }
            }
            .formStyle(.grouped)
            .scrollContentBackground(.hidden)
            Text(ownServer ? "Lookups for the domain and every name under it go to this server, unencrypted (port 53), rather than the servers you chose."
                           : "Lookups for the domain and every name under it go to the network’s own DNS servers, unencrypted, rather than the servers you chose.")
                .font(.gd(11.5)).foregroundStyle(Theme.textSecondary).fixedSize(horizontal: false, vertical: true)
            if let problem, !domain.trimmingCharacters(in: .whitespaces).isEmpty {
                Text(problem).font(.gd(11.5)).foregroundStyle(Theme.danger).fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                Spacer()
                Button("Cancel") { done(nil) }.keyboardShortcut(.cancelAction)
                Button(isNew ? "Add" : "Save") { done(exception) }
                    .keyboardShortcut(.defaultAction)
                    .disabled(problem != nil)
            }
        }
        .padding(20)
        .frame(width: 460)
    }
}

/// Choosing a server: one of the well-known ones GuardDog offers (each with who runs it, where, and what it filters),
/// or one of your own, with its key pins and, for DNS over HTTPS, a user name and password. A server of your own can be
/// changed here later.
struct DNSCatalogSheet: View {
    let catalog: [DNSCatalogEntry]
    /// Servers already chosen: not offered again.
    var exclude: [String] = []
    /// A server of your own, being changed.
    var editing: DNSServer?
    let done: (DNSServer?) -> Void

    enum Source: Hashable { case catalog, custom }

    @State private var source: Source
    @State private var chosenID: String?
    @State private var transport = DNSTransport.https
    @State private var customTransport: DNSTransport
    @State private var customName: String
    @State private var customAddress: String
    @State private var customAddresses: String
    @State private var customPort: String
    @State private var customPins: String
    @State private var customUsername: String
    @State private var customPassword = ""
    /// A password the filter keeps for the server being changed is to be forgotten.
    @State private var forgetsPassword = false

    init(catalog: [DNSCatalogEntry], exclude: [String] = [], editing: DNSServer? = nil, done: @escaping (DNSServer?) -> Void) {
        self.catalog = catalog
        self.exclude = exclude
        self.editing = editing
        self.done = done
        _source = State(initialValue: editing == nil ? .catalog : .custom)
        _customTransport = State(initialValue: editing?.transport ?? .https)
        _customName = State(initialValue: editing?.name ?? "")
        let address = editing.map { server in
            switch server.transport {
            case .https: server.url?.absoluteString ?? ""
            case .tls, .quic: server.host ?? ""
            case .plain: server.addresses.first ?? ""
            }
        }
        _customAddress = State(initialValue: address ?? "")
        _customAddresses = State(initialValue: editing.map { $0.transport == .plain ? "" : $0.addresses.joined(separator: ", ") } ?? "")
        _customPort = State(initialValue: editing?.port.map(String.init) ?? "")
        _customPins = State(initialValue: editing?.pins.joined(separator: "\n") ?? "")
        _customUsername = State(initialValue: editing?.username ?? "")
    }

    private var offered: [DNSCatalogEntry] { catalog.filter { !exclude.contains($0.id) } }
    private var chosen: DNSCatalogEntry? { chosenID.flatMap { id in offered.first { $0.id == id } } }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(editing == nil ? "Choose a DNS Server" : "Edit the DNS Server").font(.gd(15, .semibold))
            if editing == nil {
                Picker("Source", selection: $source) {
                    Text("Well-Known Servers").tag(Source.catalog)
                    Text("Your Own").tag(Source.custom)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .fixedSize()
            }
            if source == .catalog { catalogList } else { customForm }
            HStack {
                if source == .catalog, let url = chosen?.privacyPolicy {
                    Link("Privacy Policy", destination: url).font(.gd(12))
                }
                Spacer()
                Button("Cancel") { done(nil) }
                    .keyboardShortcut(.cancelAction)
                Button(editing == nil ? "Use Server" : "Save") { done(server) }
                    .keyboardShortcut(.defaultAction)
                    .disabled(server == nil || server?.problem != nil)
            }
        }
        .padding(20)
        .frame(width: 600, height: 600)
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
            Section {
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
            }
            if customTransport != .plain {
                Section {
                    LabeledContent("Key pins") {
                        TextField("Key pins", text: $customPins, prompt: Text("Optional: one per line"), axis: .vertical)
                            .labelsHidden()
                            .lineLimit(1...4)
                            .font(.code(11.5))
                            .accessibilityLabel("Server key pins")
                    }
                    if customTransport == .https {
                        TextField("User name", text: $customUsername, prompt: Text("Optional"))
                        SecureField("Password", text: $customPassword, prompt: Text(keepsPassword ? "Saved: type to change it" : "Optional"))
                        if keepsPassword {
                            HStack {
                                Spacer()
                                Button("Forget the Saved Password") { forgetsPassword = true }
                            }
                        } else if editing?.hasPassword == true, !forgetsPassword, customPassword.isEmpty {
                            Text("A changed address or user name needs the password typed again.")
                                .font(.gd(11)).foregroundStyle(Theme.warning)
                        }
                    }
                } header: {
                    Text("Advanced")
                } footer: {
                    Text(customTransport == .https
                         ? "A key pin is the SHA-256 of the server key’s SubjectPublicKeyInfo, in base64 (its “SPKI”). With pins, GuardDog takes only certificates with a pinned key: one for the server’s own key is enough even for a certificate it made itself. A user name and password are sent with each lookup (HTTP Basic), and kept only by GuardDog’s network filter."
                         : "A key pin is the SHA-256 of the server key’s SubjectPublicKeyInfo, in base64 (its “SPKI”). With pins, GuardDog takes only certificates with a pinned key: one for the server’s own key is enough even for a certificate it made itself.")
                        .font(.gd(11)).foregroundStyle(.secondary)
                }
            }
            if let problem = customServer?.problem, !customAddress.isEmpty {
                Text(problem).font(.gd(11.5)).foregroundStyle(Theme.danger)
            }
        }
        .formStyle(.grouped)
        .scrollContentBackground(.hidden)
        .frame(maxHeight: .infinity, alignment: .top)
    }

    private var server: DNSServer? {
        switch source {
        case .catalog: chosen?.server(transport)
        case .custom: customServer
        }
    }

    /// The server being changed has a password the filter keeps, and keeps it: the same address and user name, and no
    /// new one typed.
    private var keepsPassword: Bool {
        guard let editing, editing.hasPassword, !forgetsPassword, customPassword.isEmpty, customTransport == .https else { return false }
        return URL(string: customAddress.trimmingCharacters(in: .whitespacesAndNewlines)) == editing.url
            && customUsername.trimmingCharacters(in: .whitespaces) == (editing.username ?? "")
    }

    private var customServer: DNSServer? {
        let address = customAddress.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !address.isEmpty else { return nil }
        var addresses = customAddresses.split(whereSeparator: { $0 == "," || $0 == " " }).map(String.init)
        let port = UInt16(customPort.trimmingCharacters(in: .whitespaces))
        let name = customName.trimmingCharacters(in: .whitespaces)
        // Each pin as typed, made plain where it can be: one that can't be read stays, for the server to say what's wrong.
        var pins: [String] = []
        for piece in customPins.split(whereSeparator: { $0 == "\n" || $0 == "," || $0 == "\r" }) {
            let text = piece.trimmingCharacters(in: .whitespaces)
            guard !text.isEmpty else { continue }
            let pin = DNSPins.normalized(text) ?? text
            if !pins.contains(pin) { pins.append(pin) }
        }
        switch customTransport {
        case .https:
            let username = customUsername.trimmingCharacters(in: .whitespaces)
            var server = DNSServer(name: name.isEmpty ? (URL(string: address)?.host ?? address) : name, transport: .https, url: URL(string: address),
                                   addresses: addresses, port: port, pins: pins, username: username.isEmpty ? nil : username,
                                   password: customPassword.isEmpty ? nil : customPassword)
            if keepsPassword, let editing {
                // The filter has it: the server goes back saying so, and the filter puts it back.
                server.password = editing.password
                server.passwordWithheld = editing.passwordWithheld
            }
            return server
        case .plain:
            addresses = [address]
            return DNSServer(name: name.isEmpty ? address : name, transport: .plain, addresses: addresses, port: port)
        case .tls, .quic:
            return DNSServer(name: name.isEmpty ? address : name, transport: customTransport, host: address, addresses: addresses, port: port, pins: pins)
        }
    }
}
