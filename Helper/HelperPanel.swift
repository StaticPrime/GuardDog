import AppKit
import GuardDogKit
import SwiftUI

/// The panel under GuardDog's menu bar icon: the filter switch and mode, what was blocked in the last five minutes,
/// the rules that last a while, and the way into GuardDog's app.
struct HelperPanelView: View {
    let state: FilterState
    let model: HelperModel
    let traffic: HelperTraffic
    let helper: HelperDelegate
    /// In a window of its own rather than under the icon (the panel's shortcut, while the icon is hidden).
    var inWindow = false
    /// How tall the part that scrolls grows before it scrolls (debug snapshots can show all of it, `-GDTall YES`).
    static var scrollHeight: CGFloat = 460

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            Divider()
            if let version = helper.updates.available { updateRow(version) }
            if model.connection == .connected, state.isLoaded {
                ScrollView {
                    VStack(alignment: .leading, spacing: 14) {
                        controls
                        if !state.alerts.isEmpty { waiting }
                        trafficSection
                        tiles
                        blocked
                        if !temporaryRules.isEmpty { temporary }
                    }
                    .padding(14)
                    // The scroll bar floats over the rows rather than taking room beside them, so the rows keep their
                    // width, and the panel its margins, as what it shows grows taller than it and shrinks back.
                    .background(OverlayScrollBar())
                }
                .frame(maxHeight: Self.scrollHeight)
                .fixedSize(horizontal: false, vertical: true)
            } else {
                unreachable
            }
            Divider()
            footer
        }
        .frame(width: 340)
        // Under the icon, the popover is glass already; in a window of its own, the panel brings its own. Either way
        // what's carded in it is a thin pane.
        .environment(\.isOnGlass, true)
        .background {
            if inWindow { FloatingGround().ignoresSafeArea() } else { Theme.paneWash }
        }
    }

    // MARK: Parts

    private var header: some View {
        HStack(spacing: 8) {
            if inWindow {
                // The window's own close button, in line with the header.
                IconButton(symbol: "xmark.circle.fill", help: "Close the Panel", size: 20, iconSize: 13, tint: Theme.textTertiary) {
                    helper.closePanel()
                }
                .padding(.leading, -4)
            }
            Image(systemName: "shield.lefthalf.filled")
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(Theme.accent)
            Text("GuardDog").font(.gd(14, .bold)).foregroundStyle(Theme.textPrimary)
            Spacer()
            StatusCapsule(title: statusTitle, color: statusColor)
        }
        .frame(minHeight: 22)
        .padding(.leading, 14)
        .padding(.trailing, 10)
        .padding(.vertical, 10)
    }

    /// A newer version of GuardDog, found by the update check (`HelperUpdates`): Update… opens GuardDog, which installs it.
    private func updateRow(_ version: String) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "arrow.down.circle.fill")
                .font(.system(size: 15))
                .foregroundStyle(Theme.accent)
                .accessibilityHidden(true)
            Text("GuardDog \(version) is available")
                .font(.gd(12, .medium))
                .foregroundStyle(Theme.onSelection)
                .lineLimit(1)
            Spacer(minLength: 6)
            Button("Update…") { helper.updates.install() }
                .controlSize(.small)
                .help("Open GuardDog to install version \(version)")
                .accessibilityLabel("Update GuardDog to version \(version)")
        }
        .padding(.leading, 10)
        .padding(.trailing, 7)
        .padding(.vertical, 6)
        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Theme.selection))
        .padding(.horizontal, 14)
        .padding(.top, 12)
    }

    private var statusTitle: String {
        guard model.connection == .connected else { return model.connection == .connecting ? "Connecting" : "Not Reachable" }
        guard state.settings.filterSwitch.isOn(at: Date()) else { return "Filter Off" }
        return switch state.mode {
        case .ask: "Asking"
        case .allowSilently: "Allowing Silently"
        case .denySilently: "Denying Silently"
        }
    }

    private var statusColor: Color {
        guard model.connection == .connected else { return Theme.textTertiary }
        guard state.settings.filterSwitch.isOn(at: Date()) else { return Theme.danger }
        return state.mode == .ask ? Theme.success : Theme.toReview
    }

    private var controls: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Toggle(isOn: Binding(get: { state.settings.filterSwitch.isOn(at: Date()) }, set: { on in
                    setSwitch(on ? .on : .off)
                })) {
                    Text("Network filter").font(.gd(12.5, .medium))
                }
                .toggleStyle(.switch)
                .controlSize(.small)
                Spacer()
                if case let .offUntil(end) = state.settings.filterSwitch, end > Date() {
                    Text("Off until \(end.formatted(date: .omitted, time: .shortened))")
                        .font(.gd(11)).foregroundStyle(Theme.danger)
                } else if state.settings.filterSwitch.isOn(at: Date()) {
                    Button("Off for 5 Minutes") { setSwitch(.offUntil(Date().addingTimeInterval(300))) }
                        .controlSize(.small)
                }
            }
            Picker("Mode", selection: Binding(get: { state.mode }, set: { mode in
                helper.run("The mode couldn’t be changed.") { try await state.change { $0.mode = mode; $0.hasChosenMode = true } }
            })) {
                ForEach(FilterMode.allCases, id: \.self) { Text($0.title).tag($0) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .disabled(!state.settings.filterSwitch.isOn(at: Date()) || state.activeProfile?.mode != nil)
            // As wide as the rows, never wider: see `SegmentsFitRow`.
            .background(SegmentsFitRow())
            Text(modeExplanation)
                .font(.gd(11))
                .foregroundStyle(Theme.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
            if state.settings.dns.isOn { dnsLine }
            if !state.library.profiles.isEmpty {
                HStack(spacing: 8) {
                    Text("Profile").font(.gd(12.5, .medium))
                    Spacer()
                    Picker("Profile", selection: Binding(get: { state.settings.activeProfileID }, set: { id in
                        helper.run("The profile couldn’t be switched.") { try await state.activateProfile(id) }
                    })) {
                        Text("None").tag(UUID?.none)
                        Divider()
                        ForEach(state.library.profiles) { Text($0.name).tag(UUID?.some($0.id)) }
                    }
                    .labelsHidden()
                    .fixedSize()
                    .controlSize(.small)
                }
            }
            if hasSoundRules { soundSwitch }
        }
    }

    /// Whether any rule plays a sound: then the panel has a switch for them.
    private var hasSoundRules: Bool {
        state.rules.contains { $0.action == .playSound && $0.isEnabled }
    }

    /// Sound rules on or off, without going to Settings.
    private var soundSwitch: some View {
        HStack(spacing: 8) {
            Text("Rule sounds").font(.gd(12.5, .medium))
            Spacer()
            Toggle("Rule sounds", isOn: Binding(get: { model.preferences.playsSoundRules }, set: { helper.setPlaysSounds($0) }))
                .toggleStyle(.switch)
                .controlSize(.mini)
                .labelsHidden()
                .accessibilityLabel("Play sounds for “Play Sound” rules")
        }
        .help("Play sounds for “Play Sound” rules")
    }

    /// GuardDog's DNS proxy: how it's doing, and the server it asks first. Opens the DNS page.
    private var dnsLine: some View {
        Button {
            helper.open(.dns)
        } label: {
            HStack(spacing: 8) {
                Text("DNS").font(.gd(12.5, .medium)).foregroundStyle(Theme.textPrimary)
                Spacer()
                ColorDot(color: DNSText.color(model.dnsState), size: 8)
                Text(dnsSummary).font(.gd(11.5)).foregroundStyle(Theme.textSecondary).lineLimit(1)
                Image(systemName: "chevron.right").font(.system(size: 9, weight: .semibold)).foregroundStyle(Theme.textTertiary)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("Show GuardDog’s DNS page")
        .accessibilityLabel("DNS: \(dnsSummary)")
    }

    private var dnsSummary: String {
        let state = (model.dnsState ?? .off).title
        guard let first = self.state.settings.dns.servers.first else { return "\(state) · the network’s servers" }
        return "\(state) · \(first.title)"
    }

    private var modeExplanation: String {
        guard state.settings.filterSwitch.isOn(at: Date()) else { return "Every connection is allowed while the filter is off." }
        if let profile = state.activeProfile, profile.mode != nil {
            return "Set by the profile “\(profile.name)”. " + state.mode.explanation
        }
        return state.mode.explanation
    }

    /// The last five minutes: sent above the line, received below, and the busiest apps.
    private var trafficSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            // One line, whatever the rates: fast ones are set a size or two smaller (and, past that, cut short) rather
            // than wrap, which would push everything below down a line, and back up, as they change each second.
            ViewThatFits(in: .horizontal) {
                trafficHeading(ratesSize: 10.5)
                trafficHeading(ratesSize: 9.5)
                trafficHeading(ratesSize: 8.5)
            }
            Self.trafficChart(traffic.chart, interval: traffic.chartInterval, focus: chartFocus)
                .help("Click to show this time in the Monitor. ⌘ frames 30 seconds, ⌥ 50 seconds, ⌥⌘ all five minutes.")
                .accessibilityAction(named: "Show in the Monitor") { helper.showInMonitor(traffic.chartInterval) }
            ForEach(traffic.topApps, id: \.identity.key) { entry in
                TopAppRow(identity: entry.identity, bytes: entry.bytes, close: helper.closePanel) { helper.denyForAWhile(entry.identity) }
            }
        }
    }

    /// The traffic section's title, with how fast data is going out and coming in beside it while data flows.
    private func trafficHeading(ratesSize: CGFloat) -> some View {
        HStack(alignment: .firstTextBaseline) {
            sectionTitle("Traffic in the Last 5 Minutes")
                .lineLimit(1)
                .layoutPriority(1)
            Spacer()
            if model.preferences.panelRates.shows(sent: traffic.rate.sent, received: traffic.rate.received) {
                Text("↑ \(HelperTraffic.rateText(traffic.rate.sent))  ↓ \(HelperTraffic.rateText(traffic.rate.received))")
                    .font(.gd(ratesSize).monospacedDigit())
                    .foregroundStyle(Theme.textSecondary)
                    .lineLimit(1)
                    .accessibilityLabel("Sending \(HelperTraffic.rateText(traffic.rate.sent)), receiving \(HelperTraffic.rateText(traffic.rate.received))")
            }
        }
    }

    /// The chart of the last five minutes, with a line and its time on every minute that keep their places as the five
    /// minutes slide by.
    static func trafficChart(_ buckets: [ChartBucket], interval: DateInterval, focus: ChartFocus?) -> some View {
        TrafficChart(buckets: buckets, interval: interval, step: HelperTraffic.chartStep, compact: true, focus: focus, labelEvery: 60)
            .frame(height: 64)
    }

    /// The chart's frame around the pointer: ten seconds, or longer with ⌘ and ⌥ held. Clicking shows that time in
    /// GuardDog's Monitor.
    private var chartFocus: ChartFocus {
        let traffic = traffic, helper = helper
        return ChartFocus(duration: {
            let keys = NSEvent.modifierFlags
            return FocusFrame.duration(command: keys.contains(.command), option: keys.contains(.option), whole: traffic.chartInterval.duration)
        }, open: { helper.showInMonitor($0) })
    }

    /// The person's widgets: what was denied and blocked, data sent and received, and more (Edit Widgets…).
    private var tiles: some View {
        PanelWidgetsView(model: model, helper: helper)
    }

    private func setSwitch(_ value: FilterSwitch) {
        helper.run("The filter couldn’t be switched.") { try await state.change { $0.filterSwitch = value } }
    }

    private var waiting: some View {
        let count = state.alerts.count
        return HStack(spacing: 8) {
            PanelDot()
            Text(count == 1 ? "1 connection is waiting for your answer" : "\(count) connections are waiting for your answer")
                .font(.gd(12, .medium))
                .foregroundStyle(Theme.textPrimary)
            Spacer()
        }
        .padding(9)
        .badgeBackground(Theme.accent, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
    }

    private var blocked: some View {
        VStack(alignment: .leading, spacing: 6) {
            sectionTitle("Blocked in the Last 5 Minutes")
            let apps = model.blockedApps
            if apps.isEmpty {
                Text("Nothing was blocked.")
                    .font(.gd(11.5))
                    .foregroundStyle(Theme.textTertiary)
            } else {
                ForEach(apps.prefix(6), id: \.identity.key) { entry in
                    BlockedRow(identity: entry.identity, items: entry.items, helper: helper)
                }
            }
        }
    }

    private var temporaryRules: [Rule] {
        state.rules.filter { $0.lifetime.isTemporary && $0.isEnabled }.sorted { ($0.lifetime.endDate ?? .distantFuture) < ($1.lifetime.endDate ?? .distantFuture) }
    }

    private var temporary: some View {
        VStack(alignment: .leading, spacing: 6) {
            sectionTitle("Rules That Last a While")
            TimelineView(.periodic(from: .now, by: 1)) { context in
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(temporaryRules.prefix(6)) { rule in
                        TemporaryRow(rule: rule, now: context.date) { helper.cancel(rule) }
                    }
                }
            }
        }
    }

    private var unreachable: some View {
        VStack(spacing: 8) {
            Image(systemName: "shield.slash")
                .font(.system(size: 26))
                .foregroundStyle(Theme.textTertiary)
            Text(model.connection == .connecting ? "Reaching GuardDog’s network filter…" : "GuardDog’s network filter isn’t reachable.")
                .font(.gd(12.5, .medium))
                .foregroundStyle(Theme.textPrimary)
            if case let .unavailable(reason) = model.connection {
                Text(reason)
                    .font(.gd(11))
                    .foregroundStyle(Theme.textSecondary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Button("Open GuardDog") { helper.open(.monitor) }
        }
        .frame(maxWidth: .infinity)
        .padding(20)
    }

    private var footer: some View {
        HStack(spacing: 6) {
            PanelButton(title: "Monitor", symbol: "network") { helper.open(.monitor) }
            PanelButton(title: "Rules", symbol: "list.bullet.rectangle", badge: state.reviewCount) {
                helper.open(state.reviewCount > 0 ? .review : .rules)
            }
            PanelButton(title: "Settings", symbol: "gearshape") { helper.open(.settings) }
            // No Quit: GuardDog Helper always runs, and only uninstalling GuardDog removes it.
            Spacer()
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
    }

    private func sectionTitle(_ title: String) -> some View {
        Text(title.uppercased())
            .font(.gd(10.5, .semibold))
            .foregroundStyle(Theme.textSecondary)
            .accessibilityAddTraits(.isHeader)
    }
}

/// An app that was blocked: its icon and name, where it tried to go, and Allow for 5 Minutes, with the rest in a menu
/// (and the row's context menu): Show in Monitor, Show Rules or Show in Blocklist, Copy Domain and Copy IP Address.
private struct BlockedRow: View {
    let identity: ProcessIdentity
    let items: [HelperModel.Blocked]
    let helper: HelperDelegate

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            Image(nsImage: AppIcons.icon(for: identity))
                .resizable()
                .frame(width: 22, height: 22)
                .accessibilityHidden(true)
            // The buttons beside the name; where it tried to go below, the panel's whole width.
            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 6) {
                    Text(identity.displayName).font(.gd(12, .medium)).foregroundStyle(Theme.textPrimary).lineLimit(1)
                        .accessibilityLabel("\(identity.displayName): \(summary)")
                    Spacer(minLength: 6)
                    Button("Allow for 5 Minutes", action: allow)
                        .controlSize(.small)
                        .disabled(identity.isUnknown)
                        .accessibilityLabel("Allow \(identity.displayName) for 5 Minutes")
                    Menu {
                        menuItems
                    } label: {
                        Image(systemName: "ellipsis.circle")
                    }
                    .menuStyle(.borderlessButton)
                    .menuIndicator(.hidden)
                    .fixedSize()
                    .help("More for \(identity.displayName)")
                    .accessibilityLabel("More for \(identity.displayName)")
                }
                Text(summary).font(.gd(10.5)).foregroundStyle(Theme.textSecondary).lineLimit(1).truncationMode(.middle)
                    .accessibilityHidden(true)
            }
        }
        .contentShape(Rectangle())
        .contextMenu { menuItems }
    }

    @ViewBuilder
    private var menuItems: some View {
        let offered = BlockedChoices(items)
        Button("Show in Monitor") { helper.showInMonitor(items) }
        if offered.showsRules {
            Button("Show Rules") { helper.showRules(for: identity) }
                .disabled(identity.isUnknown)
        }
        choices("Show in Blocklist", offered.entries) { helper.showInBlocklist($0) }
        Divider()
        choices("Copy Domain", offered.domains, dimmedWhenNone: true) { helper.copy($0) }
        choices("Copy IP Address", offered.addresses, dimmedWhenNone: true) { helper.copy($0) }
        Divider()
        Button("Allow for 5 Minutes", action: allow)
            .disabled(identity.isUnknown)
        HealthyPawsScanButton(programs: [identity], before: helper.closePanel)
    }

    /// An item for one value, a submenu for several; for none, no item, or a dimmed one.
    @ViewBuilder
    private func choices(_ title: String, _ values: [String], dimmedWhenNone: Bool = false, _ action: @escaping (String) -> Void) -> some View {
        if values.count > 1 {
            Menu(title) {
                ForEach(values, id: \.self) { value in Button(value) { action(value) } }
            }
        } else if let value = values.first {
            Button(title) { action(value) }
        } else if dimmedWhenNone {
            Button(title) {}.disabled(true)
        }
    }

    private func allow() { helper.allowForAWhile(identity) }

    private var summary: String {
        var names: [String] = []
        for item in items where !names.contains(item.facts.remoteName) { names.append(item.facts.remoteName) }
        let shown = names.prefix(2).joined(separator: ", ")
        let count = items.count == 1 ? "1 connection" : "\(items.count) connections"
        return names.count > 2 ? "\(count): \(shown) and \(names.count - 2) more" : "\(count): \(shown)"
    }
}

