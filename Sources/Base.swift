// Briques communes : réglages, calcul des jours, formats de date, couleurs.
import AppKit

/// Lancé avec `--test-mode` : l'appli refuse toute écriture hors de l'agenda de test.
let isTestMode = ["--test-mode", "--selftest-ek", "--seed-demo", "--clear-test", "--frames"].contains { CommandLine.arguments.contains($0) }
let testCalendarTitle = "Test calendrier maison"

/// Instant du lancement du processus, pour mesurer l'ouverture à froid.
let processStart: Date = {
    var info = kinfo_proc()
    var size = MemoryLayout<kinfo_proc>.stride
    var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, getpid()]
    if sysctl(&mib, 4, &info, &size, nil, 0) == 0 {
        let t = info.kp_proc.p_un.__p_starttime
        return Date(timeIntervalSince1970: Double(t.tv_sec) + Double(t.tv_usec) / 1e6)
    }
    return Date()
}()

/// Jalons de démarrage (affichés avec --bench).
func mark(_ what: String) {
    if CommandLine.arguments.contains("--bench") { log(String(format: "  %5.0f ms  %@", Date().timeIntervalSince(processStart) * 1000, what)) }
}

func log(_ s: String) {
    FileHandle.standardError.write((s + "\n").data(using: .utf8)!)
}

enum Layout: String { case days, month }

enum Prefs {
    static let d = UserDefaults.standard
    static var days: Int {
        get { min(7, max(1, d.object(forKey: "days") as? Int ?? 7)) }
        set { d.set(newValue, forKey: "days") }
    }
    /// 7 jours glissants (aujourd'hui en premier) plutôt que la semaine du lundi au dimanche.
    static var rolling: Bool {
        get { d.bool(forKey: "rolling") }
        set { d.set(newValue, forKey: "rolling") }
    }
    static var layout: Layout {
        get { Layout(rawValue: d.string(forKey: "layout") ?? "") ?? .days }
        set { d.set(newValue.rawValue, forKey: "layout") }
    }
    static var hourHeight: CGFloat {
        get { CGFloat(d.object(forKey: "hourHeight") as? Double ?? 48) }
        set { d.set(Double(newValue), forKey: "hourHeight") }
    }
    static var extraTimeZones: [String] {
        get { d.stringArray(forKey: "extraTimeZones") ?? [] }
        set { d.set(newValue, forKey: "extraTimeZones") }
    }
    static var showWeekNumbers: Bool {
        get { d.object(forKey: "weekNumbers") as? Bool ?? true }
        set { d.set(newValue, forKey: "weekNumbers") }
    }
    static var showHolidays: Bool {
        get { d.object(forKey: "holidays") as? Bool ?? true }
        set { d.set(newValue, forKey: "holidays") }
    }
    static var showDeclined: Bool {
        get { d.object(forKey: "showDeclined") as? Bool ?? true }
        set { d.set(newValue, forKey: "showDeclined") }
    }
    /// Minutes avant une réunion pour la notification (0 = pas de notification).
    static var notifyMinutes: Int {
        get { d.object(forKey: "notifyMinutes") as? Int ?? 1 }
        set { d.set(newValue, forKey: "notifyMinutes") }
    }
    static var showSidebar: Bool {
        get { d.object(forKey: "sidebar") as? Bool ?? true }
        set { d.set(newValue, forKey: "sidebar") }
    }
    static var menuBarTitle: Bool {
        get { d.object(forKey: "menuBarTitle") as? Bool ?? true }
        set { d.set(newValue, forKey: "menuBarTitle") }
    }
}

/// Les jours sont numérotés à partir du lundi 3 janvier 2000 (indice 0).
/// Un indice entier par jour évite les calculs de dates pendant le défilement.
enum Days {
    static var cal: Calendar = makeCal()
    static func makeCal() -> Calendar {
        var c = Calendar(identifier: .gregorian)
        c.locale = Locale(identifier: "fr_FR")
        c.timeZone = .current
        c.firstWeekday = 2
        c.minimumDaysInFirstWeek = 4
        return c
    }
    static var ref = cal.date(from: DateComponents(year: 2000, month: 1, day: 3))!
    private static var cache: [Int: Date] = [:]

    static func resetTimeZone() {
        cal = makeCal()
        ref = cal.date(from: DateComponents(year: 2000, month: 1, day: 3))!
        cache = [:]
        Fmt.reset()
    }
    static func date(_ i: Int) -> Date {
        if let d = cache[i] { return d }
        let d = cal.date(byAdding: .day, value: i, to: ref)!
        if cache.count > 4000 { cache.removeAll(keepingCapacity: true) }
        cache[i] = d
        return d
    }
    static func index(_ d: Date) -> Int {
        cal.dateComponents([.day], from: ref, to: cal.startOfDay(for: d)).day!
    }
    static var today: Int { index(Date()) }
    /// 0 = lundi … 6 = dimanche
    static func weekday(_ i: Int) -> Int { ((i % 7) + 7) % 7 }
    static func weekStart(_ i: Int) -> Int { i - weekday(i) }
    static func minutes(_ d: Date, inDay i: Int) -> Double { d.timeIntervalSince(date(i)) / 60 }
    static func weekNumber(_ i: Int) -> Int { cal.component(.weekOfYear, from: date(i)) }
    static func monthStart(_ i: Int) -> Int {
        let c = cal.dateComponents([.year, .month], from: date(i))
        return index(cal.date(from: c)!)
    }
    static func addMonths(_ i: Int, _ n: Int) -> Int {
        index(cal.date(byAdding: .month, value: n, to: date(monthStart(i)))!)
    }
}

