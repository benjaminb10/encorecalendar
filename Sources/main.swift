// Point d'entrée : menus, autorisations, mesures (ouverture, mémoire, fluidité) et auto-tests.
import AppKit
import EventKit
import UserNotifications

final class AppDelegate: NSObject, NSApplicationDelegate, UNUserNotificationCenterDelegate {
    static var shared: AppDelegate!
    var main: MainController!
    let args = CommandLine.arguments

    func applicationDidFinishLaunching(_ n: Notification) {
        mark("applicationDidFinishLaunching")
        if args.contains("--dark") { NSApp.appearance = NSAppearance(named: .darkAqua) }
        if args.contains("--selftest") { exit(SelfTest.parser() ? 0 : 1) }
        buildMenu()
        mark("menus")
        UNUserNotificationCenter.current().delegate = self
        Store.shared.start()
        mark("EventKit prêt (\(Store.shared.calendars.count) agendas)")
        main = MainController()
        mark("fenêtre construite")
        if let i = args.firstIndex(of: "--date"), args.count > i + 1, let d = Fmt.f("yyyy-MM-dd").date(from: args[i + 1]) {
            main.goTo(day: Days.index(d))
            main.grid.startDay = Double(main.alignedStart(for: Days.index(d)))
        }
        main.grid.onFirstFullDraw = { [weak self] in self?.firstDraw() }
        main.window.makeKeyAndOrderFront(nil)
        NSApp.activate()
        mark("fenêtre affichée")
        // Filet : en vue mois (la grille ne se dessine pas), les panneaux arrivent quand même.
        DispatchQueue.main.asyncAfter(deadline: .now() + (main.isMonth ? 0 : 1)) { self.main.installPanels() }

        switch Store.status {
        case .fullAccess: afterAccess()
        case .notDetermined: Store.shared.requestAccess { [weak self] _ in self?.accessChanged() }
        default: break
        }
    }

    func accessChanged() {
        Store.shared.reloadCalendars()
        main.updateAccessView()
        main.applyLayout(animated: false, goToday: true)
        if Store.authorized { afterAccess() }
    }

    private func afterAccess() {
        main.state.calVersion += 1
        DispatchQueue.main.async {
            MenuBar.shared.start()
            if !self.args.contains("--no-notifications") { Notifier.requestAuth() }
            if self.args.contains("--selftest-ek") { SelfTest.eventKit() }
            if self.args.contains("--seed-demo") { SelfTest.seedDemo(self.main) }
            if self.args.contains("--clear-test") { SelfTest.clearTest() }
            if self.args.contains("--sticky-test") { Sticky.shared.test() }
            // --set-end <titre exact> <yyyy-MM-dd HH:mm> : corrige l'heure de fin d'un seul événement (±7 jours), à la demande de Ben.
            if let k = self.args.firstIndex(of: "--set-end"), self.args.count > k + 2, let end = Fmt.f("yyyy-MM-dd HH:mm").date(from: self.args[k + 2]) {
                let st = Store.shared, t = Days.today
                let hits = st.ek.events(matching: st.ek.predicateForEvents(withStart: Days.date(t - 7), end: Days.date(t + 8), calendars: nil))
                    .filter { $0.title == self.args[k + 1] }
                if hits.count == 1, let e = hits.first, end > e.startDate {
                    e.endDate = end
                    do { try st.ek.save(e, span: .thisEvent, commit: true); log("CORRIGÉ « \(e.title ?? "") » fin \(self.args[k + 2])") }
                    catch { log("ÉCHEC \(error.localizedDescription)") }
                } else { log("ÉCHEC \(hits.count) événement(s) trouvé(s), rien modifié") }
            }
            // --notif-status : ce que macOS sait des notifications de l'appli (lecture seule).
            if self.args.contains("--notif-status") {
                let c = UNUserNotificationCenter.current()
                c.getNotificationSettings { st in
                    log("NOTIF autorisation=\(st.authorizationStatus.rawValue) (2=oui) alertes=\(st.alertSetting.rawValue) (2=oui) style=\(st.alertStyle.rawValue) (1=bannière, 2=alerte) son=\(st.soundSetting.rawValue) centre=\(st.notificationCenterSetting.rawValue)")
                }
                c.getPendingNotificationRequests { reqs in
                    let f = Fmt.f("EEE d HH:mm:ss")
                    let next = reqs.compactMap { r -> (Date, String)? in
                        guard let t = r.trigger as? UNCalendarNotificationTrigger, let d = t.nextTriggerDate() else { return nil }
                        return (d, r.content.title)
                    }.sorted { $0.0 < $1.0 }
                    log("NOTIF en attente : \(reqs.count)")
                    for (d, t) in next.prefix(5) { log("NOTIF   \(f.string(from: d))  \(t)") }
                }
                c.getDeliveredNotifications { del in
                    log("NOTIF délivrées encore visibles : \(del.count)")
                    for n in del.sorted(by: { $0.date < $1.date }) { log("NOTIF   délivrée \(Fmt.f("EEE d HH:mm").string(from: n.date))  \(n.request.content.title)") }
                }
            }
            // --find <texte> : affiche (lecture seule) les événements des 7 derniers et 7 prochains jours qui contiennent ce texte.
            if let k = self.args.firstIndex(of: "--find"), self.args.count > k + 1 {
                let st = Store.shared, t = Days.today
                for e in st.ek.events(matching: st.ek.predicateForEvents(withStart: Days.date(t - 7), end: Days.date(t + 8), calendars: nil))
                where (e.title ?? "").localizedCaseInsensitiveContains(self.args[k + 1]) {
                    log("TROUVÉ « \(e.title ?? "") » \(Fmt.f("EEE d MMM HH:mm").string(from: e.startDate)) → \(Fmt.f("EEE d MMM HH:mm").string(from: e.endDate)) journée=\(e.isAllDay) agenda=\(e.calendar?.title ?? "") rappels(min avant)=\((e.alarms ?? []).map { $0.absoluteDate.map { d in Int(e.startDate.timeIntervalSince(d) / 60) } ?? Int(-$0.relativeOffset / 60) })")
                }
            }
            if self.args.contains("--frames") { Frames.start(self.main) }
        }
    }

