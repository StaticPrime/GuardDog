import AppKit
import GuardDogKit
import SwiftUI

// The faces of GuardDog's widgets: what each one shows, drawn from the filter's summary (`ActivitySummary`). They're
// plain SwiftUI, so GuardDog's app can draw them too (for its debug snapshots of the widget gallery), and they leave the
// tapping to whoever shows them: the widget extension adds links and App Intents buttons; anywhere else they're only
// drawn. This file is part of the widget extension as well as the app and the helper.

/// How big a widget is drawn: macOS's small, medium and large widgets.
enum WidgetFaceSize: String, CaseIterable, Sendable {
    case small, medium, large

    /// The size macOS gives a widget of this size, about, for drawing one outside a widget.
    var points: CGSize {
        switch self {
        case .small: CGSize(width: 170, height: 170)
        case .medium: CGSize(width: 364, height: 170)
        case .large: CGSize(width: 364, height: 382)
        }
    }
}

/// GuardDog's colors in a widget: the app's (`Theme`), picked by the color scheme the widget is drawn in. macOS draws
/// widgets in a process of its own, where colors that follow a window's appearance can't go.
struct WidgetPalette {
    let isDark: Bool

    init(_ scheme: ColorScheme) { isDark = scheme == .dark }

    var surface: Color { pick(0xFFFFFF, 0x242528) }
    var track: Color { pick(0xE0E4E9, 0x3A3B40) }
    var primary: Color { pick(0x1D1F21, 0xE4E6E8) }
    var secondary: Color { pick(0x50565D, 0xB0B5BB) }
    var tertiary: Color { pick(0x6A7077, 0x8F959C) }
    /// GuardDog's orange: data sent.
    var sent: Color { pick(0xE97502, 0xFF9F43) }
    var sentText: Color { pick(0xA34F00, 0xFFB066) }
    /// The shield's blue: data received.
    var received: Color { pick(0x1E6FD9, 0x8AB4F8) }
    var receivedText: Color { pick(0x1A5DB8, 0x8AB4F8) }
    var denied: Color { pick(0xBC201E, 0xF28B82) }
    var success: Color { pick(0x157232, 0x81C995) }
    var onAccent: Color { pick(0xFFFFFF, 0x2B1400) }

    private func pick(_ light: UInt32, _ dark: UInt32) -> Color {
        let hex = isDark ? dark : light
        return Color(.sRGB, red: Double((hex >> 16) & 0xFF) / 255, green: Double((hex >> 8) & 0xFF) / 255, blue: Double(hex & 0xFF) / 255)
    }
}

/// Figures in the widgets' words.
enum WidgetText {
    static func bytes(_ value: UInt64) -> String {
        value == 0 ? "0 KB" : ByteCountFormatter.string(fromByteCount: Int64(clamping: value), countStyle: .file)
    }

    static func rate(_ bytesPerSecond: Double) -> String {
        bytesPerSecond < 1 ? "0 KB/s" : ByteCountFormatter.string(fromByteCount: Int64(bytesPerSecond), countStyle: .file) + "/s"
    }

    static func time(_ date: Date) -> String { date.formatted(date: .omitted, time: .shortened) }

    /// What the filter is doing, as GuardDog Helper's panel says it.
    static func status(_ summary: ActivitySummary, at now: Date) -> String {
        guard summary.isOn(at: now) else { return "Filter Off" }
        return switch summary.mode {
        case .ask: "Asking"
        case .allowSilently: "Allowing Silently"
        case .denySilently: "Denying Silently"
        }
    }

    /// The line under it: until when the filter is off, or the profile that's on.
    static func statusDetail(_ summary: ActivitySummary, at now: Date) -> String {
        if case let .offUntil(end) = summary.filterSwitch, end > now { return "Off until \(time(end))" }
        guard summary.isOn(at: now) else { return "Every connection is allowed." }
        if let profile = summary.profileName { return "Profile: \(profile)" }
        return "No profile is on."
    }
}

