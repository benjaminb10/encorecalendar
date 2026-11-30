// Création d'un événement en une ligne : « dej Marc jeudi 13h », « call 30 min demain 9h30 »,
// « Lunch with Sarah tomorrow at noon ». Français et anglais.
import Foundation

struct Parsed: Equatable {
    var title: String
    var start: Date?
    var end: Date?
    var allDay: Bool
    var hasDate: Bool
    var hasTime: Bool
}

enum QuickAdd {
    private static let weekdays: [(String, Int)] = [
        ("lundi", 0), ("mardi", 1), ("mercredi", 2), ("jeudi", 3), ("vendredi", 4), ("samedi", 5), ("dimanche", 6),
        ("monday", 0), ("tuesday", 1), ("wednesday", 2), ("thursday", 3), ("friday", 4), ("saturday", 5), ("sunday", 6),
        ("tue", 1), ("tues", 1), ("wed", 2), ("thu", 3), ("thur", 3), ("thurs", 3), ("fri", 4), ("sat", 5), ("sun", 6),
    ]
    private static let months: [(String, Int)] = [
        ("janvier", 1), ("janv", 1), ("fevrier", 2), ("fevr", 2), ("fev", 2), ("mars", 3), ("avril", 4), ("avr", 4),
        ("mai", 5), ("juin", 6), ("juillet", 7), ("juil", 7), ("aout", 8), ("septembre", 9), ("sept", 9),
        ("octobre", 10), ("novembre", 11), ("decembre", 12),
        ("january", 1), ("jan", 1), ("february", 2), ("feb", 2), ("march", 3), ("mar", 3), ("april", 4), ("apr", 4),
        ("may", 5), ("june", 6), ("jun", 6), ("july", 7), ("jul", 7), ("august", 8), ("aug", 8), ("september", 9),
        ("sep", 9), ("october", 10), ("oct", 10), ("november", 11), ("nov", 11), ("december", 12), ("dec", 12),
    ]

    private static func rx(_ p: String) -> NSRegularExpression {
        try! NSRegularExpression(pattern: p, options: [.caseInsensitive])
    }
    private static let monthAlt = months.map(\.0).sorted { $0.count > $1.count }.joined(separator: "|")
    private static let dayAlt = weekdays.map(\.0).sorted { $0.count > $1.count }.joined(separator: "|")
    // Une heure : 13h, 13h30, 13:30, 9am, 9.30pm, 9 h 30
    private static let T = #"(\d{1,2})(?:\s?h\s?(\d{2})?|[.:](\d{2}))?\s?(am|pm)?"#

