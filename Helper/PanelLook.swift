import AppKit
import GuardDogKit
import SwiftUI

/// The menu bar panel's look, as TidyPaws' and HealthyPaws' panels have it: the Monitor's backdrop (the background colour
/// chosen in Settings, or its deep blue with Rotating colors), the same in light and dark as the window's pages are, with
/// translucent cards on it, white words, and GuardDog's orange.
///
/// Contrast, worked out on the deep blue's lightest part (its top left) with a card (white at 0.08) over it: white words
/// read at 7.1:1, the softer white at 6.0:1, the orange for words at 5.7:1 and amber at 5.1:1. On a tile that's
/// selected or under the pointer (white at 0.14) they read at 6.1, 5.2, 4.8 and 4.4:1, so no words on a tile are amber:
/// there it's for symbols only. On the backdrop itself, where the filter's state is written large, its green reads at
/// 6.0:1, its blue at 5.5:1, coral at 4.8:1 and amber at 6.3:1, and still at 5.7, 5.2, 4.5 and 5.9:1 where the glow
/// behind the pug begins. In a chart's well (black at 0.3) the chart's own grey times read at 4.8:1. The charts' orange
/// and blue read at 4.0 and 4.2:1 on a card, 3.4 and 3.6:1 on a raised one.
enum PanelLook {
    static let width: CGFloat = 392
    /// The corners of the panel and its details.
    static let radius: CGFloat = 16

    /// Worked out each time, so a colour newly chosen in Settings shows.
    static var top: Color { Backdrop.monitor.colors.top }
    static var bottom: Color { Backdrop.monitor.colors.bottom }

    static let text = Theme.onBackdrop
    static let secondary = Theme.onBackdropSecondary
    /// GuardDog's orange, for words.
    static let accent = Theme.onBackdropAccent
    static let caution = Theme.onBackdropCaution
    /// Symbols only, never words.
    static let alarm = Theme.onBackdropAlarm
    static let good = Theme.onBackdropGood

    // The filter's state, written large on the backdrop.
    /// Asking: all is well.
    static let asking = Theme.hex(0x9BE89A)
    /// Allowing or denying without asking.
    static let silent = Theme.hex(0xA8D1FF)
    /// Off: every connection is allowed.
    static let off = Theme.hex(0xFFA99E)
    /// The filter can't be reached.
    static let unreachable = Theme.hex(0xFFD48A)

    static let card = Color.white.opacity(0.08)
    static let cardRaised = Color.white.opacity(0.14)
    static let line = Color.white.opacity(0.1)
    /// Behind a chart, so its own times read.
    static let well = Color.black.opacity(0.3)
    /// A selected tile's ring: GuardDog's orange, 4.9:1 on the backdrop.
    static let ring = Theme.hex(0xFFB066)

    // Charts' colours: pictures only, each 3:1 or better on a card, raised or not.
    static let sent = Theme.hex(0xFFB066)
    static let received = Theme.hex(0x9CC9FF)
    static let track = Color.white.opacity(0.13)

    /// Big figures and titles, rounded as the window's are.
    static func figure(_ size: CGFloat, _ weight: Font.Weight = .bold) -> Font {
        .system(size: size, weight: weight, design: .rounded)
    }
}

/// The panel's backdrop: the gradient, and a soft light where the pug sits.
struct PanelBackdrop: View {
    /// Where the light is, or nil for none.
    var glow: UnitPoint? = UnitPoint(x: 0.86, y: 0.06)

    var body: some View {
        ZStack {
            LinearGradient(colors: [PanelLook.top, PanelLook.bottom], startPoint: .topLeading, endPoint: .bottomTrailing)
            if let glow {
                RadialGradient(colors: [Theme.glow.opacity(0.2), .clear], center: glow, startRadius: 0, endRadius: 120)
            }
        }
        .ignoresSafeArea()
    }
}

extension View {
    /// A translucent card on the panel's backdrop; `raised` for a tile under the pointer or selected, `ring` to outline
    /// the selected one.
    func panelCard(radius: CGFloat = 16, raised: Bool = false, ring: Color? = nil) -> some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        return background {
            shape.fill(raised ? PanelLook.cardRaised : PanelLook.card)
            if let ring {
                shape.strokeBorder(ring, lineWidth: 2)
            } else {
                shape.strokeBorder(LinearGradient(colors: [.white.opacity(0.2), .white.opacity(0.05)],
                                                  startPoint: .top, endPoint: .bottom), lineWidth: 1)
            }
        }
    }

    /// The panel or its details, always dark, in a window with rounded corners of its own.
    func panelWindowLook(glow: UnitPoint? = UnitPoint(x: 0.86, y: 0.06)) -> some View {
        let shape = RoundedRectangle(cornerRadius: PanelLook.radius, style: .continuous)
        return background(PanelBackdrop(glow: glow))
            .clipShape(shape)
            .overlay(shape.strokeBorder(.white.opacity(0.14)))
            .environment(\.colorScheme, .dark)
            .tint(Theme.glow)
    }
}

