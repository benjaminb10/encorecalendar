// Accès aux agendas par EventKit : macOS synchronise les comptes (Google, iCloud…) en arrière-plan,
// l'appli lit et écrit dans sa base locale. Les événements sont chargés par fenêtres de dates autour
// des jours affichés, jamais tous d'un coup.
import AppKit
import EventKit

/// Un événement prêt à dessiner (copie légère d'EKEvent).
struct Ev {
    /// Identifiant EventKit ; l'objet EKEvent complet n'est pas gardé en mémoire (trop lourd),
    /// il est relu à la demande avec `ek`.
    let eid: String?
    var key: String
    let title: String
    var start: Date
    var end: Date
    let allDay: Bool
    let calID: String
    let color: NSColor
    let location: String?
    let video: URL?
    let status: EKParticipantStatus
    let recurring: Bool
    /// Rappels de l'événement, en secondes avant le début (0 = au début).
    let alarms: [Double]
    let holiday: Bool
    let writable: Bool
    /// Jours couverts (bornes incluses).
    let d0: Int, d1: Int

    var declined: Bool { status == .declined }
    func with(start: Date, end: Date) -> Ev {
        var c = self
        c.start = start
        c.end = end
        return c
    }
    var pending: Bool { status == .pending }

    var ek: EKEvent? { holiday ? nil : eid.flatMap { Store.shared.find(id: $0, start: start) } }

    init(_ e: EKEvent) {
        eid = e.eventIdentifier
        let s = e.startDate ?? Date(), en = max(e.endDate ?? s, s)
        start = s
        end = en
        title = (e.title?.isEmpty == false) ? e.title! : "(Sans titre)"
        allDay = e.isAllDay
        calID = e.calendar?.calendarIdentifier ?? ""
        color = e.calendar?.color ?? .systemBlue
        location = e.location
        video = Video.find(in: [e.url?.absoluteString, e.location, e.notes])
        if let me = e.attendees?.first(where: { $0.isCurrentUser }) { status = me.participantStatus } else { status = .unknown }
        recurring = e.hasRecurrenceRules || e.isDetached
        alarms = (e.alarms ?? []).compactMap { a in
            if let d = a.absoluteDate { return s.timeIntervalSince(d) }
            return -a.relativeOffset
        }
        holiday = false
        writable = Store.canWrite(e.calendar)
        key = "\(e.eventIdentifier ?? e.calendarItemIdentifier)|\(Int(s.timeIntervalSince1970))"
        d0 = Days.index(s)
        // Fin exclusive : un événement qui finit à minuit ne déborde pas sur le lendemain.
        d1 = max(d0, Days.index(en.addingTimeInterval(en > s ? -1 : 0)))
    }

    init(holiday name: String, day: Int) {
        eid = nil
        key = "ferie|\(day)"
        title = name
        start = Days.date(day)
        end = Days.date(day + 1)
        allDay = true
        calID = "ferie"
        color = .systemGray
        location = nil
        video = nil
        status = .unknown
        recurring = false
        alarms = []
        holiday = true
        writable = false
        d0 = day
        d1 = day
    }
}

final class Store {
    static let shared = Store()
    let ek = EKEventStore()
    private(set) var calendars: [EKCalendar] = []
    var hidden: Set<String> = Set(UserDefaults.standard.stringArray(forKey: "hiddenCals") ?? []) {
        didSet { UserDefaults.standard.set(Array(hidden), forKey: "hiddenCals"); changed() }
    }
    var defaultCalID: String? {
        get { UserDefaults.standard.string(forKey: "defaultCal") }
        set { UserDefaults.standard.set(newValue, forKey: "defaultCal"); changed() }
    }

    private var byDay: [Int: [Ev]] = [:]
    private(set) var lo = 0, hi = -1
    private var pendingLo = 0, pendingHi = -1
    private let q = DispatchQueue(label: "calendrier.store", qos: .userInitiated)
    private var listeners: [UUID: () -> Void] = [:]
    private var reloadWork: DispatchWorkItem?
    /// Incrémenté à chaque changement de données : sert de clé aux caches de mise en page.
    private(set) var version = 0

    static var status: EKAuthorizationStatus { EKEventStore.authorizationStatus(for: .event) }
    static var authorized: Bool { status == .fullAccess }

