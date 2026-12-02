// Panneau de détail à droite : voir et modifier un événement, ou créer le brouillon dessiné sur la grille.
// En mode disponibilités, il affiche le texte prêt à envoyer.
import AppKit
import EventKit
import SwiftUI

enum Rec: String, CaseIterable, Identifiable {
    case none, daily, weekdays, weekly, biweekly, monthly, yearly, custom
    var id: String { rawValue }
    var label: String {
        switch self {
        case .none: return "Ne se répète pas"
        case .daily: return "Tous les jours"
        case .weekdays: return "Du lundi au vendredi"
        case .weekly: return "Toutes les semaines"
        case .biweekly: return "Toutes les deux semaines"
        case .monthly: return "Tous les mois"
        case .yearly: return "Tous les ans"
        case .custom: return "Personnalisée"
        }
    }
    static func of(_ e: EKEvent) -> Rec {
        guard let r = e.recurrenceRules?.first else { return .none }
        switch (r.frequency, r.interval) {
        case (.daily, 1): return .daily
        case (.weekly, 1):
            if let d = r.daysOfTheWeek, d.count == 5, Set(d.map(\.dayOfTheWeek.rawValue)) == Set(2...6) { return .weekdays }
            return .weekly
        case (.weekly, 2): return .biweekly
        case (.monthly, 1): return .monthly
        case (.yearly, 1): return .yearly
        default: return .custom
        }
    }
    var rule: EKRecurrenceRule? {
        switch self {
        case .none, .custom: return nil
        case .daily: return EKRecurrenceRule(recurrenceWith: .daily, interval: 1, end: nil)
        case .weekdays:
            return EKRecurrenceRule(recurrenceWith: .weekly, interval: 1,
                                    daysOfTheWeek: [.monday, .tuesday, .wednesday, .thursday, .friday].map { EKRecurrenceDayOfWeek($0) },
                                    daysOfTheMonth: nil, monthsOfTheYear: nil, weeksOfTheYear: nil, daysOfTheYear: nil, setPositions: nil, end: nil)
        case .weekly: return EKRecurrenceRule(recurrenceWith: .weekly, interval: 1, end: nil)
        case .biweekly: return EKRecurrenceRule(recurrenceWith: .weekly, interval: 2, end: nil)
        case .monthly: return EKRecurrenceRule(recurrenceWith: .monthly, interval: 1, end: nil)
        case .yearly: return EKRecurrenceRule(recurrenceWith: .yearly, interval: 1, end: nil)
        }
    }
}

struct Att: Identifiable {
    let id = UUID()
    let name: String
    let email: String?
    let status: EKParticipantStatus
    let me: Bool
    let organizer: Bool
}

final class DetailModel: ObservableObject {
    weak var ctl: MainController?
    @Published var ev: Ev?
    /// L'objet EventKit de l'événement affiché, relu une fois au chargement.
    var ekRef: EKEvent?
    @Published var isDraft = false
    @Published var title = ""
    @Published var start = Date()
    @Published var end = Date()
    @Published var allDay = false
    @Published var location = ""
    @Published var notes = ""
    @Published var url = ""
    @Published var calID = ""
    @Published var alarm: Int = -1
    @Published var rec: Rec = .none
    @Published var attendees: [Att] = []
    @Published var focusTitle = false
    @Published var myStatus: EKParticipantStatus = .unknown
    @Published var waitingMeet = false
    private var original: [String: AnyHashable] = [:]
    private var loading = false

    var writable: Bool { isDraft || (ev?.writable ?? false) }
    var video: URL? { Video.find(in: [url, location, notes]) }

    static let alarmChoices: [(Int, String)] = [(-1, "Aucun rappel"), (0, "Au début"), (5, "5 min avant"), (10, "10 min avant"),
                                                (15, "15 min avant"), (30, "30 min avant"), (60, "1 h avant"), (1440, "1 jour avant")]