/// What a face's buttons do: in the widget extension, App Intents macOS runs; anywhere else, nothing (they're only
/// drawn).
struct WidgetButtons {
    /// A button that turns the filter on (true) or off, around its label.
    var filterSwitch: @MainActor (_ on: Bool, _ label: AnyView) -> AnyView = { _, label in label }
    /// A button that chooses a mode, around its label.
    var mode: @MainActor (_ mode: FilterMode, _ label: AnyView) -> AnyView = { _, label in label }
}

/// App icons for the faces, by the app's path; a program outside an app gets the plain program icon.
@MainActor
enum WidgetIcons {
    private static var cache: [String: NSImage] = [:]

    static func icon(_ path: String?) -> NSImage {
        let key = path ?? ""
        if let cached = cache[key] { return cached }
        let image: NSImage
        if let path, FileManager.default.fileExists(atPath: path) {
            image = NSWorkspace.shared.icon(forFile: path)
        } else if path != nil {
            image = NSWorkspace.shared.icon(for: .applicationBundle)
        } else {
            image = NSWorkspace.shared.icon(for: .unixExecutable)
        }
        if cache.count > 64 { cache.removeAll() }
        cache[key] = image
        return image
    }
}

// MARK: Pieces

/// A widget's title line: a symbol and a few words, with how far back its figures go.
struct WidgetHeader: View {
    let title: String
    let symbol: String
    var detail: String? = "24 h"
    var tint: Color?
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let palette = WidgetPalette(scheme)
        HStack(spacing: 5) {
            Image(systemName: symbol)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(tint ?? palette.secondary)
                .accessibilityHidden(true)
            Text(title).font(.system(size: 12, weight: .semibold)).foregroundStyle(palette.primary).lineLimit(1)
            Spacer(minLength: 4)
            if let detail { Text(detail).font(.system(size: 10.5, weight: .medium)).foregroundStyle(palette.tertiary) }
        }
        .accessibilityElement(children: .combine)
    }
}

/// A figure and what it counts: "312" over "connections denied".
struct WidgetFigure: View {
    let value: String
    let label: String
    let tint: Color
    var size: CGFloat = 30
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(value)
                .font(.system(size: size, weight: .semibold, design: .rounded).monospacedDigit())
                .foregroundStyle(tint)
                .lineLimit(1)
                .minimumScaleFactor(0.5)
            Text(label).font(.system(size: 11)).foregroundStyle(WidgetPalette(scheme).secondary).lineLimit(1).minimumScaleFactor(0.8)
        }
        .accessibilityElement(children: .combine)
    }
}

/// A ring split into two parts: sent (from the top, clockwise) and received.
struct WidgetRing: View {
    /// The part sent, from 0 to 1; nil for an empty ring.
    let sentShare: Double?
    let sent: Color
    let received: Color
    let track: Color
    var lineWidth: CGFloat = 8

    var body: some View {
        ZStack {
            Circle().stroke(track, lineWidth: lineWidth)
            if let share = sentShare {
                Circle().trim(from: share, to: 1)
                    .stroke(received, style: StrokeStyle(lineWidth: lineWidth, lineCap: .butt))
                Circle().trim(from: 0, to: share)
                    .stroke(sent, style: StrokeStyle(lineWidth: lineWidth, lineCap: .butt))
            }
        }
        .rotationEffect(.degrees(-90))
        .padding(lineWidth / 2)
        .accessibilityHidden(true)
    }
}

/// A meter: how full a bar is, from 0 to 1.
struct WidgetMeter: View {
    let fraction: Double
    let tint: Color
    let track: Color
    var height: CGFloat = 6

    var body: some View {
        GeometryReader { proxy in
            ZStack(alignment: .leading) {
                Capsule().fill(track)
                Capsule().fill(tint).frame(width: max(fraction > 0 ? height : 0, proxy.size.width * min(1, max(0, fraction))))
            }
        }
        .frame(height: height)
        .accessibilityHidden(true)
    }
}

