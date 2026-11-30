// Fenêtre principale : barre du haut et barre latérale (SwiftUI), grille ou mois (AppKit),
// panneau de détail à droite. Gère aussi les raccourcis clavier.
import AppKit
import EventKit
import SwiftUI

/// État partagé avec les vues SwiftUI. Rien ici ne change à chaque image pendant le défilement.
final class AppState: ObservableObject {
    @Published var title = ""
    @Published var layout: Layout = Prefs.layout
    @Published var days: Int = Prefs.days
    @Published var rolling: Bool = Prefs.rolling
    @Published var selected: Ev?
    @Published var draft: (start: Date, end: Date, allDay: Bool)?
    @Published var draftID = UUID()
    @Published var availMode = false
    @Published var slotCount = 0
    @Published var calVersion = 0
    @Published var visible: (Int, Int) = (0, 0)
    @Published var showSidebar = Prefs.showSidebar
    @Published var refreshing = false
    @Published var authorized = Store.authorized
}

final class MainController: NSObject, GridHost, NSWindowDelegate {
    let state = AppState()
    let window: NSWindow
    let grid = GridView(frame: .zero)
    let month = MonthView(frame: .zero)
    let root = RootView(frame: .zero)
    private var top: NSHostingView<TopBar>?
    private var side: NSHostingView<Sidebar>?
    private var detail: NSHostingView<DetailPanel>?
    private var noAccess: NSHostingView<NoAccessView>?
    let detailModel = DetailModel()
    private var lastTitleKey = ""

