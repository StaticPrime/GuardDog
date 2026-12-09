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

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            Divider()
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
                }
                .frame(maxHeight: 460)
                .fixedSize(horizontal: false, vertical: true)
            } else {
                unreachable
            }
            Divider()
            footer
        }
        .frame(width: 340)
        .background(Theme.canvas)
    }

    // MARK: Parts

    private var header: some View {
        HStack(spacing: 8) {
            Image(systemName: "shield.lefthalf.filled")
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(Theme.accent)
            Text("GuardDog").font(.gd(14, .bold)).foregroundStyle(Theme.textPrimary)
            Spacer()
            StatusCapsule(title: statusTitle, color: statusColor)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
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
        }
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
            HStack(alignment: .firstTextBaseline) {
                sectionTitle("Traffic in the Last 5 Minutes")
                Spacer()
                Text("↑ \(HelperTraffic.rateText(traffic.rate.sent))  ↓ \(HelperTraffic.rateText(traffic.rate.received))")
                    .font(.gd(10.5).monospacedDigit())
                    .foregroundStyle(Theme.textSecondary)
                    .accessibilityLabel("Sending \(HelperTraffic.rateText(traffic.rate.sent)), receiving \(HelperTraffic.rateText(traffic.rate.received))")
            }
            TrafficChart(buckets: traffic.chart, interval: traffic.chartInterval, step: HelperTraffic.chartStep, compact: true)
                .frame(height: 64)
            ForEach(traffic.topApps, id: \.identity.key) { entry in
                HStack(spacing: 8) {
                    Image(nsImage: AppIcons.icon(for: entry.identity)).resizable().frame(width: 16, height: 16).accessibilityHidden(true)
                    Text(entry.identity.displayName).font(.gd(11.5)).foregroundStyle(Theme.textPrimary).lineLimit(1)
                    Spacer()
                    Text(ByteText.string(entry.bytes)).font(.gd(11).monospacedDigit()).foregroundStyle(Theme.textSecondary)
                }
                .accessibilityElement(children: .combine)
            }
        }
    }

    /// Today: connections blocked, data sent and received.
    private var tiles: some View {
        HStack(spacing: 8) {
            StatTile(title: "Blocked Today", value: traffic.today.denied.formatted(), tint: Theme.denied)
            StatTile(title: "Sent Today", value: ByteText.string(traffic.today.sent), tint: Theme.sent)
            StatTile(title: "Received Today", value: ByteText.string(traffic.today.received), tint: Theme.shieldText)
        }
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
        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Theme.accent.opacity(Theme.badgeTint)))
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
                    BlockedRow(identity: entry.identity, items: entry.items) { helper.allowForAWhile(entry.identity) }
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
            Spacer()
            Menu {
                Button("Quit GuardDog Helper") { NSApp.terminate(nil) }
            } label: {
                Image(systemName: "ellipsis.circle")
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .help("GuardDog Helper opens again when you log in. Settings ▸ General can turn it off.")
            .accessibilityLabel("More")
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

/// An app that was blocked: its icon and name, where it tried to go, and Allow for 5 Minutes.
private struct BlockedRow: View {
    let identity: ProcessIdentity
    let items: [HelperModel.Blocked]
    let allow: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            Image(nsImage: AppIcons.icon(for: identity))
                .resizable()
                .frame(width: 22, height: 22)
            VStack(alignment: .leading, spacing: 1) {
                Text(identity.displayName).font(.gd(12, .medium)).foregroundStyle(Theme.textPrimary).lineLimit(1)
                Text(summary).font(.gd(10.5)).foregroundStyle(Theme.textSecondary).lineLimit(1).truncationMode(.middle)
            }
            Spacer(minLength: 6)
            Button("Allow for 5 Minutes", action: allow)
                .controlSize(.small)
                .disabled(identity.isUnknown)
        }
        .accessibilityElement(children: .combine)
    }

    private var summary: String {
        var names: [String] = []
        for item in items where !names.contains(item.facts.remoteName) { names.append(item.facts.remoteName) }
        let shown = names.prefix(2).joined(separator: ", ")
        let count = items.count == 1 ? "1 connection" : "\(items.count) connections"
        return names.count > 2 ? "\(count): \(shown) and \(names.count - 2) more" : "\(count): \(shown)"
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
/// filter; `-GDShowPanel YES` opens the panel; `-GDSnapshot <file name>` writes a PNG of the panel to the temporary
/// folder and quits.
@MainActor
enum HelperDebug {
    static var defaults: UserDefaults { .standard }
    static var usesSampleData: Bool { defaults.bool(forKey: "GDSampleData") || defaults.string(forKey: "GDSnapshot") != nil }

    static func runIfRequested(_ helper: HelperDelegate) {
        if defaults.string(forKey: "GDSnapshot") != nil, defaults.object(forKey: "GDAlerts") == nil { helper.alerts.isEnabled = false }
        if defaults.bool(forKey: "GDShowPanel") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { helper.showPanel() }
        }
        guard let name = defaults.string(forKey: "GDSnapshot") else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.0) { helper.traffic.refresh(helper.currentLink) }
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.8) { snapshot(name, helper: helper) }
    }

    /// The panel drawn in a window of its own, so it needs nothing from the window server.
    private static func snapshot(_ name: String, helper: HelperDelegate) {
        let host = NSHostingView(rootView: HelperPanelView(state: helper.state, model: helper.model, traffic: helper.traffic, helper: helper))
        host.frame.size = host.fittingSize
        let window = NSWindow(contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.contentView = host
        if defaults.bool(forKey: "GDDark") {
            window.appearance = NSAppearance(named: .darkAqua)
            host.appearance = NSAppearance(named: .darkAqua)
        }
        host.layoutSubtreeIfNeeded()
        guard let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { exit(1) }
        host.cacheDisplay(in: host.bounds, to: rep)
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