    private func fields() -> [String: AnyHashable] {
        var f: [String: AnyHashable] = [:]
        f["title"] = title
        f["start"] = start
        f["end"] = end
        f["allDay"] = allDay
        f["location"] = location
        f["notes"] = notes
        f["url"] = url
        f["cal"] = calID
        f["alarm"] = alarm
        f["rec"] = rec.rawValue
        return f
    }
    var dirty: Bool { !isDraft && ev != nil && fields() != original }

    func load(_ ev: Ev?, keepEdits: Bool = false) {
        if !keepEdits, dirty, ev?.key != self.ev?.key { commit() }
        loading = true
        defer { loading = false }
        isDraft = false
        self.ev = ev
        waitingMeet = false
        guests = []; guestDraft = ""; meetRequested = false; googleError = nil; meetError = nil
        ekRef = ev?.ek
        guard let ev, let e = ekRef else {
            attendees = []
            return
        }
        title = e.title ?? ""
        start = e.startDate
        end = e.endDate
        allDay = e.isAllDay
        location = e.location ?? ""
        notes = e.notes ?? ""
        url = e.url?.absoluteString ?? ""
        calID = e.calendar?.calendarIdentifier ?? ""
        alarm = e.alarms?.first.map { Int(-$0.relativeOffset / 60) } ?? -1
        rec = Rec.of(e)
        myStatus = ev.status
        attendees = (e.attendees ?? []).map { p in
            Att(name: p.name ?? p.url.absoluteString.replacingOccurrences(of: "mailto:", with: ""),
                email: p.url.scheme == "mailto" ? p.url.absoluteString.replacingOccurrences(of: "mailto:", with: "") : nil,
                status: p.participantStatus, me: p.isCurrentUser,
                organizer: e.organizer.map { $0.url == p.url } ?? false)
        }
        if let o = e.organizer, !attendees.contains(where: { $0.organizer }) {
            attendees.insert(Att(name: o.name ?? "Organisateur", email: nil, status: .accepted, me: o.isCurrentUser, organizer: true), at: 0)
        }
        original = fields()
    }

    func loadDraft(start: Date, end: Date, allDay: Bool) {
        loading = true
        defer { loading = false }
        ev = nil
        ekRef = nil
        isDraft = true
        guests = []; guestDraft = ""; meetRequested = false; googleError = nil; meetError = nil
        title = ""
        self.start = start
        self.end = end
        self.allDay = allDay
        location = ""
        notes = ""
        url = ""
        calID = Store.shared.defaultCalendar?.calendarIdentifier ?? ""
        alarm = allDay ? -1 : 10
        rec = .none
        attendees = []
        myStatus = .unknown
        focusTitle = true
    }

