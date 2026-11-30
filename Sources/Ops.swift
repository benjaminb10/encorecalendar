// Modifications d'événements, toutes annulables (Cmd+Z). Pour un événement récurrent, on demande
// « cet événement » ou « tous les suivants », comme Notion Calendar.
import AppKit
import EventKit

/// Ce qu'il faut pour recréer ou remettre un événement dans son état d'avant.
struct Snapshot {
    let id: String?
    let title: String?
    let start: Date
    let end: Date
    let allDay: Bool
    let location: String?
    let notes: String?
    let url: URL?
    let calendar: EKCalendar?
    let alarms: [EKAlarm]

    init(_ e: EKEvent) {
        id = e.eventIdentifier
        title = e.title
        start = e.startDate
        end = e.endDate
        allDay = e.isAllDay
        location = e.location
        notes = e.notes
        url = e.url
        calendar = e.calendar
        alarms = (e.alarms ?? []).map { $0.copy() as! EKAlarm }
    }

    func apply(to e: EKEvent, times: Bool = true) {
        e.title = title
        if times {
            e.startDate = start
            e.endDate = end
            e.isAllDay = allDay
        }
        e.location = location
        e.notes = notes
        e.url = url
        if let calendar { e.calendar = calendar }
    }
}

enum Ops {
    static let undo: UndoManager = {
        let u = UndoManager()
        u.levelsOfUndo = 50
        return u
    }()
    static var store: Store { .shared }

    static func fail(_ err: Error) {
        NSSound.beep()
        let a = NSAlert()
        a.messageText = "Modification impossible"
        a.informativeText = err.localizedDescription
        a.runModal()
    }

    /// nil = annulé par l'utilisateur.
    static func askSpan(_ e: EKEvent, verb: String) -> EKSpan? {
        guard e.hasRecurrenceRules else { return .thisEvent }
        let a = NSAlert()
        a.messageText = "\(verb) un événement récurrent"
        a.informativeText = "« \(e.title ?? "") » se répète. Que faut-il \(verb.lowercased()) ?"
        a.addButton(withTitle: "Cet événement")
        a.addButton(withTitle: "Tous les suivants")
        a.addButton(withTitle: "Annuler")
        switch a.runModal() {
        case .alertFirstButtonReturn: return .thisEvent
        case .alertSecondButtonReturn: return .futureEvents
        default: return nil
        }
    }

    private static func refresh(_ dates: [Date]) {
        let idx = dates.map(Days.index)
        store.refetch((idx.min() ?? 0) - 1, (idx.max() ?? 0) + 1)
    }

    // MARK: Création

    @discardableResult
    static func create(title: String, start: Date, end: Date, allDay: Bool, calendar: EKCalendar? = nil,
                       location: String? = nil, notes: String? = nil, url: URL? = nil) -> EKEvent? {
        guard let cal = calendar ?? store.defaultCalendar else {
            fail(Store.WriteError.readOnly)
            return nil
        }
        let e = EKEvent(eventStore: store.ek)
        e.calendar = cal
        e.title = title
        e.startDate = start
        e.endDate = end
        e.isAllDay = allDay
        e.location = location
        e.notes = notes
        e.url = url
        do { try store.save(e, span: .thisEvent) } catch { fail(error); return nil }
        let id = e.eventIdentifier
        undo.registerUndo(withTarget: store) { _ in
            if let id, let x = store.find(id: id, start: start) { deleteNow(x, span: .thisEvent, label: "Créer") }
        }
        undo.setActionName("Créer")
        refresh([start, end])
        return e
    }

    // MARK: Déplacer / redimensionner

    static func move(_ e: EKEvent, start: Date, end: Date, allDay: Bool? = nil, askedSpan: EKSpan? = nil) {
        guard let span = askedSpan ?? askSpan(e, verb: "Modifier") else { refresh([e.startDate]); return }
        let before = Snapshot(e)
        e.startDate = start
        e.endDate = end
        if let allDay { e.isAllDay = allDay }
        do { try store.save(e, span: span) } catch { e.reset(); fail(error); refresh([before.start]); return }
        let id = e.eventIdentifier
        undo.registerUndo(withTarget: store) { _ in
            if let id, let x = store.find(id: id, start: start) {
                move(x, start: before.start, end: before.end, allDay: before.allDay, askedSpan: span)
            }
        }
        undo.setActionName("Déplacer")
        refresh([before.start, before.end, start, end])
    }

    // MARK: Dupliquer