/// What a blocked app's menu offers, from the connections it was denied: Show Rules (when a rule, not a blocklist, denied
/// one), the blocklist entries that denied them, and the domains and addresses they tried, most recent first.
struct BlockedChoices: Equatable {
    var showsRules: Bool
    var entries: [String]
    var domains: [String]
    var addresses: [String]

    init(_ items: [HelperModel.Blocked]) {
        showsRules = items.contains { $0.verdict.reason != .blocklist }
        entries = Self.unique(items.compactMap { $0.verdict.reason == .blocklist ? $0.verdict.entry : nil })
        // "www.example.com" → "example.com"; an address has no domain.
        domains = Self.unique(items.compactMap { item in
            item.facts.remoteHostname.flatMap { IPAddress($0) == nil ? DomainName.registrable($0) : nil }
        })
        addresses = Self.unique(items.compactMap { $0.facts.remote?.address })
    }

    /// In order, without repeats, and no more than a menu can show.
    private static func unique(_ values: [String]) -> [String] {
        var seen = Set<String>()
        return Array(values.filter { seen.insert($0).inserted }.prefix(12))
    }
}

/// One of the busiest apps of the last five minutes: its icon, name and data. Deny for 5 Minutes shows while the pointer
/// is over it, and in its context menu.
private struct TopAppRow: View {
    let identity: ProcessIdentity
    let bytes: UInt64
    /// Closes the panel, before a window of its own opens.
    let close: () -> Void
    let deny: () -> Void
    @State private var hovering = false

