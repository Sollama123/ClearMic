#!/usr/bin/env swift
// Draws the original ClearMic app icon (1024×1024 PNG). Pure CoreGraphics/AppKit — no assets
// from other projects, no third-party artwork.
//   usage: swift Scripts/make_icon.swift <output.png>
import AppKit
import CoreGraphics
import Foundation

let args = CommandLine.arguments
guard args.count >= 2 else {
    FileHandle.standardError.write(Data("usage: make_icon.swift <output.png>\n".utf8))
    exit(2)
}
let outputURL = URL(fileURLWithPath: args[1])

let size = 1024
let space = CGColorSpaceCreateDeviceRGB()
guard let ctx = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: 0,
                          space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
    fatalError("could not create bitmap context")
}

func color(_ hex: UInt32, _ alpha: CGFloat = 1) -> CGColor {
    CGColor(red: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255,
            blue: CGFloat(hex & 0xFF) / 255, alpha: alpha)
}

// Note: CoreGraphics here has origin at the bottom-left, y up.
let tile = CGRect(x: 100, y: 100, width: 824, height: 824)
let corner: CGFloat = 185
let tilePath = CGPath(roundedRect: tile, cornerWidth: corner, cornerHeight: corner, transform: nil)

// Soft drop shadow under the tile
ctx.saveGState()
ctx.setShadow(offset: CGSize(width: 0, height: -14), blur: 36, color: color(0x000000, 0.28))
ctx.addPath(tilePath)
ctx.setFillColor(color(0x1B5BDB))
ctx.fillPath()
ctx.restoreGState()

// Background gradient: deep blue at the top to teal at the bottom
ctx.saveGState()
ctx.addPath(tilePath)
ctx.clip()
let bg = CGGradient(colorsSpace: space,
                    colors: [color(0x2C7BFF), color(0x1EA8E8), color(0x12B8A6)] as CFArray,
                    locations: [0, 0.55, 1])!
ctx.drawLinearGradient(bg, start: CGPoint(x: 512, y: 924), end: CGPoint(x: 512, y: 100), options: [])

// Top-left sheen
let sheen = CGGradient(colorsSpace: space,
                       colors: [color(0xFFFFFF, 0.30), color(0xFFFFFF, 0.0)] as CFArray,
                       locations: [0, 1])!
ctx.drawRadialGradient(sheen, startCenter: CGPoint(x: 300, y: 860), startRadius: 0,
                       endCenter: CGPoint(x: 300, y: 860), endRadius: 520, options: [])

// Faint concentric "sound" rings behind the microphone
ctx.setLineWidth(14)
for (i, r) in [CGFloat(310), 380].enumerated() {
    ctx.setStrokeColor(color(0xFFFFFF, i == 0 ? 0.14 : 0.08))
    ctx.strokeEllipse(in: CGRect(x: 512 - r, y: 500 - r, width: r * 2, height: r * 2))
}
ctx.restoreGState()

// ---- Microphone glyph (white) ----
let glyph = color(0xFFFFFF)
let teal = color(0x0FA9B4)

// Capsule body
let capsule = CGRect(x: 512 - 96, y: 392, width: 192, height: 312)
let capsulePath = CGPath(roundedRect: capsule, cornerWidth: 96, cornerHeight: 96, transform: nil)
ctx.saveGState()
ctx.setShadow(offset: CGSize(width: 0, height: -8), blur: 22, color: color(0x04345C, 0.35))
ctx.addPath(capsulePath)
ctx.setFillColor(glyph)
ctx.fillPath()
ctx.restoreGState()

// Waveform cut into the capsule (teal bars — the "clear voice" mark)
ctx.saveGState()
ctx.addPath(capsulePath)
ctx.clip()
let barHeights: [CGFloat] = [96, 168, 226, 156, 88]
let barWidth: CGFloat = 22
let gap: CGFloat = 14
let totalWidth = CGFloat(barHeights.count) * barWidth + CGFloat(barHeights.count - 1) * gap
var bx = 512 - totalWidth / 2
for h in barHeights {
    let r = CGRect(x: bx, y: 548 - h / 2, width: barWidth, height: h)
    ctx.addPath(CGPath(roundedRect: r, cornerWidth: barWidth / 2, cornerHeight: barWidth / 2, transform: nil))
    bx += barWidth + gap
}
ctx.setFillColor(teal)
ctx.fillPath()
ctx.restoreGState()

// Stand arc
ctx.saveGState()
ctx.setShadow(offset: CGSize(width: 0, height: -6), blur: 16, color: color(0x04345C, 0.30))
ctx.setStrokeColor(glyph)
ctx.setLineWidth(38)
ctx.setLineCap(.round)
let arcCenter = CGPoint(x: 512, y: 470)
let arcPath = CGMutablePath()
arcPath.addArc(center: arcCenter, radius: 168, startAngle: CGFloat.pi * 1.12, endAngle: CGFloat.pi * 1.88, clockwise: false)
ctx.addPath(arcPath)
ctx.strokePath()

// Stem
let stem = CGRect(x: 512 - 19, y: 186, width: 38, height: 128)
ctx.addPath(CGPath(roundedRect: stem, cornerWidth: 19, cornerHeight: 19, transform: nil))
ctx.setFillColor(glyph)
ctx.fillPath()

// Base
let base = CGRect(x: 512 - 122, y: 150, width: 244, height: 38)
ctx.addPath(CGPath(roundedRect: base, cornerWidth: 19, cornerHeight: 19, transform: nil))
ctx.setFillColor(glyph)
ctx.fillPath()
ctx.restoreGState()

// ---- Sparkle: "clean signal" ----
func sparkle(center: CGPoint, radius: CGFloat, fill: CGColor, alpha: CGFloat) {
    let p = CGMutablePath()
    let k: CGFloat = 0.18
    p.move(to: CGPoint(x: center.x, y: center.y + radius))
    p.addQuadCurve(to: CGPoint(x: center.x + radius, y: center.y),
                   control: CGPoint(x: center.x + radius * k, y: center.y + radius * k))
    p.addQuadCurve(to: CGPoint(x: center.x, y: center.y - radius),
                   control: CGPoint(x: center.x + radius * k, y: center.y - radius * k))
    p.addQuadCurve(to: CGPoint(x: center.x - radius, y: center.y),
                   control: CGPoint(x: center.x - radius * k, y: center.y - radius * k))
    p.addQuadCurve(to: CGPoint(x: center.x, y: center.y + radius),
                   control: CGPoint(x: center.x - radius * k, y: center.y + radius * k))
    p.closeSubpath()
    ctx.addPath(p)
    ctx.setFillColor(fill.copy(alpha: alpha) ?? fill)
    ctx.fillPath()
}
ctx.saveGState()
ctx.setShadow(offset: CGSize(width: 0, height: -4), blur: 14, color: color(0x04345C, 0.25))
sparkle(center: CGPoint(x: 742, y: 776), radius: 68, fill: color(0xFFFFFF), alpha: 0.96)
sparkle(center: CGPoint(x: 812, y: 672), radius: 26, fill: color(0xFFFFFF), alpha: 0.80)
ctx.restoreGState()

guard let image = ctx.makeImage() else { fatalError("no image") }
let rep = NSBitmapImageRep(cgImage: image)
guard let png = rep.representation(using: .png, properties: [:]) else { fatalError("png encode failed") }
try png.write(to: outputURL, options: .atomic)
print("wrote \(outputURL.path) (\(png.count) bytes)")
