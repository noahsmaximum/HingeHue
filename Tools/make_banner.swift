// Renders the README banner. Usage: swift make_banner.swift <out.png>
import AppKit

let out = URL(fileURLWithPath: CommandLine.arguments[1])
let scale: CGFloat = 2
let W: CGFloat = 1280, H: CGFloat = 400

let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(W * scale), pixelsHigh: Int(H * scale),
                           bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                           colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
rep.size = NSSize(width: W, height: H)
NSGraphicsContext.saveGraphicsState()
NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
let ctx = NSGraphicsContext.current!.cgContext

// Background: deep near-black with a soft vignette.
let bg = CGRect(x: 0, y: 0, width: W, height: H)
let card = CGPath(roundedRect: bg, cornerWidth: 28, cornerHeight: 28, transform: nil)
ctx.addPath(card)
ctx.clip()
ctx.setFillColor(NSColor(red: 0.055, green: 0.055, blue: 0.075, alpha: 1).cgColor)
ctx.fill(bg)

let hinge = CGPoint(x: 330, y: 92)
let rayLength: CGFloat = 560

// Hue fan: one thin wedge per degree of lid travel, colored by the hue that angle produces.
let maxLid: CGFloat = 150
let base = NSColor(red: 0.055, green: 0.055, blue: 0.075, alpha: 1)
for i in 0..<Int(maxLid * 4) {
    let deg0 = CGFloat(i) / 4
    let a0 = deg0 * .pi / 180, a1 = (deg0 + 0.25) * .pi / 180 + 0.002
    ctx.move(to: hinge)
    ctx.addArc(center: hinge, radius: rayLength, startAngle: a0, endAngle: a1, clockwise: false)
    ctx.closePath()
    let hue = (deg0 / maxLid * 0.85 + 0.55).truncatingRemainder(dividingBy: 1)
    // Taper both ends of the fan into the background instead of a hard edge.
    let edge = min(deg0 / 12, (maxLid - deg0) / 40, 1)
    let color = NSColor(hue: hue, saturation: 0.75, brightness: 1, alpha: 1).blended(withFraction: 1 - edge, of: base)!
    ctx.setFillColor(color.cgColor)
    ctx.fillPath()
}

// Fade the fan out radially so it glows from the hinge rather than ending in a hard edge.
let fade = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: [
    NSColor(red: 0.055, green: 0.055, blue: 0.075, alpha: 0).cgColor,
    NSColor(red: 0.055, green: 0.055, blue: 0.075, alpha: 0.55).cgColor,
    NSColor(red: 0.055, green: 0.055, blue: 0.075, alpha: 1).cgColor,
] as CFArray, locations: [0, 0.45, 0.92])!
ctx.drawRadialGradient(fade, startCenter: hinge, startRadius: 0, endCenter: hinge, endRadius: rayLength, options: [.drawsAfterEndLocation])

// Left-side darkening behind the text column.
let textShade = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: [
    NSColor(red: 0.055, green: 0.055, blue: 0.075, alpha: 0).cgColor,
    NSColor(red: 0.055, green: 0.055, blue: 0.075, alpha: 0.9).cgColor,
] as CFArray, locations: [0, 1])!
ctx.drawLinearGradient(textShade, start: CGPoint(x: 560, y: 0), end: CGPoint(x: 760, y: 0), options: [.drawsAfterEndLocation])

// Angle tick marks along an arc.
ctx.setStrokeColor(NSColor.white.withAlphaComponent(0.35).cgColor)
ctx.setLineWidth(1.5)
for deg in stride(from: 0, through: 150, by: 10) {
    let a = CGFloat(deg) * .pi / 180
    let r0: CGFloat = 132, r1: CGFloat = deg % 30 == 0 ? 146 : 140
    ctx.move(to: CGPoint(x: hinge.x + r0 * cos(a), y: hinge.y + r0 * sin(a)))
    ctx.addLine(to: CGPoint(x: hinge.x + r1 * cos(a), y: hinge.y + r1 * sin(a)))
}
ctx.strokePath()

// Laptop side view: base and lid at 112°.
ctx.setLineCap(.round)
ctx.setShadow(offset: .zero, blur: 18, color: NSColor.black.withAlphaComponent(0.6).cgColor)
ctx.setStrokeColor(NSColor.white.cgColor)
ctx.setLineWidth(14)
ctx.move(to: hinge)
ctx.addLine(to: CGPoint(x: hinge.x + 250, y: hinge.y))
ctx.strokePath()
let lid: CGFloat = 112 * .pi / 180
ctx.move(to: hinge)
ctx.addLine(to: CGPoint(x: hinge.x + 250 * cos(lid), y: hinge.y + 250 * sin(lid)))
ctx.strokePath()
ctx.setShadow(offset: .zero, blur: 0, color: nil)

// Angle arc between base and lid.
ctx.setStrokeColor(NSColor.white.withAlphaComponent(0.9).cgColor)
ctx.setLineWidth(4)
ctx.addArc(center: hinge, radius: 92, startAngle: 0.12, endAngle: lid - 0.12, clockwise: false)
ctx.strokePath()

// Text column.
func draw(_ text: String, at point: CGPoint, font: NSFont, color: NSColor, kern: CGFloat = 0) {
    let attrs: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: color, .kern: kern]
    NSAttributedString(string: text, attributes: attrs).draw(at: point)
}

let textX: CGFloat = 720
draw("HingeHue", at: CGPoint(x: textX, y: 200),
     font: .systemFont(ofSize: 96, weight: .bold), color: .white, kern: -2)
draw("Your MacBook's hinge is a color dial.", at: CGPoint(x: textX + 4, y: 158),
     font: .systemFont(ofSize: 28, weight: .medium), color: NSColor.white.withAlphaComponent(0.85))
draw("Lid angle  →  wallpaper hue, live.  A macOS menu bar app.", at: CGPoint(x: textX + 4, y: 120),
     font: .systemFont(ofSize: 19, weight: .regular), color: NSColor.white.withAlphaComponent(0.5))

// Hue strip under the text.
let stripRect = CGRect(x: textX + 4, y: 92, width: 470, height: 5)
let stripPath = CGPath(roundedRect: stripRect, cornerWidth: 2.5, cornerHeight: 2.5, transform: nil)
ctx.saveGState()
ctx.addPath(stripPath)
ctx.clip()
let stripColors = (0...12).map { NSColor(hue: CGFloat($0) / 12, saturation: 0.75, brightness: 1, alpha: 1).cgColor }
let strip = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: stripColors as CFArray, locations: nil)!
ctx.drawLinearGradient(strip, start: CGPoint(x: stripRect.minX, y: 0), end: CGPoint(x: stripRect.maxX, y: 0), options: [])
ctx.restoreGState()

NSGraphicsContext.restoreGraphicsState()
try! rep.representation(using: .png, properties: [:])!.write(to: out)
print("Wrote \(out.path)")
