import AppKit
import GuardDogKit
import SwiftUI

/// The figures GuardDog Helper's panel widgets show: the filter's summary (`ActivitySummary`), asked for every few
/// seconds while the panel shows.
@Observable
@MainActor
final class PanelWidgetsModel {
    static let shared = PanelWidgetsModel()
    /// How often the figures are asked for while the panel shows.
    static let interval: TimeInterval = 3

    private(set) var summary: ActivitySummary?
    @ObservationIgnored private var asking = false
    @ObservationIgnored private var lastAsked = Date.distantPast

    /// Whether it's time to ask again.
    var isDue: Bool { Date().timeIntervalSince(lastAsked) >= Self.interval }

    func refresh(_ link: FilterLink?) {
        guard let link, !asking else { return }
        asking = true
        lastAsked = Date()
        Task {
            defer { asking = false }
            if case let .summary(summary)? = try? await link.send(.summary) { self.summary = summary }
        }
    }
}

/// The person's widgets, under the panel's own tiles and drawn as they are: the ones the person chose, two to a row,
/// and, with Edit Widgets… in the panel's "…" menu, a bar to add them and buttons on each to remove, resize and
/// arrange them (or drag them about).
struct PanelWidgetsView: View {
    let model: PanelModel
    @State private var visibility = PanelVisibility()
    @State private var dropTarget: PanelWidgetKind?

