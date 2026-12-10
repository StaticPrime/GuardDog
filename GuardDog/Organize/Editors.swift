import AppKit
import GuardDogKit
import SwiftUI

/// The bottom of an editing sheet: what's wrong (if anything), Cancel, and the button that saves.
struct SheetFooter: View {
    let problem: String?
    var failure: String?
    let saveTitle: String
    var isBusy = false
    let closer: SheetCloser
    /// Told when Cancel closes the sheet.
    var canceled: (() -> Void)?
    let save: () -> Void

    var body: some View {
        HStack {
            if let message = failure ?? problem {
                Label(message, systemImage: "exclamationmark.triangle.fill")
                    .font(.gd(11.5))
                    .foregroundStyle(failure == nil ? Theme.warning : Theme.danger)
                    .lineLimit(2)
            }
            Spacer()
            Button("Cancel") {
                closer.close()
                canceled?()
            }
                .keyboardShortcut(.cancelAction)
            Button(saveTitle, action: save)
                .keyboardShortcut(.defaultAction)
                .disabled(problem != nil || isBusy)
        }
        .padding(12)
    }
}

/// Runs a sheet's save, keeping it open with what went wrong when the filter refuses.
@MainActor
func saveFromSheet(_ closer: SheetCloser, busy: Binding<Bool>, failure: Binding<String?>, _ body: @escaping () async throws -> Void) {
    busy.wrappedValue = true
    failure.wrappedValue = nil
    Task {
        do {
            try await body()
            closer.close()
        } catch {
            failure.wrappedValue = error.localizedDescription
        }
        busy.wrappedValue = false
    }
}

/// An address typed in a sheet: an https address with a host, or what's wrong with it.
private func subscriptionAddress(_ text: String) -> (url: URL?, problem: String?) {
    let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty, trimmed != "https://" else { return (nil, "Paste the list’s address.") }
    guard let url = URL(string: trimmed), url.host() != nil else { return (nil, "That isn’t a web address.") }
    guard Subscription.isValid(url) else { return (nil, "GuardDog downloads only from https addresses.") }
    return (url, nil)
}

// MARK: Groups

/// A new group of the person's own, a subscription to a group by its address, or a change to either.
struct GroupEditorView: View {
    let actions: RuleActions
    let isNew: Bool
    let closer: SheetCloser
    private let original: RuleGroup
    @State private var name: String
    @State private var notes: String
    @State private var address: String
    @State private var interval: UpdateInterval
    @State private var ignoresAllowRules: Bool
    @State private var isBusy = false
    @State private var failure: String?

    init(actions: RuleActions, group: RuleGroup, isNew: Bool, closer: SheetCloser) {
        self.actions = actions
        self.isNew = isNew
        self.closer = closer
        original = group
        _name = State(initialValue: group.name)
        _notes = State(initialValue: group.notes)
        _address = State(initialValue: group.subscription?.url.absoluteString ?? "")
        _interval = State(initialValue: group.subscription?.interval ?? .daily)
        _ignoresAllowRules = State(initialValue: group.ignoresAllowRules)
    }

    private var isRemote: Bool { original.isRemote }
    private var isFactory: Bool { original.kind == .factory }

