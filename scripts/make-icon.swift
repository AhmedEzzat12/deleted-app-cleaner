#!/usr/bin/env swift
// Draws the app icon and writes Resources/AppIcon.icns (+ Resources/AppIcon.png for docs).
// Usage: swift scripts/make-icon.swift   (Command Line Tools only; uses AppKit, sips and iconutil)
//
// Concept: a dashed "ghost" app tile (an app that is gone) examined by a magnifying glass that reveals its
// leftover crumbs, with a sparkle for "cleaned". Hand-drawn shapes only (SF Symbols may not be used in app icons).

import AppKit

let size: CGFloat = 1024

func color(_ hex: UInt32, _ alpha: CGFloat = 1) -> NSColor {
    NSColor(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255,
            blue: CGFloat(hex & 0xFF) / 255, alpha: alpha)
}

/// Four-point sparkle centered at `c` with outer radius `r`.
func sparkle(at c: CGPoint, radius r: CGFloat) -> NSBezierPath {
    let path = NSBezierPath()
    let tips = [CGPoint(x: c.x, y: c.y + r), CGPoint(x: c.x + r, y: c.y), CGPoint(x: c.x, y: c.y - r), CGPoint(x: c.x - r, y: c.y)]
    path.move(to: tips[0])
    for i in 1...4 {
        let tip = tips[i % 4]
        // Pull the curve toward the center to get concave sides.
        path.curve(to: tip, controlPoint1: CGPoint(x: c.x + (tips[i - 1].x - c.x) * 0.18, y: c.y + (tips[i - 1].y - c.y) * 0.18),
                   controlPoint2: CGPoint(x: c.x + (tip.x - c.x) * 0.18, y: c.y + (tip.y - c.y) * 0.18))
    }
    path.close()
    return path
}

func drawIcon() -> NSBitmapImageRep {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size), pixelsHigh: Int(size), bitsPerSample: 8,
                               samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                               bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    let white = NSColor.white

    // macOS icon grid: 824pt body inset 100pt, ~185pt corner radius, soft drop shadow.
    let body = NSBezierPath(roundedRect: NSRect(x: 100, y: 100, width: 824, height: 824), xRadius: 185, yRadius: 185)
    NSGraphicsContext.saveGraphicsState()
    let shadow = NSShadow()
    shadow.shadowColor = NSColor.black.withAlphaComponent(0.32)
    shadow.shadowOffset = NSSize(width: 0, height: -14)
    shadow.shadowBlurRadius = 30
    shadow.set()
    color(0x1F4FD1).setFill()
    body.fill()
    NSGraphicsContext.restoreGraphicsState()

    NSGraphicsContext.saveGraphicsState()
    body.addClip()
    let background = NSGradient(colors: [color(0x38D1BF), color(0x2A86E0), color(0x2441C9)], atLocations: [0, 0.55, 1],
                                colorSpace: .sRGB)!
    background.draw(in: body.bounds, angle: -90)
    // Soft top highlight.
    NSGradient(colors: [white.withAlphaComponent(0.22), white.withAlphaComponent(0)])!
        .draw(in: NSRect(x: 100, y: 560, width: 824, height: 364), angle: -90)

    // Ghost app tile: dashed outline, faint fill.
    let tile = NSBezierPath(roundedRect: NSRect(x: 250, y: 400, width: 380, height: 380), xRadius: 92, yRadius: 92)
    white.withAlphaComponent(0.10).setFill()
    tile.fill()
    tile.lineWidth = 26
    tile.lineCapStyle = .round
    tile.setLineDash([50, 36], count: 2, phase: 0)
    white.withAlphaComponent(0.92).setStroke()
    tile.stroke()

    // Leftover crumbs scattered inside the tile.
    for (rect, alpha) in [(NSRect(x: 318, y: 640, width: 74, height: 74), 0.55),
                          (NSRect(x: 420, y: 668, width: 46, height: 46), 0.40),
                          (NSRect(x: 322, y: 548, width: 52, height: 52), 0.35)] {
        white.withAlphaComponent(alpha).setFill()
        NSBezierPath(roundedRect: rect, xRadius: rect.width * 0.28, yRadius: rect.width * 0.28).fill()
    }

    // Magnifying glass over the tile's lower-right corner.
    let lensCenter = CGPoint(x: 600, y: 440)
    let lensRadius: CGFloat = 150
    let lens = NSBezierPath(ovalIn: NSRect(x: lensCenter.x - lensRadius, y: lensCenter.y - lensRadius,
                                           width: lensRadius * 2, height: lensRadius * 2))
    // Repaint the background inside the lens so the glass hides the dashed outline beneath it.
    NSGraphicsContext.saveGraphicsState()
    lens.addClip()
    background.draw(in: body.bounds, angle: -90)
    NSGraphicsContext.restoreGraphicsState()
    white.withAlphaComponent(0.20).setFill()
    lens.fill()
    // Crumb magnified inside the lens.
    white.withAlphaComponent(0.85).setFill()
    NSBezierPath(roundedRect: NSRect(x: 548, y: 452, width: 84, height: 84), xRadius: 24, yRadius: 24).fill()
    lens.lineWidth = 44
    white.setStroke()
    lens.stroke()

    let direction = CGPoint(x: cos(-CGFloat.pi / 4), y: sin(-CGFloat.pi / 4))
    let handle = NSBezierPath()
    handle.move(to: CGPoint(x: lensCenter.x + direction.x * (lensRadius + 26), y: lensCenter.y + direction.y * (lensRadius + 26)))
    handle.line(to: CGPoint(x: lensCenter.x + direction.x * (lensRadius + 150), y: lensCenter.y + direction.y * (lensRadius + 150)))
    handle.lineWidth = 72
    handle.lineCapStyle = .round
    handle.stroke()

    // "Cleaned" sparkles.
    white.setFill()
    sparkle(at: CGPoint(x: 745, y: 760), radius: 78).fill()
    white.withAlphaComponent(0.85).setFill()
    sparkle(at: CGPoint(x: 822, y: 668), radius: 38).fill()

    NSGraphicsContext.restoreGraphicsState()
    NSGraphicsContext.restoreGraphicsState()
    return rep
}

func run(_ tool: String, _ args: [String]) {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: tool)
    process.arguments = args
    process.standardOutput = FileHandle.nullDevice
    try! process.run()
    process.waitUntilExit()
    precondition(process.terminationStatus == 0, "\(tool) failed")
}

let root = URL(fileURLWithPath: CommandLine.arguments[0]).deletingLastPathComponent().deletingLastPathComponent()
let resources = root.appendingPathComponent("Resources")
let master = resources.appendingPathComponent("AppIcon.png")
try! drawIcon().representation(using: .png, properties: [:])!.write(to: master)

let iconset = FileManager.default.temporaryDirectory.appendingPathComponent("AppIcon-\(UUID().uuidString).iconset")
try! FileManager.default.createDirectory(at: iconset, withIntermediateDirectories: true)
for points in [16, 32, 128, 256, 512] {
    for scale in [1, 2] {
        let pixels = points * scale
        let name = scale == 1 ? "icon_\(points)x\(points).png" : "icon_\(points)x\(points)@2x.png"
        run("/usr/bin/sips", ["-z", "\(pixels)", "\(pixels)", master.path, "--out", iconset.appendingPathComponent(name).path])
    }
}
run("/usr/bin/iconutil", ["-c", "icns", iconset.path, "-o", resources.appendingPathComponent("AppIcon.icns").path])
try? FileManager.default.removeItem(at: iconset)
print("Wrote \(resources.path)/AppIcon.icns and AppIcon.png")
