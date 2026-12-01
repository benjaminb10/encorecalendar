// Auto-tests : l'analyseur de texte (sans agenda), puis les écritures EventKit, uniquement dans
// l'agenda « Test calendrier maison ». Les vrais événements ne sont jamais touchés.
import AppKit
import EventKit

enum SelfTest {
    static func parser() -> Bool {
        // Lundi 30 novembre 2026, 10 h.
        let now = Days.cal.date(from: DateComponents(year: 2026, month: 11, day: 30, hour: 10))!
        let f = Fmt.f("yyyy-MM-dd HH:mm")
        func p(_ s: String) -> String {
            let r = QuickAdd.parse(s, now: now)
            guard let a = r.start, let b = r.end else { return "\(r.title) | -" }
            if r.allDay { return "\(r.title) | \(Fmt.f("yyyy-MM-dd").string(from: a)) journée" }
            return "\(r.title) | \(f.string(from: a)) → \(Fmt.f("HH:mm").string(from: b))"
        }
        let cases: [(String, String)] = [
            ("dej Marc jeudi 13h", "Dej Marc | 2026-12-03 13:00 → 14:00"),
            ("call 30 min demain 9h30", "Call | 2026-12-01 09:30 → 10:00"),
            ("Lunch with Sarah tomorrow at noon", "Lunch with Sarah | 2026-12-01 12:00 → 13:00"),
            ("Réunion équipe lundi de 14h à 15h30", "Réunion équipe | 2026-11-30 14:00 → 15:30"),
            ("Dentiste le 12 décembre à 10h", "Dentiste | 2026-12-12 10:00 → 11:00"),
            ("Meeting next friday 3pm for 45 minutes", "Meeting | 2026-12-04 15:00 → 15:45"),
            ("Anniversaire Paul 15/01", "Anniversaire Paul | 2027-01-15 journée"),
            ("Point produit 9:30-10:15", "Point produit | 2026-12-01 09:30 → 10:15"),
            ("Sport 18h 1h30", "Sport | 2026-11-30 18:00 → 19:30"),
            ("Point hebdo mardi 11h pendant 1h30", "Point hebdo | 2026-12-01 11:00 → 12:30"),
            ("Vacances 21 déc", "Vacances | 2026-12-21 journée"),
            ("Call with John Dec 3 at 4:30pm", "Call with John | 2026-12-03 16:30 → 17:30"),
            ("Apéro ce soir", "Apéro | 2026-11-30 19:00 → 20:00"),
            ("Coiffeur samedi 10h30", "Coiffeur | 2026-12-05 10:30 → 11:30"),
            ("Kick-off lundi prochain 9h", "Kick-off | 2026-12-07 09:00 → 10:00"),
            ("Standup 9h", "Standup | 2026-12-01 09:00 → 10:00"),
            ("Rendez-vous banque après-demain 16h", "Rendez-vous banque | 2026-12-02 16:00 → 17:00"),
            ("Weekly sync tuesday 2pm-3pm", "Weekly sync | 2026-12-01 14:00 → 15:00"),
            ("Dîner chez Léa le 5 à 20h", "Dîner chez Léa | 2026-12-05 20:00 → 21:00"),
            ("Voyage Lisbonne dans 3 jours", "Voyage Lisbonne | 2026-12-03 journée"),
            ("Acheter du pain", "Acheter du pain | -"),
            ("Conf 2 heures jeudi 10h", "Conf | 2026-12-03 10:00 → 12:00"),
        ]
        var ok = 0
        for (input, want) in cases {
            let got = p(input)
            if got == want { ok += 1 } else { print("ÉCHEC  « \(input) »\n   obtenu : \(got)\n   attendu : \(want)") }
        }
        print("Analyseur : \(ok)/\(cases.count) cas justes")
        return ok == cases.count
    }

