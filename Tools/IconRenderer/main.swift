// Renders the app icon as an .iconset (all macOS sizes) with CoreGraphics.
// Usage: icon-renderer <output.iconset directory>
//
// Design: rounded-square body with an indigo-to-cyan gradient, a soft glow,
// sound-wave arcs radiating both ways ("anywhere"), and a white microphone.
// Everything is drawn on a 1024 x 1024 canvas and scaled per size.

import CoreGraphics
import Foundation
import ImageIO

let canvas: CGFloat = 1024
let micCenter = CGPoint(x: 512, y: 596)  // center of the mic capsule

func color(_ hex: UInt32, _ alpha: CGFloat = 1) -> CGColor {
    CGColor(
        srgbRed: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255,
        blue: CGFloat(hex & 0xFF) / 255, alpha: alpha)
}

func gradient(_ stops: [(CGColor, CGFloat)]) -> CGGradient {
    CGGradient(
        colorsSpace: CGColorSpace(name: CGColorSpace.sRGB)!,
        colors: stops.map { $0.0 } as CFArray,
        locations: stops.map { $0.1 })!
}

/// Rounded square with squircle-like corners, close to the macOS icon shape.
/// Each corner is one cubic curve. k = 0.5523 would be a circular arc; a
/// larger radius with a larger k starts the bend earlier but keeps the
/// corner tight, which reads as a "continuous" corner.
func bodyPath() -> CGPath {
    let rect = CGRect(x: 100, y: 100, width: 824, height: 824)
    let r: CGFloat = 230
    let k: CGFloat = 0.66
    let p = CGMutablePath()
    let (minX, minY, maxX, maxY) = (rect.minX, rect.minY, rect.maxX, rect.maxY)
    p.move(to: CGPoint(x: minX + r, y: minY))
    p.addLine(to: CGPoint(x: maxX - r, y: minY))
    p.addCurve(
        to: CGPoint(x: maxX, y: minY + r),
        control1: CGPoint(x: maxX - r * (1 - k), y: minY),
        control2: CGPoint(x: maxX, y: minY + r * (1 - k)))
    p.addLine(to: CGPoint(x: maxX, y: maxY - r))
    p.addCurve(
        to: CGPoint(x: maxX - r, y: maxY),
        control1: CGPoint(x: maxX, y: maxY - r * (1 - k)),
        control2: CGPoint(x: maxX - r * (1 - k), y: maxY))
    p.addLine(to: CGPoint(x: minX + r, y: maxY))
    p.addCurve(
        to: CGPoint(x: minX, y: maxY - r),
        control1: CGPoint(x: minX + r * (1 - k), y: maxY),
        control2: CGPoint(x: minX, y: maxY - r * (1 - k)))
    p.addLine(to: CGPoint(x: minX, y: minY + r))
    p.addCurve(
        to: CGPoint(x: minX + r, y: minY),
        control1: CGPoint(x: minX, y: minY + r * (1 - k)),
        control2: CGPoint(x: minX + r * (1 - k), y: minY))
    p.closeSubpath()
    return p
}