    static func canWrite(_ c: EKCalendar?) -> Bool {
        guard let c, c.allowsContentModifications else { return false }
        return !isTestMode || c.title == testCalendarTitle
    }

    @discardableResult
    func listen(_ f: @escaping () -> Void) -> UUID {
        let id = UUID()
        listeners[id] = f
        return id
    }

    func changed() {
        findCache.removeAll()
        version &+= 1
        listeners.values.forEach { $0() }
    }

    func requestAccess(_ done: @escaping (Bool) -> Void) {
        ek.requestFullAccessToEvents { ok, err in
            if let err { log("Accès agenda : \(err)") }
            DispatchQueue.main.async { done(ok) }
        }
    }

    func start() {
        reloadCalendars()
        NotificationCenter.default.addObserver(forName: .EKEventStoreChanged, object: ek, queue: .main) { [weak self] _ in
            self?.scheduleReload()
        }
        NotificationCenter.default.addObserver(forName: .NSSystemTimeZoneDidChange, object: nil, queue: .main) { [weak self] _ in
            Days.resetTimeZone()
            self?.scheduleReload()
        }
        NotificationCenter.default.addObserver(forName: .NSCalendarDayChanged, object: nil, queue: .main) { [weak self] _ in
            self?.changed()
        }
    }

    func reloadCalendars() {
        calendars = ek.calendars(for: .event).sorted {
            ($0.source?.title ?? "", $0.title) < ($1.source?.title ?? "", $1.title)
        }
        if onlyTest { calendars = calendars.filter { $0.title == testCalendarTitle } }
        // Jours fériés intégrés : désactivés d'office si un agenda de jours fériés est déjà abonné.
        if UserDefaults.standard.object(forKey: "holidays") == nil, !calendars.isEmpty {
            let has = calendars.contains { $0.title.localizedCaseInsensitiveContains("férié") || $0.title.localizedCaseInsensitiveContains("holiday") }
            Prefs.showHolidays = !has
        }
    }

    var defaultCalendar: EKCalendar? {
        let writable = calendars.filter { Store.canWrite($0) }
        if let id = defaultCalID, let c = writable.first(where: { $0.calendarIdentifier == id }) { return c }
        if let c = ek.defaultCalendarForNewEvents, Store.canWrite(c) { return c }
        return writable.first
    }

    /// Demande à macOS de resynchroniser les comptes (Google, iCloud…) maintenant.
    func refreshNow() {
        ek.refreshSourcesIfNecessary()
        scheduleReload(delay: 0.05)
    }

    // MARK: Lecture

    /// `--only-test` (avec le mode test) : n'affiche que l'agenda de test, pour les essais à la souris.
    private lazy var onlyTest = isTestMode && (CommandLine.arguments.contains("--only-test") || CommandLine.arguments.contains("--frames"))

    func events(on day: Int) -> [Ev] {
        guard var list = byDay[day] else { return [] }
        if onlyTest { list = list.filter { ev in ev.holiday || calendars.first { $0.calendarIdentifier == ev.calID }?.title == testCalendarTitle } }
        if hidden.isEmpty && Prefs.showDeclined { return list }
        let showDeclined = Prefs.showDeclined
        return list.filter { !hidden.contains($0.calID) && (showDeclined || !$0.declined) }
    }

    func isLoaded(_ a: Int, _ b: Int) -> Bool { a >= lo && b <= hi }

    /// Garantit que les jours a…b sont chargés. Ce qui est visible se charge tout de suite,
    /// les marges autour en arrière-plan.
    func ensure(_ a: Int, _ b: Int) {
        if a >= lo && b <= hi {
            // Déjà là : on prépare les marges si l'on s'en approche.
            if a - lo < 10 || hi - b < 10 { extendAsync(a - 28, b + 28) }
            return
        }
        // Jour visible pas chargé : chargement immédiat, synchrone (une semaine prend quelques ms).
        let disjoint = b < lo - 1 || a > hi + 1 || hi < lo
        let (na, nb) = (a, b)
        let fresh = fetch(na, nb)
        mark("lecture EventKit de \(nb - na + 1) jours")
        if disjoint {
            byDay = fresh
            lo = na
            hi = nb
        } else {
            for (k, v) in fresh { byDay[k] = v }
            lo = min(lo, na)
            hi = max(hi, nb)
        }
        if disjoint { pendingLo = lo; pendingHi = hi } else { pendingLo = min(pendingLo, lo); pendingHi = max(pendingHi, hi) }
        version &+= 1
        extendAsync(a - 28, b + 28)
    }