/// How full a rate meter is: a scale that grows tenfold at a time, from 1 KB/s to 100 MB/s, so slow and fast traffic
/// both show.
func widgetMeterFraction(_ bytesPerSecond: Double) -> Double {
    guard bytesPerSecond >= 1_000 else { return bytesPerSecond > 0 ? 0.04 : 0 }
    return min(1, log10(bytesPerSecond / 1_000) / 5)
}

/// The last hour as bars, a minute each: sent above the line, received below, each to the scale of the busiest minute
/// either way, as the Monitor's chart draws them.
struct WidgetHourChart: View {
    let buckets: [ChartBucket]
    let sent: Color
    let received: Color
    let axis: Color
    /// For a chart of one way only (the other's counts are zero): its bars rise from the bottom, the whole height.
    var oneWay = false

    var body: some View {
        Canvas { context, size in
            let count = max(1, buckets.count)
            let peak = Double(max(1, buckets.reduce(0) { max($0, $1.counts.sent, $1.counts.received) }))
            let line = oneWay ? size.height - 0.5 : size.height / 2
            let room = oneWay ? line : line - 1
            let slot = size.width / CGFloat(count)
            let width = max(1, slot - (slot > 3 ? 1 : 0))
            for (index, bucket) in buckets.enumerated() {
                let x = CGFloat(index) * slot
                // Data shows as at least a sliver: a minute that had any isn't drawn as none.
                let up = bucket.counts.sent == 0 ? 0 : max(1, CGFloat(Double(bucket.counts.sent) / peak) * room)
                let down = bucket.counts.received == 0 ? 0 : max(1, CGFloat(Double(bucket.counts.received) / peak) * room)
                if up > 0 { context.fill(Path(CGRect(x: x, y: line - up, width: width, height: up)), with: .color(sent)) }
                if down > 0 {
                    context.fill(Path(CGRect(x: x, y: oneWay ? line - down : line, width: width, height: down)), with: .color(received))
                }
            }
            context.fill(Path(CGRect(x: 0, y: line - 0.25, width: size.width, height: 0.5)), with: .color(axis))
        }
        .accessibilityElement()
        .accessibilityLabel("The last hour’s traffic")
        .accessibilityValue(Self.spoken(buckets))
    }

    static func spoken(_ buckets: [ChartBucket]) -> String {
        let sent = buckets.reduce(0) { $0 + $1.counts.sent }, received = buckets.reduce(0) { $0 + $1.counts.received }
        return "\(WidgetText.bytes(sent)) sent, \(WidgetText.bytes(received)) received"
    }
}

/// Denied connections minute by minute across the last hour, as thin red ticks.
struct WidgetDeniedTicks: View {
    let buckets: [ChartBucket]
    let tint: Color
    let track: Color

    var body: some View {
        Canvas { context, size in
            let count = max(1, buckets.count)
            let peak = Double(max(1, buckets.map(\.counts.denied).max() ?? 1))
            let slot = size.width / CGFloat(count)
            for (index, bucket) in buckets.enumerated() {
                let rect = CGRect(x: CGFloat(index) * slot, y: 0, width: max(1, slot - 1), height: size.height)
                context.fill(Path(rect), with: .color(track))
                guard bucket.counts.denied > 0 else { continue }
                let height = max(2, size.height * CGFloat(Double(bucket.counts.denied) / peak))
                context.fill(Path(CGRect(x: rect.minX, y: size.height - height, width: rect.width, height: height)), with: .color(tint))
            }
        }
        .accessibilityElement()
        .accessibilityLabel("Connections denied in the last hour")
        .accessibilityValue("\(buckets.reduce(0) { $0 + $1.counts.denied })")
    }
}