    private func firstDraw() {
        let ms = Date().timeIntervalSince(processStart) * 1000
        log(String(format: "MESURE ouverture : %.0f ms jusqu'à la vue semaine remplie", ms))
        main.installPanels()
        if args.contains("--bench") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 3) { Bench.run(self.main) }
        }
    }

    func settingsChanged() {
        main.grid.zones = Prefs.extraTimeZones.compactMap(TimeZone.init(identifier:))
        main.grid.showWeekNumbers = Prefs.showWeekNumbers
        Store.shared.scheduleReload(delay: 0)
        MenuBar.shared.refresh()
    }

    /// Ouvre la fenêtre (depuis la barre de menus), éventuellement sur un événement.
    func show(_ ev: Ev?) {
        main.window.makeKeyAndOrderFront(nil)
        NSApp.activate()
        if let ev { main.goTo(day: ev.d0, select: ev) }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !flag { show(nil) }
        return true
    }
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    // Bannière même quand l'appli est au premier plan ; « Rejoindre » ouvre la visio.
    func userNotificationCenter(_ c: UNUserNotificationCenter, willPresent n: UNNotification,
                                withCompletionHandler done: @escaping (UNNotificationPresentationOptions) -> Void) {
        done([.banner, .sound])
    }
    func userNotificationCenter(_ c: UNUserNotificationCenter, didReceive r: UNNotificationResponse,
                                withCompletionHandler done: @escaping () -> Void) {
        if let s = r.notification.request.content.userInfo["url"] as? String, let u = URL(string: s),
           r.actionIdentifier == "join" || r.actionIdentifier == UNNotificationDefaultActionIdentifier {
            NSWorkspace.shared.open(u)
        } else {
            show(nil)
        }
        done()
    }

    // MARK: Menus

    private func buildMenu() {
        let bar = NSMenu()
        func menu(_ title: String, _ items: [NSMenuItem]) {
            let top = NSMenuItem(title: title, action: nil, keyEquivalent: "")
            let m = NSMenu(title: title)
            items.forEach(m.addItem)
            top.submenu = m
            bar.addItem(top)
        }
        func it(_ t: String, _ key: String = "", _ mods: NSEvent.ModifierFlags = .command, _ f: @escaping () -> Void) -> NSMenuItem {
            let i = ClosureItem(title: t, key: key, action: f)
            i.keyEquivalentModifierMask = mods
            return i
        }
        func sel(_ t: String, _ s: String, _ key: String, _ mods: NSEvent.ModifierFlags = .command) -> NSMenuItem {
            let i = NSMenuItem(title: t, action: NSSelectorFromString(s), keyEquivalent: key)
            i.keyEquivalentModifierMask = mods
            return i
        }
        let c = { self.main! }
        menu("Encore Calendar", [
            sel("À propos d'Encore Calendar", "orderFrontStandardAboutPanel:", ""),
            .separator(),
            it("Réglages…", ",") { SettingsWindow.show() },
            .separator(),
            sel("Masquer Encore Calendar", "hide:", "h"),
            sel("Masquer les autres", "hideOtherApplications:", "h", [.command, .option]),
            .separator(),
            sel("Quitter Encore Calendar", "terminate:", "q"),
        ])
        menu("Édition", [
            sel("Annuler", "undo:", "z"),
            sel("Rétablir", "redo:", "z", [.command, .shift]),
            .separator(),
            sel("Couper", "cut:", "x"),
            sel("Copier", "copy:", "c"),
            sel("Coller", "paste:", "v"),
            sel("Tout sélectionner", "selectAll:", "a"),
        ])
        menu("Événement", [
            it("Nouvel événement…", "n") { Palette.shared.show(c(), mode: .create) },
            it("Dupliquer", "d") { c().duplicateSelected() },
            it("Rejoindre la prochaine réunion", "j") { c().joinNext() },
            .separator(),
            it("Actualiser les agendas", "r") { c().refresh() },
        ])
        menu("Présentation", [
            it("Aujourd'hui", "t", [.command, .shift]) { c().goToday() },
            .separator(),
            it("Jour", "1") { c().setDays(1) },
            it("3 jours", "3") { c().setDays(3) },
            it("Semaine", "7") { c().setDays(7, rolling: false) },
            it("7 jours glissants", "8") { c().setDays(7, rolling: true) },
            it("Mois", "m", [.command, .shift]) { c().setMonth() },
            .separator(),
            it("Barre latérale", "s", [.command, .control]) { c().toggleSidebar() },
            it("Disponibilités", "a", [.command, .shift]) { c().toggleAvailability() },
        ])
        menu("Aller", [
            it("Commandes…", "k") { Palette.shared.show(c(), mode: .command) },
            it("Rechercher…", "f") { Palette.shared.show(c(), mode: .search) },
            it("Aller à une date…", "g") { Palette.shared.show(c(), mode: .goTo) },
        ])
        menu("Fenêtre", [
            sel("Placer dans le Dock", "performMiniaturize:", "m"),
            sel("Réduire/agrandir", "performZoom:", ""),
            it("Encore Calendar", "0") { self.show(nil) },
        ])
        menu("Aide", [
            it("Raccourcis clavier", "/") { HelpPanel.toggle(over: c().window) },
        ])
        NSApp.mainMenu = bar
    }
}

