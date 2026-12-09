#!/usr/bin/env swift
// Draws the GrowMyFeed app icon at every macOS size into App/Assets.xcassets/AppIcon.appiconset.
// Apple's macOS grid: 1024 canvas, 824 tile at (100,100), continuous (squircle) corners, soft drop shadow.
// Black tile with a soft green glow top right, white post slides, green leaf (growmyfeed-brand.html).
// Sizes of 32 px and below use a simpler, bolder version so the mark stays readable.
// Usage: swift scripts/make-icon.swift   (run from the repo root)
import AppKit
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers

let outDir = URL(fileURLWithPath: "App/Assets.xcassets/AppIcon.appiconset", isDirectory: true)
try FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)
let rgb = CGColorSpace(name: CGColorSpace.displayP3)!

func color(_ hex: UInt32, _ a: CGFloat = 1) -> CGColor {
    let srgb = CGColorSpace(name: CGColorSpace.sRGB)!
    return CGColor(colorSpace: srgb, components: [CGFloat((hex >> 16) & 0xFF) / 255, CGFloat((hex >> 8) & 0xFF) / 255, CGFloat(hex & 0xFF) / 255, a])!
}

func gradient(_ stops: [(UInt32, CGFloat, CGFloat)]) -> CGGradient {
    CGGradient(colorsSpace: rgb, colors: stops.map { color($0.0, $0.1) } as CFArray, locations: stops.map { $0.2 })!
}

/// Continuous-corner tile (superellipse), the shape macOS uses for app icons.
func squircle(_ r: CGRect) -> CGPath {
    let p = CGMutablePath()
    let n: CGFloat = 4.0
    let a = r.width / 2, b = r.height / 2
    let c = CGPoint(x: r.midX, y: r.midY)
    let steps = 1440
    for i in 0...steps {
        let t = CGFloat(i) / CGFloat(steps) * 2 * .pi
        let ct = cos(t), st = sin(t)
        let x = c.x + a * copysign(pow(abs(ct), 2 / n), ct)
        let y = c.y + b * copysign(pow(abs(st), 2 / n), st)
        i == 0 ? p.move(to: CGPoint(x: x, y: y)) : p.addLine(to: CGPoint(x: x, y: y))
    }
    p.closeSubpath()
    return p
}

func roundedRect(_ r: CGRect, _ radius: CGFloat) -> CGPath {
    CGPath(roundedRect: r, cornerWidth: radius, cornerHeight: radius, transform: nil)
}

/// The leaf slide on the 64 grid: rounded bottom corners, a quarter circle of radius 16 top left.
func leafPath() -> CGPath {
    let k: CGFloat = 4 * 0.5523
    let leaf = CGMutablePath()
    leaf.move(to: CGPoint(x: 44, y: 56))
    leaf.addCurve(to: CGPoint(x: 40, y: 52), control1: CGPoint(x: 44 - k, y: 56), control2: CGPoint(x: 40, y: 52 + k))
    leaf.addLine(to: CGPoint(x: 40, y: 24))
    leaf.addCurve(to: CGPoint(x: 56, y: 8), control1: CGPoint(x: 40, y: 15.16), control2: CGPoint(x: 47.16, y: 8))
    leaf.addLine(to: CGPoint(x: 58, y: 8))
    leaf.addLine(to: CGPoint(x: 58, y: 52))
    leaf.addCurve(to: CGPoint(x: 54, y: 56), control1: CGPoint(x: 58, y: 52 + k), control2: CGPoint(x: 54 + k, y: 56))
    leaf.closeSubpath()
    return leaf
}