    @discardableResult
    static func duplicate(_ e: EKEvent, start: Date? = nil) -> EKEvent? {
        let s = start ?? e.startDate!
        let dur = e.endDate.timeIntervalSince(e.startDate)
        let x = EKEvent(eventStore: store.ek)
        Snapshot(e).apply(to: x)
        x.calendar = Store.canWrite(e.calendar) ? e.calendar : store.defaultCalendar
        x.startDate = s
        x.endDate = s.addingTimeInterval(dur)
        for a in e.alarms ?? [] { x.addAlarm(a.copy() as! EKAlarm) }
        do { try store.save(x, span: .thisEvent) } catch { fail(error); return nil }
        let id = x.eventIdentifier
        undo.registerUndo(withTarget: store) { _ in
            if let id, let y = store.find(id: id, start: s) { deleteNow(y, span: .thisEvent, label: "Dupliquer") }
        }
        undo.setActionName("Dupliquer")
        refresh([s, x.endDate])
        return x
    }

    // MARK: Supprimer

    static func delete(_ e: EKEvent) {
        guard let span = askSpan(e, verb: "Supprimer") else { return }
        deleteNow(e, span: span, label: "Supprimer")
    }

    private static func deleteNow(_ e: EKEvent, span: EKSpan, label: String) {
        let snap = Snapshot(e)
        let wasRecurring = e.hasRecurrenceRules
        do { try store.remove(e, span: span) } catch { fail(error); return }
        if !wasRecurring {
            // Annuler une suppression : on recrée l'événement à l'identique (sans les invités, que macOS ne laisse pas écrire).
            undo.registerUndo(withTarget: store) { _ in
                let x = EKEvent(eventStore: store.ek)
                snap.apply(to: x)
                for a in snap.alarms { x.addAlarm(a) }
                do { try store.save(x, span: .thisEvent) } catch { fail(error); return }
                let id = x.eventIdentifier
                undo.registerUndo(withTarget: store) { _ in
                    if let id, let y = store.find(id: id, start: snap.start) { deleteNow(y, span: .thisEvent, label: label) }
                }
                refresh([snap.start, snap.end])
            }
            undo.setActionName(label)
        }
        refresh([snap.start, snap.end])
    }

    // MARK: Modification depuis le panneau de détail

    /// Applique `change` à l'événement puis enregistre ; annulable.
    static func edit(_ e: EKEvent, label: String = "Modifier", span: EKSpan? = nil, _ change: (EKEvent) -> Void) -> Bool {
        guard let span = span ?? askSpan(e, verb: "Modifier") else { e.reset(); return false }
        let before = Snapshot(e)
        change(e)
        do { try store.save(e, span: span) } catch { e.reset(); fail(error); return false }
        let id = e.eventIdentifier, newStart = e.startDate!
        undo.registerUndo(withTarget: store) { _ in
            if let id, let x = store.find(id: id, start: newStart) {
                _ = edit(x, label: label, span: span) { before.apply(to: $0) }
            }
        }
        undo.setActionName(label)
        refresh([before.start, before.end, e.startDate, e.endDate])
        return true
    }

    // MARK: Invitations

    /// EventKit n'a pas d'API publique pour répondre à une invitation. On essaie la propriété interne
    /// qu'utilise Calendrier d'Apple ; si elle n'existe pas, on ouvre l'événement dans Calendrier.
    static func respond(_ e: EKEvent, _ status: EKParticipantStatus) {
        let sel = NSSelectorFromString("setParticipationStatus:")
        if e.responds(to: sel), Store.canWrite(e.calendar) || e.calendar?.allowsContentModifications == true, !isTestMode {
            let before = e.attendees?.first(where: { $0.isCurrentUser })?.participantStatus ?? .unknown
            e.setValue(status.rawValue, forKey: "participationStatus")
            do {
                try store.ek.save(e, span: .thisEvent, commit: true)
                undo.registerUndo(withTarget: store) { _ in respond(e, before) }
                undo.setActionName("Répondre")
                refresh([e.startDate])
                return
            } catch {
                e.reset()
                log("Réponse à l'invitation par EventKit impossible : \(error)")
            }
        }
        openInAppleCalendar(e)
    }

    static func openInAppleCalendar(_ e: EKEvent) {
        if let id = e.calendarItemExternalIdentifier?.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed),
           let u = URL(string: "ical://ekevent/\(id)?method=show&options=more") {
            NSWorkspace.shared.open(u)
        } else {
            NSWorkspace.shared.open(URL(fileURLWithPath: "/System/Applications/Calendar.app"))
        }
    }
}
