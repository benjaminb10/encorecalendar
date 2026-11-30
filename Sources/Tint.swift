// Palette douce inspirée de Notion : chaque couleur d'agenda (souvent les couleurs vives de Google)
// est ramenée à la famille la plus proche, avec un fond pâle et un texte lisible, en clair et en sombre.
import AppKit

struct Tint {
    let bar: NSColor, fill: NSColor, text: NSColor
    let barDark: NSColor, fillDark: NSColor, textDark: NSColor

    private static func c(_ hex: UInt32) -> NSColor {
        NSColor(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255, blue: CGFloat(hex & 0xFF) / 255, alpha: 1)
    }
    private static func t(_ bar: UInt32, _ fill: UInt32, _ text: UInt32, _ barD: UInt32, _ fillD: UInt32, _ textD: UInt32) -> Tint {
        Tint(bar: c(bar), fill: c(fill), text: c(text), barDark: c(barD), fillDark: c(fillD), textDark: c(textD))
    }
    static let gray   = t(0x9B9A97, 0xF1F1EF, 0x4A4946, 0x8A8986, 0x2E2E2D, 0xCFCFCC)
    static let brown  = t(0xB0836B, 0xF5EEEA, 0x6B4636, 0xA57B66, 0x3A2C26, 0xE0C4B6)
    static let orange = t(0xE39A5B, 0xFBEEE2, 0x86501F, 0xD08A50, 0x45301F, 0xF0C9A6)
    static let yellow = t(0xDDB54A, 0xFAF3DD, 0x7A5B12, 0xC9A445, 0x423820, 0xEED9A0)
    static let green  = t(0x6FAE86, 0xEAF3EC, 0x2F6247, 0x5E9C76, 0x22372B, 0xB4DCC2)
    static let teal   = t(0x5AAEB0, 0xE6F3F3, 0x24605F, 0x4F9C9E, 0x1E3637, 0xACDADB)
    static let blue   = t(0x6A9FD6, 0xE8F1FA, 0x24527F, 0x5B8FC6, 0x1D3045, 0xB3D1F0)
    static let purple = t(0x9D82CF, 0xF1ECF9, 0x55388A, 0x8D74BD, 0x30283F, 0xD3C5EE)
    static let pink   = t(0xD6849F, 0xFAEDF2, 0x7F2F4B, 0xC57691, 0x3F2630, 0xEFC0D0)
    static let red    = t(0xDE7B72, 0xFCEDEB, 0x8A2E26, 0xCC6C63, 0x41241F, 0xF2BDB6)

    private static var cache: [UInt32: Tint] = [:]

    /// Famille la plus proche d'une couleur d'agenda.
    static func of(_ color: NSColor) -> Tint {
        let s = color.srgb
        let key = (UInt32(s.redComponent * 255) << 16) | (UInt32(s.greenComponent * 255) << 8) | UInt32(s.blueComponent * 255)
        if let t = cache[key] { return t }
        var h: CGFloat = 0, sat: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        s.getHue(&h, saturation: &sat, brightness: &b, alpha: &a)
        let deg = h * 360
        let t: Tint
        if sat < 0.18 || b < 0.25 { t = gray }
        else if deg < 14 || deg >= 342 { t = red }
        else if deg < 42 { t = b < 0.6 ? brown : orange }
        else if deg < 66 { t = yellow }
        else if deg < 160 { t = green }
        else if deg < 195 { t = teal }
        else if deg < 250 { t = blue }
        else if deg < 290 { t = purple }
        else { t = pink }
        cache[key] = t
        return t
    }

    /// Couleur « repère » (pastilles, cases à cocher) qui suit le thème clair ou sombre.
    static func ui(_ color: NSColor) -> NSColor {
        let t = of(color)
        return NSColor(name: nil) { a in a.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? t.barDark : t.bar }
    }
}
