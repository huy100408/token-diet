// Draws the app icon: Byte chomping a golden token block. Run: swift scripts/generate-icon.swift
import Foundation
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers

let p3 = CGColorSpace(name: CGColorSpace.displayP3)!
let srgb = CGColorSpace(name: CGColorSpace.sRGB)!

func color(_ hex: Int, _ alpha: CGFloat = 1) -> CGColor {
    CGColor(colorSpace: srgb, components: [CGFloat(hex >> 16 & 255) / 255, CGFloat(hex >> 8 & 255) / 255,
                                          CGFloat(hex & 255) / 255, alpha])!
}

func gradient(_ stops: [(Int, CGFloat, CGFloat)]) -> CGGradient {
    CGGradient(colorsSpace: p3, colors: stops.map { color($0.0, $0.1) } as CFArray, locations: stops.map { $0.2 })!
}

func rounded(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat, _ r: CGFloat) -> CGPath {
    CGPath(roundedRect: CGRect(x: x, y: y, width: w, height: h), cornerWidth: r, cornerHeight: r, transform: nil)
}

func circle(_ x: CGFloat, _ y: CGFloat, _ r: CGFloat) -> CGPath {
    CGPath(ellipseIn: CGRect(x: x - r, y: y - r, width: r * 2, height: r * 2), transform: nil)
}

func polyline(_ points: [(CGFloat, CGFloat)]) -> CGPath {
    let path = CGMutablePath()
    path.addLines(between: points.map { CGPoint(x: $0.0, y: $0.1) })
    return path
}

func polygon(_ points: [(CGFloat, CGFloat)]) -> CGPath {
    let path = CGMutablePath()
    path.addLines(between: points.map { CGPoint(x: $0.0, y: $0.1) })
    path.closeSubpath()
    return path
}