/// Fills a path with a vertical gradient (top to bottom on the 64 grid box given).
func fill(_ ctx: CGContext, _ path: CGPath, _ g: CGGradient, top: CGFloat, bottom: CGFloat) {
    ctx.saveGState()
    ctx.addPath(path); ctx.clip()
    ctx.drawLinearGradient(g, start: CGPoint(x: 0, y: top), end: CGPoint(x: 0, y: bottom), options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
    ctx.restoreGState()
}

/// Draws on a 1024 canvas with a top-left origin. `small` = simplified version for 16 and 32 px.
func draw(_ ctx: CGContext, small: Bool) {
    let tile = CGRect(x: 100, y: 100, width: 824, height: 824)
    let tilePath = squircle(tile)

    // Drop shadow under the tile (Apple's template: soft, slightly below).
    if !small {
        ctx.saveGState()
        ctx.setShadow(offset: CGSize(width: 0, height: 12), blur: 28, color: color(0x000000, 0.45))
        ctx.addPath(tilePath); ctx.setFillColor(color(0x000000)); ctx.fillPath()
        ctx.restoreGState()
    }

    // Tile: near-black with depth, a green glow top right and a faint violet one bottom left.
    ctx.saveGState()
    ctx.addPath(tilePath); ctx.clip()
    ctx.drawLinearGradient(gradient([(0x1F1F1F, 1, 0), (0x0C0C0C, 1, 0.55), (0x030303, 1, 1)]),
                           start: CGPoint(x: 512, y: 100), end: CGPoint(x: 512, y: 924), options: [])
    let g1 = CGPoint(x: tile.minX + 0.82 * tile.width, y: tile.minY + 0.14 * tile.height)
    ctx.drawRadialGradient(gradient([(0x4ADE80, small ? 0.22 : 0.42, 0), (0x4ADE80, 0.12, 0.45), (0x4ADE80, 0, 1)]),
                           startCenter: g1, startRadius: 0, endCenter: g1, endRadius: 0.78 * tile.width, options: [])
    if !small {
        let g2 = CGPoint(x: tile.minX + 0.1 * tile.width, y: tile.maxY - 0.05 * tile.height)
        ctx.drawRadialGradient(gradient([(0xA78BFA, 0.12, 0), (0xA78BFA, 0, 1)]),
                               startCenter: g2, startRadius: 0, endCenter: g2, endRadius: 0.6 * tile.width, options: [])
        // Glass edge: light along the top, fading down.
        ctx.saveGState()
        ctx.addPath(tilePath)
        ctx.setLineWidth(6)
        ctx.replacePathWithStrokedPath()
        ctx.clip()
        ctx.drawLinearGradient(gradient([(0xFFFFFF, 0.30, 0), (0xFFFFFF, 0.06, 0.35), (0xFFFFFF, 0.02, 1)]),
                               start: CGPoint(x: 512, y: 100), end: CGPoint(x: 512, y: 924), options: [])
        ctx.restoreGState()
    }
    ctx.restoreGState()

    // The mark on its 64 grid. Small sizes: bigger mark, full-opacity slides.
    ctx.saveGState()
    let scale: CGFloat = small ? 10.6 : 8.75
    let origin: CGFloat = 512 - 32 * scale
    ctx.translateBy(x: origin, y: origin + (small ? 8 : 6))
    ctx.scaleBy(x: scale, y: scale)

    let s1 = roundedRect(CGRect(x: 6, y: 34, width: 14, height: 22), 4)
    let s2 = roundedRect(CGRect(x: 25, y: 23, width: 14, height: 33), 4)
    let leaf = leafPath()

    // Soft shadow under the slides, and a green bloom under the leaf.
    if !small {
        ctx.saveGState()
        ctx.setShadow(offset: CGSize(width: 0, height: 1.2), blur: 3, color: color(0x000000, 0.55))
        ctx.addPath(s1); ctx.addPath(s2); ctx.setFillColor(color(0x000000, 0.9)); ctx.fillPath()
        ctx.restoreGState()
        ctx.saveGState()
        ctx.setShadow(offset: CGSize(width: 0, height: 0), blur: 9, color: color(0x4ADE80, 0.55))
        ctx.addPath(leaf); ctx.setFillColor(color(0x4ADE80)); ctx.fillPath()
        ctx.restoreGState()
    }

    fill(ctx, s1, gradient([(0xFFFFFF, small ? 0.55 : 0.50, 0), (0xFFFFFF, small ? 0.45 : 0.36, 1)]), top: 34, bottom: 56)
    fill(ctx, s2, gradient([(0xFFFFFF, small ? 0.85 : 0.82, 0), (0xFFFFFF, small ? 0.75 : 0.66, 1)]), top: 23, bottom: 56)
    fill(ctx, leaf, gradient([(0x86EFAC, 1, 0), (0x4ADE80, 1, 0.45), (0x22C55E, 1, 1)]), top: 8, bottom: 56)

    if !small {
        // Thin top highlight on each shape.
        ctx.saveGState()
        ctx.setLineWidth(0.5)
        for (path, alpha) in [(s1, 0.25), (s2, 0.35), (leaf, 0.45)] as [(CGPath, CGFloat)] {
            ctx.saveGState()
            ctx.addPath(path); ctx.clip()
            ctx.addPath(path); ctx.replacePathWithStrokedPath(); ctx.clip()
            let box = path.boundingBox
            ctx.drawLinearGradient(gradient([(0xFFFFFF, alpha, 0), (0xFFFFFF, 0, 0.25)]),
                                   start: CGPoint(x: 0, y: box.minY), end: CGPoint(x: 0, y: box.maxY), options: [])
            ctx.restoreGState()
        }
        ctx.restoreGState()
    }
    ctx.restoreGState()
}

func png(pixels: Int) -> Data {
    let ctx = CGContext(data: nil, width: pixels, height: pixels, bitsPerComponent: 8, bytesPerRow: 0, space: rgb,
                        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    ctx.setAllowsAntialiasing(true)
    ctx.setShouldAntialias(true)
    ctx.interpolationQuality = .high
    let s = CGFloat(pixels) / 1024
    ctx.translateBy(x: 0, y: CGFloat(pixels))
    ctx.scaleBy(x: s, y: -s)
    draw(ctx, small: pixels <= 32)
    let data = NSMutableData()
    let dest = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil)!
    CGImageDestinationAddImage(dest, ctx.makeImage()!, nil)
    CGImageDestinationFinalize(dest)
    return data as Data
}

var images: [[String: String]] = []
for base in [16, 32, 128, 256, 512] {
    for scale in [1, 2] {
        let name = "icon_\(base)x\(base)\(scale == 2 ? "@2x" : "").png"
        try png(pixels: base * scale).write(to: outDir.appendingPathComponent(name))
        images.append(["idiom": "mac", "size": "\(base)x\(base)", "scale": "\(scale)x", "filename": name])
    }
}
let contents: [String: Any] = ["images": images, "info": ["version": 1, "author": "xcode"]]
try JSONSerialization.data(withJSONObject: contents, options: [.prettyPrinted, .sortedKeys])
    .write(to: outDir.appendingPathComponent("Contents.json"))
print("wrote \(images.count) icons to \(outDir.path)")