    private var figures: PanelWidgetsModel { .shared }
    private var layout: PanelWidgetLayout { model.helper?.model.preferences.panelWidgets ?? .standard }
    private var editing: Bool { model.editingWidgets }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if editing { editBar }
            ForEach(Array(layout.rows.enumerated()), id: \.offset) { _, row in
                HStack(spacing: 10) {
                    ForEach(row) { widget in tile(widget) }
                    // A small widget alone in its row keeps its width.
                    if row.count == 1, row[0].size == .small { Color.clear.frame(maxWidth: .infinity, maxHeight: 1) }
                }
                .fixedSize(horizontal: false, vertical: true)
            }
        }
        .background(PanelVisibilityProbe(visibility: visibility))
        .task {
            // Asked for when the panel opens, then every few seconds while it shows.
            var wasShown = false
            while !Task.isCancelled {
                let shown = visibility.isShown
                if shown, !wasShown || figures.isDue { figures.refresh(model.helper?.currentLink) }
                wasShown = shown
                try? await Task.sleep(for: .seconds(1))
            }
        }
    }

    // MARK: Editing

    /// `-GDEditWidgets YES`, in a debug build: the panel opens with its widgets being edited, for snapshots.
    static var startsEditing: Bool {
        #if DEBUG
        UserDefaults.standard.bool(forKey: "GDEditWidgets")
        #else
        false
        #endif
    }

    private var editBar: some View {
        HStack(spacing: 8) {
            Text("Edit Widgets")
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(PanelLook.text)
                .accessibilityAddTraits(.isHeader)
            Spacer()
            Menu {
                ForEach(layout.missing, id: \.self) { kind in
                    Button(kind.title) { change { $0.add(kind) } }
                        .help(kind.detail)
                }
                if !layout.missing.isEmpty { Divider() }
                Button("Use the Standard Widgets") { change { $0 = .standard } }
                    .disabled(layout == .standard)
            } label: {
                Text("Add Widget")
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(PanelLook.text)
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .background(Capsule().fill(.white.opacity(0.14)))
            .overlay(Capsule().strokeBorder(.white.opacity(0.22)))
            .accessibilityLabel("Add Widget")
            Button("Done") { model.editingWidgets = false }
                .buttonStyle(PanelPillStyle())
        }
    }

    /// Changes the layout: shown at once, and kept in the preferences GuardDog's app and its helper share.
    private func change(_ edit: (inout PanelWidgetLayout) -> Void) {
        guard let helper = model.helper else { return }
        var next = layout
        edit(&next)
        guard next != layout else { return }
        helper.model.preferences.panelWidgets = next
        var stored = HelperPreferences.load()
        stored.panelWidgets = next
        stored.save()
    }

    // MARK: Tiles

    @ViewBuilder private func tile(_ widget: PanelWidget) -> some View {
        // Being edited, a tile makes room at its top for its buttons.
        let face = PanelWidgetFace(widget: widget, summary: figures.summary, controlsInset: editing ? 24 : 0)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        if editing {
            face
                // The same, for VoiceOver: dragging isn't for everyone.
                .accessibilityActions {
                    if layout.canMove(widget.kind, by: -1) { Button("Move Earlier") { change { $0.move(widget.kind, by: -1) } } }
                    if layout.canMove(widget.kind, by: 1) { Button("Move Later") { change { $0.move(widget.kind, by: 1) } } }
                    Button(widget.size == .small ? "Make Wide" : "Make Small") { toggleSize(widget) }
                    Button("Remove") { change { $0.remove(widget.kind) } }
                }
                .overlay(alignment: .topLeading) { editControls(widget) }
                .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .strokeBorder(dropTarget == widget.kind ? PanelLook.ring : .clear, lineWidth: 2))
                .draggable(widget.kind.rawValue)
                .dropDestination(for: String.self) { items, _ in
                    guard let kind = items.first.flatMap(PanelWidgetKind.init(rawValue:)) else { return false }
                    change { $0.move(kind, before: widget.kind) }
                    return true
                } isTargeted: { targeted in
                    if targeted { dropTarget = widget.kind } else if dropTarget == widget.kind { dropTarget = nil }
                }
        } else {
            face
        }
    }

    private func editControls(_ widget: PanelWidget) -> some View {
        HStack(spacing: 4) {
            editButton("minus", help: "Remove \(widget.kind.title)", tint: PanelLook.alarm) {
                change { $0.remove(widget.kind) }
            }
            Spacer(minLength: 0)
            editButton("chevron.left", help: "Move \(widget.kind.title) Earlier", enabled: layout.canMove(widget.kind, by: -1)) {
                change { $0.move(widget.kind, by: -1) }
            }
            editButton("chevron.right", help: "Move \(widget.kind.title) Later", enabled: layout.canMove(widget.kind, by: 1)) {
                change { $0.move(widget.kind, by: 1) }
            }
            editButton(widget.size == .small ? "arrow.left.and.right" : "arrow.right.and.line.vertical.and.arrow.left",
                       help: widget.size == .small ? "Make \(widget.kind.title) Wide" : "Make \(widget.kind.title) Small") {
                toggleSize(widget)
            }
        }
        .padding(6)
    }

    /// A small round button on a widget being edited: its symbol white, or coral to remove it.
    private func editButton(_ symbol: String, help: String, tint: Color = PanelLook.text, enabled: Bool = true,
                            action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 9, weight: .bold))
                .foregroundStyle(tint)
                .frame(width: 20, height: 20)
                .background(Circle().fill(.white.opacity(0.14)))
                .overlay(Circle().strokeBorder(.white.opacity(0.2)))
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        .opacity(enabled ? 1 : 0.4)
        .help(help)
        .accessibilityLabel(help)
    }

    private func toggleSize(_ widget: PanelWidget) {
        change { $0.resize(widget.kind, to: widget.size == .small ? .wide : .small) }
    }
}

/// One widget in the panel, drawn from the summary (dashes until it comes): its figures in white, big and rounded, and
/// its charts in the panel's orange and blue.
struct PanelWidgetFace: View {
    let widget: PanelWidget
    let summary: ActivitySummary?
    /// Room above the figures, for buttons drawn over the tile.
    var controlsInset: CGFloat = 0

    var body: some View {
        content
            .frame(maxWidth: .infinity, minHeight: 40, alignment: .leading)
            .padding(12)
            .padding(.top, controlsInset)
            .panelCard()
            .accessibilityElement(children: .ignore)
            // With no role of its own, the tile's value wouldn't be read.
            .accessibilityAddTraits(.isStaticText)
            .accessibilityLabel(widget.kind.title)
            .accessibilityValue(spoken)
            .help(widget.kind.detail)
    }