    private var problem: String? {
        if !isFactory, name.trimmingCharacters(in: .whitespaces).isEmpty { return "Give the group a name." }
        if isRemote { return subscriptionAddress(address).problem }
        return nil
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Form {
                Section {
                    if isFactory {
                        LabeledContent("Name", value: original.name)
                    } else {
                        TextField("Name", text: $name, prompt: Text(isRemote ? "Team Rules" : "Work Tools"))
                    }
                    TextField("Notes", text: $notes, prompt: Text("What the group is for"), axis: .vertical)
                        .lineLimit(1...4)
                } footer: {
                    if isFactory {
                        Text("This group comes with GuardDog. Its rules can be turned off, not changed.")
                            .font(.gd(11.5)).foregroundStyle(.secondary)
                    }
                }
                if isRemote {
                    Section {
                        TextField("Address", text: $address, prompt: Text(verbatim: "https://example.com/rules.json"))
                            .font(.code(12))
                        Picker("Update", selection: $interval) {
                            ForEach(UpdateInterval.allCases, id: \.self) { Text($0.title).tag($0) }
                        }
                        Toggle("Ignore the group’s allow rules", isOn: $ignoresAllowRules)
                    } header: {
                        Text("Subscription")
                    } footer: {
                        Text("The group is a rule file on the web, in GuardDog’s own format or the JSON rule-group format many firewalls for the Mac share. GuardDog’s network filter downloads it over https from servers with publicly trusted certificates, and its rules can be turned off one by one but not changed. Ignoring allow rules keeps a list from letting anything through.")
                            .font(.gd(11.5)).foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            .formStyle(.grouped)
            .frame(height: isRemote ? 380 : 220)
            Divider()
            SheetFooter(problem: problem, failure: failure, saveTitle: isNew ? (isRemote ? "Subscribe" : "Add Group") : "Save", isBusy: isBusy,
                        closer: closer, save: save)
        }
        .frame(width: 500)
    }

    private func save() {
        var group = original
        if !isFactory { group.name = name.trimmingCharacters(in: .whitespaces) }
        group.notes = notes.trimmingCharacters(in: .whitespacesAndNewlines)
        if isRemote, let url = subscriptionAddress(address).url {
            var subscription = group.subscription ?? Subscription(url: url)
            subscription.url = url
            subscription.interval = interval
            group.subscription = subscription
            group.ignoresAllowRules = ignoresAllowRules
        }
        let actions = actions
        saveFromSheet(closer, busy: $isBusy, failure: $failure) {
            try await actions.state.save(group)
            if isNew { actions.app.monitor.sidebar = .group(group.id) }
        }
    }
}

// MARK: Blocklists

/// A blocklist from an address of the person's own, or a change to one.
struct BlocklistEditorView: View {
    let actions: RuleActions
    let isNew: Bool
    let closer: SheetCloser
    private let original: Blocklist
    @State private var name: String
    @State private var address: String
    @State private var format: BlocklistFormat
    @State private var interval: UpdateInterval
    @State private var isBusy = false
    @State private var failure: String?

    init(actions: RuleActions, list: Blocklist, isNew: Bool, closer: SheetCloser) {
        self.actions = actions
        self.isNew = isNew
        self.closer = closer
        original = list
        _name = State(initialValue: list.name)
        _address = State(initialValue: list.subscription?.url.absoluteString ?? "")
        _format = State(initialValue: list.format)
        _interval = State(initialValue: list.subscription?.interval ?? .daily)
    }

    private var fromCatalog: Bool { original.catalogID != nil }

    private var problem: String? {
        if name.trimmingCharacters(in: .whitespaces).isEmpty { return "Give the list a name." }
        return original.isLocal ? nil : subscriptionAddress(address).problem
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Form {
                Section {
                    TextField("Name", text: $name, prompt: Text("My Blocklist"))
                    if original.isLocal {
                        LabeledContent("Entries") { Text(SubscriptionText.status(original).text).foregroundStyle(.secondary) }
                    } else if fromCatalog {
                        LabeledContent("Address") { Text(address).font(.code(11.5)).textSelection(.enabled).lineLimit(2) }
                    } else {
                        TextField("Address", text: $address, prompt: Text(verbatim: "https://example.com/hosts.txt")).font(.code(12))
                    }
                    Picker("Format", selection: $format) {
                        ForEach(BlocklistFormat.allCases, id: \.self) { Text($0.title).tag($0) }
                    }
                    .disabled(fromCatalog)
                    if !original.isLocal {
                        Picker("Update", selection: $interval) {
                            ForEach(UpdateInterval.allCases, id: \.self) { Text($0.title).tag($0) }
                        }
                    }
                } footer: {
                    Text((original.isLocal ? "The list is kept on this Mac and never downloaded: Replace Entries From File… on it reads another file. " : "") + "GuardDog reads hosts files, lists of domains (a domain covers the names in it), lists of addresses and networks, the ||name^ lines of ad-blocking filters, and JSON rule groups. Automatic works out which from what the list holds. Every entry denies connections from every app, unless a more specific rule allows them.")
                        .font(.gd(11.5)).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .formStyle(.grouped)
            .frame(height: 320)
            Divider()
            SheetFooter(problem: problem, failure: failure, saveTitle: isNew ? "Add List" : "Save", isBusy: isBusy, closer: closer, save: save)
        }
        .frame(width: 500)
    }

    private func save() {
        var list = original
        list.name = name.trimmingCharacters(in: .whitespaces)
        list.format = format
        if !original.isLocal {
            guard let url = subscriptionAddress(address).url else { return }
            list.subscription?.url = url
            list.subscription?.interval = interval
        }
        let actions = actions
        saveFromSheet(closer, busy: $isBusy, failure: $failure) {
            try await actions.state.save(list)
            if isNew { actions.app.monitor.sidebar = .blocklist(list.id) }
        }
    }
}

/// The blocklists that come with GuardDog, by category, to subscribe to; or a list from an address of one's own.
struct CatalogView: View {
    let actions: RuleActions
    let closer: SheetCloser
    @State private var chosen: Set<String> = []
    @State private var isBusy = false
    @State private var failure: String?

    private var entries: [CatalogEntry] { RuleActions.catalog }
    private var added: Set<String> { Set(actions.state.library.blocklists.compactMap(\.catalogID)) }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("Blocklists are kept by others and shared freely. GuardDog’s network filter downloads the ones you choose, keeps them up to date, and denies connections to what they list. Bigger lists catch more, and now and then something you need: an entry can always be turned off.")
                .font(.gd(12)).foregroundStyle(Theme.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
                .padding(16)
            Divider()
            List {
                ForEach(BlocklistCatalog.categories(entries), id: \.self) { category in
                    Section(category) {
                        ForEach(entries.filter { $0.category == category }) { entry in
                            row(entry)
                        }
                    }
                }
            }
            .listStyle(.inset)
            .frame(height: 400)
            .accessibilityLabel("Blocklists to add")
            Divider()
            HStack {
                Button("Add Another Address…") {
                    closer.close()
                    actions.addCustomBlocklist()
                }
                if let failure {
                    Label(failure, systemImage: "exclamationmark.triangle.fill").font(.gd(11.5)).foregroundStyle(Theme.danger).lineLimit(2)
                }
                Spacer()
                Button("Cancel") { closer.close() }
                    .keyboardShortcut(.cancelAction)
                Button(chosen.count > 1 ? "Add \(chosen.count) Lists" : "Add List") { add() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(chosen.isEmpty || isBusy)
            }
            .padding(12)
        }
        .frame(width: 620)
    }

    private func row(_ entry: CatalogEntry) -> some View {
        let isAdded = added.contains(entry.id)
        return HStack(alignment: .top, spacing: 10) {
            Toggle(entry.name, isOn: Binding(get: { isAdded || chosen.contains(entry.id) }, set: { on in
                if on { chosen.insert(entry.id) } else { chosen.remove(entry.id) }
            }))
            .labelsHidden()
            .toggleStyle(.checkbox)
            .disabled(isAdded)
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(entry.name).font(.gd(13, .semibold)).foregroundStyle(Theme.textPrimary)
                    if isAdded { StatusCapsule(title: "Added", color: Theme.allowed) }
                }
                Text(entry.description).font(.gd(11.5)).foregroundStyle(Theme.textSecondary).fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 4) {
                    Text("By \(entry.maintainer) · about \(entry.approxEntries.formatted()) entries · \(entry.format.title) ·")
                    if let licenseURL = entry.licenseURL {
                        Link(entry.license, destination: licenseURL)
                    } else {
                        Text(entry.license)
                    }
                }
                .font(.gd(11)).foregroundStyle(Theme.textTertiary)
            }
        }
        .padding(.vertical, 3)
        .contentShape(Rectangle())
        .onTapGesture {
            guard !isAdded else { return }
            if chosen.contains(entry.id) { chosen.remove(entry.id) } else { chosen.insert(entry.id) }
        }
    }