/// A plain button on the backdrop: white words, frosted behind (white words read at 5.1:1 or better on it, on a card
/// or not).
struct PanelPillStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        PanelPill(configuration: configuration)
    }
}

private struct PanelPill: View {
    let configuration: ButtonStyleConfiguration
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        configuration.label
            .font(.system(size: 12.5, weight: .semibold))
            .foregroundStyle(PanelLook.text)
            .lineLimit(1)
            .fixedSize()
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .background(Capsule().fill(.white.opacity(configuration.isPressed ? 0.24 : 0.14)))
            .overlay(Capsule().strokeBorder(.white.opacity(0.22)))
            .contentShape(Capsule())
            .opacity(isEnabled ? 1 : 0.5)
    }
}

/// A switch drawn for the panel, so it reads the same whether or not GuardDog is the active app (the panel never makes
/// it so): GuardDog's orange when on, 3.5:1 on a card, and a dim track when off, the white knob 7.1:1 on the card
/// either way. It's still a switch to VoiceOver, and Space turns it on or off when it has the keyboard's focus.
struct PanelSwitchStyle: ToggleStyle {
    func makeBody(configuration: Configuration) -> some View {
        PanelSwitch(configuration: configuration)
    }
}

private struct PanelSwitch: View {
    let configuration: ToggleStyleConfiguration
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Button { configuration.isOn.toggle() } label: {
            ZStack(alignment: configuration.isOn ? .trailing : .leading) {
                Capsule()
                    .fill(configuration.isOn ? Theme.glow : .white.opacity(0.2))
                    .overlay(Capsule().strokeBorder(.white.opacity(configuration.isOn ? 0 : 0.18)))
                Circle()
                    .fill(.white)
                    .shadow(color: .black.opacity(0.3), radius: 1.5, y: 1)
                    .padding(2)
            }
            .frame(width: 40, height: 24)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.15), value: configuration.isOn)
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .opacity(isEnabled ? 1 : 0.5)
        .accessibilityRepresentation {
            Toggle(isOn: configuration.$isOn) { configuration.label }
        }
    }
}

/// A square button with a symbol, along the panel's foot and at the top of the details.
struct PanelSquareStyle: ButtonStyle {
    var size: CGFloat = 32

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: size * 0.44, weight: .medium))
            .foregroundStyle(PanelLook.text)
            .frame(width: size, height: size)
            .background(RoundedRectangle(cornerRadius: size * 0.28, style: .continuous)
                .fill(.white.opacity(configuration.isPressed ? 0.24 : 0.12)))
            .overlay(RoundedRectangle(cornerRadius: size * 0.28, style: .continuous).strokeBorder(.white.opacity(0.16)))
            .contentShape(Rectangle())
    }
}

/// A menu behind a square button with a symbol: the "…" at the panel's foot.
struct PanelSquareMenu<Items: View>: View {
    let symbol: String
    let label: String
    @ViewBuilder var items: Items

    var body: some View {
        Menu { items } label: {
            Image(systemName: symbol)
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(PanelLook.text)
        }
        .menuStyle(.borderlessButton)
        // White, as the other buttons' symbols are, not the panel's orange.
        .tint(PanelLook.text)
        .menuIndicator(.hidden)
        .fixedSize()
        .frame(width: 32, height: 32)
        .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(.white.opacity(0.12)))
        .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).strokeBorder(.white.opacity(0.16)))
        .contentShape(Rectangle())
        .help(label)
        .accessibilityLabel(label)
    }
}

/// Words on the panel, in the softer white.
struct PanelNote: View {
    let text: String
    var color = PanelLook.secondary

    init(_ text: String, color: Color = PanelLook.secondary) {
        self.text = text
        self.color = color
    }

    var body: some View {
        Text(text)
            .font(.system(size: 12.5))
            .foregroundStyle(color)
            .fixedSize(horizontal: false, vertical: true)
    }
}

/// A titled list on a card, in the details: the apps using the most, what was blocked, the rules that last a while.
struct DetailList<Rows: View>: View {
    let title: String?
    var trailing: String?
    @ViewBuilder var rows: Rows

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let title {
                HStack {
                    Text(title).font(.system(size: 15, weight: .semibold)).foregroundStyle(PanelLook.text)
                        .accessibilityAddTraits(.isHeader)
                    Spacer()
                    if let trailing { Text(trailing).font(.system(size: 12)).foregroundStyle(PanelLook.secondary) }
                }
            }
            VStack(alignment: .leading, spacing: 2) { rows }
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .frame(maxWidth: .infinity, alignment: .leading)
                .panelCard(radius: 14)
        }
    }
}

