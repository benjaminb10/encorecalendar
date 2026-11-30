// Liens de visio (Meet, Zoom, Teams…) repérés dans un événement, et jours fériés français.
import Foundation

enum Video {
    static let regex = try! NSRegularExpression(pattern:
        #"https?://(?:meet\.google\.com/[a-z]{3,4}-[a-z]{3,4}-[a-z]{3,4}"#
        + #"|(?:[\w-]+\.)?zoom\.us/(?:j|my|w|s)/[^\s<>"']+"#
        + #"|teams\.microsoft\.com/l/meetup-join/[^\s<>"']+"#
        + #"|teams\.live\.com/meet/[^\s<>"']+"#
        + #"|(?:[\w-]+\.)?whereby\.com/[^\s<>"']+"#
        + #"|meet\.jit\.si/[^\s<>"']+"#
        + #"|[\w-]+\.webex\.com/[^\s<>"']+"#
        + #"|app\.gather\.town/[^\s<>"']+"#
        + #"|cal\.com/video/[^\s<>"']+"#
        + #"|facetime\.apple\.com/join[^\s<>"']+)"#, options: [.caseInsensitive])

    static func find(in texts: [String?]) -> URL? {
        for case let t? in texts where !t.isEmpty {
            let ns = t as NSString
            if let m = regex.firstMatch(in: t, range: NSRange(location: 0, length: min(ns.length, 20000))) {
                var s = ns.substring(with: m.range)
                while let last = s.last, ".,;)>]".contains(last) { s.removeLast() }
                if let u = URL(string: s) { return u }
            }
        }
        return nil
    }

    static func service(_ u: URL) -> String {
        let h = u.host?.lowercased() ?? ""
        if h.contains("meet.google") { return "Google Meet" }
        if h.contains("zoom") { return "Zoom" }
        if h.contains("teams") { return "Teams" }
        if h.contains("whereby") { return "Whereby" }
        if h.contains("webex") { return "Webex" }
        if h.contains("jit.si") { return "Jitsi" }
        if h.contains("facetime") { return "FaceTime" }
        return "Visio"
    }
}

enum Holidays {
    private static var cache: [Int: [(Int, String)]] = [:]

    /// Jours fériés de France métropolitaine pour une année : (indice du jour, nom).
    static func of(year y: Int) -> [(Int, String)] {
        if let c = cache[y] { return c }
        func day(_ m: Int, _ d: Int) -> Int { Days.index(Days.cal.date(from: DateComponents(year: y, month: m, day: d))!) }
        // Pâques (algorithme de Meeus)
        let a = y % 19, b = y / 100, c = y % 100, d = b / 4, e = b % 4
        let f = (b + 8) / 25, g = (b - f + 1) / 3, h = (19 * a + b - d - g + 15) % 30
        let i = c / 4, k = c % 4, l = (32 + 2 * e + 2 * i - h - k) % 7
        let m = (a + 11 * h + 22 * l) / 451
        let month = (h + l - 7 * m + 114) / 31, dd = ((h + l - 7 * m + 114) % 31) + 1
        let easter = day(month, dd)
        let list: [(Int, String)] = [
            (day(1, 1), "Jour de l'an"), (easter + 1, "Lundi de Pâques"), (day(5, 1), "Fête du Travail"),
            (day(5, 8), "Victoire 1945"), (easter + 39, "Ascension"), (easter + 50, "Lundi de Pentecôte"),
            (day(7, 14), "Fête nationale"), (day(8, 15), "Assomption"), (day(11, 1), "Toussaint"),
            (day(11, 11), "Armistice 1918"), (day(12, 25), "Noël"),
        ]
        cache[y] = list
        return list
    }
}
