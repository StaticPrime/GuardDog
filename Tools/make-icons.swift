#!/usr/bin/env swift
// Renders the GuardDog app icon at every size macOS needs.
// Usage: swift Tools/make-icons.swift GuardDog/Resources/Assets.xcassets/AppIcon.appiconset
import AppKit

let arguments = Array(CommandLine.arguments.dropFirst())
let outputFolder = URL(fileURLWithPath: arguments.first ?? ".")

func color(_ hex: UInt32, _ alpha: CGFloat = 1) -> NSColor {
    NSColor(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255,
            blue: CGFloat(hex & 0xFF) / 255, alpha: alpha)
}

/// The body's gradient (top, bottom), its base fill and the shade its shadows take: a pale sky blue.
let body = (top: UInt32(0xE3F1FF), bottom: UInt32(0xA9D1F7), base: UInt32(0xC6E1FB), shade: UInt32(0x0B3D7A))
/// The shield's gradient (top, bottom), as on the logo.
let shieldColors = (top: UInt32(0x4A97F2), bottom: UInt32(0x1559C0))

func shadow(_ hex: UInt32, _ alpha: CGFloat, blur: CGFloat, y: CGFloat) -> NSShadow {
    let shadow = NSShadow()
    shadow.shadowColor = color(hex, alpha)
    shadow.shadowBlurRadius = blur
    shadow.shadowOffset = NSSize(width: 0, height: y)
    return shadow
}

/// A shield, its top dipping from a peak in the middle and its sides meeting in a point, fitted to `rect`.
func shieldPath(in rect: NSRect) -> NSBezierPath {
    func point(_ x: CGFloat, _ y: CGFloat) -> NSPoint {
        NSPoint(x: rect.minX + x * rect.width, y: rect.minY + y * rect.height)
    }
    let path = NSBezierPath()
    path.move(to: point(0.5, 0))
    path.curve(to: point(1, 0.1), controlPoint1: point(0.7, 0.078), controlPoint2: point(0.875, 0.1))
    path.line(to: point(1, 0.46))
    path.curve(to: point(0.5, 1), controlPoint1: point(1, 0.74), controlPoint2: point(0.76, 0.9))
    path.curve(to: point(0, 0.46), controlPoint1: point(0.24, 0.9), controlPoint2: point(0, 0.74))
    path.line(to: point(0, 0.1))
    path.curve(to: point(0.5, 0), controlPoint1: point(0.125, 0.1), controlPoint2: point(0.3, 0.078))
    path.close()
    return path
}