extension CGContext {
    func fill(_ path: CGPath, _ c: CGColor) {
        addPath(path); setFillColor(c); fillPath()
    }
    /// Vertical gradient clipped to the path.
    func fill(_ path: CGPath, top: Int, bottom: Int) {
        let box = path.boundingBox
        saveGState(); addPath(path); clip()
        drawLinearGradient(gradient([(top, 1, 0), (bottom, 1, 1)]), start: CGPoint(x: box.midX, y: box.minY),
                           end: CGPoint(x: box.midX, y: box.maxY), options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
        restoreGState()
    }
    func stroke(_ path: CGPath, _ c: CGColor, _ width: CGFloat) {
        addPath(path); setStrokeColor(c); setLineWidth(width); setLineCap(.round); setLineJoin(.round); strokePath()
    }
    func glow(_ x: CGFloat, _ y: CGFloat, _ radius: CGFloat, _ hex: Int, _ alpha: CGFloat) {
        drawRadialGradient(gradient([(hex, alpha, 0), (hex, alpha * 0.35, 0.5), (hex, 0, 1)]),
                           startCenter: CGPoint(x: x, y: y), startRadius: 0,
                           endCenter: CGPoint(x: x, y: y), endRadius: radius, options: [])
    }
    /// Shadow offsets and blur ignore the CTM, so scale them by hand. Positive dy is downwards.
    func shadowed(_ c: CGColor, blur: CGFloat, dy: CGFloat = 0, _ draw: () -> Void) {
        let scale = CGFloat(width) / 1024
        saveGState()
        setShadow(offset: CGSize(width: 0, height: -dy * scale), blur: blur * scale, color: c)
        beginTransparencyLayer(auxiliaryInfo: nil)
        draw()
        endTransparencyLayer()
        restoreGState()
    }
}

func backdrop(_ g: CGContext) {
    g.drawRadialGradient(gradient([(0x1C7A59, 1, 0), (0x0B3D2E, 1, 0.42), (0x020706, 1, 1)]),
                         startCenter: CGPoint(x: 512, y: 440), startRadius: 0,
                         endCenter: CGPoint(x: 512, y: 440), endRadius: 750,
                         options: [.drawsAfterEndLocation])
}

// MARK: - Full art (1024 grid, y down)

func drawFull(_ g: CGContext) {
    backdrop(g)
    g.glow(512, 500, 470, 0x5CF2B8, 0.20)
    g.fill(CGPath(ellipseIn: CGRect(x: 230, y: 878, width: 564, height: 72), transform: nil), color(0x000000, 0.45))

    // Antennae
    for (base, tip) in [(CGPoint(x: 408, y: 215), CGPoint(x: 342, y: 98)), (CGPoint(x: 616, y: 215), CGPoint(x: 682, y: 98))] {
        let stem = CGMutablePath()
        stem.move(to: base)
        stem.addQuadCurve(to: tip, control: CGPoint(x: base.x + (tip.x - base.x) * 0.1, y: tip.y + 25))
        g.stroke(stem, color(0x56806F), 32)
        g.glow(tip.x, tip.y, 92, 0x5CF2B8, 0.55)
        g.fill(circle(tip.x, tip.y, 36), top: 0xC4FFE8, bottom: 0x2FD39A)
        g.fill(circle(tip.x - 11, tip.y - 12, 9), color(0xFFFFFF, 0.9))
    }

    // Body with a soft lighter rim
    let body = rounded(222, 164, 580, 748, 282)
    g.shadowed(color(0x000000, 0.55), blur: 48, dy: 20) { g.fill(body, color(0x0E1513)) }
    g.saveGState()
    g.addPath(body); g.clip()
    g.drawRadialGradient(gradient([(0x23342E, 1, 0), (0x0E1513, 1, 0.75), (0x0A100F, 1, 1)]),
                         startCenter: CGPoint(x: 420, y: 270), startRadius: 0,
                         endCenter: CGPoint(x: 512, y: 520), endRadius: 500, options: [.drawsAfterEndLocation])
    g.shadowed(color(0x8FE8C8, 0.75), blur: 34) { g.stroke(body, color(0x6FBFA2), 14) }
    g.restoreGState()
    // Eyes
    for x in [CGFloat(391), 633] {
        g.fill(circle(x, 394, 112), color(0x050908))
        g.shadowed(color(0x5CF2B8, 0.7), blur: 38) { g.fill(circle(x, 394, 98), color(0x5CF2B8)) }
        g.fill(circle(x, 394, 98), top: 0xB5FFE2, bottom: 0x3BDDA2)
        let pupil = x < 512 ? x + 5 : x - 5
        g.fill(circle(pupil, 416, 55), color(0x07110E))
        g.fill(circle(pupil - 19, 393, 21), color(0xFFFFFF))
        g.fill(circle(pupil + 22, 437, 9), color(0xFFFFFF, 0.85))
    }

    // Mouth cavity
    let mouth = rounded(256, 540, 512, 270, 70)
    g.fill(mouth, color(0x020504))
    g.saveGState()
    g.addPath(mouth); g.clip()
    g.glow(512, 668, 290, 0xFFB52E, 0.6)
    g.restoreGState()

    // Open mouth reaches the corners of the head, so no rim shows between block and jaw
    g.saveGState()
    g.addPath(body); g.clip()
    g.fill(rounded(200, 690, 624, 110, 0), color(0x020504))
    g.restoreGState()

    token(g)

    let columns: [CGFloat] = [278, 398, 518, 638]
    // Tooth tips sit a fixed depth inside the tilted block's top and bottom edges.
    let topTip: (CGFloat) -> CGFloat = { 642 - ($0 + 54 - 512) * 0.0752 }
    let bottomTip: (CGFloat) -> CGFloat = { 710 - ($0 + 54 - 512) * 0.0752 }
    // Upper teeth hang from a mint gum that matches the jaw
    for x in columns { g.fill(rounded(x, 530, 108, topTip(x) - 530, 30), top: 0xC4DCD3, bottom: 0xFFFFFF) }
    g.shadowed(color(0x000000, 0.45), blur: 16, dy: 8) {
        g.fill(rounded(250, 514, 524, 44, 22), top: 0x8CFFD2, bottom: 0x2FC590)
    }
    // Lower teeth bite up into the block
    for x in columns { g.fill(rounded(x, bottomTip(x), 108, 120, 30), top: 0xFFFFFF, bottom: 0xB4D2C7) }

    // Gold closes over each tooth tip: repaint the block inside a jagged clip, then darken the broken edge.
    for x in columns {
        for (tip, dir) in [(topTip(x), CGFloat(-1)), (bottomTip(x), 1)] {
            let jag: [(CGFloat, CGFloat)] = [(-5, 4), (22, 34), (44, 16), (72, 40), (90, 18), (113, 4)]
            let points = jag.map { (x + $0.0, tip + dir * $0.1 - ($0.0 - 54) * 0.075) }
            let region = polyline(points).mutableCopy()!
            region.addLine(to: CGPoint(x: x + 113, y: tip - dir * 16))
            region.addLine(to: CGPoint(x: x - 5, y: tip - dir * 16))
            region.closeSubpath()
            g.saveGState()
            g.addPath(region); g.clip()
            token(g, body: false)
            g.restoreGState()
            g.stroke(polyline(points), color(0x6B3F02), 11)
            g.saveGState()
            g.translateBy(x: 0, y: dir * -9)
            g.stroke(polyline(points), color(0xFFF0B8, 0.9), 5)
            g.restoreGState()
        }
    }

    // Jaw plate
    let jaw = CGMutablePath()
    jaw.move(to: CGPoint(x: 232, y: 762))
    jaw.addLine(to: CGPoint(x: 792, y: 762))
    jaw.addArc(tangent1End: CGPoint(x: 834, y: 762), tangent2End: CGPoint(x: 806, y: 866), radius: 36)
    jaw.addArc(tangent1End: CGPoint(x: 790, y: 920), tangent2End: CGPoint(x: 690, y: 920), radius: 74)
    jaw.addArc(tangent1End: CGPoint(x: 234, y: 920), tangent2End: CGPoint(x: 214, y: 850), radius: 74)
    jaw.addArc(tangent1End: CGPoint(x: 190, y: 762), tangent2End: CGPoint(x: 260, y: 762), radius: 36)
    jaw.closeSubpath()
    g.shadowed(color(0x000000, 0.6), blur: 30, dy: 14) { g.fill(jaw, color(0x5CF2B8)) }
    g.fill(jaw, top: 0x8CFFD2, bottom: 0x21AD7C)
    g.fill(rounded(250, 775, 524, 14, 7), color(0xFFFFFF, 0.55))

    // Hinge bolts
    for x in [CGFloat(240), 784] {
        g.shadowed(color(0x000000, 0.55), blur: 14, dy: 7) { g.fill(circle(x, 840, 40), color(0x2B3F38)) }
        g.fill(circle(x, 840, 40), top: 0x8FBBAA, bottom: 0x1D2C27)
        g.fill(circle(x, 840, 25), top: 0xD9FFF0, bottom: 0x4FAE8C)
        let hex = (0..<6).map { i in (x + 12 * cos(CGFloat(i) * .pi / 3), 840 + 12 * sin(CGFloat(i) * .pi / 3)) }
        g.fill(polygon(hex), color(0x14392C))
    }

    // Shards thrown off by the bite
    for (x, y, size, angle) in [(104.0, 548.0, 62.0, 0.4), (924, 508, 50, -0.5)] as [(CGFloat, CGFloat, CGFloat, CGFloat)] {
        g.saveGState()
        g.translateBy(x: x, y: y); g.rotate(by: angle)
        g.shadowed(color(0xFFC83D, 0.7), blur: 20) {
            g.fill(polygon([(-size / 2, -size / 3), (size / 2, -size / 2), (size / 4, size / 2)]), color(0xFFD256))
        }
        g.restoreGState()
    }
}

/// A golden block wider than the mouth, gripped like a dog holds a bone.
/// `body: false` repaints only the front face, without glow or shadow.
func token(_ g: CGContext, body: Bool = true) {
    g.saveGState()
    g.translateBy(x: 512, y: 668); g.rotate(by: -0.075)
    if body {
        g.glow(0, 0, 390, 0xFFC83D, 0.4)
        g.shadowed(color(0x000000, 0.6), blur: 34, dy: 14) {
            for depth in stride(from: CGFloat(34), through: 2, by: -2) {
                g.fill(rounded(-366 + depth, -74 - depth, 704, 164, 40), color(0xC4830C))
            }
            g.fill(rounded(-366, -74, 704, 164, 40), color(0xFFC83D))
        }
    }
    g.fill(rounded(-366, -74, 704, 164, 40), top: 0xFFE27C, bottom: 0xEFA417)
    g.fill(rounded(-334, -64, 640, 14, 7), color(0xFFF6D0, 0.8))
    g.restoreGState()
}

// MARK: - Small art (16 grid, pixel snapped for 16 and 32 px)

func drawSmall(_ g: CGContext, pixels: Int) {
    backdrop(g)
    g.saveGState()
    g.scaleBy(x: 64, y: 64)
    let big = pixels >= 32

    // Antennae
    for x in [CGFloat(4), 11] {
        if big { g.fill(rounded(x + 0.25, 1, 0.5, 1.5, 0), color(0x4E7A6B)) }
        g.fill(rounded(x, big ? 0.5 : 0, 1, 1, big ? 0.5 : 0), color(0x5CF2B8))
    }
    let body = rounded(2, 2, 12, 13.5, 5)
    g.fill(body, color(0x0E1513))
    g.saveGState(); g.addPath(body); g.clip()
    g.stroke(body, color(0x6FBFA2), big ? 0.8 : 1)
    g.restoreGState()

    // Eyes
    for x in [CGFloat(3.5), 8.5] {
        g.fill(rounded(x, 4, 4, 4, big ? 2 : 1.3), color(0x5CF2B8))
        let px = x < 8 ? x + 2 : x
        g.fill(rounded(px, 5.5, 2, 2, big ? 1 : 0), color(0x07110E))
        if big { g.fill(rounded(px, 5.5, 1, 1, 0.5), color(0xFFFFFF)) }
    }

    // Solid block in the mouth, wider than the head, with a fang at each side
    g.fill(rounded(2, 8.5, 12, 4, 0), color(0x020504))
    g.fill(rounded(1, 9, 14, 3, big ? 0.5 : 0), color(0xFFC83D))
    if big {
        g.fill(rounded(1.5, 9, 13, 0.5, 0), color(0xFFEDAF))
        for x in [CGFloat(4), 10.5] { g.fill(rounded(x, 8.5, 1.5, 2.5, 0.5), color(0xFFFFFF)) }
    }
    g.fill(rounded(2, 12, 12, 3.5, 1), color(0x5CF2B8))
    if big {
        for x in [CGFloat(2.5), 12] { g.fill(rounded(x, 12.5, 1.5, 1.5, 0.75), color(0x1D4A3A)) }
    }
    g.restoreGState()
}

// MARK: - Export

func render(_ pixels: Int) -> CGImage {
    let g = CGContext(data: nil, width: pixels, height: pixels, bitsPerComponent: 8, bytesPerRow: 0, space: p3,
                      bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
    g.interpolationQuality = .high
    g.translateBy(x: 0, y: CGFloat(pixels))
    g.scaleBy(x: CGFloat(pixels) / 1024, y: -CGFloat(pixels) / 1024)
    if pixels <= 32 { drawSmall(g, pixels: pixels) } else { drawFull(g) }
    return g.makeImage()!
}

func write(_ image: CGImage, to url: URL) throws {
    guard let out = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil) else {
        throw CocoaError(.fileWriteUnknown)
    }
    CGImageDestinationAddImage(out, image, nil)
    guard CGImageDestinationFinalize(out) else { throw CocoaError(.fileWriteUnknown) }
}

let repo = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
let resources = repo.appendingPathComponent("Resources")
let launchKit = repo.appendingPathComponent("launch-kit")
let iconset = FileManager.default.temporaryDirectory.appendingPathComponent("TokenDiet-\(UUID().uuidString)/AppIcon.iconset")
for dir in [resources, launchKit, iconset] {
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
}
for points in [16, 32, 128, 256, 512] {
    try write(render(points), to: iconset.appendingPathComponent("icon_\(points)x\(points).png"))
    try write(render(points * 2), to: iconset.appendingPathComponent("icon_\(points)x\(points)@2x.png"))
}
let iconutil = Process()
iconutil.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
iconutil.arguments = ["-c", "icns", iconset.path, "-o", resources.appendingPathComponent("AppIcon.icns").path]
try iconutil.run()
iconutil.waitUntilExit()
guard iconutil.terminationStatus == 0 else { exit(1) }
try write(render(240), to: launchKit.appendingPathComponent("ph-thumbnail.png"))

// Optional: `swift scripts/generate-icon.swift <dir>` also writes preview PNGs there.
if CommandLine.arguments.count > 1 {
    let previews = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
    try FileManager.default.createDirectory(at: previews, withIntermediateDirectories: true)
    for size in [1024, 128, 32, 16] {
        try write(render(size), to: previews.appendingPathComponent("\(size).png"))
    }
}
try FileManager.default.removeItem(at: iconset.deletingLastPathComponent())
print("wrote Resources/AppIcon.icns and launch-kit/ph-thumbnail.png")
