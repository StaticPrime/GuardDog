import AppKit
import GuardDogKit

/// The menu bar icon: GuardDog's shield (the symbol says what the filter is doing), and beside it, as Settings ▸ Menu Bar
/// chooses, the last five minutes as a small chart (sent above the line, received below), two small bars for how fast
/// data is going out and coming in now, or those rates in figures. In the menu bar's own black or white, which macOS
/// draws for the menu bar it's on, or in GuardDog's colors: sent in orange, received in blue.
enum MenuBarIcon {
    static let height: CGFloat = 18
    private static let glyphWidth: CGFloat = 18
    private static let gap: CGFloat = 3
    static let chartWidth: CGFloat = 34
    private static let barWidth: CGFloat = 4
    private static let barGap: CGFloat = 2
    private static let font = NSFont.monospacedDigitSystemFont(ofSize: 9, weight: .medium)
    /// Wide enough for the longest rate, so the icon doesn't change width as the figures do.
    private static let textWidth: CGFloat = {
        ceil(("↑ 888.8 MB/s" as NSString).size(withAttributes: [.font: font]).width)
    }()

    /// The icon. `flashing`: drawn red for a moment after a connection is denied (a template image is tinted red by
    /// its button instead, `contentTintColor`).
    static func image(symbol: String, description: String, style: HelperPreferences.IconStyle, inColor: Bool, flashing: Bool,
                      sent: Double, received: Double, history: RateHistory) -> NSImage {
        guard style.showsTraffic else {
            let image = NSImage(systemSymbolName: symbol, accessibilityDescription: description) ?? NSImage()
            image.isTemplate = true
            return image
        }
        let graphicWidth: CGFloat = switch style {
        case .glyphAndChart: chartWidth
        case .glyphAndBars: barWidth * 2 + barGap
        default: textWidth
        }
        let glyph = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?
            .withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: 13, weight: .regular))
        let colors = Colors(inColor: inColor, flashing: flashing)
        let image = NSImage(size: NSSize(width: glyphWidth + gap + graphicWidth, height: height), flipped: false) { _ in
            if let glyph { drawGlyph(glyph, color: colors.shield) }
            let graphic = NSRect(x: glyphWidth + gap, y: 0, width: graphicWidth, height: height)
            switch style {
            case .glyphAndChart: drawChart(history, in: graphic, colors: colors)
            case .glyphAndBars: drawMeter(sent: sent, received: received, in: graphic, colors: colors)
            default: drawRates(sent: sent, received: received, in: graphic, colors: colors)
            }
            return true
        }
        image.isTemplate = !inColor
        image.accessibilityDescription = "\(description). Sending \(HelperTraffic.rateText(sent)), receiving \(HelperTraffic.rateText(received))."
        return image
    }

    /// The colors a drawing uses. A template image's colors don't matter, only how opaque they are: macOS draws it in
    /// the menu bar's own color.
    private struct Colors {
        let shield: NSColor
        let sent: NSColor
        let received: NSColor
        let sentText: NSColor
        let receivedText: NSColor
        /// The chart's line and the meter's empty part.
        let faint: NSColor

        init(inColor: Bool, flashing: Bool) {
            if inColor {
                // Resolved as the icon is drawn, for the menu bar it's on.
                shield = flashing ? .systemRed : .labelColor
                sent = Theme.sentNS
                received = Theme.receivedNS
                sentText = Theme.accentTextNS
                receivedText = Theme.shieldTextNS
                // Made for the menu bar's appearance as it's drawn (a system color made fainter is fixed when it's made).
                faint = NSColor(name: nil) { appearance in
                    appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? NSColor(white: 1, alpha: 0.3) : NSColor(white: 0, alpha: 0.25)
                }
            } else {
                shield = .black
                sent = .black
                received = .black
                sentText = .black
                receivedText = .black
                faint = NSColor.black.withAlphaComponent(0.3)
            }
        }
    }

    private static func drawGlyph(_ glyph: NSImage, color: NSColor) {
        let size = glyph.size
        let rect = NSRect(x: (glyphWidth - size.width) / 2, y: (height - size.height) / 2, width: size.width, height: size.height)
        glyph.draw(in: rect)
        // The symbol is a mask: color it where it was drawn.
        color.setFill()
        rect.fill(using: .sourceAtop)
    }

    /// The last five minutes, newest on the right: how fast data went out above the line, came in below it, on a
    /// square-root scale so a trickle beside a download still shows.
    private static func drawChart(_ history: RateHistory, in rect: NSRect, colors: Colors) {
        let rates = history.rates
        let peak = history.peak
        let bar = rect.width / CGFloat(RateHistory.count)
        let middle = rect.midY
        let reach = rect.height / 2 - 1
        colors.faint.setFill()
        NSRect(x: rect.minX, y: middle - 0.25, width: rect.width, height: 0.5).fill()
        let sent = NSBezierPath(), received = NSBezierPath()
        for (index, rate) in rates.enumerated() {
            let x = rect.minX + CGFloat(RateHistory.count - rates.count + index) * bar
            let up = CGFloat(min(1, (rate.sent / peak).squareRoot())) * reach
            let down = CGFloat(min(1, (rate.received / peak).squareRoot())) * reach
            if up >= 0.25 { sent.appendRect(NSRect(x: x, y: middle, width: bar, height: up)) }
            if down >= 0.25 { received.appendRect(NSRect(x: x, y: middle - down, width: bar, height: down)) }
        }
        colors.sent.setFill()
        sent.fill()
        colors.received.setFill()
        received.fill()
    }

    /// Two bars, sent then received, filled a sixth for each tenfold of the rate now (see `RateMeter`).
    private static func drawMeter(sent: Double, received: Double, in rect: NSRect, colors: Colors) {
        let track = rect.insetBy(dx: 0, dy: 1)
        for (index, (rate, color)) in [(sent, colors.sent), (received, colors.received)].enumerated() {
            let x = rect.minX + CGFloat(index) * (barWidth + barGap)
            let whole = NSRect(x: x, y: track.minY, width: barWidth, height: track.height)
            colors.faint.setFill()
            NSBezierPath(roundedRect: whole, xRadius: 1, yRadius: 1).fill()
            let filled = CGFloat(RateMeter.fraction(rate)) * track.height
            guard filled > 0 else { continue }
            color.setFill()
            NSBezierPath(roundedRect: NSRect(x: x, y: track.minY, width: barWidth, height: max(1.5, filled)), xRadius: 1, yRadius: 1).fill()
        }
    }

    /// How fast data is going out (↑) and coming in (↓), in figures.
    private static func drawRates(sent: Double, received: Double, in rect: NSRect, colors: Colors) {
        ("↑ " + HelperTraffic.rateText(sent) as NSString).draw(at: NSPoint(x: rect.minX, y: 8.5),
                                                               withAttributes: [.font: font, .foregroundColor: colors.sentText])
        ("↓ " + HelperTraffic.rateText(received) as NSString).draw(at: NSPoint(x: rect.minX, y: -0.5),
                                                                   withAttributes: [.font: font, .foregroundColor: colors.receivedText])
    }
}
