#!/usr/bin/env swift
import AppKit
import CoreGraphics

let outputIconsetDir = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "AppIcon.iconset"
let fm = FileManager.default
try? fm.removeItem(atPath: outputIconsetDir)
try fm.createDirectory(atPath: outputIconsetDir, withIntermediateDirectories: true)

func renderIcon(size: Int) -> Data {
    let s = CGFloat(size)
    let rep = NSBitmapImageRep(
        bitmapDataPlanes: nil,
        pixelsWide: size,
        pixelsHigh: size,
        bitsPerSample: 8,
        samplesPerPixel: 4,
        hasAlpha: true,
        isPlanar: false,
        colorSpaceName: .deviceRGB,
        bytesPerRow: 0,
        bitsPerPixel: 0
    )!

    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    let ctx = NSGraphicsContext.current!.cgContext

    // Flip to top-left 1024x1024 design coordinate space
    ctx.translateBy(x: 0, y: s)
    ctx.scaleBy(x: s / 1024.0, y: -s / 1024.0)

    let inset: CGFloat = 82
    let rect = CGRect(x: inset, y: inset, width: 1024 - inset * 2, height: 1024 - inset * 2)
    let radius = rect.width * 0.225
    let bgPath = CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil)

    // Squircle drop shadow
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: 22), blur: 36, color: NSColor.black.withAlphaComponent(0.45).cgColor)
    ctx.addPath(bgPath)
    ctx.setFillColor(NSColor(srgbRed: 0.08, green: 0.03, blue: 0.24, alpha: 1).cgColor)
    ctx.fillPath()
    ctx.restoreGState()

    // Clip to squircle
    ctx.saveGState()
    ctx.addPath(bgPath)
    ctx.clip()

    // Deep Twitch violet -> midnight indigo background gradient
    let bgColors = [
        NSColor(srgbRed: 0.31, green: 0.11, blue: 0.82, alpha: 1).cgColor,
        NSColor(srgbRed: 0.06, green: 0.02, blue: 0.20, alpha: 1).cgColor
    ] as CFArray
    let bgGrad = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: bgColors, locations: [0.0, 1.0])!
    ctx.drawLinearGradient(bgGrad, start: CGPoint(x: rect.minX, y: rect.minY), end: CGPoint(x: rect.maxX, y: rect.maxY), options: [])

    // Subtle ambient top-right cyan + center violet glow
    let glowColors = [
        NSColor(srgbRed: 0.28, green: 0.92, blue: 1.0, alpha: 0.38).cgColor,
        NSColor(srgbRed: 0.28, green: 0.92, blue: 1.0, alpha: 0.0).cgColor
    ] as CFArray
    let glow = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: glowColors, locations: [0.0, 1.0])!
    ctx.drawRadialGradient(glow, startCenter: CGPoint(x: 780, y: 240), startRadius: 0, endCenter: CGPoint(x: 780, y: 240), endRadius: 420, options: [])

    // Helper to scale 1024-space content nicely inside the squircle safe zone
    ctx.saveGState()
    ctx.translateBy(x: 512, y: 512)
    ctx.scaleBy(x: 0.84, y: 0.84)
    ctx.translateBy(x: -512, y: -512)

    // Right split panes (ice-cyan gradient)
    let cyanColors = [
        NSColor(srgbRed: 0.82, green: 0.99, blue: 1.0, alpha: 0.96).cgColor,
        NSColor(srgbRed: 0.41, green: 0.89, blue: 1.0, alpha: 0.92).cgColor,
        NSColor(srgbRed: 0.27, green: 0.64, blue: 1.0, alpha: 0.88).cgColor
    ] as CFArray
    let cyanGrad = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: cyanColors, locations: [0.0, 0.48, 1.0])!

    for paneRect in [CGRect(x: 594, y: 160, width: 286, height: 314), CGRect(x: 594, y: 522, width: 286, height: 314)] {
        let p = CGPath(roundedRect: paneRect, cornerWidth: 78, cornerHeight: 78, transform: nil)
        ctx.saveGState()
        ctx.setShadow(offset: CGSize(width: 0, height: 14), blur: 24, color: NSColor.black.withAlphaComponent(0.38).cgColor)
        ctx.addPath(p)
        ctx.setFillColor(NSColor(srgbRed: 0.45, green: 0.85, blue: 1.0, alpha: 1).cgColor)
        ctx.fillPath()
        ctx.restoreGState()

        ctx.saveGState()
        ctx.addPath(p)
        ctx.clip()
        ctx.drawLinearGradient(cyanGrad, start: CGPoint(x: paneRect.minX, y: paneRect.minY), end: CGPoint(x: paneRect.maxX, y: paneRect.maxY), options: [])
        ctx.restoreGState()
    }

    // Left primary pearl chat pane with smooth teardrop tail
    let leftPath = CGMutablePath()
    leftPath.move(to: CGPoint(x: 224, y: 160))
    leftPath.addLine(to: CGPoint(x: 466, y: 160))
    leftPath.addCurve(to: CGPoint(x: 546, y: 240), control1: CGPoint(x: 510.2, y: 160), control2: CGPoint(x: 546, y: 195.8))
    leftPath.addLine(to: CGPoint(x: 546, y: 756))
    leftPath.addCurve(to: CGPoint(x: 466, y: 836), control1: CGPoint(x: 546, y: 800.2), control2: CGPoint(x: 510.2, y: 836))
    leftPath.addLine(to: CGPoint(x: 304, y: 836))
    leftPath.addCurve(to: CGPoint(x: 162, y: 886), control1: CGPoint(x: 262, y: 868), control2: CGPoint(x: 212, y: 885))
    leftPath.addCurve(to: CGPoint(x: 151, y: 864), control1: CGPoint(x: 149, y: 886), control2: CGPoint(x: 143, y: 875))
    leftPath.addCurve(to: CGPoint(x: 182, y: 790), control1: CGPoint(x: 169, y: 841), control2: CGPoint(x: 180, y: 816))
    leftPath.addCurve(to: CGPoint(x: 167, y: 760), control1: CGPoint(x: 183, y: 778), control2: CGPoint(x: 176, y: 769))
    leftPath.addCurve(to: CGPoint(x: 144, y: 696), control1: CGPoint(x: 151, y: 744), control2: CGPoint(x: 144, y: 722))
    leftPath.addLine(to: CGPoint(x: 144, y: 240))
    leftPath.addCurve(to: CGPoint(x: 224, y: 160), control1: CGPoint(x: 144, y: 195.8), control2: CGPoint(x: 179.8, y: 160))
    leftPath.closeSubpath()

    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: 16), blur: 28, color: NSColor.black.withAlphaComponent(0.42).cgColor)
    ctx.addPath(leftPath)
    ctx.setFillColor(NSColor.white.cgColor)
    ctx.fillPath()
    ctx.restoreGState()

    let pearlColors = [
        NSColor(srgbRed: 1.0, green: 1.0, blue: 1.0, alpha: 0.98).cgColor,
        NSColor(srgbRed: 0.97, green: 0.95, blue: 1.0, alpha: 0.94).cgColor,
        NSColor(srgbRed: 0.87, green: 0.81, blue: 1.0, alpha: 0.90).cgColor
    ] as CFArray
    let pearlGrad = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: pearlColors, locations: [0.0, 0.58, 1.0])!
    ctx.saveGState()
    ctx.addPath(leftPath)
    ctx.clip()
    ctx.drawLinearGradient(pearlGrad, start: CGPoint(x: 144, y: 160), end: CGPoint(x: 546, y: 886), options: [])
    ctx.restoreGState()

    // 2 crystalline deep-indigo chat bars
    let barColors = [
        NSColor(srgbRed: 0.46, green: 0.19, blue: 1.0, alpha: 1.0).cgColor,
        NSColor(srgbRed: 0.29, green: 0.07, blue: 0.87, alpha: 1.0).cgColor,
        NSColor(srgbRed: 0.15, green: 0.02, blue: 0.54, alpha: 1.0).cgColor
    ] as CFArray
    let barGrad = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: barColors, locations: [0.0, 0.52, 1.0])!

    for barRect in [CGRect(x: 216, y: 403, width: 258, height: 66), CGRect(x: 216, y: 515, width: 192, height: 66)] {
        let bp = CGPath(roundedRect: barRect, cornerWidth: 33, cornerHeight: 33, transform: nil)
        ctx.saveGState()
        ctx.setShadow(offset: CGSize(width: 0, height: 8), blur: 14, color: NSColor.black.withAlphaComponent(0.26).cgColor)
        ctx.addPath(bp)
        ctx.setFillColor(NSColor(srgbRed: 0.30, green: 0.08, blue: 0.85, alpha: 1).cgColor)
        ctx.fillPath()
        ctx.restoreGState()

        ctx.saveGState()
        ctx.addPath(bp)
        ctx.clip()
        ctx.drawLinearGradient(barGrad, start: CGPoint(x: barRect.minX, y: barRect.minY), end: CGPoint(x: barRect.maxX, y: barRect.maxY), options: [])
        ctx.restoreGState()
    }

    ctx.restoreGState() // end safe-zone transform

    // Crisp inner glass rim
    let rimPath = CGPath(roundedRect: rect.insetBy(dx: 5, dy: 5), cornerWidth: radius - 5, cornerHeight: radius - 5, transform: nil)
    ctx.addPath(rimPath)
    ctx.setStrokeColor(NSColor.white.withAlphaComponent(0.18).cgColor)
    ctx.setLineWidth(10)
    ctx.strokePath()

    ctx.restoreGState() // end squircle clip
    NSGraphicsContext.restoreGraphicsState()

    return rep.representation(using: .png, properties: [:])!
}

let specs: [(String, Int)] = [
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

for (name, px) in specs {
    let data = renderIcon(size: px)
    try data.write(to: URL(fileURLWithPath: "\(outputIconsetDir)/\(name)"))
}
print("Generated iconset at \(outputIconsetDir)")
