// Draws the ToddTV app icon at every size macOS needs and writes the AppIcon set.
// Usage: swift mac/scripts/make-icon.swift [output .appiconset folder]
// Default output: mac/ToddTV/Assets.xcassets/AppIcon.appiconset, found from this script's own folder.
import AppKit
import CoreGraphics

func color(_ hex: UInt32, _ alpha: CGFloat = 1) -> CGColor {
    CGColor(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255,
            blue: CGFloat(hex & 0xFF) / 255, alpha: alpha)
}

func linearGradient(_ context: CGContext, in path: CGPath, colors: [CGColor], from start: CGPoint, to end: CGPoint) {
    context.saveGState()
    context.addPath(path)
    context.clip()
    let gradient = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB), colors: colors as CFArray, locations: nil)!
    context.drawLinearGradient(gradient, start: start, end: end, options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
    context.restoreGState()
}

/// Draws the icon on a 1024-point canvas (origin bottom left), following Apple's macOS icon grid:
/// an 824-point rounded square with a 100-point margin and a soft shadow.
func drawIcon(in context: CGContext) {
    let tile = CGRect(x: 100, y: 100, width: 824, height: 824)
    let tilePath = CGPath(roundedRect: tile, cornerWidth: 185, cornerHeight: 185, transform: nil)

    context.saveGState()
    context.setShadow(offset: CGSize(width: 0, height: -12), blur: 28, color: color(0x000000, 0.45))
    context.addPath(tilePath)
    context.setFillColor(color(0x16171C))
    context.fillPath()
    context.restoreGState()
    linearGradient(context, in: tilePath, colors: [color(0x2C2F38), color(0x101115)],
                   from: CGPoint(x: 512, y: 924), to: CGPoint(x: 512, y: 100))

    // A faint teal glow behind the set.
    context.saveGState()
    context.addPath(tilePath)
    context.clip()
    let glow = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB),
                          colors: [color(0x21D0B2, 0.28), color(0x21D0B2, 0)] as CFArray, locations: [0, 1])!
    context.drawRadialGradient(glow, startCenter: CGPoint(x: 512, y: 470), startRadius: 0,
                               endCenter: CGPoint(x: 512, y: 470), endRadius: 430, options: [])
    context.restoreGState()

    let light = color(0xF2F2F7)

    // Antennas.
    context.saveGState()
    context.setStrokeColor(light)
    context.setLineWidth(24)
    context.setLineCap(.round)
    context.move(to: CGPoint(x: 512, y: 684)); context.addLine(to: CGPoint(x: 404, y: 792))
    context.move(to: CGPoint(x: 512, y: 684)); context.addLine(to: CGPoint(x: 620, y: 792))
    context.strokePath()
    context.setFillColor(light)
    for x in [404.0, 620.0] {
        context.fillEllipse(in: CGRect(x: x - 22, y: 792 - 22, width: 44, height: 44))
    }
    context.restoreGState()

    // Stand.
    context.setFillColor(light)
    context.addPath(CGPath(roundedRect: CGRect(x: 412, y: 214, width: 200, height: 30), cornerWidth: 15, cornerHeight: 15, transform: nil))
    context.fillPath()

    // Body (light bezel) and screen (accent gradient).
    let body = CGRect(x: 204, y: 258, width: 616, height: 430)
    context.saveGState()
    context.setShadow(offset: CGSize(width: 0, height: -10), blur: 24, color: color(0x000000, 0.35))
    context.addPath(CGPath(roundedRect: body, cornerWidth: 72, cornerHeight: 72, transform: nil))
    context.setFillColor(light)
    context.fillPath()
    context.restoreGState()

    let screen = body.insetBy(dx: 34, dy: 34)
    let screenPath = CGPath(roundedRect: screen, cornerWidth: 44, cornerHeight: 44, transform: nil)
    linearGradient(context, in: screenPath, colors: [color(0x2BE0C2), color(0x1BAE96), color(0x2F7FE0)],
                   from: CGPoint(x: screen.minX, y: screen.maxY), to: CGPoint(x: screen.maxX, y: screen.minY))
    // A soft sheen on the top half of the screen.
    linearGradient(context, in: screenPath, colors: [color(0xFFFFFF, 0.18), color(0xFFFFFF, 0)],
                   from: CGPoint(x: 512, y: screen.maxY), to: CGPoint(x: 512, y: screen.midY))

    // Play symbol, with rounded corners.
    let play = CGMutablePath()
    play.move(to: CGPoint(x: 466, y: 393))
    play.addLine(to: CGPoint(x: 466, y: 553))
    play.addLine(to: CGPoint(x: 600, y: 473))
    play.closeSubpath()
    context.saveGState()
    context.setShadow(offset: CGSize(width: 0, height: -4), blur: 10, color: color(0x000000, 0.25))
    context.beginTransparencyLayer(auxiliaryInfo: nil)  // one shadow for the fill and the rounded outline together
    context.addPath(play)
    context.setFillColor(color(0xFFFFFF))
    context.setStrokeColor(color(0xFFFFFF))
    context.setLineWidth(30)
    context.setLineJoin(.round)
    context.drawPath(using: .fillStroke)
    context.endTransparencyLayer()
    context.restoreGState()
}

func png(pixels: Int) -> Data {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels, bitsPerSample: 8,
                               samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                               bytesPerRow: 0, bitsPerPixel: 0)!
    let graphics = NSGraphicsContext(bitmapImageRep: rep)!
    let context = graphics.cgContext
    context.interpolationQuality = .high
    context.scaleBy(x: CGFloat(pixels) / 1024, y: CGFloat(pixels) / 1024)
    drawIcon(in: context)
    graphics.flushGraphics()
    return rep.representation(using: .png, properties: [:])!
}

let scriptFolder = URL(fileURLWithPath: CommandLine.arguments[0]).standardizedFileURL.deletingLastPathComponent()
let output = CommandLine.arguments.count > 1
    ? URL(fileURLWithPath: CommandLine.arguments[1])
    : scriptFolder.appendingPathComponent("../ToddTV/Assets.xcassets/AppIcon.appiconset").standardizedFileURL
try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)

var images: [[String: String]] = []
for points in [16, 32, 128, 256, 512] {
    for scale in [1, 2] {
        let name = "icon_\(points)x\(points)\(scale == 2 ? "@2x" : "").png"
        try png(pixels: points * scale).write(to: output.appendingPathComponent(name))
        images.append(["idiom": "mac", "size": "\(points)x\(points)", "scale": "\(scale)x", "filename": name])
    }
}
let contents: [String: Any] = ["images": images, "info": ["author": "xcode", "version": 1]]
let json = try JSONSerialization.data(withJSONObject: contents, options: [.prettyPrinted, .sortedKeys])
try json.write(to: output.appendingPathComponent("Contents.json"))
print("Wrote \(images.count) icon images to \(output.path)")
