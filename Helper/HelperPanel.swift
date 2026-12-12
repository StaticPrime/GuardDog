import AppKit
import GuardDogKit
import SwiftUI

/// The panel under GuardDog's menu bar icon, as TidyPaws' and HealthyPaws' panels are: the filter's state, with the pug;
/// a tile each for the network filter, DNS, the profile, traffic, what was blocked in the last five minutes and the
/// rules that last a while, each opening its details beside the panel (`PanelDetailView`); the next thing worth doing;
/// the person's widgets; and the way into GuardDog's app.
struct HelperPanelView: View {
    let model: PanelModel

    private var helper: HelperDelegate? { model.helper }

    var body: some View {
        let state = model.state
        VStack(alignment: .leading, spacing: 0) {
            header(state)
            if state.isConnected {
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        tiles(state)
                        NextStepCard(model: model, steps: PanelStep.all(state))
                        PanelWidgetsView(model: model)
                    }
                    .padding(.horizontal, 16)
                    .padding(.bottom, 16)
                    // The scroll bar floats over the tiles rather than taking room beside them, so the tiles keep their
                    // width, and the panel its margins, as what it shows grows taller than it and shrinks back.
                    .background(OverlayScrollBar())
                }
                .frame(maxHeight: model.scrollHeight)
                .fixedSize(horizontal: false, vertical: true)
            }
            footer(state)
        }
        .frame(width: PanelLook.width)
        .panelWindowLook()
    }

    // MARK: Header and foot

    private func header(_ state: PanelState) -> some View {
        let status = Self.status(state)
        return HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 8) {
                    if model.inWindow {
                        // In a window of its own, the panel's close button.
                        Button { helper?.closePanel() } label: { Image(systemName: "xmark") }
                            .buttonStyle(PanelSquareStyle(size: 20))
                            .help("Close the Panel")
                            .accessibilityLabel("Close the Panel")
                    }
                    Text("GuardDog")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(PanelLook.secondary)
                }
                Text(status.title)
                    .font(PanelLook.figure(27))
                    .foregroundStyle(status.color)
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
                Text(status.line)
                    .font(.system(size: 12.5))
                    .foregroundStyle(PanelLook.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isHeader)
            Spacer(minLength: 8)
            PugDisc(size: 70)
        }
        .padding(.horizontal, 20)
        .padding(.top, 18)
        .padding(.bottom, 14)
    }

    /// The filter's state in a word or two, its colour, and a line under it.
    static func status(_ state: PanelState) -> (title: String, color: Color, line: String) {
        switch state.reach {
        case .connecting:
            return ("Connecting", PanelLook.text, "Reaching GuardDog’s network filter…")
        case let .unavailable(reason):
            return ("Not Reachable", PanelLook.unreachable, reason)
        case .connected:
            guard state.isOn else {
                if case let .offUntil(end) = state.filterSwitch, end > Date() {
                    return ("Off", PanelLook.off, "Every connection is allowed until \(end.formatted(date: .omitted, time: .shortened))")
                }
                return ("Off", PanelLook.off, "Every connection is allowed")
            }
            return switch state.mode {
            case .ask: ("Asking", PanelLook.asking, "GuardDog asks about new connections")
            case .allowSilently: ("Allowing Silently", PanelLook.silent, "New connections are allowed without asking")
            case .denySilently: ("Denying Silently", PanelLook.silent, "New connections are denied without asking")
            }
        }
    }

    private func footer(_ state: PanelState) -> some View {
        HStack(spacing: 8) {
            Button { helper?.open(.monitor) } label: {
                HStack(spacing: 7) {
                    Image(systemName: "pawprint.fill").accessibilityHidden(true)
                    Text("Open GuardDog")
                }
            }
            .buttonStyle(PanelPillStyle())
            .help("Open GuardDog’s Monitor")
            Spacer()
            Button { helper?.open(.settings) } label: { Image(systemName: "gearshape") }
                .buttonStyle(PanelSquareStyle())
                .help("Settings")
                .accessibilityLabel("Settings")
            PanelSquareMenu(symbol: "ellipsis", label: "More") { moreItems(state) }
            // No Quit: GuardDog Helper always runs, and only uninstalling GuardDog removes it.
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(Color.black.opacity(0.2))
        .overlay(alignment: .top) { Rectangle().fill(PanelLook.line).frame(height: 1) }
    }

    /// The "…" menu: the ways into GuardDog's app, rule sounds, the widgets, and the update check.
    @ViewBuilder private func moreItems(_ state: PanelState) -> some View {
        Button("Monitor") { helper?.open(.monitor) }
        // To Review, while there are rules to review.
        Button("Rules") { helper?.open(state.toReview > 0 ? .review : .rules) }
        if state.hasSoundRules {
            Divider()
            Toggle("Rule Sounds", isOn: Binding(get: { state.playsSounds }, set: { helper?.setPlaysSounds($0) }))
                .help("Play sounds for “Play Sound” rules")
        }
        if state.isConnected {
            Divider()
            Button("Edit Widgets…") { model.editingWidgets = true }
                .help("Add, remove, resize and arrange the panel’s widgets")
        }
        Divider()
        Button(state.isCheckingForUpdates ? "Checking for Updates…" : "Check for Updates…") {
            helper?.closePanel()
            helper?.updates.checkNow()
        }
        .disabled(!state.updateChecks || state.isCheckingForUpdates)
    }

    // MARK: Tiles

    /// Two to a row, the last across its row when it's on its own (`PanelState.tileRows`).
    private func tiles(_ state: PanelState) -> some View {
        VStack(spacing: 10) {
            ForEach(state.tileRows, id: \.self) { row in
                HStack(spacing: 10) {
                    ForEach(row, id: \.self) { tile($0, state) }
                }
                .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    @ViewBuilder private func tile(_ tile: PanelTile, _ state: PanelState) -> some View {
        let selected = model.detail == tile
        let open = { model.toggleDetail(tile) }
        switch tile {
        case .traffic:
            let face = Self.face(tile, state)
            PanelTileButton(face: face, title: tile.title, stacked: true, selected: selected, action: open) {
                TrafficMiniChart(buckets: state.chart, interval: state.chartInterval).frame(width: 176, height: 40)
            }
        case .blocked, .temporary:
            // What's said changes with the time: how long ago, how long left.
            TimelineView(.periodic(from: .now, by: tile == .temporary ? 1 : 10)) { context in
                PanelTileButton(face: Self.face(tile, state, now: context.date), title: tile.title, selected: selected, action: open) {
                    EmptyView()
                }
            }
        default:
            PanelTileButton(face: Self.face(tile, state), title: tile.title, selected: selected, action: open) { EmptyView() }
        }
    }

    /// What a tile shows: its symbol and colour, and how it stands in a few words.
    struct Face {
        var symbol: String
        var palette: TilePalette
        var value: String
        /// A little more, after the value when there's room and under it when there isn't.
        var more: String?
        /// One line to show in place of value and more when they don't fit on one, rather than two lines.
        var short: String?
    }

    static let dnsSymbol = "network.badge.shield.half.filled"

    static func face(_ tile: PanelTile, _ state: PanelState, now: Date = Date()) -> Face {
        switch tile {
        case .filter:
            if state.isOn { return Face(symbol: "shield.lefthalf.filled", palette: .orange, value: "On", more: modeWords(state.mode),
                                                        short: modeWords(state.mode)) }
            if case let .offUntil(end) = state.filterSwitch, end > now {
                return Face(symbol: "shield.slash.fill", palette: .coral, value: "Off until \(end.formatted(date: .omitted, time: .shortened))")
            }
            return Face(symbol: "shield.slash.fill", palette: .coral, value: "Off")
        case .dns:
            guard state.dnsIsOn else { return Face(symbol: dnsSymbol, palette: .slate, value: "Off") }
            return Face(symbol: dnsSymbol, palette: dnsPalette(state.dnsState), value: (state.dnsState ?? .off).title,
                        more: state.dnsServers.first?.name ?? "the network’s servers")
        case .profile:
            return Face(symbol: "person.2.crop.square.stack.fill", palette: .violet, value: state.activeProfile?.name ?? "None")
        case .traffic:
            guard state.showsRates else { return Face(symbol: "arrow.up.arrow.down", palette: .blue, value: "Last 2 minutes") }
            return Face(symbol: "arrow.up.arrow.down", palette: .blue, value: "↓ \(HelperTraffic.rateText(state.rate.received))",
                        more: "↑ \(HelperTraffic.rateText(state.rate.sent))")
        case .blocked:
            guard let last = state.blocked.first else { return Face(symbol: "hand.raised.slash.fill", palette: .coral, value: "–") }
            return Face(symbol: "hand.raised.slash.fill", palette: .coral, value: last.identity.displayName,
                        more: DNSText.ago(last.items.first?.at, now: now))
        case .temporary:
            guard let first = state.temporary.first else { return Face(symbol: "timer", palette: .amber, value: "–") }
            if case let .until(end) = first.lifetime {
                return Face(symbol: "timer", palette: .amber, value: "Ends in \(remaining(until: end, now: now))")
            }
            return Face(symbol: "timer", palette: .amber, value: lifetimeWords(first.lifetime))
        }
    }

    /// The mode as the panel's state says it.
    static func modeWords(_ mode: FilterMode) -> String {
        switch mode {
        case .ask: "Asking"
        case .allowSilently: "Allowing Silently"
        case .denySilently: "Denying Silently"
        }
    }

    static func dnsPalette(_ state: DNSState?) -> TilePalette {
        switch state {
        case .active: .teal
        case .idle: .blue
        case .degraded: .amber
        case .failing: .coral
        case .off, nil: .slate
        }
    }

    /// "4:12", or "1:04:12" an hour or more ahead.
    static func remaining(until end: Date, now: Date) -> String {
        let left = max(0, end.timeIntervalSince(now))
        return Duration.seconds(left.rounded(.up)).formatted(.time(pattern: left >= 3600 ? .hourMinuteSecond : .minuteSecond))
    }

    /// How long a rule lasts, when it isn't to a time.
    static func lifetimeWords(_ lifetime: RuleLifetime) -> String {
        switch lifetime {
        case .until: "Until a time"
        case .untilQuit: "Until the app quits"
        case .untilLogout: "Until logout"
        case .untilRestart: "Until restart"
        case .forever: "Forever"
        }
    }
}

/// One of the panel's tiles: its icon, name and how it stands, and a small chart on its right when it has one. A click
/// shows its details beside the panel, or hides them again.
struct PanelTileButton<Graphic: View>: View {
    let face: HelperPanelView.Face
    let title: String
    /// The value and the more on lines of their own always, so the tile keeps its height as they change.
    var stacked = false
    let selected: Bool
    let action: () -> Void
    @ViewBuilder var graphic: Graphic
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(alignment: .center, spacing: 10) {
                HStack(alignment: .top, spacing: 10) {
                    IconTile(symbol: face.symbol, palette: face.palette, size: 30)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(title)
                            .font(.system(size: 13.5, weight: .semibold))
                            .foregroundStyle(PanelLook.text)
                            .lineLimit(1)
                        if stacked {
                            line(face.value).lineLimit(1).minimumScaleFactor(0.8)
                            line(face.more ?? " ").lineLimit(1).minimumScaleFactor(0.8)
                        } else {
                            ViewThatFits(in: .horizontal) {
                                line(face.more.map { "\(face.value) · \($0)" } ?? face.value).lineLimit(1)
                                if let short = face.short { line(short).lineLimit(1) }
                                VStack(alignment: .leading, spacing: 1) {
                                    line(face.value).lineLimit(2).truncationMode(.middle)
                                    if let more = face.more { line(more).lineLimit(1).truncationMode(.middle) }
                                }
                            }
                        }
                    }
                    Spacer(minLength: 0)
                }
                .frame(maxHeight: .infinity, alignment: .top)
                graphic
            }
            .padding(12)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .contentShape(Rectangle())
            .panelCard(raised: hovering || selected, ring: selected ? PanelLook.ring : nil)
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help(selected ? "Hide the details" : "Show more about \(title)")
        .accessibilityElement(children: .ignore)
        .accessibilityLabel([title, face.value, face.more].compactMap { $0 }.joined(separator: ", "))
        .accessibilityHint(selected ? "Hides the details" : "Shows the details beside the panel")
        .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
    }

    private func line(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 12).monospacedDigit())
            .foregroundStyle(PanelLook.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }
}