    var body: some View {
        HStack(spacing: 8) {
            Image(nsImage: AppIcons.icon(for: identity)).resizable().frame(width: 16, height: 16)
            Text(identity.displayName).font(.gd(11.5)).foregroundStyle(Theme.textPrimary).lineLimit(1)
            Spacer(minLength: 6)
            if hovering, !identity.isUnknown {
                Button("Deny for 5 Minutes", action: deny)
                    .controlSize(.mini)
                    .help("Deny every connection of \(identity.displayName) for five minutes")
            }
            Text(ByteText.string(bytes)).font(.gd(11).monospacedDigit()).foregroundStyle(Theme.textSecondary)
        }
        .frame(height: 18)
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .contextMenu {
            Button("Deny for 5 Minutes", action: deny).disabled(identity.isUnknown)
            HealthyPawsScanButton(programs: [identity], before: close)
        }
        // One element, with Deny for 5 Minutes as its action (the button shows only under the pointer).
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(identity.displayName), \(ByteText.string(bytes))")
        .accessibilityAction(named: "Deny for 5 Minutes") { if !identity.isUnknown { deny() } }
    }
}

/// A rule that lasts a while: what it does, how long is left, and Cancel.
private struct TemporaryRow: View {
    let rule: Rule
    let now: Date
    let cancel: () -> Void

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Circle()
                .fill(rule.action == .deny ? Theme.denied : (rule.action == .allow ? Theme.allowed : Theme.waiting))
                .frame(width: 7, height: 7)
            VStack(alignment: .leading, spacing: 1) {
                Text(rule.sentence).font(.gd(11.5)).foregroundStyle(Theme.textPrimary).lineLimit(2)
                Text(remaining).font(.gd(10.5).monospacedDigit()).foregroundStyle(Theme.textSecondary)
            }
            Spacer(minLength: 6)
            Button("Cancel", action: cancel).controlSize(.small)
                .accessibilityLabel("Cancel: \(rule.sentence)")
        }
    }

    private var remaining: String {
        switch rule.lifetime {
        case let .until(end):
            let left = max(0, end.timeIntervalSince(now))
            return left < 1 ? "Ending" : Duration.seconds(left.rounded(.up)).formatted(.time(pattern: left >= 3600 ? .hourMinuteSecond : .minuteSecond)) + " left"
        case .untilQuit: return "Until the app quits"
        case .untilLogout: return "Until logout"
        case .untilRestart: return "Until restart"
        case .forever: return "Forever"
        }
    }
}

