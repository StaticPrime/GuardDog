import AppKit
import GuardDogKit
import SwiftUI

/// A tile's details, beside the panel: the filter's switch and modes, the DNS servers, the profiles to choose from, the
/// last five minutes' traffic and the apps using the most, what was blocked, and the rules that last a while. Like the
/// panel, it shows only what GuardDog Helper knows already.
struct PanelDetailView: View {
    let model: PanelModel

    private var helper: HelperDelegate? { model.helper }

    var body: some View {
        let state = model.state
        VStack(alignment: .leading, spacing: 0) {
            if let tile = model.detail {
                HStack(alignment: .center) {
                    Text(tile.title)
                        .font(PanelLook.figure(22))
                        .foregroundStyle(PanelLook.text)
                        .lineLimit(1)
                        .accessibilityAddTraits(.isHeader)
                    Spacer(minLength: 8)
                    Button { model.detail = nil } label: { Image(systemName: "xmark") }
                        .buttonStyle(PanelSquareStyle())
                        .help("Hide the details")
                        .accessibilityLabel("Hide the details")
                }
                .padding(.horizontal, 18)
                .padding(.top, 16)
                .padding(.bottom, 12)
                ScrollView {
                    VStack(alignment: .leading, spacing: 14) { content(tile, state) }
                        .padding(.horizontal, 16)
                        .padding(.bottom, 18)
                        .background(OverlayScrollBar())
                }
                .frame(maxHeight: model.scrollHeight + 60)
                .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(width: PanelLook.width)
        .panelWindowLook(glow: nil)
    }

    @ViewBuilder private func content(_ tile: PanelTile, _ state: PanelState) -> some View {
        switch tile {
        case .filter: filter(state)
        case .dns: dns(state)
        case .profile: profile(state)
        case .traffic: traffic(state)
        case .blocked: blocked(state)
        case .temporary: temporary(state)
        }
    }

    /// Its tile's symbol, then how it stands in big type, with a line under it.
    private func summary(_ face: HelperPanelView.Face, _ title: String, _ line: String?) -> some View {
        HStack(alignment: .center, spacing: 14) {
            IconTile(symbol: face.symbol, palette: face.palette, size: 44)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(PanelLook.figure(19, .semibold))
                    .foregroundStyle(PanelLook.text)
                    .fixedSize(horizontal: false, vertical: true)
                if let line { PanelNote(line) }
            }
            Spacer(minLength: 0)
        }
        .accessibilityElement(children: .combine)
    }

    /// The way to the page that does more, in GuardDog.
    private func open(_ title: String, _ destination: AppDestination) -> some View {
        Button(title) { helper?.open(destination) }
            .buttonStyle(PanelPillStyle())
            .frame(maxWidth: .infinity, alignment: .trailing)
    }

    // MARK: Network Filter

    @ViewBuilder private func filter(_ state: PanelState) -> some View {
        let face = HelperPanelView.face(.filter, state)
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .center, spacing: 14) {
                summary(face, state.isOn ? "On" : "Off", switchLine(state))
                Toggle("Network Filter", isOn: Binding(get: { state.isOn }, set: { model.setSwitch($0 ? .on : .off) }))
                    .toggleStyle(PanelSwitchStyle())
                    .labelsHidden()
                    .accessibilityLabel("Network Filter")
            }
            if state.isOn {
                Button("Off for 5 Minutes") { model.setSwitch(.offUntil(Date().addingTimeInterval(300))) }
                    .buttonStyle(PanelPillStyle())
                    .help("Turn the network filter off, and on again in five minutes")
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .panelCard()
        VStack(alignment: .leading, spacing: 8) {
            Text("Mode").font(.system(size: 15, weight: .semibold)).foregroundStyle(PanelLook.text)
                .accessibilityAddTraits(.isHeader)
            ChoiceList {
                ForEach(FilterMode.allCases, id: \.self) { mode in
                    ChoiceRow(title: mode.title, chosen: state.mode == mode) { model.setMode(mode) }
                }
            }
            .disabled(!state.isOn || state.modeProfile != nil)
            PanelNote(modeLine(state))
        }
    }

    /// When the filter comes back on, or what being off means.
    private func switchLine(_ state: PanelState) -> String? {
        guard !state.isOn else { return nil }
        if case let .offUntil(end) = state.filterSwitch, end > Date() {
            return "Back on at \(end.formatted(date: .omitted, time: .shortened))"
        }
        return nil
    }

    /// The mode's explanation, as GuardDog's Settings has it.
    private func modeLine(_ state: PanelState) -> String {
        guard state.isOn else { return "Every connection is allowed while the filter is off." }
        if let profile = state.modeProfile { return "Set by the profile “\(profile)”. " + state.mode.explanation }
        return state.mode.explanation
    }

    // MARK: DNS

    @ViewBuilder private func dns(_ state: PanelState) -> some View {
        let face = HelperPanelView.face(.dns, state)
        if state.dnsIsOn {
            summary(face, (state.dnsState ?? .off).title, state.dnsServers.first?.title ?? "The network’s own servers")
            if state.dnsServers.count > 1 {
                DetailList(title: "Servers") {
                    ForEach(Array(state.dnsServers.enumerated()), id: \.offset) { _, server in
                        DetailRow(title: server.title)
                    }
                }
            }
        } else {
            summary(face, "Off", nil)
        }
        open("Show DNS Page", .dns)
    }

    // MARK: Profile

    @ViewBuilder private func profile(_ state: PanelState) -> some View {
        ChoiceList {
            ChoiceRow(title: "None", chosen: state.activeProfileID == nil) { model.activateProfile(nil) }
            ForEach(state.profiles) { profile in
                ChoiceRow(title: profile.name, chosen: state.activeProfileID == profile.id) { model.activateProfile(profile.id) }
            }
        }
        open("Show Profiles", .profiles)
    }

    // MARK: Traffic

    @ViewBuilder private func traffic(_ state: PanelState) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Self.trafficChart(state.chart, interval: state.chartInterval, focus: chartFocus(state))
                .help("Click to show this time in the Monitor. ⌘ frames 30 seconds, ⌥ 50 seconds, ⌥⌘ all five minutes.")
                .accessibilityAction(named: "Show in the Monitor") { helper?.showInMonitor(state.chartInterval) }
            if state.showsRates {
                HStack(alignment: .top) {
                    KeyFigure(color: Theme.received, name: "Receiving", value: HelperTraffic.rateText(state.rate.received))
                    Spacer()
                    KeyFigure(color: Theme.sent, name: "Sending", value: HelperTraffic.rateText(state.rate.sent))
                    Spacer()
                }
            }
        }
        .padding(12)
        // A darker well, so the chart's own times read.
        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(PanelLook.well))
        if !state.topApps.isEmpty {
            DetailList(title: "Using the Most") {
                ForEach(state.topApps, id: \.identity.key) { entry in
                    TopAppRow(identity: entry.identity, bytes: entry.bytes, close: { helper?.closePanel() }) {
                        helper?.denyForAWhile(entry.identity)
                    }
                }
            }
        }
    }

    /// The chart of the last five minutes, with a line and its time on every minute that keep their places as the five
    /// minutes slide by.
    static func trafficChart(_ buckets: [ChartBucket], interval: DateInterval, focus: ChartFocus?) -> some View {
        TrafficChart(buckets: buckets, interval: interval, step: HelperTraffic.chartStep, compact: true, focus: focus, labelEvery: 60)
            .frame(height: 96)
    }

    /// How wide the chart is in the details: the details' width, less the margins and the well's.
    static let chartWidth = PanelLook.width - 2 * 16 - 2 * 12

    /// The chart's frame around the pointer: ten seconds, or longer with ⌘ and ⌥ held. Clicking shows that time in
    /// GuardDog's Monitor.
    private func chartFocus(_ state: PanelState) -> ChartFocus {
        let whole = state.chartInterval.duration
        let helper = helper
        return ChartFocus(duration: {
            let keys = NSEvent.modifierFlags
            return FocusFrame.duration(command: keys.contains(.command), option: keys.contains(.option), whole: whole)
        }, open: { helper?.showInMonitor($0) })
    }

    // MARK: Blocked

    @ViewBuilder private func blocked(_ state: PanelState) -> some View {
        if state.blocked.isEmpty {
            PanelNote("Nothing was blocked.")
        } else if let helper {
            DetailList(title: nil) {
                ForEach(state.blocked.prefix(6), id: \.identity.key) { entry in
                    BlockedRow(identity: entry.identity, items: entry.items, helper: helper)
                }
            }
        }
    }

    // MARK: Temporary Rules

    @ViewBuilder private func temporary(_ state: PanelState) -> some View {
        if state.temporary.isEmpty {
            PanelNote("No rules last a while now.")
        } else {
            TimelineView(.periodic(from: .now, by: 1)) { context in
                DetailList(title: nil) {
                    ForEach(state.temporary.prefix(6)) { rule in
                        TemporaryRow(rule: rule, now: context.date) { helper?.cancel(rule) }
                    }
                }
            }
        }
    }
}