/// A button's look in a face: a filled capsule for the action, or an outlined one.
struct WidgetCapsuleLabel: View {
    let title: String
    var symbol: String?
    var filled = false
    var selected = false
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let palette = WidgetPalette(scheme)
        HStack(spacing: 4) {
            if let symbol { Image(systemName: symbol).font(.system(size: 10, weight: .semibold)).accessibilityHidden(true) }
            Text(title).font(.system(size: 11.5, weight: .semibold)).lineLimit(1).minimumScaleFactor(0.8)
        }
        .foregroundStyle(filled || selected ? palette.onAccent : palette.primary)
        .frame(maxWidth: .infinity, minHeight: 24)
        .padding(.horizontal, 8)
        .background(Capsule().fill(filled || selected ? palette.sent : palette.track.opacity(0.6)))
        .contentShape(Capsule())
    }
}

// MARK: Faces

/// The filter's switch and mode, with buttons that change them.
struct WidgetStatusFace: View {
    let summary: ActivitySummary
    let size: WidgetFaceSize
    var now = Date()
    var buttons = WidgetButtons()
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let palette = WidgetPalette(scheme)
        let isOn = summary.isOn(at: now)
        HStack(alignment: .top, spacing: 14) {
            VStack(alignment: .leading, spacing: 6) {
                WidgetHeader(title: "GuardDog", symbol: isOn ? "shield.lefthalf.filled" : "shield.slash", detail: nil,
                             tint: isOn ? palette.sent : palette.denied)
                Spacer(minLength: 0)
                Text(WidgetText.status(summary, at: now))
                    .font(.system(size: size == .small ? 19 : 22, weight: .semibold))
                    .foregroundStyle(isOn ? palette.primary : palette.denied)
                    .lineLimit(2)
                    .minimumScaleFactor(0.7)
                Text(WidgetText.statusDetail(summary, at: now))
                    .font(.system(size: 11)).foregroundStyle(palette.secondary).lineLimit(2)
                Spacer(minLength: 0)
                switchButton(isOn: isOn)
            }
            if size != .small {
                VStack(alignment: .leading, spacing: 5) {
                    Text("Mode").font(.system(size: 11, weight: .semibold)).foregroundStyle(palette.secondary)
                    if summary.switchingLocked {
                        Label("An administrator’s say-so is needed to change it. Open GuardDog.", systemImage: "lock.fill")
                            .font(.system(size: 11)).foregroundStyle(palette.secondary)
                    } else if summary.profileSetsMode, let profile = summary.profileName {
                        Text("Set by the profile “\(profile)”.").font(.system(size: 11)).foregroundStyle(palette.secondary)
                    }
                    ForEach(FilterMode.allCases, id: \.self) { mode in
                        modeButton(mode, enabled: isOn && !summary.profileSetsMode && !summary.switchingLocked)
                    }
                }
                .frame(maxWidth: .infinity)
            }
        }
    }

    @ViewBuilder private func switchButton(isOn: Bool) -> some View {
        let label = WidgetCapsuleLabel(title: isOn ? "Turn Off" : "Turn On", symbol: isOn ? "pause.fill" : "play.fill", filled: !isOn)
        if summary.switchingLocked {
            label.opacity(0.5).accessibilityLabel(isOn ? "Turn the filter off: needs an administrator" : "Turn the filter on: needs an administrator")
        } else {
            buttons.filterSwitch(!isOn, AnyView(label)).accessibilityLabel(isOn ? "Turn the filter off" : "Turn the filter on")
        }
    }

    @ViewBuilder private func modeButton(_ mode: FilterMode, enabled: Bool) -> some View {
        let label = WidgetCapsuleLabel(title: mode.title, selected: summary.mode == mode)
        if enabled, summary.mode != mode {
            buttons.mode(mode, AnyView(label)).accessibilityLabel("Mode: \(mode.title)")
        } else {
            label.opacity(enabled || summary.mode == mode ? 1 : 0.5)
                .accessibilityLabel("Mode: \(mode.title)")
                .accessibilityAddTraits(summary.mode == mode ? .isSelected : [])
        }
    }
}