enum Fmt {
    private static var cache: [String: DateFormatter] = [:]
    static func reset() { cache = [:] }
    static func f(_ format: String) -> DateFormatter {
        if let f = cache[format] { return f }
        let f = DateFormatter()
        f.locale = Locale(identifier: "fr_FR")
        f.dateFormat = format
        cache[format] = f
        return f
    }
    static func time(_ d: Date) -> String { f("HH:mm").string(from: d) }
    /// « 13 h », « 13 h 30 » : forme française courte pour les textes à envoyer.
    static func hourFr(_ d: Date) -> String {
        let c = Days.cal.dateComponents([.hour, .minute], from: d)
        return c.minute == 0 ? "\(c.hour!) h" : String(format: "%d h %02d", c.hour!, c.minute!)
    }
    static func range(_ a: Date, _ b: Date) -> String { "\(time(a)) – \(time(b))" }
    static func dayLong(_ d: Date) -> String { f("EEEE d MMMM").string(from: d) }
    static func dayMedium(_ d: Date) -> String { f("EEE d MMM").string(from: d) }
    static func monthYear(_ d: Date) -> String { f("MMMM yyyy").string(from: d).capitalized(with: Locale(identifier: "fr_FR")) }
    static func duration(_ minutes: Int) -> String {
        if minutes < 60 { return "\(minutes) min" }
        let h = minutes / 60, m = minutes % 60
        return m == 0 ? "\(h) h" : "\(h) h \(String(format: "%02d", m))"
    }
}

extension NSColor {
    var srgb: NSColor { usingColorSpace(.sRGB) ?? self }
    func mix(_ other: NSColor, _ t: CGFloat) -> NSColor {
        let a = srgb, b = other.srgb
        return NSColor(srgbRed: a.redComponent + (b.redComponent - a.redComponent) * t,
                       green: a.greenComponent + (b.greenComponent - a.greenComponent) * t,
                       blue: a.blueComponent + (b.blueComponent - a.blueComponent) * t,
                       alpha: a.alphaComponent + (b.alphaComponent - a.alphaComponent) * t)
    }
}

/// Palette de l'interface, claire ou sombre selon le système.
struct Theme {
    let dark: Bool
    let bg, line, lineSoft, text, textDim, textFaint, weekend, now, accent, selection: NSColor

    static func of(_ appearance: NSAppearance) -> Theme {
        let dark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        return dark ? Theme.darkTheme : Theme.lightTheme
    }
    static let lightTheme = Theme(
        dark: false,
        bg: NSColor(srgbRed: 1, green: 1, blue: 1, alpha: 1),
        line: NSColor(srgbRed: 0.90, green: 0.90, blue: 0.89, alpha: 1),
        lineSoft: NSColor(srgbRed: 0.95, green: 0.95, blue: 0.94, alpha: 1),
        text: NSColor(srgbRed: 0.13, green: 0.13, blue: 0.12, alpha: 1),
        textDim: NSColor(srgbRed: 0.45, green: 0.45, blue: 0.43, alpha: 1),
        textFaint: NSColor(srgbRed: 0.62, green: 0.62, blue: 0.60, alpha: 1),
        weekend: NSColor(srgbRed: 0.985, green: 0.983, blue: 0.978, alpha: 1),
        now: NSColor(srgbRed: 0.92, green: 0.26, blue: 0.21, alpha: 1),
        accent: NSColor(srgbRed: 0.92, green: 0.26, blue: 0.21, alpha: 1),
        selection: NSColor(srgbRed: 0.20, green: 0.45, blue: 0.95, alpha: 1))
    static let darkTheme = Theme(
        dark: true,
        bg: NSColor(srgbRed: 0.105, green: 0.105, blue: 0.11, alpha: 1),
        line: NSColor(srgbRed: 0.20, green: 0.20, blue: 0.21, alpha: 1),
        lineSoft: NSColor(srgbRed: 0.155, green: 0.155, blue: 0.16, alpha: 1),
        text: NSColor(srgbRed: 0.92, green: 0.92, blue: 0.91, alpha: 1),
        textDim: NSColor(srgbRed: 0.60, green: 0.60, blue: 0.58, alpha: 1),
        textFaint: NSColor(srgbRed: 0.45, green: 0.45, blue: 0.44, alpha: 1),
        weekend: NSColor(srgbRed: 0.125, green: 0.125, blue: 0.13, alpha: 1),
        now: NSColor(srgbRed: 1.0, green: 0.36, blue: 0.30, alpha: 1),
        accent: NSColor(srgbRed: 1.0, green: 0.36, blue: 0.30, alpha: 1),
        selection: NSColor(srgbRed: 0.35, green: 0.58, blue: 1.0, alpha: 1))

    /// Couleurs d'un événement à partir de la couleur de son agenda (palette douce, voir Tint).
    func eventColors(_ c: NSColor, selected: Bool, past: Bool) -> (fill: NSColor, bar: NSColor, text: NSColor, sub: NSColor) {
        let t = Tint.of(c)
        let bar = dark ? t.barDark : t.bar
        if selected {
            let f = dark ? t.barDark.mix(.black, 0.15) : t.text.mix(t.bar, 0.35)
            return (f, f, .white, NSColor.white.withAlphaComponent(0.82))
        }
        var fill = dark ? t.fillDark : t.fill
        var text = dark ? t.textDark : t.text
        var sub = text.mix(fill, 0.35)
        var b = bar
        if past {
            fill = fill.mix(bg, 0.5)
            text = text.mix(bg, 0.42)
            sub = sub.mix(bg, 0.45)
            b = b.mix(bg, 0.5)
        }
        return (fill, b, text, sub)
    }
}
