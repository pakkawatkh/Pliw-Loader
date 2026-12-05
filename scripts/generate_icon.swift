#!/usr/bin/env swift
import AppKit
import CoreGraphics
import Foundation

// Generates a crisp Apple-style frosted-glass AppIcon.icns for PliwLoader
// with the unified Pliw App ("P.") bottom-right corner badge.
let args = CommandLine.arguments
let outPath = args.count > 1 ? args[1] : "Resources/AppIcon.icns"
let previewPngPath = args.count > 2 ? args[2] : nil
let extIconsDir = args.count > 3 ? args[3] : nil

func renderIcon(size: Int) -> Data? {
    let s = CGFloat(size)
    let colorSpace = CGColorSpaceCreateDeviceRGB()
    guard let ctx = CGContext(
        data: nil,
        width: size,
        height: size,
        bitsPerComponent: 8,
        bytesPerRow: 0,
        space: colorSpace,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    ) else { return nil }

    ctx.interpolationQuality = .high
    ctx.setAllowsAntialiasing(true)
    ctx.setShouldAntialias(true)

    // 1. Standard macOS squircle (84% of canvas, centered) with soft drop shadow
    let innerSize = s * 0.84
    let inset = (s - innerSize) * 0.5
    let cardRect = CGRect(x: inset, y: inset, width: innerSize, height: innerSize)
    let cardRadius = innerSize * 0.225
    let cardPath = CGPath(roundedRect: cardRect, cornerWidth: cardRadius, cornerHeight: cardRadius, transform: nil)

    ctx.saveGState()
    ctx.setShadow(
        offset: CGSize(width: 0, height: -s * 0.014),
        blur: s * 0.028,
        color: CGColor(red: 0, green: 0, blue: 0, alpha: 0.22)
    )
    ctx.addPath(cardPath)
    ctx.setFillColor(CGColor(red: 0.10, green: 0.30, blue: 0.78, alpha: 1.0))
    ctx.fillPath()
    ctx.restoreGState()

    // 2. Luminous Sky-Cyan -> Electric Azure -> Deep Cobalt gradient background
    ctx.saveGState()
    ctx.addPath(cardPath)
    ctx.clip()

    let bgColors = [
        CGColor(red: 0.06, green: 0.65, blue: 0.96, alpha: 1.0), // #0FA6F5 luminous sky blue top-left
        CGColor(red: 0.14, green: 0.39, blue: 0.94, alpha: 1.0), // #2463F0 electric azure center
        CGColor(red: 0.11, green: 0.20, blue: 0.62, alpha: 1.0)  // #1C339E deep cobalt bottom-right
    ] as CFArray
    if let bgGrad = CGGradient(colorsSpace: colorSpace, colors: bgColors, locations: [0.0, 0.52, 1.0]) {
        ctx.drawLinearGradient(
            bgGrad,
            start: CGPoint(x: cardRect.minX, y: cardRect.maxY),
            end: CGPoint(x: cardRect.maxX, y: cardRect.minY),
            options: []
        )
    }

    // Soft top-left specular radial glow
    let glowColors = [
        CGColor(red: 0.72, green: 0.94, blue: 1.0, alpha: 0.38),
        CGColor(red: 0.72, green: 0.94, blue: 1.0, alpha: 0.0)
    ] as CFArray
    if let glow = CGGradient(colorsSpace: colorSpace, colors: glowColors, locations: [0.0, 1.0]) {
        ctx.drawRadialGradient(
            glow,
            startCenter: CGPoint(x: cardRect.minX + innerSize * 0.24, y: cardRect.maxY - innerSize * 0.16),
            startRadius: 0,
            endCenter: CGPoint(x: cardRect.minX + innerSize * 0.24, y: cardRect.maxY - innerSize * 0.16),
            endRadius: innerSize * 0.68,
            options: []
        )
    }
    ctx.restoreGState()

    // Subtle inner rim highlight on squircle
    ctx.saveGState()
    let rimPath = CGPath(
        roundedRect: cardRect.insetBy(dx: s * 0.005, dy: s * 0.005),
        cornerWidth: cardRadius * 0.98,
        cornerHeight: cardRadius * 0.98,
        transform: nil
    )
    ctx.addPath(rimPath)
    ctx.setStrokeColor(CGColor(red: 1, green: 1, blue: 1, alpha: 0.24))
    ctx.setLineWidth(max(1.0, s * 0.008))
    ctx.strokePath()
    ctx.restoreGState()

    // 3. Frosted-glass PliwLoader centerpiece:
    //    - Translucent speed streaks behind arrow (multi-segment parallel download)
    //    - Crisp luminous white downward arrow
    //    - Frosted multi-segment progress tray below arrow (kept clear of bottom-right P. badge)
    let cx = cardRect.midX - innerSize * 0.02
    let cy = cardRect.midY + innerSize * 0.04

    // 3a. Soft frosted glass backing disc
    let discR = innerSize * 0.31
    let discRect = CGRect(x: cx - discR, y: cy - discR + innerSize * 0.02, width: discR * 2, height: discR * 2)
    ctx.saveGState()
    ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 0.14))
    ctx.fillEllipse(in: discRect)
    ctx.setStrokeColor(CGColor(red: 1, green: 1, blue: 1, alpha: 0.28))
    ctx.setLineWidth(max(1.0, s * 0.006))
    ctx.strokeEllipse(in: discRect)
    ctx.restoreGState()

    // 3b. Bold frosted-white downward download arrow
    let stemW = innerSize * 0.135
    let stemH = innerSize * 0.24
    let headW = innerSize * 0.38
    let headH = innerSize * 0.205
    let arrowTopY = cy + innerSize * 0.245
    let stemBotY = arrowTopY - stemH
    let tipY = stemBotY - headH

    let arrowPath = CGMutablePath()
    let rStem = stemW * 0.32
    // Start top-left of stem with rounded top corners
    arrowPath.move(to: CGPoint(x: cx - stemW * 0.5, y: stemBotY))
    arrowPath.addLine(to: CGPoint(x: cx - stemW * 0.5, y: arrowTopY - rStem))
    arrowPath.addQuadCurve(to: CGPoint(x: cx - stemW * 0.5 + rStem, y: arrowTopY), control: CGPoint(x: cx - stemW * 0.5, y: arrowTopY))
    arrowPath.addLine(to: CGPoint(x: cx + stemW * 0.5 - rStem, y: arrowTopY))
    arrowPath.addQuadCurve(to: CGPoint(x: cx + stemW * 0.5, y: arrowTopY - rStem), control: CGPoint(x: cx + stemW * 0.5, y: arrowTopY))
    arrowPath.addLine(to: CGPoint(x: cx + stemW * 0.5, y: stemBotY))
    // Arrowhead right wing -> rounded tip -> left wing
    let wingR = innerSize * 0.024
    let rightWing = CGPoint(x: cx + headW * 0.5, y: stemBotY)
    let tipPt = CGPoint(x: cx, y: tipY)
    let leftWing = CGPoint(x: cx - headW * 0.5, y: stemBotY)
    arrowPath.addArc(tangent1End: rightWing, tangent2End: tipPt, radius: wingR)
    arrowPath.addArc(tangent1End: tipPt, tangent2End: leftWing, radius: wingR)
    arrowPath.addArc(tangent1End: leftWing, tangent2End: CGPoint(x: cx - stemW * 0.5, y: stemBotY), radius: wingR)
    arrowPath.closeSubpath()

    ctx.saveGState()
    ctx.setShadow(
        offset: CGSize(width: 0, height: -s * 0.018),
        blur: s * 0.036,
        color: CGColor(red: 0.04, green: 0.12, blue: 0.38, alpha: 0.36)
    )
    ctx.addPath(arrowPath)
    ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 0.98))
    ctx.fillPath()
    ctx.restoreGState()

    // 3c. 3-segment frosted progress bar beneath arrow (kept clearly left of bottom-right PW badge)
    let barTotalW = innerSize * 0.44
    let barH = innerSize * 0.064
    let barGap = innerSize * 0.024
    let segW = (barTotalW - barGap * 2) / 3.0
    let barStartX = cardRect.minX + innerSize * 0.165
    let barY = cardRect.minY + innerSize * 0.165
    let segAlphas: [CGFloat] = [0.96, 0.82, 0.56]

    for i in 0..<3 {
        let sx = barStartX + CGFloat(i) * (segW + barGap)
        let segRect = CGRect(x: sx, y: barY, width: segW, height: barH)
        let segPath = CGPath(roundedRect: segRect, cornerWidth: barH * 0.5, cornerHeight: barH * 0.5, transform: nil)
        ctx.saveGState()
        ctx.setShadow(
            offset: CGSize(width: 0, height: -s * 0.010),
            blur: s * 0.020,
            color: CGColor(red: 0.04, green: 0.12, blue: 0.38, alpha: 0.28)
        )
        ctx.addPath(segPath)
        ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: segAlphas[i]))
        ctx.fillPath()
        ctx.restoreGState()
    }

    // 4. Unified Pliw App ("P.") bottom-right corner badge (26% size, 0.05 inset)
    let badgeSize = s * 0.26
    let badgeInset = s * 0.05
    let badgeRect = CGRect(
        x: s - badgeInset - badgeSize,
        y: badgeInset,
        width: badgeSize,
        height: badgeSize
    )
    let badgeCorner = badgeSize * 0.25
    let borderW = max(2.0, badgeSize * 0.065)

    // White cutout ring + soft shadow
    ctx.saveGState()
    let ringRect = badgeRect.insetBy(dx: -borderW * 0.5, dy: -borderW * 0.5)
    let ringPath = CGPath(
        roundedRect: ringRect,
        cornerWidth: badgeCorner + borderW * 0.35,
        cornerHeight: badgeCorner + borderW * 0.35,
        transform: nil
    )
    ctx.setShadow(
        offset: CGSize(width: 0, height: -badgeSize * 0.045),
        blur: badgeSize * 0.12,
        color: CGColor(red: 0, green: 0, blue: 0, alpha: 0.42)
    )
    ctx.addPath(ringPath)
    ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 0.96))
    ctx.fillPath()
    ctx.restoreGState()

    // Dark macOS squircle fill
    ctx.saveGState()
    let badgePath = CGPath(roundedRect: badgeRect, cornerWidth: badgeCorner, cornerHeight: badgeCorner, transform: nil)
    ctx.addPath(badgePath)
    ctx.clip()
    let badgeGradCols = [
        CGColor(red: 0x2c / 255.0, green: 0x2c / 255.0, blue: 0x2e / 255.0, alpha: 1.0),
        CGColor(red: 0x14 / 255.0, green: 0x14 / 255.0, blue: 0x16 / 255.0, alpha: 1.0)
    ] as CFArray
    if let bg = CGGradient(colorsSpace: colorSpace, colors: badgeGradCols, locations: [0.0, 1.0]) {
        ctx.drawLinearGradient(
            bg,
            start: CGPoint(x: badgeRect.midX, y: badgeRect.maxY),
            end: CGPoint(x: badgeRect.midX, y: badgeRect.minY),
            options: []
        )
    }
    ctx.restoreGState()

    // Subtle inner rim on badge
    ctx.saveGState()
    let bRim = CGPath(
        roundedRect: badgeRect.insetBy(dx: badgeSize * 0.015, dy: badgeSize * 0.015),
        cornerWidth: badgeCorner * 0.94,
        cornerHeight: badgeCorner * 0.94,
        transform: nil
    )
    ctx.addPath(bRim)
    ctx.setStrokeColor(CGColor(red: 1, green: 1, blue: 1, alpha: 0.16))
    ctx.setLineWidth(max(1.0, badgeSize * 0.02))
    ctx.strokePath()
    ctx.restoreGState()

    // Geometric "Orbit L·i" (PW + L·i) monogram inside badge
    func mapPt(_ svgX: CGFloat, _ svgY: CGFloat) -> CGPoint {
        CGPoint(
            x: badgeRect.minX + (svgX / 64.0) * badgeSize,
            y: badgeRect.minY + (1.0 - svgY / 64.0) * badgeSize
        )
    }
    ctx.saveGState()
    let accentColor = CGColor(red: 0xa1 / 255.0, green: 0xa1 / 255.0, blue: 0xa6 / 255.0, alpha: 1.0)
    let primaryColor = CGColor(red: 0xf5 / 255.0, green: 0xf5 / 255.0, blue: 0xf7 / 255.0, alpha: 1.0)
    ctx.setLineCap(.round)
    ctx.setLineJoin(.round)

    if size >= 32 {
        let center = mapPt(32.0, 32.0)
        let orbitR = badgeSize * (21.5 / 64.0)
        ctx.setStrokeColor(accentColor)
        ctx.setFillColor(accentColor)
        ctx.setLineWidth(max(1.0, badgeSize * (3.0 / 64.0)))
        ctx.beginPath()
        ctx.addArc(center: center, radius: orbitR, startAngle: 138 * .pi / 180, endAngle: -56 * .pi / 180, clockwise: false)
        ctx.strokePath()
        ctx.beginPath()
        ctx.addArc(center: center, radius: orbitR, startAngle: 22 * .pi / 180, endAngle: -34 * .pi / 180, clockwise: true)
        ctx.strokePath()
        let dotC = mapPt(47.2, 16.8)
        let dotR = badgeSize * (2.3 / 64.0)
        ctx.fillEllipse(in: CGRect(x: dotC.x - dotR, y: dotC.y - dotR, width: dotR * 2, height: dotR * 2))
    }

    let pPath = CGMutablePath()
    pPath.move(to: mapPt(18.6, 41.1))
    pPath.addLine(to: mapPt(22.4, 22.9))
    pPath.addLine(to: mapPt(28.8, 22.9))
    pPath.addCurve(to: mapPt(33.6, 28.2), control1: mapPt(32.3, 22.9), control2: mapPt(34.3, 25.0))
    pPath.addCurve(to: mapPt(26.8, 33.4), control1: mapPt(33.0, 31.5), control2: mapPt(30.3, 33.4))
    pPath.addLine(to: mapPt(22.9, 33.4))

    let wPath = CGMutablePath()
    wPath.move(to: mapPt(31.2, 22.9))
    wPath.addLine(to: mapPt(34.1, 41.1))
    wPath.addLine(to: mapPt(39.0, 29.1))
    wPath.addLine(to: mapPt(42.4, 41.1))
    wPath.addLine(to: mapPt(46.7, 22.9))

    ctx.setStrokeColor(primaryColor)
    ctx.setLineWidth(max(1.2, badgeSize * (3.9 / 64.0)))
    ctx.addPath(pPath)
    ctx.strokePath()
    ctx.addPath(wPath)
    ctx.strokePath()
    ctx.restoreGState()

    guard let cgImg = ctx.makeImage() else { return nil }
    let rep = NSBitmapImageRep(cgImage: cgImg)
    return rep.representation(using: .png, properties: [:])
}

