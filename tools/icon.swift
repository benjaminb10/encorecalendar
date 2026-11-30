// Icône de l'appli : swift tools/icon.swift b <dossier.iconset> (b = choix de Ben le 30/11 : fond clair, ligne rouge seule)
import AppKit

func rgb(_ h: UInt32, _ a: CGFloat = 1) -> CGColor {
    CGColor(srgbRed: CGFloat((h >> 16) & 0xFF) / 255, green: CGFloat((h >> 8) & 0xFF) / 255, blue: CGFloat(h & 0xFF) / 255, alpha: a)
}

func draw(_ ctx: CGContext, _ S: CGFloat, _ v: String) {
    ctx.scaleBy(x: S / 1024, y: S / 1024)
    let body = CGRect(x: 100, y: 100, width: 824, height: 824)
    let shape = CGPath(roundedRect: body, cornerWidth: 185, cornerHeight: 185, transform: nil)
    let dark = v == "c"
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -10), blur: 24, color: rgb(0x000000, 0.25))
    ctx.addPath(shape)
    ctx.setFillColor(rgb(dark ? 0x232322 : 0xFBFAF7))
    ctx.fillPath()
    ctx.restoreGState()
    ctx.saveGState()
    ctx.addPath(shape)
    ctx.clip()
    switch v {
    case "a": // Un événement doux traversé par la ligne rouge de l'heure.
        let r = CGRect(x: 300, y: 330, width: 424, height: 380)
        let p = CGPath(roundedRect: r, cornerWidth: 56, cornerHeight: 56, transform: nil)
        ctx.addPath(p); ctx.setFillColor(rgb(0xDCE9F8)); ctx.fillPath()
        ctx.saveGState(); ctx.addPath(p); ctx.clip()
        ctx.setFillColor(rgb(0x6A9FD6)); ctx.fill(CGRect(x: 300, y: 330, width: 48, height: 380))
        ctx.restoreGState()
        ctx.setFillColor(rgb(0xE5483D))
        ctx.fill(CGRect(x: 200, y: 452, width: 624, height: 24))
        ctx.fillEllipse(in: CGRect(x: 172, y: 424, width: 80, height: 80))
    case "b": // Seulement la ligne rouge de l'heure, épurée.
        ctx.setFillColor(rgb(0xE5E2DC))
        for y in [330.0, 694.0] { ctx.fill(CGRect(x: 230, y: y, width: 564, height: 14)) }
        ctx.setFillColor(rgb(0xE5483D))
        ctx.fill(CGRect(x: 270, y: 500, width: 524, height: 30))
        ctx.fillEllipse(in: CGRect(x: 200, y: 465, width: 100, height: 100))
    default: // Fond sombre, ligne rouge.
        ctx.setFillColor(rgb(0xFFFFFF, 0.14))
        for y in [330.0, 694.0] { ctx.fill(CGRect(x: 230, y: y, width: 564, height: 14)) }
        ctx.setFillColor(rgb(0xFF5A4E))
        ctx.fill(CGRect(x: 270, y: 500, width: 524, height: 30))
        ctx.fillEllipse(in: CGRect(x: 200, y: 465, width: 100, height: 100))
    }
    ctx.restoreGState()
    ctx.addPath(shape)
    ctx.setStrokeColor(rgb(0x000000, 0.10))
    ctx.setLineWidth(3)
    ctx.strokePath()
}

let v = CommandLine.arguments[1], out = CommandLine.arguments[2]
try? FileManager.default.createDirectory(atPath: out, withIntermediateDirectories: true)
for (name, px) in [("16x16", 16), ("16x16@2x", 32), ("32x32", 32), ("32x32@2x", 64), ("128x128", 128), ("128x128@2x", 256),
                   ("256x256", 256), ("256x256@2x", 512), ("512x512", 512), ("512x512@2x", 1024)] {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: px, pixelsHigh: px, bitsPerSample: 8, samplesPerPixel: 4,
                               hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    let g = NSGraphicsContext(bitmapImageRep: rep)!
    draw(g.cgContext, CGFloat(px), v)
    g.flushGraphics()
    try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: "\(out)/icon_\(name).png"))
}
