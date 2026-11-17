// Run with: swift tools/make_icon.swift
//
// Generates the Mark Assist app icon — the approved "Note" pair: a speech
// bubble with a tick knocked out of it. Cream ground + ink mark for the
// default icon, ink ground + cream mark for iOS's dark appearance.
//
// Masters are 1024 × 1024 and full-bleed: iOS applies its own mask, so the
// artwork must not round its own corners.
import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

let size = 1024
let space = CGColorSpace(name: CGColorSpace.sRGB)!

// Palette from the approved icon sheet.
let cream: UInt32 = 0xF4F1EA
let ink: UInt32 = 0x12141A

func cgColor(_ hex: UInt32, _ alpha: CGFloat = 1) -> CGColor {
    let r = CGFloat((hex >> 16) & 0xFF) / 255
    let g = CGFloat((hex >> 8) & 0xFF) / 255
    let b = CGFloat(hex & 0xFF) / 255
    return CGColor(colorSpace: space, components: [r, g, b, alpha])!
}

/// The bubble silhouette, in the icon sheet's 0–1024 coordinates (y down).
func bubblePath() -> CGPath {
    let path = CGMutablePath()
    let corner: CGFloat = 76
    path.move(to: CGPoint(x: 252, y: 300))
    // Top-left
    path.addArc(tangent1End: CGPoint(x: 252, y: 224),
                tangent2End: CGPoint(x: 328, y: 224), radius: corner)
    path.addLine(to: CGPoint(x: 696, y: 224))
    // Top-right
    path.addArc(tangent1End: CGPoint(x: 772, y: 224),
                tangent2End: CGPoint(x: 772, y: 300), radius: corner)
    path.addLine(to: CGPoint(x: 772, y: 548))
    // Bottom-right
    path.addArc(tangent1End: CGPoint(x: 772, y: 624),
                tangent2End: CGPoint(x: 696, y: 624), radius: corner)
    // Bottom edge, then the tail hanging into the lower left.
    path.addLine(to: CGPoint(x: 508, y: 624))
    path.addLine(to: CGPoint(x: 352, y: 764))
    path.addLine(to: CGPoint(x: 352, y: 624))
    path.addLine(to: CGPoint(x: 328, y: 624))
    // Bottom-left
    path.addArc(tangent1End: CGPoint(x: 252, y: 624),
                tangent2End: CGPoint(x: 252, y: 548), radius: corner)
    path.closeSubpath()
    return path
}

func renderIcon(ground: UInt32, mark: UInt32, to url: URL) {
    let ctx = CGContext(
        data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: 0,
        space: space, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
    )!

    // Work in the sheet's own coordinates (origin top-left, y down).
    ctx.translateBy(x: 0, y: CGFloat(size))
    ctx.scaleBy(x: 1, y: -1)

    let bounds = CGRect(x: 0, y: 0, width: CGFloat(size), height: CGFloat(size))
    ctx.setFillColor(cgColor(ground))
    ctx.fill(bounds)

    // The mark: bubble filled, tick cut straight back out of it. Painting the
    // tick in the ground colour is the same as a knockout while the tick stays
    // inside the bubble, and keeps the anti-aliased edges clean.
    ctx.setFillColor(cgColor(mark))
    ctx.addPath(bubblePath())
    ctx.fillPath()

    let tick = CGMutablePath()
    tick.move(to: CGPoint(x: 384, y: 438))
    tick.addLine(to: CGPoint(x: 468, y: 522))
    tick.addLine(to: CGPoint(x: 656, y: 320))
    ctx.addPath(tick)
    ctx.setStrokeColor(cgColor(ground))
    ctx.setLineWidth(66)
    ctx.setLineCap(.round)
    ctx.setLineJoin(.round)
    ctx.strokePath()

    let image = ctx.makeImage()!
    let dest = CGImageDestinationCreateWithURL(
        url as CFURL, UTType.png.identifier as CFString, 1, nil
    )!
    CGImageDestinationAddImage(dest, image, nil)
    CGImageDestinationFinalize(dest)
    print("Wrote \(url.path)")
}

let defaults = "MarkingAssistant/Support/Assets.xcassets/AppIcon.appiconset"
let lightPath = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "\(defaults)/AppIcon-1024.png"
let darkPath = CommandLine.arguments.count > 2 ? CommandLine.arguments[2] : "\(defaults)/AppIcon-1024-Dark.png"

renderIcon(ground: cream, mark: ink, to: URL(fileURLWithPath: lightPath))
renderIcon(ground: ink, mark: cream, to: URL(fileURLWithPath: darkPath))