    static func eventKit() {
        let store = Store.shared
        var lines: [String] = []
        func check(_ name: String, _ cond: Bool) { lines.append((cond ? "OK    " : "ÉCHEC ") + name) }
        guard let tc = try? store.testCalendar() else { log("ÉCHEC agenda de test"); return }
        check("agenda de test « \(tc.title) » (source : \(tc.source?.title ?? "?"))", true)
        let day = Days.today + 1
        let s = Days.at(day, 9 * 60), e = Days.at(day, 10 * 60)
        func inTest() -> [EKEvent] {
            store.ek.events(matching: store.ek.predicateForEvents(withStart: Days.date(day - 1), end: Days.date(day + 2), calendars: [tc]))
                .filter { $0.title?.hasPrefix("Auto-test") == true }
        }
        func range() -> String? { inTest().first.map { Fmt.range($0.startDate, $0.endDate) } }
        for x in inTest() { try? store.remove(x, span: .thisEvent) }
        // Chaque étape dans son propre tour de boucle, comme des clics distincts (un pas d'annulation chacun).
        func glisser() -> EKEvent? { inTest().first { $0.title == "Auto-test glisser" } }
        let wait: [() -> Void] = Array(repeating: {}, count: 7)
        let steps: [() -> Void] = [
            { Ops.create(title: "Auto-test création", start: s, end: e, allDay: false, calendar: tc) },
            { check("création dans l'agenda de test", inTest().count == 1)
              if let c = inTest().first { Ops.move(c, start: s.addingTimeInterval(3600), end: e.addingTimeInterval(5400)) } },
            { check("déplacement + redimensionnement (10:00–11:30)", range() == "10:00 – 11:30"); Ops.undo.undo() },
            { check("annuler le déplacement (retour 09:00–10:00)", range() == "09:00 – 10:00"); Ops.undo.redo() },
            { check("rétablir le déplacement", range() == "10:00 – 11:30")
              if let c = inTest().first { Ops.duplicate(c, start: c.startDate.addingTimeInterval(3 * 3600)) } },
            { check("dupliquer", inTest().count == 2); Ops.undo.undo() },
            { check("annuler la duplication", inTest().count == 1)
              if let c = inTest().first { _ = Ops.edit(c, span: .thisEvent) { $0.title = "Auto-test renommé"; $0.location = "Paris" } } },
            { check("modifier titre et lieu", inTest().first?.title == "Auto-test renommé" && inTest().first?.location == "Paris")
              if let c = inTest().first { Ops.delete(c) } },
            { check("supprimer", inTest().isEmpty); Ops.undo.undo() },
            // Déplacer au lendemain un événement affiché dans le panneau, puis modifier sa fin et « toute la journée » depuis le
            // panneau. Attention : fenêtre en arrière-plan, SwiftUI ne met pas le panneau à jour, donc ces étapes n'attrapent pas
            // le bug du 01/12 (onChange qui décalait la fin) : celui-là se vérifie à la souris (CLAUDE.md).
            { if let x = Ops.create(title: "Auto-test glisser", start: Days.at(day, 13 * 60 + 45), end: Days.at(day, 15 * 60 + 30), allDay: false, calendar: tc) {
                  AppDelegate.shared.main.gridSelected(Ev(x))
              } },
            { if let c = glisser() {
                  let s2 = Days.cal.date(byAdding: .day, value: 1, to: c.startDate)!, e2 = Days.cal.date(byAdding: .day, value: 1, to: c.endDate)!
                  Ops.move(c, start: s2, end: e2)
                  if let id = c.eventIdentifier, let m = store.find(id: id, start: s2) { AppDelegate.shared.main.gridSelected(Ev(m)) }
              } },
        ] + wait + [
            { let c = glisser()
              check("déplacer au lendemain : même horaire (le bug d'affichage du panneau se vérifie à la souris, voir CLAUDE.md)", c.map { Days.index($0.startDate) == day + 1 && Fmt.range($0.startDate, $0.endDate) == "13:45 – 15:30" && !$0.isAllDay } == true)
              // Modification de la fin depuis le panneau.
              let m = AppDelegate.shared.main.detailModel
              check("le panneau affiche l'événement déplacé", m.ev?.title == "Auto-test glisser" && Days.index(m.start) == day + 1)
              m.end = Days.at(day + 1, 16 * 60)
              m.changed() },
        ] + wait + [
            { let c = glisser()
              check("panneau : fin changée à 16:00, début inchangé", c.map { Fmt.range($0.startDate, $0.endDate) } == "13:45 – 16:00")
              let m = AppDelegate.shared.main.detailModel
              m.allDay = true
              m.changed() },
        ] + wait + [
            { check("panneau : passer en « toute la journée »", glisser()?.isAllDay == true)
              AppDelegate.shared.main.gridSelected(nil) },
            { check("annuler la suppression (événement recréé)", inTest().first?.title == "Auto-test renommé")
              let p = QuickAdd.parse("Auto-test dej Marc demain 13h")
              if let ps = p.start, let pe = p.end {
                  let x = Ops.create(title: p.title, start: ps, end: pe, allDay: p.allDay, calendar: tc)
                  check("création en une ligne « Auto-test dej Marc demain 13h »", x.map { Fmt.range($0.startDate, $0.endDate) } == "13:00 – 14:00")
              }
              // Garde-fou : toute écriture hors de l'agenda de test doit être refusée.
              if let real = store.ek.calendars(for: .event).first(where: { $0.allowsContentModifications && $0.title != testCalendarTitle }) {
                  let x = EKEvent(eventStore: store.ek)
                  x.calendar = real
                  x.title = "NE DOIT PAS EXISTER"
                  x.startDate = s
                  x.endDate = e
                  var refused = false
                  do { try store.save(x, span: .thisEvent) } catch { refused = true }
                  check("écriture refusée dans un vrai agenda (« \(real.title) »)", refused)
              }
              for x in inTest() { try? store.remove(x, span: .thisEvent) }
              check("nettoyage de l'agenda de test", inTest().isEmpty)
              Ops.undo.removeAllActions()
              let out = lines.joined(separator: "\n")
              log("AUTOTEST EK\n" + out)
              if CommandLine.arguments.contains("--quit-after-test") { NSApp.terminate(nil) } },
        ]
        func run(_ i: Int) {
            guard i < steps.count else { return }
            steps[i]()
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { run(i + 1) }
        }
        run(0)
    }

