import AppKit
import GuardDogKit
import SwiftUI

/// The rule editor, as a sheet over the main window: New Rule, or Edit on a rule.
@MainActor
enum RuleEditorSheet {
    /// The sheet on show, for the self-test.
    private(set) static weak var current: NSWindow?

    static func show(_ draft: RuleDraft, over window: NSWindow?, actions: RuleActions) {
        let closer = SheetCloser()
        let host = NSHostingController(rootView: RuleEditorView(draft: draft, closer: closer, actions: actions))
        host.sizingOptions = .preferredContentSize
        let sheet = NSWindow(contentViewController: host)
        sheet.title = draft.isNew ? "New Rule" : "Edit Rule"
        sheet.styleMask = [.titled, .closable]
        sheet.identifier = NSUserInterfaceItemIdentifier("GuardDogRuleEditor")
        closer.window = sheet
        current = sheet
        if let window { window.beginSheet(sheet) } else { sheet.center(); sheet.makeKeyAndOrderFront(nil) }
    }
}

struct RuleEditorView: View {
    @Bindable var draft: RuleDraft
    let closer: SheetCloser
    let actions: RuleActions
    @State private var isSaving = false
    @State private var failure: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
                .padding(.horizontal, 24)
                .padding(.top, 20)
                .padding(.bottom, 6)
            form
            Divider()
            footer
                .padding(.horizontal, 20)
                .padding(.vertical, 14)
        }
        .frame(width: 560)
        .background(Self.ground)
        // The switches in GuardDog's orange, which stands out at 3.3:1 or better from a light or a dark sheet.
        .tint(Theme.tickFill)
    }

    /// The sheet's ground: GuardDog's canvas in light; in dark, a step lighter than the window's panels, so the sheet
    /// stands off the dark window behind it. Its words read at 11.3:1 on it in dark (secondary 6.9:1, a warning 8.7:1, a
    /// failure 5.9:1), and at 15.3:1 on the canvas in light (6.9:1, 5.5:1, 5.8:1).
    static let ground = Theme.dynamic(light: 0xF4F6F9, dark: 0x2A2B2F)

    /// What the sheet is, which a sheet has no title bar to show: the action's tile, New Rule or Edit Rule, and the
    /// rule as it will read, or that it isn't finished.
    private var header: some View {
        let tile = Self.tile(draft.action)
        return HStack(alignment: .top, spacing: 14) {
            IconTile(symbol: tile.symbol, palette: tile.palette, size: 42)
            VStack(alignment: .leading, spacing: 4) {
                Text(draft.isNew ? "New Rule" : "Edit Rule")
                    .font(.system(size: 22, weight: .bold, design: .rounded))
                    .foregroundStyle(Theme.textPrimary)
                    .accessibilityAddTraits(.isHeader)
                Text(draft.problem == nil ? draft.preview : "This rule isn’t finished.")
                    .font(.gd(13, .medium))
                    .foregroundStyle(draft.problem == nil ? Theme.textPrimary : Theme.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
            }
            Spacer(minLength: 0)
        }
    }

    /// The tile for what a rule does: Allow green, Deny coral, Ask orange; blue, violet and slate for the rules that
    /// only watch.
    static func tile(_ action: RuleAction) -> (symbol: String, palette: TilePalette) {
        switch action {
        case .allow: ("checkmark", .green)
        case .deny: ("xmark", .coral)
        case .ask: ("questionmark", .orange)
        case .notify: ("bell.fill", .blue)
        case .playSound: ("speaker.wave.2.fill", .violet)
        case .hide: ("eye.slash.fill", .slate)
        }
    }

    private var form: some View {
        Form {
            Section {
                Picker("Action", selection: $draft.action) {
                    ForEach([RuleAction.allow, .deny, .ask], id: \.self) { Text($0.title).tag($0) }
                    Divider()
                    ForEach([RuleAction.notify, .playSound], id: \.self) { Text($0.title).tag($0) }
                    Divider()
                    Text(RuleAction.hide.title).tag(RuleAction.hide)
                }
                if draft.action == .hide {
                    explanation("Hidden connections are still allowed or denied by the other rules, but the Monitor doesn’t list them and their history isn’t kept.")
                }
                if draft.action.tells {
                    Picker("For", selection: $draft.noticeScope) {
                        ForEach(NoticeScope.allCases, id: \.self) { Text($0.title).tag($0) }
                    }
                    if draft.action == .playSound {
                        LabeledContent("Sound") {
                            HStack(spacing: 6) {
                                Picker("Sound", selection: $draft.sound) {
                                    Text("\(RuleSound.standard.title) (standard)").tag(String?.none)
                                    Section("GuardDog") {
                                        ForEach(RuleSound.tones.dropFirst()) { Text(soundTitle($0)).tag(String?.some($0.id)) }
                                    }
                                    Section("macOS") {
                                        ForEach(RuleSound.system) { Text($0.title).tag(String?.some($0.id)) }
                                    }
                                }
                                .labelsHidden()
                                .fixedSize()
                                Button {
                                    Chimes.shared.preview(RuleSound.named(draft.sound))
                                } label: {
                                    Image(systemName: "play.circle")
                                }
                                .buttonStyle(.borderless)
                                .help("Play the sound")
                                .accessibilityLabel("Play the sound")
                            }
                        }
                    }
                    explanation(draft.action == .playSound
                                ? "Decides nothing: it plays the sound once the other rules have allowed or denied a connection. Turn sounds on or off in Settings ▸ Notifications."
                                : "Decides nothing: it shows a notification once the other rules have allowed or denied a connection. Turn these on or off in Settings ▸ Notifications.")
                }
                Picker("Process", selection: $draft.process) {
                    Text("Any process").tag(RuleDraft.ProcessChoice.any)
                    Text("Any validly signed process").tag(RuleDraft.ProcessChoice.anySigned)
                    Text("Any macOS process").tag(RuleDraft.ProcessChoice.macOS)
                    Text("macOS services").tag(RuleDraft.ProcessChoice.macOSServices)
                    Text("Any Simulator process").tag(RuleDraft.ProcessChoice.simulator)
                    if !draft.programs.isEmpty {
                        Divider()
                        ForEach(draft.programs, id: \.key) { program in
                            Text(draft.programTitles[program.key] ?? program.displayName).tag(RuleDraft.ProcessChoice.program(program.key))
                        }
                    }
                }
                if draft.program != nil {
                    Picker("Through", selection: $draft.via) {
                        Text("Itself, or any process connecting for it").tag(String?.none)
                        ForEach(draft.viaChoices, id: \.key) { via in
                            Text(via.displayName).tag(String?.some(via.key))
                        }
                    }
                    Toggle("Check the code signature", isOn: $draft.checksIdentity)
                    Text(draft.checksIdentity
                         ? "The rule applies while the app is signed as it is now. If its code changes, GuardDog asks again."
                         : "The rule applies to whatever program is at the app’s path, however it’s signed.")
                        .font(.gd(11.5)).foregroundStyle(.secondary)
                }
                Picker("Run by", selection: $draft.owner) {
                    ForEach(draft.owners, id: \.self) { Text(ownerTitle($0)).tag($0) }
                }
            }
            Section {
                Picker("Direction", selection: $draft.direction) {
                    ForEach(DirectionMatch.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented)
                Picker("Connections", selection: $draft.remoteKind) {
                    ForEach(RuleDraft.RemoteKind.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                if draft.remoteKind.hasEntries {
                    LabeledContent(draft.remoteKind.title) {
                        TextField(draft.remoteKind.title, text: $draft.entries, prompt: Text(draft.remoteKind.prompt), axis: .vertical)
                            .labelsHidden()
                            .lineLimit(1...4)
                            .multilineTextAlignment(.trailing)
                            .font(.code(12))
                    }
                    if draft.remoteKind == .domains {
                        Text(verbatim: "A domain covers every name in it: example.com covers www.example.com too.")
                            .font(.gd(11.5)).foregroundStyle(.secondary)
                    }
                }
                LabeledContent("Ports") {
                    TextField("Ports", text: $draft.ports, prompt: Text("Any"))
                        .labelsHidden()
                        .multilineTextAlignment(.trailing)
                        .font(.code(12))
                }
                Picker("Protocol", selection: $draft.transport) {
                    Text("Any").tag(TransportProtocol?.none)
                    ForEach([TransportProtocol.tcp, .udp, .icmp], id: \.self) { Text($0.title).tag(TransportProtocol?.some($0)) }
                }
            }
            Section {
                Picker("Priority", selection: $draft.priority) {
                    Text("Normal").tag(RulePriority.normal)
                    Text("High").tag(RulePriority.high)
                    if draft.original?.priority == .override { Text("Override").tag(RulePriority.override) }
                }
                .pickerStyle(.segmented)
                Picker("Lasts", selection: $draft.lifetime) {
                    Text("Forever").tag(RuleDraft.LifetimeChoice.forever)
                    if let original = draft.original, original.lifetime.isTemporary {
                        Text(RuleText.lifetime(original.lifetime)).tag(RuleDraft.LifetimeChoice.unchanged)
                    }
                    ForEach([RuleDraft.LifetimeChoice.oneMinute, .fiveMinutes, .oneHour, .oneDay], id: \.self) { Text($0.title).tag($0) }
                }
                Toggle("Rule is on", isOn: $draft.isEnabled)
                Toggle("To review", isOn: $draft.needsReview)
                if let fixed = draft.fixedGroup {
                    LabeledContent("Group", value: fixed.name)
                } else if !draft.groups.isEmpty {
                    Picker("Group", selection: $draft.groupID) {
                        Text("None").tag(UUID?.none)
                        ForEach(draft.groups) { Text($0.name).tag(UUID?.some($0.id)) }
                    }
                }
                if !draft.profiles.isEmpty {
                    Picker("Applies", selection: $draft.profileID) {
                        Text("In every profile").tag(UUID?.none)
                        ForEach(draft.profiles) { Text("In \($0.name)").tag(UUID?.some($0.id)) }
                    }
                }
                TextField("Notes", text: $draft.notes, prompt: Text("Why this rule is here"), axis: .vertical)
                    .lineLimit(2...5)
            } footer: {
                Text("A high-priority rule decides before every normal one, however specific. Otherwise the most specific rule decides.")
                    .font(.gd(11.5)).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .scrollContentBackground(.hidden)
        .frame(height: 500)
    }

    private func explanation(_ text: String) -> some View {
        Text(text)
            .font(.gd(11.5))
            .foregroundStyle(Theme.textSecondary)
            .fixedSize(horizontal: false, vertical: true)
    }

    private func soundTitle(_ sound: RuleSound) -> String {
        sound.followsTraffic ? "\(sound.title) (follows the traffic)" : sound.title
    }

    private func ownerTitle(_ owner: RuleOwner) -> String {
        switch owner {
        case .anyone: "Anyone"
        case .system: "macOS (root and system accounts)"
        case let .user(userID): userID == getuid() ? "Me (\(owner.title))" : owner.title
        }
    }

    /// What's wrong, if anything, then Cancel, and Add Rule or Save as a paw button: the one thing to do.
    private var footer: some View {
        HStack(spacing: 10) {
            if let message = failure ?? draft.problem {
                Label(message, systemImage: "exclamationmark.triangle.fill")
                    .font(.gd(11.5))
                    .foregroundStyle(failure == nil ? Theme.warning : Theme.danger)
                    .lineLimit(2)
            }
            Spacer()
            Button("Cancel") { closer.close() }
                .buttonStyle(PanelPillStyle(large: true))
                .keyboardShortcut(.cancelAction)
            PawButton(draft.isNew ? "Add Rule" : "Save", look: .orange, busy: isSaving, compact: true) { save() }
                .keyboardShortcut(.defaultAction)
                .disabled(draft.problem != nil || isSaving)
        }
    }

    private func save() {
        isSaving = true
        failure = nil
        Task {
            do {
                try await actions.save(draft)
                closer.close()
            } catch {
                failure = error.localizedDescription
            }
            isSaving = false
        }
    }
}

/// A rule's action in a capsule: Allow in green, Deny in red, Ask in orange; blue while it waits to be reviewed.
struct ActionCapsule: View {
    let action: RuleAction
    var needsReview = false
    /// In a list's narrow column: "Notify" and "Sound" for the longer titles.
    var isCompact = false

    var body: some View {
        HStack(spacing: 3) {
            if let symbol { Image(systemName: symbol).font(.system(size: 9, weight: .semibold)) }
            Text(isCompact ? shortTitle : action.title)
        }
        .font(.gd(11, .semibold))
        .foregroundStyle(color)
        .padding(.horizontal, 7)
        .padding(.vertical, 2)
        .badgeBackground(color, in: Capsule())
        .overlay(alignment: .topTrailing) {
            if needsReview {
                Circle().fill(Theme.shield).frame(width: 7, height: 7).offset(x: 2, y: -2)
            }
        }
        .fixedSize()
        // One label for the capsule: an overlay's own label may not be read with the text it sits on.
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(needsReview ? "\(action.title), to review" : action.title)
    }

    /// The rules that only watch carry a symbol of what they do.
    private var symbol: String? {
        switch action {
        case .allow, .deny, .ask: nil
        case .hide: "eye.slash"
        case .notify: "bell"
        case .playSound: "speaker.wave.2"
        }
    }

    private var shortTitle: String {
        switch action {
        case .notify: "Notify"
        case .playSound: "Sound"
        default: action.title
        }
    }

    private var color: Color {
        switch action {
        case .allow: Theme.allowed
        case .deny: Theme.denied
        case .ask: Theme.accentText
        // Watchers: they decide nothing, so they take no verdict's color.
        case .hide, .notify, .playSound: Theme.textSecondary
        }
    }
}

/// How rules read in lists and cards.
enum RuleText {
    /// Whether a rule is about an app: made for it, or for a process connecting for it.
    static func isAbout(_ rule: Rule, _ identity: ProcessIdentity) -> Bool {
        guard case let .program(program) = rule.process else { return false }
        let same: (ProcessIdentity) -> Bool = { program.checksIdentity ? $0.key == identity.key : $0.path == identity.path }
        return same(program.identity) || program.via.map(same) == true
    }

    static func lifetime(_ lifetime: RuleLifetime, now: Date = Date()) -> String {
        switch lifetime {
        case .forever: "Forever"
        case let .until(date):
            date <= now ? "Ended" : "Until " + date.formatted(date: Calendar.current.isDate(date, inSameDayAs: now) ? .omitted : .abbreviated, time: .shortened)
        case .untilQuit: "Until the app quits"
        case .untilLogout: "Until logout"
        case .untilRestart: "Until restart"
        }
    }

    static func origin(_ origin: RuleOrigin) -> String {
        switch origin {
        case .user: "Made in the rules editor"
        case .alert: "An answer to an alert"
        case .monitor: "Made in the Monitor"
        case .silentMode: "Made while GuardDog decided silently"
        case .fallback: "Made when no one could answer"
        case .autoAnswer: "Made when an alert went unanswered"
        case .factory: "Comes with GuardDog"
        case .identityChange: "Made when the app’s code changed"
        case .imported: "Imported from a rule file"
        case .subscription: "From a subscribed rule group"
        case .installedApps: "Made for the apps already on the Mac"
        }
    }

    /// "example.com · TCP 443", for a list's column.
    static func connections(_ rule: Rule) -> String {
        var parts = [rule.remote.title]
        let port = rule.ports.isAny ? "" : rule.ports.description
        let proto = rule.transport?.title ?? ""
        let tail = [proto, port].filter { !$0.isEmpty }.joined(separator: " ")
        if !tail.isEmpty { parts.append(tail) }
        return parts.joined(separator: " · ")
    }

    static func direction(_ direction: DirectionMatch) -> String {
        switch direction {
        case .outgoing: "arrow.up.right"
        case .incoming: "arrow.down.left"
        case .both: "arrow.up.arrow.down"
        }
    }

    static func lastUsed(_ rule: Rule, now: Date = Date()) -> String {
        guard let used = rule.lastUsed else { return "Never" }
        if now.timeIntervalSince(used) < 60 { return "Just now" }
        let formatter = RelativeDateTimeFormatter()
        formatter.unitsStyle = .short
        return formatter.localizedString(for: used, relativeTo: now)
    }
}