    private func add() {
        let picked = entries.filter { chosen.contains($0.id) }
        let actions = actions
        saveFromSheet(closer, busy: $isBusy, failure: $failure) {
            try await actions.add(picked)
            actions.app.monitor.sidebar = .blocklists
        }
    }
}

// MARK: Profiles

/// A new profile, or a change to one: its name, the mode it sets, and notes.
struct ProfileEditorView: View {
    let actions: RuleActions
    let isNew: Bool
    let closer: SheetCloser
    private let original: Profile
    @State private var name: String
    @State private var mode: FilterMode?
    @State private var notes: String
    @State private var turnOn = false
    @State private var isBusy = false
    @State private var failure: String?

    init(actions: RuleActions, profile: Profile, isNew: Bool, closer: SheetCloser) {
        self.actions = actions
        self.isNew = isNew
        self.closer = closer
        original = profile
        _name = State(initialValue: profile.name)
        _mode = State(initialValue: profile.mode)
        _notes = State(initialValue: profile.notes)
    }

    private var problem: String? {
        name.trimmingCharacters(in: .whitespaces).isEmpty ? "Give the profile a name." : nil
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Form {
                Section {
                    TextField("Name", text: $name, prompt: Text("Presenting"))
                    Picker("Mode", selection: $mode) {
                        Text("As set for GuardDog").tag(FilterMode?.none)
                        ForEach(FilterMode.allCases, id: \.self) { Text($0.title).tag(FilterMode?.some($0)) }
                    }
                    TextField("Notes", text: $notes, prompt: Text("When to use it"), axis: .vertical)
                        .lineLimit(1...4)
                    if isNew { Toggle("Turn it on now", isOn: $turnOn) }
                } footer: {
                    Text("A profile is a set of rules for a situation: at work, on a café’s Wi-Fi, while presenting. Its rules apply only while it’s on, along with the rules that apply in every profile. It can set the mode too, while it’s on. One profile is on at a time, or none.")
                        .font(.gd(11.5)).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .formStyle(.grouped)
            .frame(height: 300)
            Divider()
            SheetFooter(problem: problem, failure: failure, saveTitle: isNew ? "Add Profile" : "Save", isBusy: isBusy, closer: closer, save: save)
        }
        .frame(width: 480)
    }

    private func save() {
        var profile = original
        profile.name = name.trimmingCharacters(in: .whitespaces)
        profile.mode = mode
        profile.notes = notes.trimmingCharacters(in: .whitespacesAndNewlines)
        let actions = actions
        let turnOn = turnOn
        saveFromSheet(closer, busy: $isBusy, failure: $failure) {
            try await actions.state.save(profile)
            if turnOn { try await actions.state.activateProfile(profile.id) }
            if isNew { actions.app.monitor.sidebar = .profile(profile.id) }
        }
    }
}

// MARK: Several rules

/// Edit for several rules at once: each field changes them all, or is left as each has it.
struct MultiEditView: View {
    let actions: RuleActions
    let ids: [UUID]
    let closer: SheetCloser

