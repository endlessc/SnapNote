#!/usr/bin/env swift
import AppKit

// Generates a crisp native macOS squircle AppIcon.iconset using CoreGraphics (no external dependencies)
let outDir = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "AppIcon.iconset"
try FileManager.default.createDirectory(atPath: outDir, withIntermediateDirectories: true)

let sizes: [(String, Int)] = [
    ("icon_16x16.png", 16),
    ("icon_16x16@2x.png", 32),
    ("icon_32x32.png", 32),
    ("icon_32x32@2x.png", 64),
    ("icon_128x128.png", 128),
    ("icon_128x128@2x.png", 256),
    ("icon_256x256.png", 256),
    ("icon_256x256@2x.png", 512),
    ("icon_512x512.png", 512),
    ("icon_512x512@2x.png", 1024)
]

func renderIcon(px: Int) -> Data {
    let s = CGFloat(px)
    let rep = NSBitmapImageRep(
        bitmapDataPlanes: nil,
        pixelsWide: px,
        pixelsHigh: px,
        bitsPerSample: 8,
        samplesPerPixel: 4,
        hasAlpha: true,
        isPlanar: false,
        colorSpaceName: .deviceRGB,
        bytesPerRow: 0,
        bitsPerPixel: 0
    )!
    rep.size = NSSize(width: s, height: s)

    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)

    let inset = s * 0.08
    let cardRect = NSRect(x: inset, y: inset, width: s - inset * 2, height: s - inset * 2)
    let corner = s * 0.22

    // Frosted obsidian-indigo squircle base
    let bgPath = NSBezierPath(roundedRect: cardRect, xRadius: corner, yRadius: corner)
    let grad = NSGradient(colors: [
        NSColor(calibratedRed: 0.14, green: 0.16, blue: 0.24, alpha: 1.0),
        NSColor(calibratedRed: 0.09, green: 0.10, blue: 0.15, alpha: 1.0)
    ])!
    grad.draw(in: bgPath, angle: -90)

    // Subtle top glass rim highlight
    NSColor.white.withAlphaComponent(0.18).setStroke()
    bgPath.lineWidth = max(1, s * 0.014)
    bgPath.stroke()

    // Crisp translucent white note card inside with folded corner + warm amber pin accent
    let noteInsetX = s * 0.25
    let noteInsetY = s * 0.23
    let noteW = s - noteInsetX * 2
    let noteH = s - noteInsetY * 2
    let fold = noteW * 0.26
    let nr = s * 0.07

    let noteRect = NSRect(x: noteInsetX, y: noteInsetY, width: noteW, height: noteH)
    let notePath = NSBezierPath(roundedRect: noteRect, xRadius: nr, yRadius: nr)
    let noteGrad = NSGradient(colors: [
        NSColor(calibratedRed: 0.98, green: 0.98, blue: 1.0, alpha: 0.96),
        NSColor(calibratedRed: 0.88, green: 0.90, blue: 0.95, alpha: 0.94)
    ])!
    noteGrad.draw(in: notePath, angle: -90)

    // Warm amber pin dot at top-left of note card
    let dotR = s * 0.048
    let dotRect = NSRect(x: noteRect.minX + s * 0.07, y: noteRect.maxY - s * 0.115 - dotR, width: dotR * 2, height: dotR * 2)
    NSColor(calibratedRed: 0.98, green: 0.62, blue: 0.14, alpha: 1.0).setFill()
    NSBezierPath(ovalIn: dotRect).fill()

    // Clean note text lines
    let lineH = max(1.5, s * 0.036)
    let lineColor = NSColor(calibratedRed: 0.22, green: 0.25, blue: 0.35, alpha: 0.78)
    lineColor.setFill()

    let l1 = NSRect(x: noteRect.minX + s * 0.20, y: noteRect.maxY - s * 0.135, width: noteW * 0.44, height: lineH)
    NSBezierPath(roundedRect: l1, xRadius: lineH / 2, yRadius: lineH / 2).fill()

    let l2 = NSRect(x: noteRect.minX + s * 0.075, y: noteRect.midY + s * 0.01, width: noteW * 0.72, height: lineH)
    NSBezierPath(roundedRect: l2, xRadius: lineH / 2, yRadius: lineH / 2).fill()

    let l3 = NSRect(x: noteRect.minX + s * 0.075, y: noteRect.midY - s * 0.105, width: noteW * 0.52, height: lineH)
    NSBezierPath(roundedRect: l3, xRadius: lineH / 2, yRadius: lineH / 2).fill()

    // Bottom-right folded corner accent triangle
    let foldPath = NSBezierPath()
    foldPath.move(to: NSPoint(x: noteRect.maxX - fold, y: noteRect.minY))
    foldPath.line(to: NSPoint(x: noteRect.maxX, y: noteRect.minY + fold))
    foldPath.line(to: NSPoint(x: noteRect.maxX - fold, y: noteRect.minY + fold))
    foldPath.close()
    NSColor(calibratedRed: 0.24, green: 0.48, blue: 0.96, alpha: 0.85).setFill()
    foldPath.fill()

    NSGraphicsContext.restoreGraphicsState()
    return rep.representation(using: .png, properties: [:])!
}

for (name, px) in sizes {
    let data = renderIcon(px: px)
    let url = URL(fileURLWithPath: outDir).appendingPathComponent(name)
    try data.write(to: url)
}
print("Generated iconset in \(outDir)")