    /// Enregistre les changements (événement existant) ou crée le brouillon.
    func commit() {
        guard !loading else { return }
        if end <= start { end = start.addingTimeInterval(allDay ? 86400 : 1800) }
        if isDraft {
            let cal = Store.shared.calendars.first { $0.calendarIdentifier == calID }
            let t = title.trimmingCharacters(in: .whitespaces)
            var s = start, e = end
            if allDay { s = Days.cal.startOfDay(for: s); e = max(Days.cal.startOfDay(for: e), s.addingTimeInterval(86400)) }
            if useGoogle && (!guests.isEmpty || meetRequested) {
                // Invités ou Meet : l'événement est créé directement chez Google (qui envoie les invitations),
                // macOS le synchronise ensuite.
                googleBusy = true
                Google.shared.create(title: t.isEmpty ? "Nouvel événement" : t, start: s, end: e, allDay: allDay, calendar: cal,
                                     location: location, notes: notes, guests: guests, meet: meetRequested,
                                     alarmMinutes: alarm >= 0 ? alarm : nil) { [weak self] r in
                    guard let self else { return }
                    self.googleBusy = false
                    switch r {
                    case .success: self.ctl?.cancelDraft()
                    case let .failure(err): self.googleError = err.localizedDescription
                    }
                }
                return
            }
            guard let x = Ops.create(title: t.isEmpty ? "Nouvel événement" : t, start: s, end: e, allDay: allDay, calendar: cal,
                                     location: location.isEmpty ? nil : location, notes: notes.isEmpty ? nil : notes,
                                     url: URL(string: url.trimmingCharacters(in: .whitespaces))) else { return }
            applyExtras(x, save: true)
            ctl?.cancelDraft()
            ctl?.selectAfterWrite(x)
            return
        }
        guard let ev, let e = ekRef ?? ev.ek, dirty else { return }
        let o = original
        let ok = Ops.edit(e) { x in
            if title != o["title"] as? String { x.title = title }
            if location != o["location"] as? String { x.location = location.isEmpty ? nil : location }
            if notes != o["notes"] as? String { x.notes = notes.isEmpty ? nil : notes }
            if url != o["url"] as? String { x.url = URL(string: url.trimmingCharacters(in: .whitespaces)) }
            if allDay != o["allDay"] as? Bool { x.isAllDay = allDay }
            if start != o["start"] as? Date || end != o["end"] as? Date || allDay != o["allDay"] as? Bool {
                x.startDate = start
                x.endDate = end
            }
            if calID != o["cal"] as? String, let c = Store.shared.calendars.first(where: { $0.calendarIdentifier == calID }) { x.calendar = c }
            if alarm != o["alarm"] as? Int || rec.rawValue != o["rec"] as? String { applyExtras(x, save: false) }
        }
        if ok { original = fields() } else { load(ev) }
    }

    private func applyExtras(_ x: EKEvent, save: Bool) {
        let wantsAlarm = alarm >= 0
        let wantsRec = rec != .none && rec != .custom
        if save && !wantsAlarm && !wantsRec { return }
        for a in x.alarms ?? [] { x.removeAlarm(a) }
        if wantsAlarm { x.addAlarm(EKAlarm(relativeOffset: -Double(alarm) * 60)) }
        if rec != .custom {
            for r in x.recurrenceRules ?? [] { x.removeRecurrenceRule(r) }
            if let r = rec.rule { x.addRecurrenceRule(r) }
        }
        if save { try? Store.shared.save(x, span: .thisEvent) }
    }

    /// Changement « discret » (heure, agenda, rappel…) : enregistré tout de suite pour un événement existant.
    func changed() {
        guard !loading, !isDraft else {
            if isDraft { ctl?.grid.draft = (start, end, allDay); ctl?.month.draft = (start, end, allDay) }
            return
        }
        commitWork?.cancel()
        let w = DispatchWorkItem { [weak self] in self?.commit() }
        commitWork = w
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.8, execute: w)
    }
    private var commitWork: DispatchWorkItem?

    // MARK: Visio

    /// Ouvre meet.new ; dès que le lien est copié et qu'on revient dans l'appli, il est ajouté.
    @Published var meetError: String?
    /// Invités ajoutés dans le panneau (envoyés par Google) et lien Meet demandé pour un brouillon.
    @Published var guests: [String] = []
    @Published var guestDraft = ""
    @Published var meetRequested = false
    @Published var googleBusy = false
    @Published var googleError: String?

    var calendar: EKCalendar? { Store.shared.calendars.first { $0.calendarIdentifier == calID } }
    var isGoogleCal: Bool { Google.isGoogle(calendar) }
    var useGoogle: Bool { isGoogleCal && Google.shared.connected }

    /// Ajoute un invité : tout de suite chez Google pour un événement existant, à la création pour un brouillon.
    func addGuest() {
        let mail = guestDraft.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard mail.contains("@"), mail.contains("."), !mail.contains(" ") else { googleError = "Adresse email invalide."; return }
        guestDraft = ""
        googleError = nil
        if isDraft { if !guests.contains(mail) { guests.append(mail) }; return }
        guard let e = ekRef ?? ev?.ek else { return }
        googleBusy = true
        guests.append(mail)
        Google.shared.update(e, addGuests: [mail], addMeet: false) { [weak self] r in
            guard let self else { return }
            self.googleBusy = false
            if case let .failure(err) = r { self.googleError = err.localizedDescription; self.guests.removeAll { $0 == mail } }
        }
    }

    /// Crée la réunion Meet tout seul (navigateur par défaut, en arrière-plan) et met le lien dans l'événement.
    func addMeet() {
        guard !waitingMeet else { return }
        if useGoogle {
            // Par l'API Google : rien ne s'ouvre, le lien est rattaché à l'événement chez Google.
            if isDraft { meetRequested = true; return }
            guard let e = ekRef ?? ev?.ek else { return }
            waitingMeet = true
            meetError = nil
            Google.shared.update(e, addGuests: [], addMeet: true) { [weak self] r in
                guard let self else { return }
                self.waitingMeet = false
                switch r {
                case let .success(u): if let u { self.url = u.absoluteString }
                case let .failure(err): self.meetError = err.localizedDescription
                }
            }
            return
        }
        waitingMeet = true
        meetError = nil
        let key = ev?.key
        Meet.create { [weak self] r in
            guard let self else { return }
            self.waitingMeet = false
            switch r {
            case let .success(u):
                guard self.isDraft || self.ev?.key == key else { return }
                self.url = u.absoluteString
                if !self.isDraft { self.commit() }
            case let .failure(e):
                self.meetError = e.localizedDescription
            }
        }
    }

    func checkPasteboardForMeet() {
        guard waitingMeet, let s = NSPasteboard.general.string(forType: .string),
              let u = Video.find(in: [s]), u.host?.contains("meet.google") == true else { return }
        waitingMeet = false
        url = u.absoluteString
        if isDraft { return }
        commit()
    }
}