/// Draws the icon in a 1024x1024 design space with a top-left origin. `detailed` adds what only shows at large sizes.
func drawIcon(detailed: Bool) {
    // Body: a light rounded square on the macOS icon grid (824pt body, 100pt margin).
    let bodyRect = NSRect(x: 100, y: 100, width: 824, height: 824)
    let bodyPath = NSBezierPath(roundedRect: bodyRect, xRadius: 186, yRadius: 186)
    NSGraphicsContext.saveGraphicsState()
    shadow(body.shade, 0.30, blur: 22, y: -10).set()
    color(body.base).setFill()
    bodyPath.fill()
    NSGraphicsContext.restoreGraphicsState()
    NSGradient(starting: color(body.top), ending: color(body.bottom))!.draw(in: bodyPath, angle: 90)

    // The shield.
    let shieldRect = NSRect(x: 276, y: 190, width: 472, height: 664)
    let shield = shieldPath(in: shieldRect)
    NSGraphicsContext.saveGraphicsState()
    shadow(body.shade, 0.34, blur: 24, y: -12).set()
    color(shieldColors.bottom).setFill()
    shield.fill()
    NSGraphicsContext.restoreGraphicsState()
    NSGradient(starting: color(shieldColors.top), ending: color(shieldColors.bottom))!.draw(in: shield, angle: -90)
    // A pale rim inside its edge.
    let rim = shieldPath(in: shieldRect.insetBy(dx: 34, dy: 40))
    rim.lineWidth = 12
    color(0xFFFFFF, 0.32).setStroke()
    rim.stroke()

    // The laptop on the shield: a white screen with a pale display, and its base.
    let screen = NSRect(x: 366, y: 392, width: 292, height: 196)
    NSGraphicsContext.saveGraphicsState()
    shadow(0x0B3D7A, 0.35, blur: 14, y: -6).set()
    NSColor.white.setFill()
    NSBezierPath(roundedRect: screen, xRadius: 22, yRadius: 22).fill()
    let base = NSBezierPath()
    base.move(to: NSPoint(x: 334, y: 600))
    base.line(to: NSPoint(x: 690, y: 600))
    base.line(to: NSPoint(x: 672, y: 636))
    base.line(to: NSPoint(x: 352, y: 636))
    base.close()
    base.fill()
    NSGraphicsContext.restoreGraphicsState()
    let display = screen.insetBy(dx: 20, dy: 20)
    color(0xD7E8FD).setFill()
    NSBezierPath(roundedRect: display, xRadius: 8, yRadius: 8).fill()

    // On the display: a green check (allowed) and a red minus (denied), as on the logo, where they're big enough to see.
    if detailed {
        let check = NSBezierPath()
        check.move(to: NSPoint(x: display.minX + 40, y: display.midY + 2))
        check.line(to: NSPoint(x: display.minX + 74, y: display.midY + 34))
        check.line(to: NSPoint(x: display.minX + 128, y: display.midY - 34))
        check.lineWidth = 24
        check.lineCapStyle = .round
        check.lineJoinStyle = .round
        color(0x1E9E4A).setStroke()
        check.stroke()
        let minusCircle = NSRect(x: display.maxX - 120, y: display.midY - 44, width: 88, height: 88)
        color(0xD93025).setFill()
        NSBezierPath(ovalIn: minusCircle).fill()
        NSColor.white.setFill()
        NSBezierPath(roundedRect: NSRect(x: minusCircle.minX + 20, y: minusCircle.midY - 9, width: minusCircle.width - 40, height: 18),
                     xRadius: 9, yRadius: 9).fill()
    } else {
        color(shieldColors.bottom).setFill()
        NSBezierPath(roundedRect: display.insetBy(dx: 40, dy: 44), xRadius: 10, yRadius: 10).fill()
    }

    // Paw print badge on the left, overlapping the shield's lower-left side, as on every PuggleSoft icon.
    let center = NSPoint(x: 322, y: 724)
    let pads: [NSRect] = [
        NSRect(x: center.x - 92, y: center.y - 30, width: 184, height: 150),
        NSRect(x: center.x - 152, y: center.y - 112, width: 70, height: 88),
        NSRect(x: center.x - 82, y: center.y - 168, width: 72, height: 92),
        NSRect(x: center.x + 10, y: center.y - 168, width: 72, height: 92),
        NSRect(x: center.x + 82, y: center.y - 112, width: 70, height: 88),
    ]
    NSGraphicsContext.saveGraphicsState()
    shadow(0x7C2D12, 0.25, blur: 12, y: -6).set()
    NSColor.white.setFill()
    for pad in pads { NSBezierPath(ovalIn: pad.insetBy(dx: -18, dy: -18)).fill() }
    NSGraphicsContext.restoreGraphicsState()
    color(0xFFB020).setFill()
    for pad in pads { NSBezierPath(ovalIn: pad).fill() }
}

func render(size: Int) -> Data {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: size, pixelsHigh: size, bitsPerSample: 8,
                               samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                               bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    let context = NSGraphicsContext(bitmapImageRep: rep)!
    NSGraphicsContext.current = context
    context.imageInterpolation = .high
    let transform = NSAffineTransform()
    transform.translateX(by: 0, yBy: CGFloat(size))
    transform.scaleX(by: CGFloat(size) / 1024, yBy: -CGFloat(size) / 1024)
    transform.concat()
    drawIcon(detailed: size >= 128)
    NSGraphicsContext.restoreGraphicsState()
    return rep.representation(using: .png, properties: [:])!
}

try! FileManager.default.createDirectory(at: outputFolder, withIntermediateDirectories: true)
let sizes: [(points: Int, scale: Int)] = [(16, 1), (16, 2), (32, 1), (32, 2), (128, 1), (128, 2), (256, 1), (256, 2), (512, 1), (512, 2)]
var images: [[String: String]] = []
for (points, scale) in sizes {
    let name = "icon_\(points)x\(points)\(scale == 2 ? "@2x" : "").png"
    try! render(size: points * scale).write(to: outputFolder.appendingPathComponent(name))
    images.append(["idiom": "mac", "size": "\(points)x\(points)", "scale": "\(scale)x", "filename": name])
}
let contents: [String: Any] = ["images": images, "info": ["author": "xcode", "version": 1]]
let json = try! JSONSerialization.data(withJSONObject: contents, options: [.prettyPrinted, .sortedKeys])
try! json.write(to: outputFolder.appendingPathComponent("Contents.json"))
print("Wrote \(sizes.count) icons to \(outputFolder.path)")