    /// Which of the rules' groups or profiles: as each has it, none, or one.
    enum Choice: Hashable {
        case unchanged, none
        case some(UUID)
    }

    @State private var action: RuleAction?
    @State private var priority: RulePriority?
    @State private var enabled: Bool?
    @State private var approve = false
    @State private var group = Choice.unchanged
    @State private var profile = Choice.unchanged
    @State private var isBusy = false
    @State private var failure: String?

    private var state: FilterState { actions.state }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Form {
                Section {
                    Picker("Action", selection: $action) {
                        Text("Leave as it is").tag(RuleAction?.none)
                        Divider()
                        ForEach(RuleAction.allCases, id: \.self) { Text($0.title).tag(RuleAction?.some($0)) }
                    }
                    Picker("Priority", selection: $priority) {
                        Text("Leave as it is").tag(RulePriority?.none)
                        Divider()
                        Text("Normal").tag(RulePriority?.some(.normal))
                        Text("High").tag(RulePriority?.some(.high))
                    }
                    Picker("State", selection: $enabled) {
                        Text("Leave as it is").tag(Bool?.none)
                        Divider()
                        Text("On").tag(Bool?.some(true))
                        Text("Off").tag(Bool?.some(false))
                    }
                    Toggle("Approve them (they leave To Review)", isOn: $approve)
                }
                Section {
                    Picker("Group", selection: $group) {
                        Text("Leave as it is").tag(Choice.unchanged)
                        Divider()
                        Text("None").tag(Choice.none)
                        ForEach(state.library.groups.filter { $0.kind == .local }) { Text($0.name).tag(Choice.some($0.id)) }
                    }
                    Picker("Applies", selection: $profile) {
                        Text("Leave as it is").tag(Choice.unchanged)
                        Divider()
                        Text("In every profile").tag(Choice.none)
                        ForEach(state.library.profiles) { Text("In \($0.name)").tag(Choice.some($0.id)) }
                    }
                } footer: {
                    Text("Rules from subscribed groups aren’t changed, and rules that come with GuardDog stay in their group.")
                        .font(.gd(11.5)).foregroundStyle(.secondary)
                }
            }
            .formStyle(.grouped)
            .frame(height: 380)
            Divider()
            SheetFooter(problem: nil, failure: failure, saveTitle: "Change \(ids.count) Rules", isBusy: isBusy, closer: closer, save: save)
        }
        .frame(width: 460)
    }

    private func save() {
        let rules = actions.changeable(ids).map { rule -> Rule in
            var rule = rule
            if let action { rule.action = action }
            if let priority, rule.priority != .override { rule.priority = priority }
            if let enabled { rule.isEnabled = enabled }
            if approve { rule.needsReview = false }
            let movable = rule.origin != .factory && state.library.group(rule.groupID)?.kind != .factory
            switch group {
            case .unchanged: break
            case .none: if movable { rule.groupID = nil }
            case let .some(id): if movable { rule.groupID = id }
            }
            switch profile {
            case .unchanged: break
            case .none: rule.profileID = nil
            case let .some(id): rule.profileID = id
            }
            return rule
        }
        let state = state
        saveFromSheet(closer, busy: $isBusy, failure: $failure) { try await state.update(rules) }
    }
}