// MARK: Vue

struct DetailPanel: View {
    @ObservedObject var model: DetailModel
    let ctl: MainController
    @ObservedObject var state: AppState
    @FocusState private var titleFocused: Bool

    init(model: DetailModel, ctl: MainController) {
        self.model = model
        self.ctl = ctl
        self.state = ctl.state
    }

    var body: some View {
        Group {
            if state.availMode {
                AvailabilityView(ctl: ctl, state: state)
            } else if model.isDraft || model.ev != nil {
                content
            } else {
                Color.clear
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color.panel)
        .overlay(alignment: .leading) { Rectangle().fill(Color.line).frame(width: 1) }
    }

    private var calendars: [EKCalendar] { Store.shared.calendars.filter { Store.canWrite($0) || $0.calendarIdentifier == model.calID } }
    private var calColor: Color {
        let c = Store.shared.calendars.first { $0.calendarIdentifier == model.calID }?.color ?? model.ev?.color ?? .systemBlue
        return Color(nsColor: Tint.ui(c))
    }

    private var content: some View {
        let editable = model.writable
        return VStack(alignment: .leading, spacing: 0) {
            HStack {
                Menu {
                    ForEach(calendars, id: \.calendarIdentifier) { c in
                        Button(c.title + (c.source.map { " · \($0.title)" } ?? "")) { model.calID = c.calendarIdentifier; model.changed() }
                    }
                } label: {
                    HStack(spacing: 6) {
                        Circle().fill(calColor).frame(width: 9, height: 9)
                        Text(Store.shared.calendars.first { $0.calendarIdentifier == model.calID }?.title ?? (model.ev?.holiday == true ? "Jours fériés" : ""))
                            .font(.system(size: 12, weight: .medium)).foregroundStyle(Color.dim)
                    }
                }
                .menuStyle(.borderlessButton).fixedSize().disabled(!editable)
                Spacer()
                ToolButton(symbol: "xmark", help: "Fermer (Échap)") {
                    if model.isDraft { ctl.cancelDraft() } else { ctl.gridSelected(nil) }
                }
            }
            .padding(.top, 40)
            .padding(.horizontal, 16)

            TextField(model.isDraft ? "Nouvel événement" : "Titre", text: $model.title, axis: .vertical)
                .textFieldStyle(.plain)
                .font(.system(size: 19, weight: .semibold))
                .lineLimit(1...4)
                .focused($titleFocused)
                .disabled(!editable)
                .onSubmit { model.commit() }
                .padding(.horizontal, 16).padding(.top, 10).padding(.bottom, 12)

            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    timeSection(editable)
                    videoSection(editable)
                    row("mappin.and.ellipse") {
                        TextField("Lieu", text: $model.location).textFieldStyle(.plain).disabled(!editable)
                            .onSubmit { model.commit() }
                    }
                    row("bell") {
                        Picker("", selection: user(\.alarm)) {
                            ForEach(DetailModel.alarmChoices, id: \.0) { Text($0.1).tag($0.0) }
                        }
                        .labelsHidden().pickerStyle(.menu).fixedSize().disabled(!editable)
                    }
                    if !model.attendees.isEmpty { attendeesSection }
                    if editable && model.isGoogleCal { inviteSection }
                    row("text.alignleft") {
                        TextField("Notes", text: $model.notes, axis: .vertical)
                            .textFieldStyle(.plain).lineLimit(1...14).disabled(!editable)
                            .font(.system(size: 12.5))
                    }
                }
                .padding(.horizontal, 16)
                .padding(.bottom, 16)
            }

            Divider().overlay(Color.line)
            footer(editable).padding(12)
        }
        .font(.system(size: 13))
        .onAppear { if model.focusTitle { titleFocused = true; model.focusTitle = false } }
        .onChange(of: model.focusTitle) { if model.focusTitle { titleFocused = true; model.focusTitle = false } }
        .onChange(of: state.draftID) { titleFocused = true }
        .onExitCommand { if model.isDraft { ctl.cancelDraft() } else { ctl.gridSelected(nil) } }
    }

    /// Liaison qui n'enregistre que les changements faits par l'utilisateur. (Un `onChange` se déclenchait aussi quand
    /// le panneau rechargeait l'événement après un glisser-déposer : la fin était décalée une 2e fois et réenregistrée.)
    private func user<T: Equatable>(_ kp: ReferenceWritableKeyPath<DetailModel, T>, _ also: ((T, T) -> Void)? = nil) -> Binding<T> {
        Binding(get: { model[keyPath: kp] }, set: { new in
            let old = model[keyPath: kp]
            guard old != new else { return }
            model[keyPath: kp] = new
            also?(old, new)
            model.changed()
        })
    }

    private func row<C: View>(_ symbol: String, @ViewBuilder _ c: () -> C) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Image(systemName: symbol).font(.system(size: 12)).foregroundStyle(Color.faint).frame(width: 16)
            c()
            Spacer(minLength: 0)
        }
    }

    private func timeSection(_ editable: Bool) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            row("clock") {
                VStack(alignment: .leading, spacing: 6) {
                    if editable {
                        HStack(spacing: 6) {
                            // Déplacer le début garde la durée, comme partout ailleurs.
                            DatePicker("", selection: user(\.start) { old, new in model.end = model.end.addingTimeInterval(new.timeIntervalSince(old)) },
                                       displayedComponents: model.allDay ? [.date] : [.date, .hourAndMinute])
                                .labelsHidden().datePickerStyle(.field)
                        }
                        HStack(spacing: 6) {
                            Text("à").foregroundStyle(Color.dim)
                            DatePicker("", selection: user(\.end), displayedComponents: model.allDay ? [.date] : [.date, .hourAndMinute])
                                .labelsHidden().datePickerStyle(.field)
                        }
                        Toggle("Toute la journée", isOn: user(\.allDay))
                            .toggleStyle(.checkbox).font(.system(size: 12))
                    } else {
                        Text(model.allDay ? Fmt.dayLong(model.start).capitalized + " · toute la journée"
                             : Fmt.dayLong(model.start).capitalized + "\n" + Fmt.range(model.start, model.end))
                    }
                    if !model.allDay {
                        Text(Fmt.duration(Int(model.end.timeIntervalSince(model.start) / 60)))
                            .font(.system(size: 11)).foregroundStyle(Color.faint)
                    }
                }
            }
            row("repeat") {
                Picker("", selection: user(\.rec)) {
                    ForEach(Rec.allCases.filter { $0 != .custom || model.rec == .custom }) { Text($0.label).tag($0) }
                }
                .labelsHidden().pickerStyle(.menu).fixedSize().disabled(!editable)
            }
        }
    }

    @ViewBuilder
    private func videoSection(_ editable: Bool) -> some View {
        if let v = model.video {
            row("video") {
                VStack(alignment: .leading, spacing: 6) {
                    Button { NSWorkspace.shared.open(v) } label: {
                        Text("Rejoindre \(Video.service(v))").font(.system(size: 12.5, weight: .semibold))
                            .padding(.horizontal, 14).frame(height: 28)
                            .background(RoundedRectangle(cornerRadius: 6).fill(Color.accentRed))
                            .foregroundStyle(.white)
                    }
                    .buttonStyle(.plain)
                    HStack(spacing: 8) {
                        Text(v.absoluteString).font(.system(size: 11)).foregroundStyle(Color.dim).lineLimit(1).truncationMode(.middle)
                        Button {
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(v.absoluteString, forType: .string)
                        } label: { Image(systemName: "doc.on.doc").font(.system(size: 11)) }
                        .buttonStyle(.plain).foregroundStyle(Color.dim).help("Copier le lien")
                    }
                }
            }
        } else if editable && model.meetRequested {
            row("video") {
                HStack(spacing: 8) {
                    Text("Lien Google Meet créé à l'enregistrement").font(.system(size: 12.5, weight: .medium)).foregroundStyle(Color.accentRed)
                    Button { model.meetRequested = false } label: { Image(systemName: "xmark.circle.fill").font(.system(size: 11)) }
                        .buttonStyle(.plain).foregroundStyle(Color.faint).help("Retirer")
                }
            }
        } else if editable {
            row("video") {
                VStack(alignment: .leading, spacing: 6) {
                    Button { model.addMeet() } label: {
                        Text(model.waitingMeet ? "Création du lien Meet…" : "Ajouter un lien Google Meet")
                            .font(.system(size: 12.5, weight: .medium))
                    }
                    .buttonStyle(.plain).foregroundStyle(Color.accentRed).disabled(model.waitingMeet)
                    if let e = model.meetError { Text(e).font(.system(size: 11)).foregroundStyle(Color.dim).fixedSize(horizontal: false, vertical: true) }
                    TextField("ou colle un lien Zoom, Teams…", text: $model.url).textFieldStyle(.plain).font(.system(size: 12))
                        .onSubmit { model.commit() }
                }
            }
        }
    }

    /// Inviter par email : Google envoie l'invitation (compte Google connecté requis).
    @ObservedObject private var google = Google.shared
    @ViewBuilder
    private var inviteSection: some View {
        row("person.badge.plus") {
            VStack(alignment: .leading, spacing: 6) {
                if google.connected {
                    HStack(spacing: 6) {
                        TextField("Inviter (email)", text: $model.guestDraft).textFieldStyle(.plain).font(.system(size: 12.5))
                            .onSubmit { model.addGuest() }
                        if model.googleBusy { ProgressView().controlSize(.small) }
                    }
                    ForEach(model.guests, id: \.self) { g in
                        HStack(spacing: 6) {
                            Image(systemName: model.isDraft ? "envelope" : "paperplane").font(.system(size: 10)).foregroundStyle(Color.faint)
                            Text(g).font(.system(size: 12))
                            Text(model.isDraft ? "invité à la création" : "invitation envoyée").font(.system(size: 10.5)).foregroundStyle(Color.faint)
                            if model.isDraft {
                                Button { model.guests.removeAll { $0 == g } } label: { Image(systemName: "xmark.circle.fill").font(.system(size: 10)) }
                                    .buttonStyle(.plain).foregroundStyle(Color.faint)
                            }
                        }
                    }
                } else {
                    Button(google.connecting ? "Connexion à Google…" : "Connecter Google pour inviter des participants") { google.connect() }
                        .buttonStyle(.plain).foregroundStyle(Color.accentRed).font(.system(size: 12.5, weight: .medium))
                        .disabled(google.connecting || !google.configured)
                }
                if let e = model.googleError { Text(e).font(.system(size: 11)).foregroundStyle(Color.dim).fixedSize(horizontal: false, vertical: true) }
            }
        }
    }

    private var attendeesSection: some View {
        row("person.2") {
            VStack(alignment: .leading, spacing: 6) {
                let counts = Dictionary(grouping: model.attendees, by: { $0.status.rawValue }).mapValues(\.count)
                Text("\(model.attendees.count) participants · \(counts[EKParticipantStatus.accepted.rawValue] ?? 0) oui"
                     + ((counts[EKParticipantStatus.declined.rawValue] ?? 0) > 0 ? " · \(counts[EKParticipantStatus.declined.rawValue]!) non" : "")
                     + ((counts[EKParticipantStatus.pending.rawValue] ?? 0) > 0 ? " · \(counts[EKParticipantStatus.pending.rawValue]!) en attente" : ""))
                    .font(.system(size: 11.5)).foregroundStyle(Color.dim)
                ForEach(model.attendees.prefix(30)) { a in
                    HStack(spacing: 7) {
                        statusIcon(a.status)
                        Text(a.name + (a.me ? " (moi)" : "")).font(.system(size: 12.5)).lineLimit(1)
                        if a.organizer { Text("organise").font(.system(size: 10.5)).foregroundStyle(Color.faint) }
                    }
                    .help(a.email ?? a.name)
                }
                if model.myStatus != .unknown, let ek = model.ekRef {
                    HStack(spacing: 6) {
                        Text("Je viens ?").font(.system(size: 12)).foregroundStyle(Color.dim)
                        respond("Oui", .accepted, ek)
                        respond("Peut-être", .tentative, ek)
                        respond("Non", .declined, ek)
                    }
                    .padding(.top, 4)
                }
            }
        }
    }

    private func respond(_ label: String, _ s: EKParticipantStatus, _ ek: EKEvent) -> some View {
        let on = model.myStatus == s
        return Button { Ops.respond(ek, s) } label: {
            Text(label).font(.system(size: 11.5, weight: .medium))
                .padding(.horizontal, 9).frame(height: 22)
                .background(RoundedRectangle(cornerRadius: 5).fill(on ? Color.accentRed : Color.clear))
                .overlay(RoundedRectangle(cornerRadius: 5).stroke(on ? Color.clear : Color.line, lineWidth: 1))
                .foregroundStyle(on ? Color.white : Color.primary)
        }
        .buttonStyle(.plain)
    }

    private func statusIcon(_ s: EKParticipantStatus) -> some View {
        let (name, color): (String, Color) = {
            switch s {
            case .accepted: return ("checkmark.circle.fill", .green)
            case .declined: return ("xmark.circle.fill", .red)
            case .tentative: return ("questionmark.circle.fill", .orange)
            default: return ("circle.dotted", Color.faint)
            }
        }()
        return Image(systemName: name).font(.system(size: 11)).foregroundStyle(color)
    }

    @ViewBuilder
    private func footer(_ editable: Bool) -> some View {
        if model.isDraft {
            HStack {
                Button("Annuler") { ctl.cancelDraft() }.keyboardShortcut(.cancelAction)
                Spacer()
                Button("Créer") { model.commit() }.keyboardShortcut(.defaultAction)
            }
        } else if let ev = model.ev, let ek = model.ekRef {
            HStack(spacing: 2) {
                if editable {
                    ToolButton(symbol: "trash", help: "Supprimer (⌫)") { ctl.deleteSelected(ev) }
                }
                ToolButton(symbol: "plus.square.on.square", help: "Dupliquer (⌘D)") { ctl.duplicateSelected() }
                ToolButton(symbol: "arrow.up.forward.app", help: "Ouvrir dans Calendrier d'Apple") { Ops.openInAppleCalendar(ek) }
                Spacer()
                if model.dirty {
                    Button("Enregistrer") { model.commit() }.keyboardShortcut(.defaultAction)
                } else if !editable {
                    Text(isTestMode ? "Mode test : lecture seule" : "Lecture seule").font(.system(size: 11)).foregroundStyle(Color.faint)
                }
            }
        } else {
            EmptyView()
        }
    }
}