/// Data sent and received in the last day, how fast it goes now, and the last hour.
struct WidgetTrafficFace: View {
    let summary: ActivitySummary
    let size: WidgetFaceSize
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let palette = WidgetPalette(scheme)
        switch size {
        case .small:
            VStack(alignment: .leading, spacing: 4) {
                WidgetHeader(title: "Traffic", symbol: "arrow.up.arrow.down")
                Spacer(minLength: 0)
                figures(palette, size: 20)
                Spacer(minLength: 0)
                chart(palette).frame(height: 34)
            }
        case .medium:
            HStack(spacing: 14) {
                VStack(alignment: .leading, spacing: 4) {
                    WidgetHeader(title: "Traffic", symbol: "arrow.up.arrow.down")
                    Spacer(minLength: 0)
                    figures(palette, size: 21)
                    Spacer(minLength: 0)
                    rates(palette)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                VStack(alignment: .leading, spacing: 4) {
                    Text("Last hour").font(.system(size: 10.5, weight: .medium)).foregroundStyle(palette.tertiary)
                    chart(palette)
                }
                .frame(maxWidth: .infinity)
            }
        case .large:
            VStack(alignment: .leading, spacing: 10) {
                WidgetHeader(title: "Traffic", symbol: "arrow.up.arrow.down")
                HStack(alignment: .center, spacing: 14) {
                    WidgetRing(sentShare: summary.sentShare, sent: palette.sent, received: palette.received, track: palette.track, lineWidth: 10)
                        .frame(width: 74, height: 74)
                    figures(palette, size: 24)
                    Spacer(minLength: 0)
                }
                rates(palette)
                VStack(alignment: .leading, spacing: 3) {
                    chart(palette)
                    HStack {
                        Text("An hour ago")
                        Spacer()
                        Text("Now")
                    }
                    .font(.system(size: 10)).foregroundStyle(palette.tertiary)
                }
                Text("\(summary.connections.formatted()) connections in the last 24 hours")
                    .font(.system(size: 11)).foregroundStyle(palette.secondary)
            }
        }
    }

    private func figures(_ palette: WidgetPalette, size: CGFloat) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text("↑ " + WidgetText.bytes(summary.sent))
                .font(.system(size: size, weight: .semibold, design: .rounded).monospacedDigit()).foregroundStyle(palette.sentText)
                .lineLimit(1).minimumScaleFactor(0.6)
                .accessibilityLabel("Sent \(WidgetText.bytes(summary.sent))")
            Text("↓ " + WidgetText.bytes(summary.received))
                .font(.system(size: size, weight: .semibold, design: .rounded).monospacedDigit()).foregroundStyle(palette.receivedText)
                .lineLimit(1).minimumScaleFactor(0.6)
                .accessibilityLabel("Received \(WidgetText.bytes(summary.received))")
        }
    }

    private func rates(_ palette: WidgetPalette) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Now").font(.system(size: 10.5, weight: .medium)).foregroundStyle(palette.tertiary)
            rateRow("↑", summary.sendRate, palette.sent, palette)
            rateRow("↓", summary.receiveRate, palette.received, palette)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Now sending \(WidgetText.rate(summary.sendRate)), receiving \(WidgetText.rate(summary.receiveRate))")
    }

    private func rateRow(_ arrow: String, _ rate: Double, _ tint: Color, _ palette: WidgetPalette) -> some View {
        HStack(spacing: 6) {
            Text("\(arrow) \(WidgetText.rate(rate))").font(.system(size: 11).monospacedDigit()).foregroundStyle(palette.secondary)
                .frame(width: 84, alignment: .leading)
            WidgetMeter(fraction: widgetMeterFraction(rate), tint: tint, track: palette.track, height: 5)
        }
    }

    private func chart(_ palette: WidgetPalette) -> some View {
        WidgetHourChart(buckets: summary.lastHour, sent: palette.sent, received: palette.received, axis: palette.track)
    }
}