private struct PanelButton: View {
    let title: String
    let symbol: String
    /// How many rules wait for review, shown in a badge.
    var badge = 0
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 4) {
                Image(systemName: symbol)
                Text(title)
                if badge > 0 {
                    Text("\(badge)")
                        .font(.gd(10, .semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 5)
                        .background(Capsule().fill(Theme.shield))
                }
            }
            .font(.gd(11.5, .medium))
        }
        .controlSize(.small)
        .accessibilityLabel(badge > 0 ? "\(title), \(badge) to review" : title)
    }
}

/// Keeps the scroll bar of the scroll view it's in floating over the content, as it does with a trackpad, whatever
/// System Settings ▸ Appearance says about showing scroll bars. With a mouse connected, or scroll bars shown always,
/// macOS puts the bar beside the content instead, taking its width from the content whenever the content is too tall
/// to show whole: the panel's rows would narrow and their right margin widen each time what the panel shows grew past
/// its height, and widen back as it shrank.
private struct OverlayScrollBar: NSViewRepresentable {
    func makeNSView(context: Context) -> OverlayScrollBarView { OverlayScrollBarView() }
    func updateNSView(_ view: OverlayScrollBarView, context: Context) { view.keepOverlay() }
}

/// Puts its scroll view's bar over the content, and back over it whenever macOS or SwiftUI puts it beside the content
/// again (a mouse plugged in, the setting changed). It draws nothing and takes no clicks.
private final class OverlayScrollBarView: NSView {
    private weak var watched: NSScrollView?
    private var watching: NSKeyValueObservation?

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        keepOverlay()
    }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    func keepOverlay() {
        guard let scroll = enclosingScrollView else { return }
        if scroll.scrollerStyle != .overlay { scroll.scrollerStyle = .overlay }
        guard watched !== scroll else { return }
        watched = scroll
        watching = scroll.observe(\.scrollerStyle) { scroll, _ in
            MainActor.assumeIsolated {
                if scroll.scrollerStyle != .overlay { scroll.scrollerStyle = .overlay }
            }
        }
    }
}