// MARK: Disponibilités

struct AvailabilityView: View {
    let ctl: MainController
    @ObservedObject var state: AppState
    @State private var english = false
    @State private var copied = false

    var text: String {
        let slots = ctl.grid.slots
        guard !slots.isEmpty else { return "" }
        let grouped = Dictionary(grouping: slots, by: { Days.index($0.start) })
        let tz = TimeZone.current
        var lines: [String] = []
        if english {
            let city = tz.identifier.split(separator: "/").last.map { $0.replacingOccurrences(of: "_", with: " ") } ?? tz.identifier
            lines.append("Here are my availabilities (\(city) time):")
            let df = DateFormatter()
            df.locale = Locale(identifier: "en_US")
            df.dateFormat = "EEEE, MMMM d"
            let tf = DateFormatter()
            tf.locale = Locale(identifier: "en_US")
            tf.dateFormat = "h:mm a"
            for d in grouped.keys.sorted() {
                let r = grouped[d]!.sorted { $0.start < $1.start }.map { "\(tf.string(from: $0.start)) – \(tf.string(from: $0.end))" }
                lines.append("• \(df.string(from: Days.date(d))): " + r.joined(separator: ", "))
            }
        } else {
            let city = tz.identifier.split(separator: "/").last.map { $0.replacingOccurrences(of: "_", with: " ") } ?? tz.identifier
            lines.append("Voici mes disponibilités (heure de \(city)) :")
            for d in grouped.keys.sorted() {
                let r = grouped[d]!.sorted { $0.start < $1.start }.map { "\(Fmt.hourFr($0.start)) à \(Fmt.hourFr($0.end))" }
                lines.append("• \(Fmt.dayLong(Days.date(d))) : " + r.joined(separator: ", "))
            }
        }
        return lines.joined(separator: "\n")
    }