    /// Vide l'agenda de test (il reste en place, vide).
    static func clearTest() {
        let store = Store.shared
        guard let tc = try? store.testCalendar() else { return }
        let t = Days.today
        var n = 0
        for e in store.ek.events(matching: store.ek.predicateForEvents(withStart: Days.date(t - 60), end: Days.date(t + 60), calendars: [tc])) {
            if (try? store.remove(e, span: .futureEvents)) != nil { n += 1 }
        }
        log("Agenda de test vidé : \(n) événements")
        store.refetch(t - 8, t + 9)
    }

    /// Événements de démonstration de la semaine, dans l'agenda de test uniquement (pour les captures et les essais à la souris).
    static func seedDemo(_ c: MainController) {
        let store = Store.shared
        guard let tc = try? store.testCalendar() else { return }
        let t = Days.today
        let existing = store.ek.events(matching: store.ek.predicateForEvents(withStart: Days.date(t - 7), end: Days.date(t + 14), calendars: [tc]))
        if !existing.isEmpty { return }
        func add(_ title: String, _ d: Int, _ h0: Double, _ h1: Double, url: String? = nil, loc: String? = nil, allDay: Int = 0) {
            let e = EKEvent(eventStore: store.ek)
            e.calendar = tc
            e.title = title
            if allDay > 0 {
                e.isAllDay = true
                e.startDate = Days.date(t + d)
                e.endDate = Days.date(t + d + allDay)
            } else {
                e.startDate = Days.at(t + d, h0 * 60)
                e.endDate = Days.at(t + d, h1 * 60)
            }
            e.url = url.flatMap(URL.init(string:))
            e.location = loc
            try? store.save(e, span: .thisEvent)
        }
        // Semaine fictive (captures du README) : uniquement dans l'agenda de test.
        let w = Days.weekStart(t) - t
        add("Weekly planning", w, 9, 10, url: "https://meet.google.com/abc-defg-hij")
        add("Design review", w, 11, 12.5)
        add("Call with Marc", w, 11.5, 12)
        add("Lunch with Sarah", w, 13, 14, loc: "Café de Flore")
        add("Deep work", w + 1, 9, 12)
        add("Client demo", w + 1, 14, 15, loc: "https://zoom.us/j/123456789")
        add("1:1 Léa", w + 1, 16, 16.5, url: "https://meet.google.com/xyz-abcd-efg")
        add("Product meetup", w + 2, 0, 0, allDay: 2)
        add("Standup", w + 2, 9.5, 9.75, url: "https://meet.google.com/abc-defg-hij")
        add("Hiring interview", w + 2, 15, 16, url: "https://teams.microsoft.com/l/meetup-join/demo")
        add("Gym", w + 2, 18, 19)
        add("Standup", w + 3, 9.5, 9.75, url: "https://meet.google.com/abc-defg-hij")
        add("Roadmap workshop", w + 3, 10, 12.5)
        add("Dentist", w + 3, 17, 17.75, loc: "12 rue de Rivoli")
        add("Standup", w + 4, 9.5, 9.75, url: "https://meet.google.com/abc-defg-hij")
        add("Investor update", w + 4, 11, 12)
        add("Team drinks", w + 4, 18.5, 20.5, loc: "Le Perchoir")
        add("Market & brunch", w + 5, 11, 13)
        add("Run", w + 6, 10, 11)
        // Deuxième semaine, pour que le défilement montre des jours remplis.
        add("Standup", w + 7, 9.5, 9.75, url: "https://meet.google.com/abc-defg-hij")
        add("Quarterly review", w + 7, 10, 12)
        add("Lunch with Tom", w + 7, 12.5, 13.5, loc: "Big Mamma")
        add("Focus time", w + 8, 9, 11.5)
        add("Partner call", w + 8, 14, 15, url: "https://zoom.us/j/987654321")
        add("Offsite", w + 9, 0, 0, allDay: 2)
        add("Standup", w + 9, 9.5, 9.75, url: "https://meet.google.com/abc-defg-hij")
        add("Sprint planning", w + 9, 10, 11.5)
        add("Yoga", w + 9, 18, 19)
        add("Standup", w + 10, 9.5, 9.75, url: "https://meet.google.com/abc-defg-hij")
        add("Board prep", w + 10, 13, 15)
        add("Cinema", w + 10, 20, 22)
        add("Demo day", w + 11, 14, 16.5)
        add("Brunch", w + 12, 11, 12.5)
        add("Long run", w + 13, 9, 10.5)
        store.refetch(t - 8, t + 16)
    }
}
