// Barre de menus : prochaine réunion avec compte à rebours, « Rejoindre » d'un clic,
// et notification juste avant chaque réunion.
import AppKit
import SwiftUI
import UserNotifications

final class MenuBar: NSObject, ObservableObject, NSMenuDelegate {
    static let shared = MenuBar()
    @Published var next: Ev?
    @Published var tick = 0
    private var item: NSStatusItem?
    private var timer: Timer?
    private var upcoming: [Ev] = []
    private var refreshWork: DispatchWorkItem?
    private var lastScheduled = ""

    func start() {
        if item == nil {
            let it = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
            it.button?.image = NSImage(systemSymbolName: "calendar", accessibilityDescription: "Encore Calendar")
            it.button?.imagePosition = .imageLeading
            let m = NSMenu()
            m.delegate = self
            it.menu = m
            item = it
            Store.shared.listen { [weak self] in self?.scheduleRefresh() }
        }
        refresh()
        // Recalé sur la minute pour que le compte à rebours tombe juste.
        timer?.invalidate()
        let t = Timer(fire: Date(timeIntervalSince1970: (Date().timeIntervalSince1970 / 30).rounded(.up) * 30), interval: 30, repeats: true) { [weak self] _ in
            self?.refresh()
        }
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    private func scheduleRefresh() {
        refreshWork?.cancel()
        let w = DispatchWorkItem { [weak self] in self?.refresh() }
        refreshWork = w
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5, execute: w)
    }

    func refresh() {
        let now = Date()
        upcoming = Store.shared.upcoming(hours: 36)
        // En cours (moins de 10 min après le début) ou à venir.
        next = upcoming.first { $0.start > now.addingTimeInterval(-10 * 60) || ($0.video != nil && $0.end > now) }
        tick &+= 1
        updateTitle()
        Notifier.schedule(upcoming)
    }

    func countdown(_ ev: Ev) -> String {
        let now = Date()
        let mins = Int((ev.start.timeIntervalSince(now) / 60).rounded(.up))
        if ev.start <= now {
            let left = Int((ev.end.timeIntervalSince(now) / 60).rounded(.up))
            return "En cours · fin dans \(Fmt.duration(max(1, left)))"
        }
        if mins <= 60 { return "Dans \(Fmt.duration(max(1, mins)))" }
        let d = Days.index(ev.start)
        if d == Days.today { return "Aujourd'hui à \(Fmt.time(ev.start))" }
        if d == Days.today + 1 { return "Demain à \(Fmt.time(ev.start))" }
        return Fmt.dayMedium(ev.start) + " à " + Fmt.time(ev.start)
    }

    private func updateTitle() {
        guard let b = item?.button else { return }
        guard Prefs.menuBarTitle, let ev = next, ev.start.timeIntervalSinceNow < 12 * 3600 else { b.title = ""; return }
        var t = ev.title
        if t.count > 24 { t = String(t.prefix(22)) + "…" }
        let now = Date()
        let mins = Int((ev.start.timeIntervalSince(now) / 60).rounded(.up))
        let suffix: String
        if ev.start <= now { suffix = "maintenant" }
        else if mins <= 60 { suffix = "dans \(mins) min" }
        else { suffix = Fmt.time(ev.start) }
        b.title = " \(t) · \(suffix)"
    }

    // MARK: Menu

    func menuNeedsUpdate(_ menu: NSMenu) {
        refresh()
        menu.removeAllItems()
        let now = Date()
        if let ev = next {
            let head = NSMenuItem(title: "\(ev.title) · \(countdown(ev).lowercased())", action: nil, keyEquivalent: "")
            head.isEnabled = false
            menu.addItem(head)
            if let v = ev.video {
                menu.addItem(ClosureItem(title: "Rejoindre \(Video.service(v))", key: "j") { NSWorkspace.shared.open(v) })
            }
            menu.addItem(.separator())
        }
        let today = upcoming.filter { Days.index($0.start) <= Days.today && $0.end > now }
        let tomorrow = upcoming.filter { Days.index($0.start) == Days.today + 1 }
        func section(_ title: String, _ list: [Ev]) {
            guard !list.isEmpty else { return }
            let h = NSMenuItem(title: title, action: nil, keyEquivalent: "")
            h.isEnabled = false
            menu.addItem(h)
            for ev in list.prefix(12) {
                let it = ClosureItem(title: "\(Fmt.time(ev.start))   \(ev.title)") {
                    if let v = ev.video { NSWorkspace.shared.open(v) } else { AppDelegate.shared.show(ev) }
                }
                it.image = Self.dot(ev.color)
                if ev.video != nil { it.toolTip = "Rejoindre la visio" }
                menu.addItem(it)
            }
            menu.addItem(.separator())
        }
        section("Aujourd'hui", today)
        section("Demain", tomorrow)
        if today.isEmpty && tomorrow.isEmpty {
            let it = NSMenuItem(title: "Rien de prévu d'ici demain soir", action: nil, keyEquivalent: "")
            it.isEnabled = false
            menu.addItem(it)
            menu.addItem(.separator())
        }
        menu.addItem(ClosureItem(title: "Ouvrir Encore Calendar") { AppDelegate.shared.show(nil) })
        menu.addItem(ClosureItem(title: "Actualiser maintenant") { Store.shared.refreshNow() })
        menu.addItem(.separator())
        menu.addItem(ClosureItem(title: "Quitter Encore Calendar", key: "q") { NSApp.terminate(nil) })
    }