    private static let rRange = rx(#"(?<![\w:])(?:de\s+|from\s+|entre\s+|between\s+)?"# + T + #"\s*(?:-|–|a|à|to|until|till|jusqu'?a|et|and)\s*"# + T + #"(?![\w:])"#)
    private static let rDurExplicit = rx(#"(?<![\w:])(?:pendant\s+|durant\s+|for\s+)?(\d+(?:[.,]\d+)?)\s*(min|mins|minutes?|mn|m|heures?|hours?|hrs?|h)(?:\s?(\d{2}))?(?![\w])"#)
    private static let rTime = rx(#"(?<![\w:/])(?:a\s+|à\s+|at\s+|@\s?|vers\s+|around\s+)?"# + T + #"(?![\w:/])"#)
    private static let rNoon = rx(#"(?<!\w)(?:a\s+|à\s+|at\s+)?(midi|noon|minuit|midnight)(?!\w)"#)
    private static let rRel = rx(#"(?<!\w)(aujourd'?hui|today|ce soir|tonight|apres[- ]demain|day after tomorrow|demain|tomorrow)(?!\w)"#)
    private static let rIn = rx(#"(?<!\w)(?:dans|in)\s+(\d+)\s*(jours?|days?|semaines?|weeks?)(?!\w)"#)
    private static let rNextWeek = rx(#"(?<!\w)(semaine prochaine|next week)(?!\w)"#)
    private static let rWeekday = rx(#"(?<!\w)(?:(next|this|ce)\s+)?("# + dayAlt + #")\.?(?:\s+(prochain|next))?(?!\w)"#)
    private static let rDayMonth = rx(#"(?<!\w)(?:le\s+|on\s+|the\s+)?(\d{1,2})(?:er|st|nd|rd|th)?\s+("# + monthAlt + #")\.?(?:\s+(\d{4}))?(?!\w)"#)
    private static let rMonthDay = rx(#"(?<!\w)("# + monthAlt + #")\.?\s+(\d{1,2})(?:st|nd|rd|th)?(?:,?\s+(\d{4}))?(?![\w:h])"#)
    private static let rSlash = rx(#"(?<![\w/])(\d{1,2})/(\d{1,2})(?:/(\d{2,4}))?(?![\w/])"#)
    private static let rLe = rx(#"(?<!\w)le\s+(\d{1,2})(?:er)?(?![\w:h/])"#)

    static func parse(_ input: String, now: Date = Date()) -> Parsed {
        let cal = Days.cal
        let original = input.precomposedStringWithCanonicalMapping as NSString
        var work = original.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: Locale(identifier: "fr_FR")) as NSString
        if work.length != original.length { work = original.lowercased as NSString }
        var used = [Bool](repeating: false, count: work.length)

        func free(_ r: NSRange) -> Bool { !(r.location..<(r.location + r.length)).contains { used[$0] } }
        func take(_ r: NSRange) { for i in r.location..<(r.location + r.length) { used[i] = true } }
        func g(_ m: NSTextCheckingResult, _ i: Int) -> String? {
            let r = m.range(at: i)
            return r.location == NSNotFound ? nil : work.substring(with: r)
        }
        func first(_ re: NSRegularExpression, _ ok: (NSTextCheckingResult) -> Bool = { _ in true }) -> NSTextCheckingResult? {
            re.matches(in: work as String, range: NSRange(location: 0, length: work.length)).first { free($0.range) && ok($0) }
        }
        /// Minutes depuis minuit pour les groupes (h, mh, mc, ampm) commençant à `i`.
        func minutes(_ m: NSTextCheckingResult, _ i: Int, defaultPM: String? = nil) -> Int? {
            guard var h = g(m, i).flatMap(Int.init) else { return nil }
            let mm = (g(m, i + 1) ?? g(m, i + 2)).flatMap(Int.init) ?? 0
            let ap = g(m, i + 3) ?? defaultPM
            if ap == "pm" && h < 12 { h += 12 }
            if ap == "am" && h == 12 { h = 0 }
            guard h <= 24, mm < 60 else { return nil }
            return h * 60 + mm
        }
        /// Le texte trouvé ressemble-t-il vraiment à une heure (et pas à un simple nombre) ?
        func looksLikeTime(_ m: NSTextCheckingResult, _ i: Int) -> Bool {
            if g(m, i + 1) != nil || g(m, i + 2) != nil || g(m, i + 3) != nil { return true }
            let r = m.range(at: i)
            guard r.location != NSNotFound else { return false }
            var k = r.location + r.length
            if k < work.length, work.character(at: k) == 32 { k += 1 }
            return k < work.length && work.character(at: k) == 104 // « h »
        }

        var startMin: Int?, endMin: Int?, duration: Int?
        var day: Int?

        // 1. Plage horaire « 14h-15h30 », « de 14h à 16h », « 2pm-3pm »
        if let m = first(rRange, { m in
            // « le 5 à 20h » n'est pas une plage : la 1re heure doit en être une, ou la plage être introduite (« de 9 à 11h », « 9-11h »).
            guard looksLikeTime(m, 1) || looksLikeTime(m, 5) else { return false }
            if looksLikeTime(m, 1) { return true }
            let s = work.substring(with: m.range)
            let lead = ["de ", "from ", "entre ", "between "].contains { s.hasPrefix($0) }
            return lead || s.contains("-") || s.contains("–") || s.contains(" to ")
        }) {
            let pm2 = g(m, 8)
            if let a = minutes(m, 1, defaultPM: g(m, 4) == nil ? pm2 : nil), let b = minutes(m, 5) {
                startMin = a
                endMin = b <= a ? b + 1440 : b
                take(m.range)
            }
        }
        // 2. Durée explicite « 30 min », « 1h30 » précédé de pendant/for, « 2 heures »
        for m in rDurExplicit.matches(in: work as String, range: NSRange(location: 0, length: work.length)) where free(m.range) {
            let s = work.substring(with: m.range)
            let unit = g(m, 2) ?? ""
            let hasLead = s.hasPrefix("pendant") || s.hasPrefix("durant") || s.hasPrefix("for")
            let n = Double((g(m, 1) ?? "0").replacingOccurrences(of: ",", with: ".")) ?? 0
            if unit.hasPrefix("m") && unit != "m" || (unit == "m" && hasLead) {
                duration = Int(n)
            } else if unit.hasPrefix("heure") || unit.hasPrefix("hour") || unit.hasPrefix("hr") {
                duration = Int(n * 60)
            } else if unit == "h" && hasLead {
                duration = Int(n * 60) + (g(m, 3).flatMap(Int.init) ?? 0)
            } else { continue }
            take(m.range)
            break
        }
        // 3. Midi / minuit
        if startMin == nil, let m = first(rNoon) {
            let w = g(m, 1) ?? ""
            startMin = (w == "midi" || w == "noon") ? 720 : 0
            take(m.range)
        }
        // 4. Heures isolées. S'il y en a deux, une petite valeur en « h » seule est une durée (« sport 18h 1h30 »).
        if startMin == nil {
            let all = rTime.matches(in: work as String, range: NSRange(location: 0, length: work.length)).filter { free($0.range) && looksLikeTime($0, 1) }
            var times = all
            if times.count >= 2, duration == nil,
               let i = times.firstIndex(where: { m in
                   let s = work.substring(with: m.range)
                   let lead = s.hasPrefix("a ") || s.hasPrefix("à ") || s.hasPrefix("at ") || s.hasPrefix("@")
                   return !lead && (minutes(m, 1) ?? 999) <= 240 && g(m, 4) == nil && !s.contains(":")
               }) {
                let m = times.remove(at: i)
                duration = minutes(m, 1)
                take(m.range)
            }
            if let m = times.first, let v = minutes(m, 1) {
                startMin = v
                take(m.range)
            }
        }
        // 5. Dates
        let today = Days.index(now)
        if let m = first(rRel) {
            let w = g(m, 1) ?? ""
            if w.hasPrefix("apres") || w.hasPrefix("day after") { day = today + 2 }
            else if w.hasPrefix("demain") || w == "tomorrow" { day = today + 1 }
            else {
                day = today
                if (w == "ce soir" || w == "tonight") && startMin == nil { startMin = 19 * 60 }
            }
            take(m.range)
        }
        if day == nil, let m = first(rIn) {
            let n = Int(g(m, 1) ?? "0") ?? 0
            let u = g(m, 2) ?? ""
            day = today + (u.hasPrefix("sem") || u.hasPrefix("week") ? 7 * n : n)
            take(m.range)
        }
        if day == nil, let m = first(rNextWeek) {
            day = Days.weekStart(today) + 7
            take(m.range)
        }
        if day == nil, let m = first(rWeekday) {
            let name = g(m, 2) ?? ""
            let wd = weekdays.first { $0.0 == name }!.1
            var delta = (wd - Days.weekday(today) + 7) % 7
            let next = g(m, 1) == "next" || g(m, 3) != nil
            if delta == 0 {
                // « jeudi » un jeudi : aujourd'hui si l'heure n'est pas passée, sinon la semaine prochaine.
                let nowMin = Int(Days.wallMinutes(now, day: today))
                if next || (startMin ?? 24 * 60) <= nowMin { delta = 7 }
            }
            day = today + delta
            take(m.range)
        }
        func ymd(_ d: Int, _ mo: Int, _ y: Int?) -> Int? {
            let year = y.map { $0 < 100 ? 2000 + $0 : $0 } ?? cal.component(.year, from: now)
            guard let dt = cal.date(from: DateComponents(year: year, month: mo, day: d)),
                  cal.component(.day, from: dt) == d else { return nil }
            var idx = Days.index(dt)
            if y == nil && idx < today { idx = Days.index(cal.date(byAdding: .year, value: 1, to: dt)!) }
            return idx
        }
        if day == nil, let m = first(rDayMonth) {
            let mo = months.first { $0.0 == g(m, 2) }!.1
            if let d = Int(g(m, 1) ?? ""), let idx = ymd(d, mo, g(m, 3).flatMap(Int.init)) { day = idx; take(m.range) }
        }
        if day == nil, let m = first(rMonthDay) {
            let mo = months.first { $0.0 == g(m, 1) }!.1
            if let d = Int(g(m, 2) ?? ""), let idx = ymd(d, mo, g(m, 3).flatMap(Int.init)) { day = idx; take(m.range) }
        }
        if day == nil, let m = first(rSlash) {
            if let d = Int(g(m, 1) ?? ""), let mo = Int(g(m, 2) ?? ""), mo >= 1, mo <= 12,
               let idx = ymd(d, mo, g(m, 3).flatMap(Int.init)) { day = idx; take(m.range) }
        }
        if day == nil, let m = first(rLe) {
            if let d = Int(g(m, 1) ?? ""), d >= 1, d <= 31 {
                let c = cal.dateComponents([.year, .month], from: now)
                var idx = ymd(d, c.month!, c.year!)
                if idx == nil || idx! < today, let nm = cal.date(byAdding: .month, value: 1, to: now) {
                    let c2 = cal.dateComponents([.year, .month], from: nm)
                    idx = ymd(d, c2.month!, c2.year!)
                }
                if let idx { day = idx; take(m.range) }
            }
        }

        // 6. Titre : ce qui reste, sans les mots de liaison laissés en bout de phrase.
        var title = ""
        for i in 0..<original.length where !used[i] { title += original.substring(with: NSRange(location: i, length: 1)) }
        let connectors: Set<String> = ["a", "à", "at", "le", "on", "de", "du", "pour", "for", "@", "-", "–", ",", "the", "ce", "this", "et", "and", "le", "la", "vers"]
        var words = title.split(whereSeparator: { $0 == " " || $0 == "\t" }).map(String.init)
        while let l = words.last, connectors.contains(l.lowercased()) { words.removeLast() }
        while let f = words.first, connectors.contains(f.lowercased()), words.count > 1 { words.removeFirst() }
        title = words.joined(separator: " ")
        if let f = title.first { title = f.uppercased() + title.dropFirst() }

        let hasTime = startMin != nil
        let hasDate = day != nil
        guard hasTime || hasDate else {
            return Parsed(title: title, start: nil, end: nil, allDay: false, hasDate: false, hasTime: false)
        }
        if hasTime && !hasDate {
            // Heure déjà passée aujourd'hui : c'est pour demain.
            let nowMin = Int(Days.wallMinutes(now, day: today))
            day = startMin! <= nowMin ? today + 1 : today
        }
        let d = day!
        if !hasTime {
            return Parsed(title: title, start: Days.date(d), end: Days.date(d + 1), allDay: true, hasDate: true, hasTime: false)
        }
        let s = Days.at(d, Double(startMin!))
        let e: Date
        if let endMin { e = endMin >= 1440 ? Days.at(d + 1, Double(endMin - 1440)) : Days.at(d, Double(endMin)) }
        else { e = s.addingTimeInterval(Double(duration ?? 60) * 60) }
        return Parsed(title: title, start: s, end: e, allDay: false, hasDate: hasDate, hasTime: true)
    }

    /// Résumé lisible : « jeu. 3 déc. · 13:00 – 14:00 ».
    static func describe(_ p: Parsed) -> String {
        guard let s = p.start, let e = p.end else { return "" }
        if p.allDay { return Fmt.dayMedium(s) + " · toute la journée" }
        return Fmt.dayMedium(s) + " · " + Fmt.range(s, e)
    }
}
