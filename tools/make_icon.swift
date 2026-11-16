// Run with: swift tools/make_icon.swift
// Generates the 1024x1024 app icon: warm paper, ruled lines, deep-red margin,
// deep-red pen checkmark (2026-11 warm-paper/navy guidelines).
import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

let size = 1024
let space = CGColorSpace(name: CGColorSpace.sRGB)!
let ctx = CGContext(
    data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: 0,
    space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
)!

let s = CGFloat(size)

func cgColor(_ hex: UInt32, _ alpha: CGFloat = 1) -> CGColor {
    let r: CGFloat = CGFloat((hex >> 16) & 0xFF) / 255
    let g: CGFloat = CGFloat((hex >> 8) & 0xFF) / 255
    let b: CGFloat = CGFloat(hex & 0xFF) / 255
    return CGColor(colorSpace: space, components: [r, g, b, alpha])!
}

// Paper background, warm off-white (MAColor.surface #FAF9F7).
ctx.setFillColor(cgColor(0xFA_F9_F7))
ctx.fill(CGRect(x: 0, y: 0, width: s, height: s))

// Ruled lines (MAColor.surfaceHigh #E9E8E6).
ctx.setFillColor(cgColor(0xE9_E8_E6))
var lineY: CGFloat = 320
while lineY < s - 120 {
    ctx.fill(CGRect(x: 96, y: lineY, width: s - 96 - 96, height: 5))
    lineY += 118
}

// Deep-red margin line (MAInk.pen #7D201D).
ctx.setFillColor(cgColor(0x7D_20_1D))
ctx.fill(CGRect(x: 210, y: 96, width: 14, height: s - 192))

// Deep-red pen checkmark with a subtle ink shadow.
let shadow = CGColor(red: 0.20, green: 0.06, blue: 0.06, alpha: 0.25)
ctx.setShadow(offset: CGSize(width: 0, height: -14), blur: 30, color: shadow)
let check = CGMutablePath()
check.move(to: CGPoint(x: 340, y: 560))
check.addLine(to: CGPoint(x: 470, y: 420))
check.addLine(to: CGPoint(x: 730, y: 720))
ctx.addPath(check)
ctx.setStrokeColor(cgColor(0x7D201D))
ctx.setLineWidth(96)
ctx.setLineCap(.round)
ctx.setLineJoin(.round)
ctx.strokePath()
ctx.setShadow(offset: .zero, blur: 0, color: nil)

let output = ctx.makeImage()!
let url = URL(fileURLWithPath: CommandLine.arguments.count > 1
    ? CommandLine.arguments[1]
    : "AppIcon-1024.png")
let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil)!
CGImageDestinationAddImage(dest, output, nil)
CGImageDestinationFinalize(dest)
print("Wrote \(url.path)")
