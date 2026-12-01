// Renders HingeHue's app icon into an .iconset folder. Usage: swift make_icon.swift <out.iconset>
import AppKit

let outDir = URL(fileURLWithPath: CommandLine.arguments[1])
try? FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)

func render(_ px: Int) -> Data {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: px, pixelsHigh: px, bitsPerSample: 8,
                               samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                               colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    let ctx = NSGraphicsContext.current!.cgContext
    let s = CGFloat(px)

    // Rounded-square body
    let inset = s * 0.1
    let body = CGRect(x: inset, y: inset, width: s - 2 * inset, height: s - 2 * inset)
    let shape = CGPath(roundedRect: body, cornerWidth: body.width * 0.225, cornerHeight: body.width * 0.225, transform: nil)
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -s * 0.01), blur: s * 0.03, color: NSColor.black.withAlphaComponent(0.35).cgColor)
    ctx.addPath(shape)
    ctx.setFillColor(NSColor.black.cgColor)
    ctx.fillPath()
    ctx.restoreGState()

    ctx.saveGState()
    ctx.addPath(shape)
    ctx.clip()
    // Hue wheel radiating from the hinge
    let hinge = CGPoint(x: s * 0.40, y: s * 0.30)
    let slices = 360
    for i in 0..<slices {
        let a0 = CGFloat(i) / CGFloat(slices) * 2 * .pi
        let a1 = CGFloat(i + 1) / CGFloat(slices) * 2 * .pi + 0.01
        ctx.move(to: hinge)
        ctx.addArc(center: hinge, radius: s * 1.5, startAngle: a0, endAngle: a1, clockwise: false)
        ctx.closePath()
        ctx.setFillColor(NSColor(hue: CGFloat(i) / CGFloat(slices), saturation: 0.72, brightness: 0.97, alpha: 1).cgColor)
        ctx.fillPath()
    }
    // Soft darkening toward the bottom for depth
    let shade = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(),
                           colors: [NSColor.black.withAlphaComponent(0.35).cgColor, NSColor.black.withAlphaComponent(0).cgColor] as CFArray,
                           locations: [0, 1])!
    ctx.drawLinearGradient(shade, start: CGPoint(x: 0, y: inset), end: CGPoint(x: 0, y: s * 0.6), options: [])
    ctx.restoreGState()

    // Laptop side view: base + lid opened to ~115°
    ctx.setStrokeColor(NSColor.white.cgColor)
    ctx.setLineCap(.round)
    ctx.setLineWidth(s * 0.06)
    let length = s * 0.40
    ctx.move(to: hinge)
    ctx.addLine(to: CGPoint(x: hinge.x + length, y: hinge.y))
    ctx.strokePath()
    let lidAngle = 115.0 * Double.pi / 180
    ctx.move(to: hinge)
    ctx.addLine(to: CGPoint(x: hinge.x + length * cos(lidAngle), y: hinge.y + length * sin(lidAngle)))
    ctx.strokePath()
    // Angle arc
    ctx.setLineWidth(s * 0.025)
    ctx.setStrokeColor(NSColor.white.withAlphaComponent(0.85).cgColor)
    ctx.addArc(center: hinge, radius: length * 0.42, startAngle: 0.15, endAngle: lidAngle - 0.15, clockwise: false)
    ctx.strokePath()

    NSGraphicsContext.restoreGraphicsState()
    return rep.representation(using: .png, properties: [:])!
}

for base in [16, 32, 128, 256, 512] {
    try! render(base).write(to: outDir.appendingPathComponent("icon_\(base)x\(base).png"))
    try! render(base * 2).write(to: outDir.appendingPathComponent("icon_\(base)x\(base)@2x.png"))
}