    private func extendAsync(_ a: Int, _ b: Int) {
        if a >= pendingLo && b <= pendingHi { return }
        pendingLo = min(a, pendingLo)
        pendingHi = max(b, pendingHi)
        let curLo = lo, curHi = hi
        let ranges = [(a, curLo - 1), (curHi + 1, b)].filter { $0.0 <= $0.1 }
        guard !ranges.isEmpty else { return }
        q.async { [weak self] in
            guard let self else { return }
            var all: [Int: [Ev]] = [:]
            for r in ranges { for (k, v) in self.fetch(r.0, r.1) { all[k] = v } }
            DispatchQueue.main.async {
                // Le cache a été remplacé entre-temps (saut loin) : on ne mélange pas.
                guard self.lo == curLo || self.hi == curHi else { return }
                for (k, v) in all { self.byDay[k] = v }
                self.lo = min(self.lo, a)
                self.hi = max(self.hi, b)
                self.trim(center: (a + b) / 2)
                self.changed()
            }
        }
    }

    /// Garde au plus ~8 mois en mémoire autour de la zone regardée.
    private func trim(center: Int) {
        let keep = 60
        guard hi - lo > keep * 2 else { return }
        let nlo = max(lo, center - keep), nhi = min(hi, center + keep)
        byDay = byDay.filter { $0.key >= nlo && $0.key <= nhi }
        lo = nlo
        hi = nhi
        pendingLo = nlo
        pendingHi = nhi
    }