/// Connections denied in the last day, and of them, those a blocklist denied.
struct WidgetDeniedFace: View {
    let summary: ActivitySummary
    let size: WidgetFaceSize
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let palette = WidgetPalette(scheme)
        VStack(alignment: .leading, spacing: 6) {
            WidgetHeader(title: size == .small ? "Denied" : "Denied & Blocked", symbol: "hand.raised.fill", tint: palette.denied)
            Spacer(minLength: 0)
            if size == .small {
                WidgetFigure(value: summary.denied.formatted(), label: "connections denied", tint: palette.denied, size: 32)
                Spacer(minLength: 0)
                blocklistLine(palette)
            } else {
                HStack(alignment: .bottom, spacing: 16) {
                    WidgetFigure(value: summary.denied.formatted(), label: "connections denied", tint: palette.denied, size: 32)
                    WidgetFigure(value: summary.blockedByBlocklists.formatted(), label: "by blocklists", tint: palette.primary, size: 32)
                    Spacer(minLength: 0)
                }
                Spacer(minLength: 0)
                VStack(alignment: .leading, spacing: 3) {
                    WidgetDeniedTicks(buckets: summary.lastHour, tint: palette.denied, track: palette.track.opacity(0.5)).frame(height: 18)
                    Text("Denied in the last hour").font(.system(size: 10)).foregroundStyle(palette.tertiary)
                }
            }
        }
    }

    private func blocklistLine(_ palette: WidgetPalette) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            WidgetMeter(fraction: summary.denied == 0 ? 0 : Double(summary.blockedByBlocklists) / Double(summary.denied),
                        tint: palette.denied.opacity(0.7), track: palette.track, height: 5)
            Text("\(summary.blockedByBlocklists.formatted()) by blocklists").font(.system(size: 11)).foregroundStyle(palette.secondary)
                .lineLimit(1).minimumScaleFactor(0.8)
        }
        .accessibilityElement(children: .combine)
    }
}

/// Lookups GuardDog's DNS answered in the last day, or that it's off.
struct WidgetDNSFace: View {
    let summary: ActivitySummary
    let size: WidgetFaceSize
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let palette = WidgetPalette(scheme)
        VStack(alignment: .leading, spacing: 6) {
            WidgetHeader(title: "DNS", symbol: "server.rack", detail: summary.dnsLookups == nil ? nil : "24 h")
            Spacer(minLength: 0)
            if let lookups = summary.dnsLookups {
                let blocked = summary.dnsBlocked ?? 0
                if size == .small {
                    WidgetFigure(value: lookups.formatted(), label: "lookups", tint: palette.receivedText, size: 30)
                    Spacer(minLength: 0)
                    Text("\(blocked.formatted()) blocked").font(.system(size: 11)).foregroundStyle(palette.secondary)
                } else {
                    HStack(alignment: .bottom, spacing: 16) {
                        WidgetFigure(value: lookups.formatted(), label: "lookups answered", tint: palette.receivedText, size: 32)
                        WidgetFigure(value: blocked.formatted(), label: "blocked", tint: palette.denied, size: 32)
                        Spacer(minLength: 0)
                    }
                    Spacer(minLength: 0)
                    WidgetMeter(fraction: lookups == 0 ? 0 : Double(blocked) / Double(lookups), tint: palette.denied.opacity(0.7),
                                track: palette.track, height: 5)
                    Text(lookups == 0 ? "No lookups yet" : "\((Double(blocked) / Double(lookups)).formatted(.percent.precision(.fractionLength(0)))) of lookups blocked")
                        .font(.system(size: 10.5)).foregroundStyle(palette.tertiary)
                }
            } else {
                Text("GuardDog’s DNS is off").font(.system(size: size == .small ? 15 : 17, weight: .semibold)).foregroundStyle(palette.primary)
                Text("Lookups go to the network’s DNS servers.").font(.system(size: 11)).foregroundStyle(palette.secondary)
                    .lineLimit(3)
                Spacer(minLength: 0)
            }
        }
    }
}