/// Choices on a card, one under another: the modes, the profiles.
struct ChoiceList<Rows: View>: View {
    @ViewBuilder var rows: Rows

    var body: some View {
        VStack(alignment: .leading, spacing: 2) { rows }
            .padding(6)
            .frame(maxWidth: .infinity, alignment: .leading)
            .panelCard(radius: 14)
    }
}

/// One row of a `DetailList`: a name, with a figure on the right.
struct DetailRow: View {
    let title: String
    var value: String?

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(title)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(PanelLook.text)
                .lineLimit(1)
                .truncationMode(.middle)
            Spacer(minLength: 6)
            if let value {
                Text(value)
                    .font(.system(size: 12.5).monospacedDigit())
                    .foregroundStyle(PanelLook.secondary)
                    .lineLimit(1)
                    .fixedSize()
            }
        }
        .padding(.vertical, 6)
        .accessibilityElement(children: .combine)
    }
}

/// An app that was blocked: its icon and name, where it tried to go, and Allow for 5 Minutes, with the rest in a menu
/// (and the row's context menu): Show in Monitor, Show Rules or Show in Blocklist, Copy Domain and Copy IP Address.
private struct BlockedRow: View {
    let identity: ProcessIdentity
    let items: [HelperModel.Blocked]
    let helper: HelperDelegate

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(nsImage: AppIcons.icon(for: identity))
                .resizable()
                .frame(width: 24, height: 24)
                .accessibilityHidden(true)
            // The buttons beside the name; where it tried to go below.
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(identity.displayName)
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(PanelLook.text)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .accessibilityLabel("\(identity.displayName): \(summary)")
                    Spacer(minLength: 6)
                    Button("Allow for 5 Minutes", action: allow)
                        .buttonStyle(PanelPillStyle())
                        .disabled(identity.isUnknown)
                        .accessibilityLabel("Allow \(identity.displayName) for 5 Minutes")
                    Menu {
                        menuItems
                    } label: {
                        Image(systemName: "ellipsis")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(PanelLook.text)
                    }
                    .menuStyle(.borderlessButton)
                    .menuIndicator(.hidden)
                    .fixedSize()
                    .frame(width: 28, height: 28)
                    .background(Circle().fill(.white.opacity(0.12)))
                    .overlay(Circle().strokeBorder(.white.opacity(0.16)))
                    .help("More for \(identity.displayName)")
                    .accessibilityLabel("More for \(identity.displayName)")
                }
                Text(summary)
                    .font(.system(size: 12))
                    .foregroundStyle(PanelLook.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .accessibilityHidden(true)
            }
        }
        .padding(.vertical, 6)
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
        return names.count > 2 ? "\(shown) and others" : shown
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
        HStack(spacing: 10) {
            Image(nsImage: AppIcons.icon(for: identity))
                .resizable()
                .frame(width: 22, height: 22)
                .accessibilityHidden(true)
            Text(identity.displayName)
                .font(.system(size: 13))
                .foregroundStyle(PanelLook.text)
                .lineLimit(1)
                .truncationMode(.middle)
            Spacer(minLength: 6)
            if hovering, !identity.isUnknown {
                Button("Deny for 5 Minutes", action: deny)
                    .buttonStyle(PanelPillStyle())
                    .help("Deny every connection of \(identity.displayName) for five minutes")
            }
            Text(ByteText.string(bytes))
                .font(.system(size: 12.5).monospacedDigit())
                .foregroundStyle(PanelLook.secondary)
                .lineLimit(1)
        }
        .frame(height: 30)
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
        HStack(alignment: .center, spacing: 10) {
            Image(systemName: symbol)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(color)
                .frame(width: 16)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(rule.sentence)
                    .font(.system(size: 12.5))
                    .foregroundStyle(PanelLook.text)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
                Text(remaining)
                    .font(.system(size: 12).monospacedDigit())
                    .foregroundStyle(PanelLook.secondary)
            }
            Spacer(minLength: 6)
            Button("Cancel", action: cancel)
                .buttonStyle(PanelPillStyle())
                .accessibilityLabel("Cancel: \(rule.sentence)")
        }
        .padding(.vertical, 6)
    }

    /// Allowed, denied or another action, as the Rules list marks them.
    private var symbol: String {
        switch rule.action {
        case .allow: "checkmark.circle.fill"
        case .deny: "xmark.circle.fill"
        default: "circle.fill"
        }
    }

    private var color: Color {
        switch rule.action {
        case .allow: PanelLook.good
        case .deny: PanelLook.alarm
        default: PanelLook.caution
        }
    }

    private var remaining: String {
        switch rule.lifetime {
        case let .until(end):
            return end.timeIntervalSince(now) < 1 ? "Ending" : HelperPanelView.remaining(until: end, now: now) + " left"
        default:
            return HelperPanelView.lifetimeWords(rule.lifetime)
        }
    }
}