    /// Recharge tout ce qui est en mémoire (après un changement venu de macOS).
    func scheduleReload(delay: Double = 0.25) {
        reloadWork?.cancel()
        let w = DispatchWorkItem { [weak self] in self?.reloadAll() }
        reloadWork = w
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: w)
    }

    private func reloadAll() {
        reloadCalendars()
        guard hi >= lo else { changed(); return }
        let a = lo, b = hi
        q.async { [weak self] in
            guard let self else { return }
            let fresh = self.fetch(a, b)
            DispatchQueue.main.async {
                for d in a...b { self.byDay[d] = fresh[d] }
                self.changed()
            }
        }
    }

    /// Relit tout de suite quelques jours (après une modification faite dans l'appli).
    func refetch(_ a: Int, _ b: Int) {
        let fresh = fetch(a, b)
        for d in a...b { byDay[d] = fresh[d] }
        changed()
    }

    private func fetch(_ a: Int, _ b: Int) -> [Int: [Ev]] {
        var out: [Int: [Ev]] = [:]
        guard Store.authorized, a <= b else { return out }
        // Par tranches de 2 semaines, dans un autoreleasepool : les objets EventKit sont libérés aussitôt.
        var x = a
        while x <= b {
            let y = min(b, x + 13)
            autoreleasepool {
                let pred = ek.predicateForEvents(withStart: Days.date(x), end: Days.date(y + 1), calendars: nil)
                for e in ek.events(matching: pred) {
                    let ev = Ev(e)
                    // Un événement long déjà vu dans la tranche précédente n'est pas compté deux fois.
                    if ev.d0 < x && x != a { continue }
                    let from = max(a, ev.d0)
                    for d in from...max(from, min(b, ev.d1)) { out[d, default: []].append(ev) }
                }
            }
            x = y + 1
        }
        if Prefs.showHolidays {
            let y0 = Days.cal.component(.year, from: Days.date(a)), y1 = Days.cal.component(.year, from: Days.date(b))
            for y in y0...y1 {
                for (d, name) in Holidays.of(year: y) where d >= a && d <= b {
                    out[d, default: []].append(Ev(holiday: name, day: d))
                }
            }
        }
        return out
    }

    /// Événements des prochaines heures, lus directement (barre de menus, notifications).
    func upcoming(hours: Double = 24) -> [Ev] {
        guard Store.authorized else { return [] }
        let now = Date()
        let pred = ek.predicateForEvents(withStart: now.addingTimeInterval(-6 * 3600), end: now.addingTimeInterval(hours * 3600), calendars: nil)
        return ek.events(matching: pred).map(Ev.init)
            .filter { !$0.allDay && $0.end > now && !hidden.contains($0.calID) && !$0.declined }
            .filter { ev in !onlyTest || calendars.contains { $0.calendarIdentifier == ev.calID } }
            .sorted { $0.start < $1.start }
    }

    /// Recherche dans le titre, le lieu et les notes, sur un an autour d'aujourd'hui.
    func search(_ text: String, done: @escaping ([Ev]) -> Void) {
        let needle = text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
        guard Store.authorized, needle.count >= 2 else { done([]); return }
        q.async { [weak self] in
            guard let self else { return }
            let today = Days.today
            var found: [Ev] = []
            var seen = Set<String>()
            // Du plus proche au plus lointain : d'abord les 3 mois autour d'aujourd'hui.
            let chunks = [(-30, 60), (60, 200), (-200, -30), (200, 400), (-400, -200)]
            for (x, y) in chunks {
                let pred = self.ek.predicateForEvents(withStart: Days.date(today + x), end: Days.date(today + y), calendars: nil)
                for e in self.ek.events(matching: pred) {
                    let hay = [e.title, e.location, e.notes].compactMap { $0 }.joined(separator: " ")
                        .folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
                    guard hay.contains(needle) else { continue }
                    let ev = Ev(e)
                    if seen.insert(ev.key).inserted, !self.hidden.contains(ev.calID) { found.append(ev) }
                }
                if found.count >= 60 { break }
            }
            let now = Date()
            found.sort { abs($0.start.timeIntervalSince(now)) < abs($1.start.timeIntervalSince(now)) }
            DispatchQueue.main.async { done(Array(found.prefix(60))) }
        }
    }

    private var findCache: [String: EKEvent] = [:]

    /// Retrouve une occurrence précise (événements récurrents compris). Petit cache vidé à chaque changement.
    func find(id: String, start: Date) -> EKEvent? {
        let k = "\(id)|\(Int(start.timeIntervalSince1970))"
        if let e = findCache[k] { return e }
        let pred = ek.predicateForEvents(withStart: start.addingTimeInterval(-86400), end: start.addingTimeInterval(86400), calendars: nil)
        let all = ek.events(matching: pred).filter { $0.eventIdentifier == id }
        let e = all.first(where: { abs($0.startDate.timeIntervalSince(start)) < 1 }) ?? all.first
        if findCache.count > 40 { findCache.removeAll() }
        if let e { findCache[k] = e }
        return e
    }

    // MARK: Écriture (toujours vérifiée par canWrite)

    enum WriteError: LocalizedError {
        case readOnly
        var errorDescription: String? {
            isTestMode ? "Mode test : écriture refusée hors de l'agenda « \(testCalendarTitle) »." : "Cet agenda est en lecture seule."
        }
    }

    func save(_ e: EKEvent, span: EKSpan) throws {
        guard Store.canWrite(e.calendar) else { throw WriteError.readOnly }
        try ek.save(e, span: span, commit: true)
    }

    func remove(_ e: EKEvent, span: EKSpan) throws {
        guard Store.canWrite(e.calendar) else { throw WriteError.readOnly }
        try ek.remove(e, span: span, commit: true)
    }

    /// Crée (ou retrouve) l'agenda local réservé aux tests.
    func testCalendar() throws -> EKCalendar {
        reloadCalendars()
        if let c = calendars.first(where: { $0.title == testCalendarTitle }) { return c }
        let sources = ek.sources
        guard let src = sources.first(where: { $0.sourceType == .local })
            ?? sources.first(where: { $0.sourceType == .calDAV && $0.title.lowercased().contains("icloud") }) else {
            throw NSError(domain: "calendrier", code: 1, userInfo: [NSLocalizedDescriptionKey: "Aucune source pour créer l'agenda de test"])
        }
        let c = EKCalendar(for: .event, eventStore: ek)
        c.title = testCalendarTitle
        c.source = src
        c.cgColor = NSColor.systemTeal.cgColor
        try ek.saveCalendar(c, commit: true)
        reloadCalendars()
        return c
    }
}