let tmpIconset = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("PliwLoader.iconset")
try? FileManager.default.removeItem(at: tmpIconset)
try FileManager.default.createDirectory(at: tmpIconset, withIntermediateDirectories: true)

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
    if let png = renderIcon(size: px) {
        try png.write(to: tmpIconset.appendingPathComponent(name))
        if px == 512, let previewPngPath = previewPngPath {
            let previewURL = URL(fileURLWithPath: previewPngPath)
            try FileManager.default.createDirectory(at: previewURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            try png.write(to: previewURL)
        }
    }
}

if let extIconsDir {
    let dirURL = URL(fileURLWithPath: extIconsDir, isDirectory: true)
    try FileManager.default.createDirectory(at: dirURL, withIntermediateDirectories: true)
    for px in [16, 48, 128] {
        if let png = renderIcon(size: px) {
            try png.write(to: dirURL.appendingPathComponent("icon\(px).png"))
        }
    }
}

let outURL = URL(fileURLWithPath: outPath)
try FileManager.default.createDirectory(at: outURL.deletingLastPathComponent(), withIntermediateDirectories: true)

let proc = Process()
proc.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
proc.arguments = ["-c", "icns", tmpIconset.path, "-o", outURL.path]
try proc.run()
proc.waitUntilExit()
try? FileManager.default.removeItem(at: tmpIconset)

if proc.terminationStatus == 0 {
    print("Generated icon at \(outURL.path)")
} else {
    fputs("iconutil failed with status \(proc.terminationStatus)\n", stderr)
    exit(1)
}