/// The next thing worth doing, one at a time: what it is, and the paw button that does it or opens GuardDog where it's
/// done. With more than one, arrows step through them. With nothing to do, it isn't there.
struct NextStepCard: View {
    let model: PanelModel
    let steps: [PanelStep]
    @State private var index = 0

    var body: some View {
        if !steps.isEmpty {
            let shown = steps[min(index, steps.count - 1)]
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 6) {
                    Text("Next Step")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(PanelLook.text)
                        .accessibilityAddTraits(.isHeader)
                    Spacer()
                    if steps.count > 1 { pager(count: steps.count) }
                }
                HStack(alignment: .top, spacing: 14) {
                    IconTile(symbol: shown.symbol, palette: Self.palette(shown.palette), size: 40)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(shown.title)
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(PanelLook.text)
                            .fixedSize(horizontal: false, vertical: true)
                        PawButton(shown.button, compact: true) { model.perform(shown.action) }
                            .padding(.top, 8)
                    }
                    Spacer(minLength: 0)
                }
                .padding(14)
                .frame(maxWidth: .infinity, alignment: .leading)
                .panelCard()
            }
            .onChange(of: steps.map(\.id)) { index = 0 }
        }
    }

    private func pager(count: Int) -> some View {
        HStack(spacing: 2) {
            Button { index = (index + count - 1) % count } label: { Image(systemName: "chevron.left") }
                .help("Previous")
                .accessibilityLabel("Previous")
            Text("\(min(index, count - 1) + 1) of \(count)")
                .font(.system(size: 12).monospacedDigit())
                .foregroundStyle(PanelLook.secondary)
                .frame(minWidth: 40)
            Button { index = (index + 1) % count } label: { Image(systemName: "chevron.right") }
                .help("Next")
                .accessibilityLabel("Next")
        }
        .buttonStyle(.borderless)
        .font(.system(size: 12, weight: .semibold))
        .foregroundStyle(PanelLook.text)
    }

    static func palette(_ palette: PanelStep.Palette) -> TilePalette {
        switch palette {
        case .orange: .orange
        case .coral: .coral
        case .violet: .violet
        case .blue: .blue
        }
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

#if DEBUG
/// Launch arguments for checking GuardDog Helper by itself: `-GDSampleData YES` uses the sample traffic in place of the
/// filter, and preferences of its own (`-GDHelperPreferences <JSON>` to start from); `-GDShowPanel YES` opens the panel;
/// `-GDSnapshot <file name>` writes a PNG of the panel to the temporary folder and quits (`-GDPanelWindow YES` draws it
/// as its window shows it, for the shortcut while the icon is hidden; `-GDPanelState` and `-GDPanelDetail` draw it in
/// a made-up state, with a tile's details beside it, as `PanelSnapshots` says; `-GDTall YES` all of it, unscrolled;
/// `-GDSnapshotIcons YES` draws the menu bar icon's styles instead); `-GDCheckForUpdates YES` checks as the icon's Check
/// for Updates… does; `-GDSelfCheck YES` checks the icon, the panel's actions and the shortcuts (`HelperSelfCheck`) and
/// quits.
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
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.0) { helper.traffic.refresh(helper.currentLink) }
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.0) { PanelWidgetsModel.shared.refresh(helper.currentLink) }
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.8) {
            if defaults.bool(forKey: "GDSnapshotIcons") {
                write(HelperSelfCheck.iconSheet(dark: defaults.bool(forKey: "GDDark")), to: name)
            } else {
                PanelSnapshots.draw(name, helper: helper)
            }
        }
    }

    /// Writes a view's drawing as a PNG to the temporary folder (and prints it, with `-GDSnapshotPrint YES`), and quits.
    static func write(_ view: NSView, to name: String) {
        guard let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else {
            print("GDSnapshot: nothing to draw (\(view.bounds))")
            exit(1)
        }
        view.cacheDisplay(in: view.bounds, to: rep)
        write(rep, to: name)
    }

    /// Writes a drawing as a PNG to the temporary folder (and prints it, with `-GDSnapshotPrint YES`), and quits.
    static func write(_ rep: NSBitmapImageRep, to name: String) {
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