/// The last connections the filter denied: the app, the server, the time.
struct WidgetRecentDeniedFace: View {
    let summary: ActivitySummary
    let size: WidgetFaceSize
    /// Wraps a row in a link to it in the Monitor; nil for none.
    var link: ((ActivitySummary.Denial) -> URL)?
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let palette = WidgetPalette(scheme)
        let rows = Array(summary.recentDenials.prefix(size == .large ? ActivitySummary.recentLimit : size == .medium ? 3 : 1))
        VStack(alignment: .leading, spacing: size == .large ? 8 : 6) {
            WidgetHeader(title: "Recently Denied", symbol: "hand.raised.fill", detail: nil, tint: palette.denied)
            if rows.isEmpty {
                Spacer(minLength: 0)
                Text("Nothing was denied in the last 24 hours.").font(.system(size: 12)).foregroundStyle(palette.secondary)
                Spacer(minLength: 0)
            } else if size == .small, let denial = rows.first {
                Spacer(minLength: 0)
                Image(nsImage: WidgetIcons.icon(denial.appPath)).resizable().frame(width: 30, height: 30).accessibilityHidden(true)
                Text(denial.app).font(.system(size: 13, weight: .semibold)).foregroundStyle(palette.primary).lineLimit(1)
                Text(denial.remote).font(.system(size: 11)).foregroundStyle(palette.secondary).lineLimit(1).truncationMode(.middle)
                Text(WidgetText.time(denial.at)).font(.system(size: 10.5)).foregroundStyle(palette.tertiary)
            } else {
                ForEach(rows) { denial in row(denial, palette) }
                Spacer(minLength: 0)
            }
        }
    }

    @ViewBuilder private func row(_ denial: ActivitySummary.Denial, _ palette: WidgetPalette) -> some View {
        let content = HStack(spacing: 8) {
            Image(nsImage: WidgetIcons.icon(denial.appPath)).resizable().frame(width: 20, height: 20).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 0) {
                Text(denial.app).font(.system(size: 12, weight: .semibold)).foregroundStyle(palette.primary).lineLimit(1)
                Text(denial.remote).font(.system(size: 11)).foregroundStyle(palette.secondary).lineLimit(1).truncationMode(.middle)
            }
            Spacer(minLength: 4)
            if denial.byBlocklist {
                Text("Blocklist").font(.system(size: 9.5, weight: .semibold)).foregroundStyle(palette.denied)
                    .padding(.horizontal, 5).padding(.vertical, 1)
                    .background(Capsule().fill(palette.denied.opacity(0.12)))
            }
            Text(WidgetText.time(denial.at)).font(.system(size: 10.5).monospacedDigit()).foregroundStyle(palette.tertiary)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(denial.app) \(denial.isIncoming ? "from" : "to") \(denial.remote), denied at \(WidgetText.time(denial.at))"
            + (denial.byBlocklist ? " by a blocklist" : ""))
        if let link { Link(destination: link(denial)) { content } } else { content }
    }
}

/// What a widget shows when GuardDog's network filter can't be reached.
struct WidgetUnreachableFace: View {
    let size: WidgetFaceSize
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let palette = WidgetPalette(scheme)
        VStack(alignment: size == .small ? .leading : .center, spacing: 6) {
            Image(systemName: "shield.slash").font(.system(size: 22)).foregroundStyle(palette.tertiary).accessibilityHidden(true)
            Text("GuardDog’s network filter isn’t running")
                .font(.system(size: 13, weight: .semibold)).foregroundStyle(palette.primary)
                .multilineTextAlignment(size == .small ? .leading : .center)
                .fixedSize(horizontal: false, vertical: true)
            Text("Open GuardDog to set it up or turn it on.")
                .font(.system(size: 11)).foregroundStyle(palette.secondary)
                .multilineTextAlignment(size == .small ? .leading : .center)
            WidgetCapsuleLabel(title: "Open GuardDog", filled: true).frame(maxWidth: 150)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: size == .small ? .leading : .center)
    }
}