    override init() {
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1320, height: 860),
                          styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                          backing: .buffered, defer: false)
        super.init()
        window.title = "Encore Calendar"
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.minSize = NSSize(width: 720, height: 480)
        window.setFrameAutosaveName("MainWindow")
        if !window.setFrameUsingName("MainWindow") { window.center() }
        window.delegate = self
        window.isReleasedWhenClosed = false
        // Pas de restauration de fenêtres par macOS : l'appli se replace seule (évite l'alerte « a quitté inopinément »).
        window.isRestorable = false
        window.tabbingMode = .disallowed

        // Les panneaux SwiftUI (≈150 ms à créer) sont installés juste après le premier dessin de la grille.
        root.ctl = self
        for v in [grid, month] as [NSView] { root.addSubview(v) }
        window.contentView = root
        window.isMovableByWindowBackground = true

        grid.host = self
        month.host = self
        grid.days = state.days
        detailModel.ctl = self

        Store.shared.listen { [weak self] in self?.storeChanged() }
        NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
            self?.detailModel.checkPasteboardForMeet()
        }
        applyLayout(animated: false, goToday: true)
        updateAccessView()
    }

    // MARK: Disposition

    func installPanels() {
        guard top == nil else { return }
        let t = NSHostingView(rootView: TopBar(state: state, ctl: self))
        let sd = NSHostingView(rootView: Sidebar(state: state, ctl: self))
        let d = NSHostingView(rootView: DetailPanel(model: detailModel, ctl: self))
        // Pas de taille imposée par SwiftUI : c'est relayout() qui place tout.
        for v in [t, sd, d] as [NSView] {
            if let h = v as? NSHostingView<TopBar> { h.sizingOptions = [] }
            if let h = v as? NSHostingView<Sidebar> { h.sizingOptions = [] }
            if let h = v as? NSHostingView<DetailPanel> { h.sizingOptions = [] }
            root.addSubview(v)
        }
        top = t
        side = sd
        detail = d
        relayout()
        mark("panneaux installés")
    }

    func relayout() {
        let b = root.bounds
        let topH: CGFloat = 52
        let sideW: CGFloat = state.showSidebar ? 232 : 0
        let detW: CGFloat = (state.selected != nil || state.draft != nil) && !state.availMode ? 320 : (state.availMode ? 300 : 0)
        side?.isHidden = sideW == 0
        side?.frame = NSRect(x: 0, y: 0, width: sideW, height: b.height)
        top?.frame = NSRect(x: sideW, y: b.height - topH, width: b.width - sideW - detW, height: topH)
        let main = NSRect(x: sideW, y: 0, width: b.width - sideW - detW, height: b.height - topH)
        grid.frame = main
        month.frame = main
        detail?.isHidden = detW == 0
        detail?.frame = NSRect(x: b.width - detW, y: 0, width: detW, height: b.height)
        root.sidebarWidth = sideW
        noAccess?.frame = NSRect(x: sideW, y: 0, width: b.width - sideW, height: b.height - topH)
    }

    func updateAccessView() {
        state.authorized = Store.authorized
        if Store.authorized {
            noAccess?.removeFromSuperview()
            noAccess = nil
        } else if noAccess == nil {
            let v = NSHostingView(rootView: NoAccessView(ctl: self))
            root.addSubview(v)
            noAccess = v
        }
        relayout()
    }

    // MARK: Navigation

    var isMonth: Bool { state.layout == .month }

    /// Premier jour affiché pour que `day` soit visible, selon le mode.
    func alignedStart(for day: Int) -> Int {
        if state.days == 7 && !state.rolling { return Days.weekStart(day) }
        return day
    }

    func applyLayout(animated: Bool, goToday: Bool = false) {
        Prefs.layout = state.layout
        Prefs.days = state.days
        Prefs.rolling = state.rolling
        let anchor = goToday ? Days.today : currentAnchorDay
        grid.isHidden = isMonth
        month.isHidden = !isMonth
        if isMonth {
            month.goTo(day: anchor, animated: false)
        } else {
            grid.days = state.days
            grid.stopAnimation()
            grid.startDay = Double(alignedStart(for: anchor))
            if goToday { DispatchQueue.main.async { self.grid.scrollToNow() } }
        }
        relayout()
        gridMoved()
        focusMain()
    }

    /// Le jour « de référence » à l'écran (sert à garder sa place en changeant de vue).
    var currentAnchorDay: Int {
        if isMonth { return month.anchorDay }
        let (lo, hi) = (Int(grid.animationTarget.rounded()), Int(grid.animationTarget.rounded()) + state.days - 1)
        let t = Days.today
        return (t >= lo && t <= hi) ? t : lo
    }

    func goToday() {
        if isMonth { month.goTo(day: Days.today, animated: true); return }
        grid.animate(to: Double(alignedStart(for: Days.today)))
        grid.scrollToNow()
    }

    func step(_ dir: Int) {
        if isMonth { month.goTo(day: Days.addMonths(month.anchorDay, dir), animated: true); return }
        let base = grid.animationTarget.rounded()
        let n = state.days == 7 && !state.rolling ? 7 : state.days
        grid.animate(to: base + Double(dir * n))
    }

    func goTo(day: Int, select ev: Ev? = nil) {
        if isMonth {
            month.goTo(day: day, animated: true)
        } else {
            let (lo, hi) = (Int(grid.startDay.rounded()), Int(grid.startDay.rounded()) + state.days - 1)
            if day < lo || day > hi { grid.animate(to: Double(alignedStart(for: day))) }
        }
        if let ev {
            Store.shared.ensure(day - 1, day + 1)
            grid.selectedKey = ev.key
            month.selectedKey = ev.key
            gridSelected(ev)
            if !isMonth { grid.reveal(ev) }
        }
    }

    func setDays(_ n: Int, rolling: Bool? = nil) {
        state.layout = .days
        state.days = n
        if let rolling { state.rolling = rolling }
        applyLayout(animated: true)
    }
    func setMonth() {
        state.layout = .month
        applyLayout(animated: true)
    }

    func gridMoved() {
        let (lo, hi): (Int, Int)
        if isMonth {
            (lo, hi) = month.visibleRange
        } else {
            (lo, hi) = grid.visibleRange
        }
        let mid = isMonth ? month.anchorDay : Int((grid.startDay + Double(state.days) / 2 - 0.01).rounded(.down))
        let first = Days.date(isMonth ? mid : Int(grid.startDay.rounded()))
        let last = Days.date(isMonth ? mid : Int(grid.startDay.rounded()) + state.days - 1)
        var t = Fmt.monthYear(first)
        if !isMonth && Days.cal.component(.month, from: first) != Days.cal.component(.month, from: last) {
            let f = Fmt.f("MMM").string(from: first).replacingOccurrences(of: ".", with: "").capitalized
            let l = Fmt.f("MMM yyyy").string(from: last).replacingOccurrences(of: ".", with: "")
            t = "\(f) – \(l)"
        }
        if t != lastTitleKey { lastTitleKey = t; state.title = t }
        if state.visible != (lo, hi) { state.visible = (lo, hi) }
    }

    func focusMain() { window.makeFirstResponder(isMonth ? month : grid) }

    // MARK: GridHost

    func gridSelected(_ ev: Ev?) {
        if state.draft != nil { cancelDraft() }
        state.selected = ev
        grid.selectedKey = ev?.key
        month.selectedKey = ev?.key
        detailModel.load(ev)
        relayout()
        if ev == nil { focusMain() }
    }

    func gridOpen(_ ev: Ev) {
        gridSelected(ev)
        if ev.writable { focusDetail() }
    }

    func gridDraft(start: Date, end: Date, allDay: Bool) {
        state.selected = nil
        grid.selectedKey = nil
        month.selectedKey = nil
        state.draft = (start, end, allDay)
        state.draftID = UUID()
        grid.draft = (start, end, allDay)
        month.draft = (start, end, allDay)
        detailModel.loadDraft(start: start, end: end, allDay: allDay)
        relayout()
        focusDetail()
    }

    /// Donne le clavier au panneau de détail (champ titre), sinon les lettres tapées partent dans les raccourcis.
    func focusDetail() {
        DispatchQueue.main.async {
            guard let d = self.detail else { return }
            self.window.makeFirstResponder(d)
            self.detailModel.focusTitle = false
            self.detailModel.focusTitle = true
        }
    }

    func cancelDraft() {
        state.draft = nil
        grid.draft = nil
        month.draft = nil
        detailModel.load(nil)
        relayout()
        focusMain()
    }

    func gridSlotsChanged() { state.slotCount = grid.slots.count }

    func gridMenu(for ev: Ev) -> NSMenu? {
        let m = NSMenu()
        func item(_ t: String, _ f: @escaping () -> Void) {
            let i = ClosureItem(title: t, action: f)
            m.addItem(i)
        }
        if ev.holiday { return nil }
        if let v = ev.video {
            item("Rejoindre \(Video.service(v))") { NSWorkspace.shared.open(v) }
            item("Copier le lien de visio") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(v.absoluteString, forType: .string)
            }
            m.addItem(.separator())
        }
        item("Ouvrir") { [weak self] in self?.gridOpen(ev) }
        if let ek = ev.ek {
            item("Dupliquer") { [weak self] in if let x = Ops.duplicate(ek) { self?.selectAfterWrite(x) } }
            if ev.status != .unknown {
                m.addItem(.separator())
                item("Accepter") { Ops.respond(ek, .accepted) }
                item("Peut-être") { Ops.respond(ek, .tentative) }
                item("Refuser") { Ops.respond(ek, .declined) }
            }
            if ev.writable {
                m.addItem(.separator())
                item("Supprimer") { [weak self] in self?.deleteSelected(ev) }
            }
        }
        return m
    }

    func selectAfterWrite(_ e: EKEvent) {
        let ev = Ev(e)
        gridSelected(ev)
    }

    func deleteSelected(_ ev: Ev? = nil) {
        guard let ev = ev ?? state.selected, let ek = ev.ek, ev.writable else { NSSound.beep(); return }
        Ops.delete(ek)
        gridSelected(nil)
    }

    func duplicateSelected() {
        guard let ev = state.selected, let ek = ev.ek else { NSSound.beep(); return }
        if let x = Ops.duplicate(ek) { selectAfterWrite(x) }
    }

    func joinNext() {
        let now = Date()
        let next = Store.shared.upcoming(hours: 12).first { $0.video != nil && $0.end > now && $0.start < now.addingTimeInterval(3600 * 3) }
        if let v = next?.video { NSWorkspace.shared.open(v) } else { NSSound.beep() }
    }

    func toggleAvailability() {
        state.availMode.toggle()
        grid.availMode = state.availMode
        if state.availMode {
            if isMonth { setDays(7, rolling: false) }
            gridSelected(nil)
        }
        relayout()
        focusMain()
    }

    func refresh() {
        state.refreshing = true
        Store.shared.refreshNow()
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { self.state.refreshing = false }
    }

    private func storeChanged() {
        state.calVersion &+= 1
        // L'événement affiché a peut-être bougé ou disparu : on le relit.
        if let sel = state.selected, !sel.holiday {
            if let ek = sel.ek {
                let ev = Ev(ek)
                if ev.key != sel.key || ev.title != sel.title || ev.start != sel.start || ev.end != sel.end || ev.status != sel.status {
                    state.selected = ev
                    grid.selectedKey = ev.key
                    month.selectedKey = ev.key
                    detailModel.load(ev, keepEdits: true)
                }
            } else {
                gridSelected(nil)
            }
        }
    }

    // MARK: Clavier (inspiré de Notion Calendar ; « ? » affiche l'aide)

    func gridKey(_ e: NSEvent) -> Bool {
        let flags = e.modifierFlags.intersection(.deviceIndependentFlagsMask)
        let chars = e.charactersIgnoringModifiers?.lowercased() ?? ""
        let cmd = flags.contains(.command)
        if cmd { return false }
        switch e.keyCode {
        case 53: // Échap
            if state.availMode { toggleAvailability(); return true }
            if state.draft != nil { cancelDraft(); return true }
            if state.selected != nil { gridSelected(nil); return true }
            return true
        case 51, 117: deleteSelected(); return true // Retour arrière, Suppr
        case 36, 76: if let s = state.selected { gridOpen(s) }; return true // Entrée
        case 123: step(-1); return true // ←
        case 124: step(1); return true // →
        case 125: if !isMonth { grid.scrollY = min(grid.maxScroll, grid.scrollY + grid.hourH) }; return true
        case 126: if !isMonth { grid.scrollY = max(0, grid.scrollY - grid.hourH) }; return true
        default: break
        }
        switch chars {
        case "t": goToday()
        case "j", "n": step(1)
        case "k", "p": step(-1)
        case "d": setDays(1)
        case "w", "s": setDays(7, rolling: false)
        case "m": setMonth()
        case "r": setDays(7, rolling: !(state.rolling && state.days == 7))
        case "2", "3", "4", "5", "6": setDays(Int(chars)!)
        case "1": setDays(1)
        case "7": setDays(7)
        case "c": Palette.shared.show(self, mode: .create)
        case "/": Palette.shared.show(self, mode: .search)
        case "g": Palette.shared.show(self, mode: .goTo)
        case "a": toggleAvailability()
        case "?": HelpPanel.toggle(over: window)
        case "b": toggleSidebar()
        default: return false
        }
        return true
    }

    func toggleSidebar() {
        state.showSidebar.toggle()
        Prefs.showSidebar = state.showSidebar
        relayout()
    }

    // MARK: Fenêtre

    func windowDidResize(_ notification: Notification) { relayout() }
    func windowWillReturnUndoManager(_ window: NSWindow) -> UndoManager? { Ops.undo }
}

/// Vue racine : se contente de replacer les enfants quand la fenêtre change de taille.
final class RootView: NSView {
    weak var ctl: MainController?
    var sidebarWidth: CGFloat = 0
    override var isFlipped: Bool { false }
    override func layout() {
        super.layout()
        ctl?.relayout()
    }
}

/// Élément de menu qui exécute une fermeture.
final class ClosureItem: NSMenuItem {
    private let fn: () -> Void
    init(title: String, key: String = "", action: @escaping () -> Void) {
        fn = action
        super.init(title: title, action: #selector(run), keyEquivalent: key)
        target = self
    }
    required init(coder: NSCoder) { fatalError() }
    @objc private func run() { fn() }
}