/// Lets the segmented control it's behind (the mode switch) take the width of the panel's rows. Its labels' full width
/// is a point and a half more than the rows have, and AppKit holds a control to its labels' width more firmly than to
/// the width SwiftUI gives it: now and then, as AppKit settled the panel's layout (opening, closing, changing size),
/// the switch took its labels' width and every row widened with it, moving the right margin and rewrapping the text
/// below, until a later layout narrowed it again. The switch draws its labels whole at the rows' width.
private struct SegmentsFitRow: NSViewRepresentable {
    func makeNSView(context: Context) -> SegmentsFitRowView { SegmentsFitRowView() }
    func updateNSView(_ view: SegmentsFitRowView, context: Context) { view.letControlNarrow() }
}

/// Finds the segmented control it sits behind and lets it be narrower than its labels' full width. It draws nothing and
/// takes no clicks.
private final class SegmentsFitRowView: NSView {
    private weak var control: NSSegmentedControl?

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        letControlNarrow()
    }

    override func layout() {
        super.layout()
        letControlNarrow()
    }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    func letControlNarrow() {
        guard let window, let control = control?.window === window ? control : find(in: window) else { return }
        self.control = control
        guard control.contentCompressionResistancePriority(for: .horizontal) > .defaultLow else { return }
        control.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        control.superview?.needsLayout = true
    }

    /// The segmented control over this view's middle (SwiftUI puts it beside this view, not around it).
    private func find(in window: NSWindow) -> NSSegmentedControl? {
        guard let root = window.contentView, bounds.width > 0 else { return nil }
        let middle = convert(NSPoint(x: bounds.midX, y: bounds.midY), to: nil)
        func search(_ view: NSView) -> NSSegmentedControl? {
            if let control = view as? NSSegmentedControl, control.convert(control.bounds, to: nil).contains(middle) { return control }
            return view.subviews.lazy.compactMap(search).first
        }
        return search(root)
    }
}

