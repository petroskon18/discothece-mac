// Draws the Discothēcē app icon on the macOS icon grid and writes an .iconset folder.
// Usage: swift scripts/make-icon.swift <out.iconset>   then   iconutil -c icns <out.iconset>
//
// The artwork is the Android icon (docs/brand/icon.svg, a 108-unit canvas): the D of Discothēcē
// as a record halfway out of its sleeve. Here it sits on a paper rounded-rect tile with the
// standard macOS icon margins and shadow.
import AppKit

let paper = NSColor(srgbRed: 0xF4 / 255, green: 0xEF / 255, blue: 0xE6 / 255, alpha: 1)
let ink = NSColor(srgbRed: 0x2A / 255, green: 0x24 / 255, blue: 0x20 / 255, alpha: 1)
let oxblood = NSColor(srgbRed: 0x7A / 255, green: 0x2E / 255, blue: 0x2A / 255, alpha: 1)
let brass = NSColor(srgbRed: 0xB0 / 255, green: 0x8D / 255, blue: 0x57 / 255, alpha: 1)

func drawIcon(in ctx: CGContext) {
    // macOS grid on a 1024 canvas: 824 pt tile, 100 pt margins, ~185 pt corner radius.
    let tile = CGRect(x: 100, y: 100, width: 824, height: 824)
    let tilePath = CGPath(roundedRect: tile, cornerWidth: 185, cornerHeight: 185, transform: nil)

    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -10), blur: 24, color: NSColor.black.withAlphaComponent(0.28).cgColor)
    ctx.addPath(tilePath)
    ctx.setFillColor(paper.cgColor)
    ctx.fillPath()
    ctx.restoreGState()

    // A faint edge so the tile reads on light backgrounds.
    ctx.addPath(tilePath)
    ctx.setStrokeColor(ink.withAlphaComponent(0.08).cgColor)
    ctx.setLineWidth(2)
    ctx.strokePath()

    // Artwork in SVG units (y down). Art bounds: x 37.5…74.5, y 26…82 → centre (56, 54).
    ctx.saveGState()
    ctx.addPath(tilePath)
    ctx.clip()
    let s: CGFloat = 824 / 68   // the D fills about 82% of the tile
    ctx.translateBy(x: 512, y: 512)
    ctx.scaleBy(x: s, y: -s)
    ctx.translateBy(x: -56, y: -54)
    ctx.translateBy(x: 2.5, y: 0)

    let centre = CGPoint(x: 44, y: 54)
    func halfDisc(_ r: CGFloat) -> CGPath {
        let p = CGMutablePath()
        p.move(to: CGPoint(x: 44, y: 54 - r))
        p.addArc(center: centre, radius: r, startAngle: -.pi / 2, endAngle: .pi / 2, clockwise: false)
        p.closeSubpath()
        return p
    }
    ctx.addPath(halfDisc(28))
    ctx.setFillColor(ink.cgColor)
    ctx.fillPath()

    ctx.setStrokeColor(paper.cgColor)
    ctx.setLineWidth(1.35)
    for r in [23.5, 19.5, 15.5] as [CGFloat] {
        let p = CGMutablePath()
        p.addArc(center: centre, radius: r, startAngle: -.pi / 2, endAngle: .pi / 2, clockwise: false)
        ctx.addPath(p)
        ctx.strokePath()
    }

    ctx.addPath(halfDisc(10))
    ctx.setFillColor(brass.cgColor)
    ctx.fillPath()

    ctx.setFillColor(oxblood.cgColor)
    ctx.fill(CGRect(x: 35, y: 26, width: 9, height: 56))
    ctx.restoreGState()
}

func png(pixels: Int) -> Data {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels,
                               bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                               colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    let gc = NSGraphicsContext(bitmapImageRep: rep)!
    let ctx = gc.cgContext
    ctx.interpolationQuality = .high
    ctx.scaleBy(x: CGFloat(pixels) / 1024, y: CGFloat(pixels) / 1024)
    drawIcon(in: ctx)
    gc.flushGraphics()
    return rep.representation(using: .png, properties: [:])!
}

let out = URL(fileURLWithPath: CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "AppIcon.iconset")
try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
for size in [16, 32, 128, 256, 512] {
    try png(pixels: size).write(to: out.appendingPathComponent("icon_\(size)x\(size).png"))
    try png(pixels: size * 2).write(to: out.appendingPathComponent("icon_\(size)x\(size)@2x.png"))
}
print("Wrote \(out.path)")