// MARK: Mesures

enum Bench {
    /// Mémoire « réelle » du processus (celle qu'affiche le Moniteur d'activité).
    static func footprintMB() -> Double {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        let kr = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count) }
        }
        return kr == KERN_SUCCESS ? Double(info.phys_footprint) / 1_048_576 : -1
    }

    /// Fait défiler la grille sur 4 mois aller-retour, image par image, et mesure le temps de dessin.
    static func run(_ c: MainController) {
        log(String(format: "MESURE mémoire au repos : %.1f Mo", footprintMB()))
        let g = c.grid
        var times: [Double] = []
        var intervals: [Double] = []
        var frame = 0
        let total = 240
        let start = g.startDay
        var last = CACurrentMediaTime()
        let link = g.displayLink(target: BenchTarget.shared, selector: #selector(BenchTarget.tick(_:)))
        BenchTarget.shared.fn = { l in
            let now = CACurrentMediaTime()
            intervals.append((now - last) * 1000)
            last = now
            frame += 1
            // 60 jours vers l'avant puis retour, avec du vertical.
            let t = Double(frame) / Double(total)
            g.startDay = start + 60 * sin(t * .pi)
            g.scrollY = min(g.maxScroll, max(0, CGFloat(300 + 200 * sin(t * 4 * .pi))))
            g.display()
            times.append(g.lastDrawMs)
            if frame >= total {
                l.invalidate()
                times.sort()
                intervals.removeFirst()
                intervals.sort()
                let avg = times.reduce(0, +) / Double(times.count)
                log(String(format: "MESURE dessin d'une image : moyenne %.2f ms, médiane %.2f ms, 95e centile %.2f ms, max %.2f ms",
                           avg, times[times.count / 2], times[Int(Double(times.count) * 0.95)], times.last!))
                log(String(format: "MESURE intervalle entre images : médiane %.2f ms (%.0f i/s), 95e centile %.2f ms",
                           intervals[intervals.count / 2], 1000 / intervals[intervals.count / 2], intervals[Int(Double(intervals.count) * 0.95)]))
                log(String(format: "MESURE mémoire après défilement de 4 mois : %.1f Mo", footprintMB()))
                g.startDay = start
                DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
                    log(String(format: "MESURE mémoire 2 s après : %.1f Mo", footprintMB()))
                    if CommandLine.arguments.contains("--quit-after-bench") { NSApp.terminate(nil) }
                }
            }
        }
        link.add(to: .main, forMode: .common)
    }
}