/// The pulsing dot of a connection waiting for an answer.
private struct PanelDot: View {
    @State private var on = false

    var body: some View {
        Circle()
            .fill(Theme.waiting)
            .frame(width: 8, height: 8)
            .opacity(on ? 1 : 0.35)
            .onAppear {
                withAnimation(.easeInOut(duration: 0.9).repeatForever(autoreverses: true)) { on = true }
            }
    }
}

#if DEBUG
/// Launch arguments for checking GuardDog Helper by itself: `-GDSampleData YES` uses the sample traffic in place of the
/// filter, and preferences of its own (`-GDHelperPreferences <JSON>` to start from); `-GDShowPanel YES` opens the panel;
/// `-GDSnapshot <file name>` writes a PNG of the panel to the temporary folder and quits (`-GDPanelWindow YES` draws it
/// as its window shows it, for the shortcut while the icon is hidden; `-GDSnapshotIcons YES` draws the menu bar icon's
/// styles instead); `-GDCheckForUpdates YES` checks as the icon's Check for Updates… does; `-GDSelfCheck YES` checks the
/// icon, the panel's actions and the shortcuts (`HelperSelfCheck`) and quits.
@MainActor
enum HelperDebug {
    static var defaults: UserDefaults { .standard }
    static var usesSampleData: Bool {
        defaults.bool(forKey: "GDSampleData") || defaults.string(forKey: "GDSnapshot") != nil || defaults.bool(forKey: "GDSelfCheck")
    }