    private var isWide: Bool { widget.size == .wide }

    @ViewBuilder private var content: some View {
        switch widget.kind {
        case .denied:
            HStack(spacing: 10) {
                figure(count(\.denied), "Denied · 24 h")
                if isWide, let summary {
                    Spacer(minLength: 0)
                    WidgetDeniedTicks(buckets: summary.lastHour, tint: PanelLook.alarm, track: PanelLook.track)
                        .frame(width: 130, height: 26)
                }
            }
        case .blocked:
            HStack(spacing: 10) {
                figure(count(\.blockedByBlocklists), isWide ? "Blocked by blocklists · 24 h" : "By blocklists · 24 h")
                if isWide, let summary {
                    Spacer(minLength: 0)
                    VStack(alignment: .trailing, spacing: 4) {
                        WidgetMeter(fraction: summary.denied == 0 ? 0 : Double(summary.blockedByBlocklists) / Double(summary.denied),
                                    tint: PanelLook.alarm, track: PanelLook.track, height: 5)
                            .frame(width: 110)
                        Text("of \(summary.denied.formatted()) denied").font(.system(size: 12)).foregroundStyle(PanelLook.secondary)
                    }
                }
            }
        case .dnsLookups:
            if let summary, summary.dnsLookups == nil {
                figure("Off", "GuardDog’s DNS is off")
            } else {
                HStack(spacing: 10) {
                    figure(summary?.dnsLookups.map { $0.formatted() } ?? "–", "DNS lookups · 24 h")
                    if isWide, let blocked = summary?.dnsBlocked {
                        Spacer(minLength: 0)
                        figure(blocked.formatted(), "Blocked").frame(width: 110, alignment: .leading)
                    }
                }
            }
        case .traffic:
            if isWide {
                HStack(spacing: 10) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("↑ " + bytes(\.sent)).font(PanelLook.figure(15, .semibold).monospacedDigit())
                        Text("↓ " + bytes(\.received)).font(PanelLook.figure(15, .semibold).monospacedDigit())
                    }
                    .foregroundStyle(PanelLook.text)
                    .lineLimit(1)
                    Spacer(minLength: 0)
                    hourChart(sent: true, received: true).frame(width: 150, height: 34)
                }
            } else {
                figure(summary.map { WidgetText.bytes($0.total) } ?? "–", "Traffic · 24 h")
            }
        case .trafficRing:
            HStack(spacing: 10) {
                WidgetRing(sentShare: summary?.sentShare, sent: PanelLook.sent, received: PanelLook.received, track: PanelLook.track,
                           lineWidth: isWide ? 7 : 6)
                    .frame(width: isWide ? 42 : 36, height: isWide ? 42 : 36)
                if isWide {
                    figure(bytes(\.sent), "Sent · 24 h")
                    figure(bytes(\.received), "Received · 24 h")
                } else {
                    figure(summary.map { WidgetText.bytes($0.total) } ?? "–", "Traffic · 24 h")
                }
            }
        case .sent:
            HStack(spacing: 10) {
                figure(bytes(\.sent), "Sent · 24 h")
                if isWide { Spacer(minLength: 0); hourChart(sent: true, received: false).frame(width: 150, height: 30) }
            }
        case .received:
            HStack(spacing: 10) {
                figure(bytes(\.received), "Received · 24 h")
                if isWide { Spacer(minLength: 0); hourChart(sent: false, received: true).frame(width: 150, height: 30) }
            }
        case .rate:
            if isWide {
                HStack(spacing: 10) {
                    figure("↑ " + rate(\.sendRate), "Sending now")
                    figure("↓ " + rate(\.receiveRate), "Receiving now")
                }
            } else {
                VStack(alignment: .leading, spacing: 2) {
                    Text("↑ " + rate(\.sendRate)).font(PanelLook.figure(13.5, .semibold).monospacedDigit())
                    Text("↓ " + rate(\.receiveRate)).font(PanelLook.figure(13.5, .semibold).monospacedDigit())
                    Text("Now").font(.system(size: 12)).foregroundStyle(PanelLook.secondary)
                }
                .foregroundStyle(PanelLook.text)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
            }
        case .rateMeters:
            VStack(alignment: .leading, spacing: 5) {
                meter("↑", \.sendRate, PanelLook.sent)
                meter("↓", \.receiveRate, PanelLook.received)
                if !isWide { Text("Now").font(.system(size: 12)).foregroundStyle(PanelLook.secondary) }
            }
        }
    }

    private func figure(_ value: String, _ caption: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(value).font(PanelLook.figure(19).monospacedDigit()).foregroundStyle(PanelLook.text).lineLimit(1).minimumScaleFactor(0.6)
            Text(caption).font(.system(size: 12)).foregroundStyle(PanelLook.secondary).lineLimit(1).minimumScaleFactor(0.8)
        }
    }

    private func meter(_ arrow: String, _ value: KeyPath<ActivitySummary, Double>, _ tint: Color) -> some View {
        HStack(spacing: 6) {
            Text(isWide ? "\(arrow) \(rate(value))" : arrow)
                .font(.system(size: isWide ? 12.5 : 12, weight: .medium).monospacedDigit())
                .foregroundStyle(PanelLook.secondary)
                .frame(width: isWide ? 96 : 12, alignment: .leading)
            WidgetMeter(fraction: summary.map { widgetMeterFraction($0[keyPath: value]) } ?? 0, tint: tint, track: PanelLook.track)
        }
    }

    private func hourChart(sent: Bool, received: Bool) -> some View {
        let buckets = (summary?.lastHour ?? []).map { bucket in
            ChartBucket(start: bucket.start, counts: HistoryCounts(sent: sent ? bucket.counts.sent : 0, received: received ? bucket.counts.received : 0))
        }
        return WidgetHourChart(buckets: buckets, sent: PanelLook.sent, received: PanelLook.received, axis: PanelLook.track,
                               oneWay: sent != received)
    }

    private func count(_ value: KeyPath<ActivitySummary, Int>) -> String {
        summary.map { $0[keyPath: value].formatted() } ?? "–"
    }

    private func bytes(_ value: KeyPath<ActivitySummary, UInt64>) -> String {
        summary.map { WidgetText.bytes($0[keyPath: value]) } ?? "–"
    }

    private func rate(_ value: KeyPath<ActivitySummary, Double>) -> String {
        summary.map { WidgetText.rate($0[keyPath: value]) } ?? "–"
    }

    /// The figures for VoiceOver.
    private var spoken: String {
        guard let summary else { return "Not known yet" }
        return switch widget.kind {
        case .denied: "\(summary.denied) connections denied in the last 24 hours"
        case .blocked: "\(summary.blockedByBlocklists) connections denied by blocklists in the last 24 hours, of \(summary.denied) denied"
        case .dnsLookups: summary.dnsLookups.map { "\($0) lookups in the last 24 hours, \(summary.dnsBlocked ?? 0) blocked" }
            ?? "GuardDog’s DNS is off"
        case .traffic, .trafficRing: "\(WidgetText.bytes(summary.sent)) sent and \(WidgetText.bytes(summary.received)) received in the last 24 hours"
        case .sent: "\(WidgetText.bytes(summary.sent)) sent in the last 24 hours"
        case .received: "\(WidgetText.bytes(summary.received)) received in the last 24 hours"
        case .rate, .rateMeters: "Sending \(WidgetText.rate(summary.sendRate)), receiving \(WidgetText.rate(summary.receiveRate))"
        }
    }
}

/// Whether the panel's window is on screen: its figures are asked for only while it is.
@MainActor
final class PanelVisibility {
    weak var view: NSView?
    var isShown: Bool { view?.window?.isVisible == true }
}

private struct PanelVisibilityProbe: NSViewRepresentable {
    let visibility: PanelVisibility

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        visibility.view = view
        return view
    }

    func updateNSView(_ view: NSView, context: Context) {
        visibility.view = view
    }
}