    static func dot(_ c: NSColor) -> NSImage {
        let img = NSImage(size: NSSize(width: 10, height: 10), flipped: false) { r in
            Tint.ui(c).setFill()
            NSBezierPath(ovalIn: r.insetBy(dx: 1.5, dy: 1.5)).fill()
            return true
        }
        return img
    }
}

enum Notifier {
    static var authorized = false
    static func requestAuth() {
        let c = UNUserNotificationCenter.current()
        let join = UNNotificationAction(identifier: "join", title: "Rejoindre", options: [.foreground])
        c.setNotificationCategories([
            UNNotificationCategory(identifier: "meeting-video", actions: [join], intentIdentifiers: []),
            UNNotificationCategory(identifier: "meeting", actions: [], intentIdentifiers: []),
        ])
        c.requestAuthorization(options: [.alert, .sound]) { ok, err in
            log("Notifications : \(ok ? "autorisées" : "refusées")\(err.map { " (\($0.localizedDescription))" } ?? "")")
            DispatchQueue.main.async {
                authorized = ok
                if ok && CommandLine.arguments.contains("--notif-test") {
                    let n = UNMutableNotificationContent()
                    n.title = "Encore Calendar"
                    n.body = "Essai : les notifications avant tes réunions fonctionnent."
                    n.sound = .default
                    c.add(UNNotificationRequest(identifier: "essai-\(Int(Date().timeIntervalSince1970))", content: n, trigger: UNTimeIntervalNotificationTrigger(timeInterval: 2, repeats: false))) { err in
                        log("NOTIF essai envoyée : \(err.map { "ERREUR \($0)" } ?? "acceptée par macOS")")
                    }
                }
                MenuBar.shared.refresh()
            }
        }
    }

    /// Une notification par événement à venir (hors journée entière et refusés), N minutes avant.
    /// Une notification par rappel de l'événement (« 10 min avant », « au début »…). Sans rappel, le réglage global.
    static func schedule(_ list: [Ev]) {
        let now = Date()
        let fallback = Prefs.notifyMinutes > 0 ? [Double(Prefs.notifyMinutes) * 60] : []
        var items: [(fire: Date, lead: Double, ev: Ev)] = []
        for ev in list {
            let leads = Set(ev.alarms.isEmpty ? fallback : ev.alarms.map { max(0, $0) })
            for lead in leads {
                let fire = ev.start.addingTimeInterval(-lead)
                // On garde aussi les 5 dernières minutes, pour le rappel à l'écran (Mac qui sortait de veille).
                if fire > now.addingTimeInterval(-300) { items.append((fire, lead, ev)) }
            }
        }
        func ident(_ ev: Ev, _ lead: Double) -> String { "ev|\(ev.key)|\(Int(lead))|\(ev.title)|\(Int(ev.end.timeIntervalSince1970))|\(ev.video?.absoluteString ?? "")" }
        Sticky.shared.plan(items.map { StickyItem(id: ident($0.ev, $0.lead), fire: $0.fire, lead: $0.lead, ev: $0.ev) })
        guard authorized else { return }
        // Marge de 5 s : macOS ne reçoit pas ce qui partirait dans l'instant.
        items = items.filter { $0.fire > now.addingTimeInterval(5) }
        // macOS garde au plus 64 notifications en attente par appli : on prend les 60 plus proches.
        items.sort { $0.fire < $1.fire }
        items = Array(items.prefix(60))
        // L'identifiant porte tout ce qui change le contenu : une notification identique n'est jamais retouchée.
        var wanted: [String: (fire: Date, lead: Double, ev: Ev)] = [:]
        for it in items { wanted[ident(it.ev, it.lead)] = it }
        let sig = wanted.keys.sorted().joined()
        if sig == lastSig { return }
        lastSig = sig
        let c = UNUserNotificationCenter.current()
        // On ne fait que la différence (avant, tout était effacé et recréé toutes les 30 s).
        c.getPendingNotificationRequests { reqs in
            DispatchQueue.main.async {
                let pending = Set(reqs.map(\.identifier).filter { $0.hasPrefix("ev") })
                let stale = pending.subtracting(wanted.keys)
                if !stale.isEmpty { c.removePendingNotificationRequests(withIdentifiers: Array(stale)) }
                var added = 0
                for (id, it) in wanted where !pending.contains(id) {
                    let ev = it.ev
                    let content = UNMutableNotificationContent()
                    content.title = ev.title
                    let mins = Int((it.lead / 60).rounded())
                    var body = mins == 0 ? "Maintenant" : (mins < 60 ? "Dans \(mins) min" : "Dans \(Fmt.duration(mins))")
                    body += " · \(Fmt.range(ev.start, ev.end))"
                    if let l = ev.location, !l.isEmpty, !l.hasPrefix("http") { body += " · \(l)" }
                    content.body = body
                    content.sound = .default
                    if let v = ev.video {
                        content.categoryIdentifier = "meeting-video"
                        content.userInfo = ["url": v.absoluteString]
                    } else {
                        content.categoryIdentifier = "meeting"
                    }
                    let comps = Days.cal.dateComponents([.year, .month, .day, .hour, .minute, .second], from: it.fire)
                    let trig = UNCalendarNotificationTrigger(dateMatching: comps, repeats: false)
                    c.add(UNNotificationRequest(identifier: id, content: content, trigger: trig)) { err in
                        if let err { log("NOTIF ERREUR « \(ev.title) » : \(err)") }
                    }
                    added += 1
                }
                log("Notifications : \(wanted.count) programmées (\(added) ajoutées, \(stale.count) retirées), prochaine : \(items.first.map { "\($0.ev.title) à \(Fmt.time($0.fire))" } ?? "aucune")")
            }
        }
    }
    private static var lastSig = ""
}