    var body: some View {
        let _ = state.slotCount
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Disponibilités").font(.system(size: 17, weight: .semibold))
                Spacer()
                ToolButton(symbol: "xmark", help: "Quitter (Échap)") { ctl.toggleAvailability() }
            }
            .padding(.top, 40)
            Text("Glisse sur la grille pour choisir des créneaux. Un clic sur un créneau le retire.")
                .font(.system(size: 12)).foregroundStyle(Color.dim)
            Picker("", selection: $english) {
                Text("Français").tag(false)
                Text("English").tag(true)
            }
            .pickerStyle(.segmented).labelsHidden()
            ScrollView {
                Text(text.isEmpty ? "Aucun créneau choisi." : text)
                    .font(.system(size: 12.5))
                    .foregroundStyle(text.isEmpty ? Color.faint : Color.primary)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(10)
            }
            .background(RoundedRectangle(cornerRadius: 8).fill(Color.surface))
            .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color.line, lineWidth: 1))
            HStack {
                Button("Tout effacer") { ctl.grid.slots = [] }.disabled(text.isEmpty)
                Spacer()
                Button(copied ? "Copié" : "Copier le texte") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(text, forType: .string)
                    copied = true
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { copied = false }
                }
                .keyboardShortcut(.defaultAction).disabled(text.isEmpty)
            }
        }
        .padding(.horizontal, 16).padding(.bottom, 16)
    }
}