final class BenchTarget: NSObject {
    static let shared = BenchTarget()
    var fn: ((CADisplayLink) -> Void)?
    @objc func tick(_ l: CADisplayLink) { fn?(l) }
}

/// `--frames` : pour fabriquer un GIF. Chaque signal USR1 fait avancer la grille d'une image (aller-retour
/// d'une semaine avec accélération et freinage), pour qu'un script capture la fenêtre entre deux images.
final class FrameSource {
    var handler: () -> Void = {}
    private let src: DispatchSourceSignal
    init(signal sig: Int32, queue: DispatchQueue) { src = DispatchSource.makeSignalSource(signal: sig, queue: queue) }
    func setEventHandler(_ f: @escaping () -> Void) { src.setEventHandler(handler: f) }
    func resume() { src.resume() }
}

enum Frames {
    static var src: FrameSource?
    static var i = 0
    static func start(_ c: MainController) {
        let g = c.grid
        let base = Double(Days.weekStart(Days.today))
        g.startDay = base
        g.scrollToHour(8.5)
        signal(SIGUSR1, SIG_IGN)
        let s = FrameSource(signal: SIGUSR1, queue: .main)
        s.handler = {
            i += 1
            // 125 images : pause 8, aller 50, pause 9, retour 50, pause 8.
            func ease(_ t: Double) -> Double { t < 0.5 ? 4 * t * t * t : 1 - pow(-2 * t + 2, 3) / 2 }
            var x = 0.0
            if i <= 8 { x = 0 } else if i <= 58 { x = ease(Double(i - 8) / 50) } else if i <= 67 { x = 1 } else if i <= 117 { x = 1 - ease(Double(i - 67) / 50) }
            g.startDay = base + 7 * x
            g.display()
        }
        s.setEventHandler { s.handler() }
        s.resume()
        src = s
        log("FRAMES prêt")
        // --frames-out <dossier> : l'appli dessine elle-même les 125 images de la fenêtre (rapide, sans capture d'écran).
        if let k = CommandLine.arguments.firstIndex(of: "--frames-out"), CommandLine.arguments.count > k + 1 {
            let dir = CommandLine.arguments[k + 1]
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
                let v = c.root
                for n in 0..<125 {
                    if n > 0 { s.handler() }
                    v.layoutSubtreeIfNeeded()
                    guard let rep = v.bitmapImageRepForCachingDisplay(in: v.bounds) else { continue }
                    v.cacheDisplay(in: v.bounds, to: rep)
                    try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: String(format: "%@/f%03d.png", dir, n)))
                }
                log("FRAMES écrites")
                NSApp.terminate(nil)
            }
        }
    }
}

// MARK: Point d'entrée

mark("main")
UserDefaults.standard.register(defaults: ["NSQuitAlwaysKeepsWindows": false])
let app = NSApplication.shared
let delegate = AppDelegate()
AppDelegate.shared = delegate
app.delegate = delegate
app.setActivationPolicy(.regular)
app.run()
