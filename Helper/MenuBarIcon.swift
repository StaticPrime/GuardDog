import AppKit
import GuardDogKit

/// The menu bar icon: GuardDog's shield with a paw print (its look says what the filter is doing), and beside it, as
/// Settings ▸ Menu Bar chooses, the last five minutes as a small chart (sent above the line, received below), two small
/// bars for how fast data is going out and coming in now, or those rates in figures. In the menu bar's own black or
/// white, which macOS draws for the menu bar it's on, or in GuardDog's colors: sent in orange, received in blue.
enum MenuBarIcon {
    /// The shield's look, which says what the filter is doing. The paw print is in every one, and each tells itself
    /// apart in the menu bar's black or white alone.
    enum Glyph: CaseIterable {
        /// Filled, the paw print cut out of it: GuardDog asks about new connections.
        case asking
        /// Outlined, the paw print inside it: GuardDog decides by itself, or, dimmed by its button, the filter can't be
        /// reached.
        case silent
        /// Outlined and slashed, the paw print in front of the slash: the filter is off.
        case off
        /// Filled, the paw print cut out of it, with a dot in its corner: a connection is waiting for an answer.
        case waiting
    }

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
    static func image(glyph: Glyph, description: String, style: HelperPreferences.IconStyle, inColor: Bool, flashing: Bool,
                      sent: Double, received: Double, history: RateHistory) -> NSImage {
        guard style.showsTraffic else {
            let image = NSImage(size: NSSize(width: glyphWidth, height: height), flipped: false) { _ in
                drawGlyph(glyph, color: .black)
                return true
            }
            image.isTemplate = true
            image.accessibilityDescription = description
            return image
        }
        let graphicWidth: CGFloat = switch style {
        case .glyphAndChart: chartWidth
        case .glyphAndBars: barWidth * 2 + barGap
        default: textWidth
        }
        let colors = Colors(inColor: inColor, flashing: flashing)
        let image = NSImage(size: NSSize(width: glyphWidth + gap + graphicWidth, height: height), flipped: false) { _ in
            drawGlyph(glyph, color: colors.shield)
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

    /// Where the glyph's parts go, in points, in the square at the image's left. Where a point is a pixel, every edge
    /// that can be is on a whole pixel, the paw print is drawn in small blocks and the slash runs from pixel to pixel,
    /// so nothing blurs; on sharper screens the paw print is drawn in curves, its outer toes turned outward.
    private struct Layout {
        /// The shield's sides, its top and the point at its bottom.
        let left, right, top, tip: CGFloat
        /// How wide the shield's edge is.
        let stroke: CGFloat
        let slashWidth: CGFloat
        /// The clear space around the slash and the dot.
        let gap: CGFloat
        let pad: NSRect
        /// Left to right, each with how far it's turned, in degrees.
        let toes: [(rect: NSRect, angle: CGFloat)]
        /// Whether the paw print is drawn in curves, or in blocks of whole pixels.
        let rounded: Bool
        /// The dot of a connection waiting for an answer.
        let dot: NSRect

        var middle: CGFloat { (left + right) / 2 }

        init(pixelsPerPoint scale: CGFloat) {
            if scale < 1.5 {
                // An odd width, centered on a pixel: toes two pixels wide with a pixel between them.
                (left, right, top, tip, stroke, gap) = (2, 17, 17, 0.5, 1, 1)
                // As wide as a pixel's diagonal, so the slash fills one pixel in each row.
                slashWidth = 1.4
                pad = NSRect(x: 7, y: 4, width: 5, height: 4)
                toes = [(NSRect(x: 4, y: 9, width: 2, height: 3), 0), (NSRect(x: 7, y: 11, width: 2, height: 3), 0),
                        (NSRect(x: 10, y: 11, width: 2, height: 3), 0), (NSRect(x: 13, y: 9, width: 2, height: 3), 0)]
                rounded = false
                dot = NSRect(x: 14, y: 14, width: 4, height: 4)
            } else {
                (left, right, top, tip, stroke, gap) = (2, 16, 17, 0.5, 1.5, 0.75)
                slashWidth = stroke
                pad = NSRect(x: 6.4, y: 4.8, width: 5.2, height: 4.2)
                func toe(x: CGFloat, y: CGFloat, width: CGFloat, height: CGFloat, turned angle: CGFloat) -> (rect: NSRect, angle: CGFloat) {
                    (NSRect(x: x - width / 2, y: y - height / 2, width: width, height: height), angle)
                }
                toes = [toe(x: 5.25, y: 10.45, width: 1.8, height: 2.3, turned: 28), toe(x: 7.55, y: 12.1, width: 1.9, height: 2.5, turned: 8),
                        toe(x: 10.45, y: 12.1, width: 1.9, height: 2.5, turned: -8), toe(x: 12.75, y: 10.45, width: 1.8, height: 2.3, turned: -28)]
                rounded = true
                dot = NSRect(x: 13, y: 13, width: 5, height: 5)
            }
        }
    }

    /// Draws the glyph in `color`, laid out for the pixels it's drawn on. Its parts are cut from each other in a layer
    /// of their own, so the cuts are clear whatever the icon is drawn over.
    private static func drawGlyph(_ glyph: Glyph, color: NSColor) {
        guard let context = NSGraphicsContext.current else { return }
        let device = context.cgContext.userSpaceToDeviceSpaceTransform
        let layout = Layout(pixelsPerPoint: hypot(device.a, device.b))
        let shield = shieldPath(layout)
        let paw = pawPath(layout)
        func cut(_ draw: () -> Void) {
            context.compositingOperation = .destinationOut
            draw()
            context.compositingOperation = .sourceOver
        }
        context.saveGraphicsState()
        context.cgContext.beginTransparencyLayer(auxiliaryInfo: nil)
        color.set()
        shield.stroke()
        switch glyph {
        case .asking:
            shield.fill()
            cut { paw.fill() }
        case .silent:
            paw.fill()
        case .waiting:
            shield.fill()
            cut {
                paw.fill()
                NSBezierPath(ovalIn: layout.dot.insetBy(dx: -layout.gap, dy: -layout.gap)).fill()
            }
            NSBezierPath(ovalIn: layout.dot).fill()
        case .off:
            // Corner to corner at 45 degrees, with a gap either side where it crosses the shield's edge, and behind the
            // paw print.
            let reach = layout.right - layout.left + 1
            let slash = NSBezierPath()
            slash.move(to: NSPoint(x: layout.left - 0.5, y: layout.top + 0.5))
            slash.line(to: NSPoint(x: layout.left - 0.5 + reach, y: layout.top + 0.5 - reach))
            slash.lineCapStyle = .round
            slash.lineWidth = layout.slashWidth + 2 * layout.gap
            cut { slash.stroke() }
            slash.lineWidth = layout.slashWidth
            // The space between the toes and the pad, so no piece of the slash shows between them.
            let between = NSBezierPath()
            between.move(to: NSPoint(x: layout.pad.minX, y: layout.pad.midY))
            for toe in layout.toes { between.line(to: NSPoint(x: toe.rect.midX, y: toe.rect.midY)) }
            between.line(to: NSPoint(x: layout.pad.maxX, y: layout.pad.midY))
            between.close()
            let clearance = pawPath(layout)
            clearance.lineWidth = 2 * layout.gap
            context.cgContext.beginTransparencyLayer(auxiliaryInfo: nil)
            slash.stroke()
            cut {
                between.fill()
                clearance.fill()
                clearance.stroke()
            }
            context.cgContext.endTransparencyLayer()
            paw.fill()
        }
        context.cgContext.endTransparencyLayer()
        context.restoreGraphicsState()
    }

    /// The middle of the shield's edge, which a line `stroke` wide draws: across the top with rounded corners, straight
    /// down the sides, then curving in to a point at the bottom.
    private static func shieldPath(_ layout: Layout) -> NSBezierPath {
        let inset = layout.stroke / 2
        let middle = layout.middle, right = layout.right - inset, top = layout.top - inset, tip = layout.tip + inset
        let half = right - middle, shoulder = (top + tip) / 2, corner: CGFloat = 2
        // The right half, then the left as its mirror image.
        func point(_ x: CGFloat, _ y: CGFloat, left: Bool = false) -> NSPoint { NSPoint(x: left ? 2 * middle - x : x, y: y) }
        let path = NSBezierPath()
        path.move(to: point(middle, top))
        path.line(to: point(right - corner, top))
        path.curve(to: point(right, top - corner), controlPoint1: point(right - corner * 0.45, top), controlPoint2: point(right, top - corner * 0.45))
        path.line(to: point(right, shoulder))
        path.curve(to: point(middle, tip), controlPoint1: point(right, shoulder - (shoulder - tip) * 0.4),
                   controlPoint2: point(middle + half * 0.5, tip + half * 0.35))
        path.curve(to: point(right, shoulder, left: true), controlPoint1: point(middle + half * 0.5, tip + half * 0.35, left: true),
                   controlPoint2: point(right, shoulder - (shoulder - tip) * 0.4, left: true))
        path.line(to: point(right, top - corner, left: true))
        path.curve(to: point(right - corner, top, left: true), controlPoint1: point(right, top - corner * 0.45, left: true),
                   controlPoint2: point(right - corner * 0.45, top, left: true))
        path.close()
        path.lineWidth = layout.stroke
        path.lineJoinStyle = .round
        return path
    }

    /// The paw print: the large pad, a rounded triangle, and four toes in an arc above it.
    private static func pawPath(_ layout: Layout) -> NSBezierPath {
        let pad = layout.pad
        let paw = NSBezierPath()
        if layout.rounded {
            // In parts of the pad's width from its middle, and of its height from its bottom; the left mirrors the right.
            func point(_ x: CGFloat, _ y: CGFloat, left: Bool = false) -> NSPoint {
                NSPoint(x: pad.midX + (left ? -x : x) * pad.width, y: pad.minY + y * pad.height)
            }
            paw.move(to: point(0, 1))
            paw.curve(to: point(0.5, 0.22), controlPoint1: point(0.2, 1), controlPoint2: point(0.5, 0.5))
            paw.curve(to: point(0, 0.04), controlPoint1: point(0.5, -0.02), controlPoint2: point(0.28, 0))
            paw.curve(to: point(0.5, 0.22, left: true), controlPoint1: point(0.28, 0, left: true), controlPoint2: point(0.5, -0.02, left: true))
            paw.curve(to: point(0, 1), controlPoint1: point(0.5, 0.5, left: true), controlPoint2: point(0.2, 1, left: true))
            paw.close()
        } else {
            // Its top row a pixel narrower at each end.
            paw.appendRect(NSRect(x: pad.minX, y: pad.minY, width: pad.width, height: pad.height - 1))
            paw.appendRect(NSRect(x: pad.minX + 1, y: pad.maxY - 1, width: pad.width - 2, height: 1))
        }
        for toe in layout.toes {
            let shape = NSRect(x: -toe.rect.width / 2, y: -toe.rect.height / 2, width: toe.rect.width, height: toe.rect.height)
            let path = layout.rounded ? NSBezierPath(ovalIn: shape) : NSBezierPath(rect: shape)
            var transform = AffineTransform(translationByX: toe.rect.midX, byY: toe.rect.midY)
            transform.rotate(byDegrees: toe.angle)
            path.transform(using: transform)
            paw.append(path)
        }
        return paw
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