/// One of a list's choices: its name and a line about it, ticked when it's the one chosen. The filter's modes and the
/// profiles.
struct ChoiceRow: View {
    let title: String
    var detail: String?
    let chosen: Bool
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(alignment: .center, spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(.system(size: 13.5, weight: .semibold))
                        .foregroundStyle(PanelLook.text)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    if let detail {
                        Text(detail)
                            .font(.system(size: 12))
                            .foregroundStyle(PanelLook.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                Spacer(minLength: 8)
                Image(systemName: "checkmark")
                    .font(.system(size: 13, weight: .bold))
                    .foregroundStyle(PanelLook.ring)
                    .opacity(chosen ? 1 : 0)
                    .accessibilityHidden(true)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(.white.opacity(chosen ? 0.1 : hovering ? 0.06 : 0)))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel([title, detail].compactMap { $0 }.joined(separator: ", "))
        .accessibilityAddTraits(chosen ? [.isButton, .isSelected] : .isButton)
    }
}

/// A figure's colour mark and name over the figure: a chart's key.
struct KeyFigure: View {
    let color: Color
    let name: String
    let value: String

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            Circle().fill(color).frame(width: 9, height: 9)
                .overlay(Circle().strokeBorder(.white.opacity(0.3), lineWidth: 0.5))
                .padding(.top, 4)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 1) {
                Text(name).font(.system(size: 12.5)).foregroundStyle(PanelLook.secondary)
                Text(value).font(.system(size: 14, weight: .semibold).monospacedDigit()).foregroundStyle(PanelLook.text)
                    .lineLimit(1)
            }
        }
        .accessibilityElement(children: .combine)
    }
}

/// The last two minutes of traffic, small, for the Traffic tile: data sent above the line in orange, received below it
/// in blue, five seconds a bar, each bar placed by its time, so a gap in the filter's history stays a gap.
struct TrafficMiniChart: View {
    let buckets: [ChartBucket]
    /// The time the buckets were asked for; the chart shows its last two minutes.
    let interval: DateInterval
    var seconds: TimeInterval = 120

    var body: some View {
        Canvas { context, size in
            let middle = size.height / 2
            context.fill(Path(CGRect(x: 0, y: middle - 0.5, width: size.width, height: 1)), with: .color(PanelLook.track))
            let start = interval.end.addingTimeInterval(-seconds)
            let shown = buckets.filter { $0.start >= start && $0.start < interval.end }
            let peak = Double(max(1, shown.reduce(0) { max($0, $1.counts.sent, $1.counts.received) }))
            let slot = size.width * HelperTraffic.chartStep / seconds
            for bucket in shown {
                let x = size.width * bucket.start.timeIntervalSince(start) / seconds + slot * 0.15
                let width = max(1, slot * 0.7)
                let up = (middle - 1) * CGFloat(Double(bucket.counts.sent) / peak)
                let down = (middle - 1) * CGFloat(Double(bucket.counts.received) / peak)
                if up > 0.3 {
                    context.fill(Path(roundedRect: CGRect(x: x, y: middle - 0.5 - max(up, 1), width: width, height: max(up, 1)),
                                      cornerRadius: min(1.5, width / 2)), with: .color(PanelLook.sent))
                }
                if down > 0.3 {
                    context.fill(Path(roundedRect: CGRect(x: x, y: middle + 0.5, width: width, height: max(down, 1)),
                                      cornerRadius: min(1.5, width / 2)), with: .color(PanelLook.received))
                }
            }
        }
        .accessibilityHidden(true)
    }
}

/// Keeps the scroll bar of the scroll view it's in floating over the content, as it does with a trackpad, whatever
/// System Settings ▸ Appearance says about showing scroll bars. With a mouse connected, or scroll bars shown always,
/// macOS puts the bar beside the content instead, taking its width from the content whenever the content is too tall
/// to show whole: the panel's tiles would narrow and their right margin widen each time what the panel shows grew past
/// its height, and widen back as it shrank.
struct OverlayScrollBar: NSViewRepresentable {
    func makeNSView(context: Context) -> OverlayScrollBarView { OverlayScrollBarView() }
    func updateNSView(_ view: OverlayScrollBarView, context: Context) { view.keepOverlay() }
}

/// Puts its scroll view's bar over the content, and back over it whenever macOS or SwiftUI puts it beside the content
/// again (a mouse plugged in, the setting changed). It draws nothing and takes no clicks.
final class OverlayScrollBarView: NSView {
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
