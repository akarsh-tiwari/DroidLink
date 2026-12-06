// Generates DroidLink's 1024x1024 macOS Squircle App Icon purely in AppKit CoreGraphics.
// Usage: swift Scripts/make_icon.swift <output.png>

import AppKit

let outputPath = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "icon_1024.png"
let size = 1024

guard let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: size, pixelsHigh: size,
                                    bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                    colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else {
    fatalError("Could not allocate bitmap")
}
NSGraphicsContext.saveGraphicsState()
NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)

func color(_ hex: UInt32, alpha: CGFloat = 1) -> NSColor {
    NSColor(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255,
            green: CGFloat((hex >> 8) & 0xFF) / 255,
            blue: CGFloat(hex & 0xFF) / 255,
            alpha: alpha)
}

func rounded(_ rect: NSRect, _ radius: CGFloat) -> NSBezierPath {
    NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius)
}

func withShadow(blur: CGFloat, drop: CGFloat, alpha: CGFloat, _ draw: () -> Void) {
    NSGraphicsContext.saveGraphicsState()
    let shadow = NSShadow()
    shadow.shadowColor = NSColor.black.withAlphaComponent(alpha)
    shadow.shadowBlurRadius = blur
    shadow.shadowOffset = NSSize(width: 0, height: -drop)
    shadow.set()
    draw()
    NSGraphicsContext.restoreGraphicsState()
}

// 1. Apple-Continuity Squircle Background (Deep Midnight → Electric Indigo → Android Emerald)
let tile = NSRect(x: 100, y: 100, width: 824, height: 824)
let tileShape = rounded(tile, 186)
withShadow(blur: 24, drop: 12, alpha: 0.32) {
    color(0x0B132B).setFill()
    tileShape.fill()
}
NSGradient(colors: [color(0x0F172A), color(0x1D4ED8), color(0x10B981)])!.draw(in: tileShape, angle: -52)

// 2. MacBook Window Silhouette (left)
let macFrame = NSRect(x: 190, y: 310, width: 420, height: 320)
withShadow(blur: 30, drop: 14, alpha: 0.38) {
    color(0xF8FAFC, alpha: 0.96).setFill()
    rounded(macFrame, 28).fill()
}
let macScreen = macFrame.insetBy(dx: 18, dy: 22)
NSGradient(starting: color(0xDBEAFE), ending: color(0xE0F2FE))!.draw(in: rounded(macScreen, 16), angle: -90)

// 3. Continuity Link Arcs in Center
let ringPath = NSBezierPath()
ringPath.lineWidth = 16
ringPath.lineCapStyle = .round
ringPath.appendArc(withCenter: NSPoint(x: 520, y: 500), radius: 92, startAngle: 135, endAngle: 225)
color(0x34D399).setStroke()
ringPath.stroke()

// 4. Sleek Android 13+ Smartphone (right, overlapping)
let phoneFrame = NSRect(x: 530, y: 240, width: 270, height: 500)
withShadow(blur: 34, drop: 16, alpha: 0.45) {
    color(0x090D16).setFill()
    rounded(phoneFrame, 48).fill()
}
let phoneScreen = phoneFrame.insetBy(dx: 14, dy: 14)
NSGradient(colors: [color(0x34D399), color(0x0EA5E9), color(0x3B82F6)])!.draw(in: rounded(phoneScreen, 36), angle: -65)
// Punch-hole camera
color(0x090D16).setFill()
NSBezierPath(ovalIn: NSRect(x: phoneFrame.midX - 9, y: phoneScreen.maxY - 32, width: 18, height: 18)).fill()

// Continuity Sync Checkmark Badge
let badge = NSRect(x: 454, y: 424, width: 116, height: 116)
withShadow(blur: 18, drop: 8, alpha: 0.35) {
    color(0xFFFFFF).setFill()
    NSBezierPath(ovalIn: badge).fill()
}
let linkSymbol = NSBezierPath()
linkSymbol.lineWidth = 13
linkSymbol.lineCapStyle = .round
linkSymbol.lineJoinStyle = .round
linkSymbol.move(to: NSPoint(x: 486, y: 480))
linkSymbol.line(to: NSPoint(x: 506, y: 460))
linkSymbol.line(to: NSPoint(x: 540, y: 502))
color(0x059669).setStroke()
linkSymbol.stroke()

NSGraphicsContext.restoreGraphicsState()

guard let png = bitmap.representation(using: .png, properties: [:]) else { fatalError("PNG encoding failed") }
try png.write(to: URL(fileURLWithPath: outputPath))
print("DroidLink icon written to \(outputPath)")