    /// Preferences for sample runs, emptied at launch so every run starts the same way, or as `-GDHelperPreferences` says.
    static let sampleDefaults: UserDefaults = {
        let name = "com.pugglesoft.GuardDog.helperSample"
        let sample = UserDefaults(suiteName: name) ?? .standard
        sample.removePersistentDomain(forName: name)
        // Read from the arguments as given: the defaults drop a value that starts with a brace but isn't a property list.
        let arguments = ProcessInfo.processInfo.arguments
        if let index = arguments.firstIndex(of: "-GDHelperPreferences"), arguments.indices.contains(index + 1),
           let preferences = try? JSONDecoder().decode(HelperPreferences.self, from: Data(arguments[index + 1].utf8)) {
            preferences.save(to: sample)
        }
        return sample
    }()

    static func runIfRequested(_ helper: HelperDelegate) {
        if defaults.bool(forKey: "GDSelfCheck") {
            helper.alerts.isEnabled = false
            helper.chimes.chimes.isSilent = true
            Task { await HelperSelfCheck.run(helper) }
            return
        }
        if defaults.string(forKey: "GDSnapshot") != nil, defaults.object(forKey: "GDAlerts") == nil { helper.alerts.isEnabled = false }
        if defaults.bool(forKey: "GDShowPanel") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { helper.showPanel() }
        }
        if defaults.bool(forKey: "GDCheckForUpdates") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) { helper.updates.checkNow() }
        }
        guard let name = defaults.string(forKey: "GDSnapshot") else { return }
        if defaults.bool(forKey: "GDTall") { HelperPanelView.scrollHeight = 2_000 }
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.0) { helper.traffic.refresh(helper.currentLink) }
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.0) { PanelWidgetsModel.shared.refresh(helper.currentLink) }
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.8) {
            if defaults.bool(forKey: "GDSnapshotIcons") {
                write(HelperSelfCheck.iconSheet(dark: defaults.bool(forKey: "GDDark")), to: name)
            } else {
                snapshot(name, helper: helper)
            }
        }
    }

    /// The panel drawn in a window of its own, so it needs nothing from the window server.
    private static func snapshot(_ name: String, helper: HelperDelegate) {
        if defaults.bool(forKey: "GDPanelWindow") {
            snapshotWindow(name, helper: helper)
            return
        }
        let host = NSHostingView(rootView: HelperPanelView(state: helper.state, model: helper.model, traffic: helper.traffic, helper: helper))
        host.frame.size = host.fittingSize
        let window = NSWindow(contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.contentView = host
        if defaults.bool(forKey: "GDDark") {
            window.appearance = NSAppearance(named: .darkAqua)
            host.appearance = NSAppearance(named: .darkAqua)
        }
        host.layoutSubtreeIfNeeded()
        write(host, to: name)
    }

    /// The panel's window as it shows, with its close button: drawn from the window's frame view.
    private static func snapshotWindow(_ name: String, helper: HelperDelegate) {
        let window = helper.panelWindow.prepare()
        if defaults.bool(forKey: "GDDark") { window.appearance = NSAppearance(named: .darkAqua) }
        window.contentView?.layoutSubtreeIfNeeded()
        guard let frame = window.contentView?.superview else {
            print("GDSnapshot: the panel's window has no frame view (\(window.frame), \(String(describing: window.contentView)))")
            exit(1)
        }
        frame.layoutSubtreeIfNeeded()
        write(frame, to: name)
    }

    /// Writes a view's drawing as a PNG to the temporary folder (and prints it, with `-GDSnapshotPrint YES`), and quits.
    static func write(_ view: NSView, to name: String) {
        guard let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else {
            print("GDSnapshot: nothing to draw (\(view.bounds))")
            exit(1)
        }
        view.cacheDisplay(in: view.bounds, to: rep)
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(name)
        let png = rep.representation(using: .png, properties: [:])
        try? png?.write(to: url)
        print("GDSnapshot: \(url.path)")
        if defaults.bool(forKey: "GDSnapshotPrint"), let png { print("GDSnapshotData: " + png.base64EncodedString()) }
        fflush(stdout)
        exit(0)
    }
}
#endif