func drawIcon(in ctx: CGContext, pixelSize: Int) {
    let small = pixelSize <= 32
    let body = bodyPath()

    // Soft drop shadow under the body.
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -14), blur: 34, color: color(0x000000, 0.35))
    ctx.addPath(body)
    ctx.setFillColor(color(0x3A2FB8))
    ctx.fillPath()
    ctx.restoreGState()

    // Body gradient: violet-indigo (top-left) to cyan (bottom-right).
    ctx.saveGState()
    ctx.addPath(body)
    ctx.clip()
    ctx.drawLinearGradient(
        gradient([(color(0x6B4BFF), 0), (color(0x4A5BF0), 0.45), (color(0x19B9E6), 1)]),
        start: CGPoint(x: 160, y: 900), end: CGPoint(x: 870, y: 120), options: [])

    // Glow behind the microphone.
    ctx.drawRadialGradient(
        gradient([(color(0xFFFFFF, 0.30), 0), (color(0xFFFFFF, 0), 1)]),
        startCenter: micCenter, startRadius: 0, endCenter: micCenter, endRadius: 420, options: [])

    // Glossy top highlight.
    ctx.drawLinearGradient(
        gradient([(color(0xFFFFFF, 0.22), 0), (color(0xFFFFFF, 0), 1)]),
        start: CGPoint(x: 512, y: 924), end: CGPoint(x: 512, y: 560), options: [])
    ctx.restoreGState()

    // Hairline inner border for definition on light backgrounds.
    ctx.saveGState()
    ctx.addPath(body)
    ctx.setStrokeColor(color(0xFFFFFF, 0.18))
    ctx.setLineWidth(4)
    ctx.strokePath()
    ctx.restoreGState()

    // Sound waves on both sides of the capsule.
    let stroke: CGFloat = small ? 52 : 36
    ctx.saveGState()
    ctx.setLineCap(.round)
    ctx.setLineWidth(stroke)
    let waves: [(radius: CGFloat, halfAngle: CGFloat, alpha: CGFloat)] =
        small ? [(258, 32, 0.95)] : [(250, 34, 0.95), (332, 36, 0.55)]
    for wave in waves {
        ctx.setStrokeColor(color(0xFFFFFF, wave.alpha))
        let a = wave.halfAngle * .pi / 180
        ctx.addArc(center: micCenter, radius: wave.radius, startAngle: -a, endAngle: a, clockwise: false)
        ctx.strokePath()
        ctx.addArc(center: micCenter, radius: wave.radius, startAngle: .pi - a, endAngle: .pi + a, clockwise: false)
        ctx.strokePath()
    }
    ctx.restoreGState()

    // Microphone glyph with a soft shadow for depth.
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -10), blur: 26, color: color(0x1B1060, 0.35))
    ctx.beginTransparencyLayer(auxiliaryInfo: nil)

    let capsule = CGPath(
        roundedRect: CGRect(x: 420, y: 436, width: 184, height: 320), cornerWidth: 92, cornerHeight: 92,
        transform: nil)
    ctx.saveGState()
    ctx.addPath(capsule)
    ctx.clip()
    ctx.drawLinearGradient(
        gradient([(color(0xFFFFFF), 0), (color(0xE4E8FF), 1)]),
        start: CGPoint(x: 512, y: 756), end: CGPoint(x: 512, y: 436), options: [])
    if !small {
        // Grille lines on the capsule.
        ctx.setStrokeColor(color(0x5A4FE0, 0.16))
        ctx.setLineWidth(10)
        ctx.setLineCap(.round)
        for y in stride(from: CGFloat(560), through: 680, by: 40) {
            ctx.move(to: CGPoint(x: 466, y: y))
            ctx.addLine(to: CGPoint(x: 558, y: y))
        }
        ctx.strokePath()
    }
    ctx.restoreGState()

    ctx.setStrokeColor(color(0xFFFFFF))
    ctx.setLineWidth(small ? 44 : 34)
    ctx.setLineCap(.round)
    // U-shaped holder.
    ctx.addArc(center: CGPoint(x: 512, y: 556), radius: 170, startAngle: .pi, endAngle: 2 * .pi, clockwise: false)
    ctx.strokePath()
    // Stem and base.
    ctx.move(to: CGPoint(x: 512, y: 386))
    ctx.addLine(to: CGPoint(x: 512, y: 300))
    ctx.move(to: CGPoint(x: 436, y: 300))
    ctx.addLine(to: CGPoint(x: 588, y: 300))
    ctx.strokePath()

    ctx.endTransparencyLayer()
    ctx.restoreGState()
}

func renderPNG(pixelSize: Int, to url: URL) throws {
    guard
        let ctx = CGContext(
            data: nil, width: pixelSize, height: pixelSize, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
    else { throw NSError(domain: "icon", code: 1) }
    ctx.interpolationQuality = .high
    ctx.setShouldAntialias(true)
    ctx.scaleBy(x: CGFloat(pixelSize) / canvas, y: CGFloat(pixelSize) / canvas)
    drawIcon(in: ctx, pixelSize: pixelSize)

    guard let image = ctx.makeImage(),
        let destination = CGImageDestinationCreateWithURL(url as CFURL, "public.png" as CFString, 1, nil)
    else { throw NSError(domain: "icon", code: 2) }
    CGImageDestinationAddImage(destination, image, nil)
    guard CGImageDestinationFinalize(destination) else { throw NSError(domain: "icon", code: 3) }
}

let arguments = CommandLine.arguments
guard arguments.count == 2 else {
    FileHandle.standardError.write("usage: icon-renderer <output.iconset>\n".data(using: .utf8)!)
    exit(2)
}
let outputDirectory = URL(fileURLWithPath: arguments[1], isDirectory: true)
try FileManager.default.createDirectory(at: outputDirectory, withIntermediateDirectories: true)

// (point size, scale) pairs required by iconutil.
let variants: [(Int, Int)] = [(16, 1), (16, 2), (32, 1), (32, 2), (128, 1), (128, 2), (256, 1), (256, 2), (512, 1), (512, 2)]
for (points, scale) in variants {
    let suffix = scale == 1 ? "" : "@\(scale)x"
    let name = "icon_\(points)x\(points)\(suffix).png"
    try renderPNG(pixelSize: points * scale, to: outputDirectory.appendingPathComponent(name))
}
print("Wrote \(variants.count) PNGs to \(outputDirectory.path)")
