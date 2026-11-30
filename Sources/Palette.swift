// Palette de commandes (⌘K), création en une ligne (C), recherche (/) et « aller à une date » (G).
import AppKit
import SwiftUI

/// Fenêtre flottante sans bordure qui accepte le clavier.
final class KeyPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

struct PItem: Identifiable {
    let id = UUID()
    var icon: String
    var title: String
    var subtitle: String = ""
    var shortcut: String = ""
    var color: NSColor?
    var action: () -> Void
}

final class PaletteModel: ObservableObject {
    @Published var text = "" { didSet { update() } }
    @Published var items: [PItem] = []
    @Published var sel = 0
    @Published var mode: Palette.Mode = .command
    weak var ctl: MainController?
    private var searchGen = 0
    private var found: [Ev] = []

    var placeholder: String {
        switch mode {
        case .command: return "Tape une commande, un événement à créer ou une recherche…"
        case .create: return "Nouvel événement : « dej Marc jeudi 13h », « call 30 min demain 9h30 »"
        case .search: return "Rechercher dans les événements…"
        case .goTo: return "Aller à une date : « 12 mars », « vendredi », « 15/01 »…"
        }
    }

    private func commands() -> [PItem] {
        guard let c = ctl else { return [] }
        return [
            PItem(icon: "calendar.circle", title: "Aller à aujourd'hui", shortcut: "T") { c.goToday() },
            PItem(icon: "plus", title: "Nouvel événement", shortcut: "C") { [weak self] in self?.reopen(.create) },
            PItem(icon: "video", title: "Rejoindre la prochaine réunion", shortcut: "⌘J") { c.joinNext() },
            PItem(icon: "calendar.badge.checkmark", title: "Disponibilités : choisir des créneaux à envoyer", shortcut: "A") { c.toggleAvailability() },
            PItem(icon: "1.square", title: "Vue jour", shortcut: "D") { c.setDays(1) },
            PItem(icon: "7.square", title: "Vue semaine", shortcut: "W") { c.setDays(7, rolling: false) },
            PItem(icon: "calendar", title: "Vue mois", shortcut: "M") { c.setMonth() },
            PItem(icon: "arrow.right.square", title: "7 jours glissants", shortcut: "R") { c.setDays(7, rolling: true) },
            PItem(icon: "3.square", title: "3 jours", shortcut: "3") { c.setDays(3) },
            PItem(icon: "5.square", title: "5 jours", shortcut: "5") { c.setDays(5) },
            PItem(icon: "arrow.uturn.right", title: "Aller à une date…", shortcut: "G") { [weak self] in self?.reopen(.goTo) },
            PItem(icon: "magnifyingglass", title: "Rechercher un événement…", shortcut: "/") { [weak self] in self?.reopen(.search) },
            PItem(icon: "arrow.clockwise", title: "Actualiser les agendas maintenant", shortcut: "⌘R") { c.refresh() },
            PItem(icon: "sidebar.left", title: "Afficher ou masquer la barre latérale", shortcut: "B") { c.toggleSidebar() },
            PItem(icon: "keyboard", title: "Raccourcis clavier", shortcut: "?") { HelpPanel.toggle(over: c.window) },
            PItem(icon: "gearshape", title: "Réglages", shortcut: "⌘,") { SettingsWindow.show() },
        ]
    }

    private func reopen(_ m: Palette.Mode) {
        DispatchQueue.main.async { if let c = self.ctl { Palette.shared.show(c, mode: m) } }
    }

    private func createItem(_ p: Parsed, force: Bool) -> PItem? {
        guard let c = ctl else { return nil }
        let raw = text.trimmingCharacters(in: .whitespaces)
        guard !raw.isEmpty, force || p.start != nil else { return nil }
        var p = p
        if p.start == nil {
            // Ni date ni heure : aujourd'hui, toute la journée.
            p.start = Days.date(Days.today)
            p.end = Days.date(Days.today + 1)
            p.allDay = true
        }
        let cal = Store.shared.defaultCalendar
        return PItem(icon: "plus.circle.fill", title: "Créer « \(p.title.isEmpty ? "Nouvel événement" : p.title) »",
                     subtitle: QuickAdd.describe(p) + (cal.map { " · \($0.title)" } ?? ""), color: cal?.color) {
            guard let s = p.start, let e = p.end else { return }
            if let x = Ops.create(title: p.title.isEmpty ? "Nouvel événement" : p.title, start: s, end: e, allDay: p.allDay) {
                c.goTo(day: Days.index(s))
                c.selectAfterWrite(x)
            }
        }
    }

    func update() {
        let raw = text.trimmingCharacters(in: .whitespaces)
        let folded = raw.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
        var out: [PItem] = []
        switch mode {
        case .create:
            if let it = createItem(QuickAdd.parse(raw), force: true) { out.append(it) }
        case .goTo:
            let p = QuickAdd.parse(raw)
            if let s = p.start, let c = ctl {
                out.append(PItem(icon: "arrow.uturn.right", title: "Aller au " + Fmt.dayLong(s), subtitle: Fmt.f("yyyy").string(from: s)) {
                    c.goTo(day: Days.index(s))
                })
            }
        case .command:
            let p = QuickAdd.parse(raw)
            if p.start != nil, let it = createItem(p, force: false) { out.append(it) }
            let cmds = commands().filter { folded.isEmpty || $0.title.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil).contains(folded) }
            out += cmds
            out += eventItems()
        case .search:
            out += eventItems()
        }
        items = out
        sel = min(sel, max(0, out.count - 1))
        if mode == .command || mode == .search { search(raw) }
    }

    private func eventItems() -> [PItem] {
        guard let c = ctl else { return [] }
        return found.prefix(30).map { ev in
            PItem(icon: ev.video != nil ? "video" : "calendar", title: ev.title,
                  subtitle: Fmt.dayMedium(ev.start).capitalized + (ev.allDay ? "" : " · " + Fmt.range(ev.start, ev.end)),
                  color: ev.color) { c.goTo(day: ev.d0, select: ev) }
        }
    }

    private var lastQuery = ""
    private func search(_ q: String) {
        guard q != lastQuery else { return }
        lastQuery = q
        searchGen += 1
        let gen = searchGen
        guard q.count >= 2 else { found = []; return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { [weak self] in
            guard let self, gen == self.searchGen else { return }
            Store.shared.search(q) { res in
                guard gen == self.searchGen else { return }
                self.found = res
                let keepSel = self.sel
                self.lastQuery = q
                self.rebuildKeepingQuery()
                self.sel = min(keepSel, max(0, self.items.count - 1))
            }
        }
    }

    private func rebuildKeepingQuery() {
        let q = lastQuery
        update()
        lastQuery = q
    }

    func run(_ i: Int? = nil) {
        let idx = i ?? sel
        guard items.indices.contains(idx) else { return }
        let a = items[idx].action
        Palette.shared.close()
        a()
    }

    func reset(_ m: Palette.Mode) {
        mode = m
        found = []
        lastQuery = ""
        sel = 0
        text = ""
        update()
    }
}

final class Palette: NSObject, NSWindowDelegate {
    enum Mode { case command, create, search, goTo }
    static let shared = Palette()
    let model = PaletteModel()
    private var panel: KeyPanel?

    func show(_ ctl: MainController, mode: Mode) {
        model.ctl = ctl
        model.reset(mode)
        if panel == nil {
            let p = KeyPanel(contentRect: NSRect(x: 0, y: 0, width: 620, height: 420), styleMask: [.borderless, .fullSizeContentView], backing: .buffered, defer: false)
            p.isFloatingPanel = true
            p.level = .floating
            p.backgroundColor = .clear
            p.isOpaque = false
            p.hasShadow = true
            p.delegate = self
            p.contentView = NSHostingView(rootView: PaletteView(model: model))
            panel = p
        }
        guard let p = panel else { return }
        let wf = ctl.window.frame
        p.setFrameOrigin(NSPoint(x: wf.midX - 310, y: wf.maxY - 140 - 420))
        p.makeKeyAndOrderFront(nil)
    }

    func close() {
        panel?.orderOut(nil)
        model.ctl?.focusMain()
    }

    func windowDidResignKey(_ notification: Notification) { panel?.orderOut(nil) }
}

struct PaletteView: View {
    @ObservedObject var model: PaletteModel
    @FocusState private var focused: Bool

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Image(systemName: model.mode == .create ? "plus" : (model.mode == .goTo ? "arrow.uturn.right" : "magnifyingglass"))
                    .font(.system(size: 15, weight: .medium)).foregroundStyle(Color.dim)
                TextField(model.placeholder, text: $model.text)
                    .textFieldStyle(.plain)
                    .font(.system(size: 16))
                    .focused($focused)
                    .onSubmit { model.run() }
                    .onKeyPress(.downArrow) { model.sel = min(model.sel + 1, max(0, model.items.count - 1)); return .handled }
                    .onKeyPress(.upArrow) { model.sel = max(model.sel - 1, 0); return .handled }
                    .onExitCommand { Palette.shared.close() }
            }
            .padding(.horizontal, 16).frame(height: 52)
            Divider().overlay(Color.line)
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(spacing: 2) {
                        ForEach(Array(model.items.enumerated()), id: \.element.id) { i, it in
                            HStack(spacing: 10) {
                                ZStack {
                                    if let c = it.color {
                                        RoundedRectangle(cornerRadius: 3).fill(Color(nsColor: Tint.ui(c))).frame(width: 4, height: 18)
                                    } else {
                                        Image(systemName: it.icon).font(.system(size: 13)).foregroundStyle(Color.dim)
                                    }
                                }
                                .frame(width: 20)
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(it.title).font(.system(size: 13.5, weight: .medium)).lineLimit(1)
                                    if !it.subtitle.isEmpty { Text(it.subtitle).font(.system(size: 11.5)).foregroundStyle(Color.dim).lineLimit(1) }
                                }
                                Spacer()
                                if !it.shortcut.isEmpty {
                                    Text(it.shortcut).font(.system(size: 11, weight: .medium).monospaced())
                                        .padding(.horizontal, 6).padding(.vertical, 2)
                                        .background(RoundedRectangle(cornerRadius: 4).stroke(Color.line, lineWidth: 1))
                                        .foregroundStyle(Color.dim)
                                }
                            }
                            .padding(.horizontal, 12).frame(height: it.subtitle.isEmpty ? 34 : 44)
                            .background(RoundedRectangle(cornerRadius: 7).fill(i == model.sel ? Color.line.opacity(0.9) : .clear))
                            .contentShape(Rectangle())
                            .onTapGesture { model.run(i) }
                            .id(i)
                        }
                    }
                    .padding(6)
                }
                .onChange(of: model.sel) { proxy.scrollTo(model.sel) }
            }
            if model.items.isEmpty {
                Text(model.text.isEmpty ? "" : "Aucun résultat").font(.system(size: 12.5)).foregroundStyle(Color.faint)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .frame(width: 620, height: 420)
        .background(RoundedRectangle(cornerRadius: 12).fill(Color.surface))
        .overlay(RoundedRectangle(cornerRadius: 12).stroke(Color.line, lineWidth: 1))
        .clipShape(RoundedRectangle(cornerRadius: 12))
        .onAppear { focused = true }
        .onChange(of: model.mode) { focused = true }
    }
}

// MARK: Aide des raccourcis

enum HelpPanel {
    private static var panel: KeyPanel?

    static let groups: [(String, [(String, String)])] = [
        ("Navigation", [("T", "Aujourd'hui"), ("J  ou  →", "Période suivante"), ("K  ou  ←", "Période précédente"),
                        ("G", "Aller à une date"), ("↑ ↓", "Monter / descendre d'une heure"), ("Trackpad", "Glisser à deux doigts : les jours défilent")]),
        ("Vues", [("D  ou  1", "Jour"), ("2 à 6", "Nombre de jours"), ("W  ou  7", "Semaine"), ("R", "7 jours glissants"),
                  ("M", "Mois"), ("B", "Barre latérale"), ("Pincer", "Zoom sur les heures")]),
        ("Événements", [("C  ou  ⌘N", "Créer en une ligne"), ("Glisser", "Créer sur la grille"), ("⌥ + glisser", "Dupliquer en déplaçant"),
                        ("Entrée", "Ouvrir le détail"), ("⌘D", "Dupliquer"), ("⌫", "Supprimer"), ("⌘Z  ⇧⌘Z", "Annuler, rétablir"),
                        ("Échap", "Fermer, désélectionner")]),
        ("Outils", [("⌘K", "Palette de commandes"), ("/  ou  ⌘F", "Rechercher"), ("A", "Disponibilités"), ("⌘J", "Rejoindre la prochaine réunion"),
                    ("⌘R", "Actualiser les agendas"), ("?", "Cette aide")]),
    ]

    static func toggle(over w: NSWindow) {
        if let p = panel, p.isVisible { p.orderOut(nil); return }
        let size = NSSize(width: 640, height: 470)
        let p = panel ?? KeyPanel(contentRect: NSRect(origin: .zero, size: size), styleMask: [.borderless], backing: .buffered, defer: false)
        p.backgroundColor = .clear
        p.isOpaque = false
        p.hasShadow = true
        p.level = .floating
        p.contentView = NSHostingView(rootView: HelpView { p.orderOut(nil) })
        p.setFrameOrigin(NSPoint(x: w.frame.midX - size.width / 2, y: w.frame.midY - size.height / 2))
        p.makeKeyAndOrderFront(nil)
        panel = p
    }
}

struct HelpView: View {
    let close: () -> Void
    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Text("Raccourcis clavier").font(.system(size: 17, weight: .semibold))
                Spacer()
                Button(action: close) { Image(systemName: "xmark") }.buttonStyle(.plain).foregroundStyle(Color.dim).keyboardShortcut(.cancelAction)
            }
            HStack(alignment: .top, spacing: 28) {
                ForEach(0..<2) { col in
                    VStack(alignment: .leading, spacing: 18) {
                        ForEach(HelpPanel.groups.indices.filter { $0 % 2 == col }, id: \.self) { gi in
                            let g = HelpPanel.groups[gi]
                            VStack(alignment: .leading, spacing: 6) {
                                Text(g.0).font(.system(size: 11.5, weight: .semibold)).foregroundStyle(Color.faint)
                                ForEach(g.1, id: \.1) { k in
                                    HStack {
                                        Text(k.1).font(.system(size: 12.5))
                                        Spacer()
                                        Text(k.0).font(.system(size: 11.5, weight: .medium).monospaced()).foregroundStyle(Color.dim)
                                    }
                                }
                            }
                        }
                    }
                    .frame(maxWidth: .infinity)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(22)
        .frame(width: 640, height: 470)
        .background(RoundedRectangle(cornerRadius: 12).fill(Color.surface))
        .overlay(RoundedRectangle(cornerRadius: 12).stroke(Color.line, lineWidth: 1))
        .clipShape(RoundedRectangle(cornerRadius: 12))
        .onKeyPress("?") { close(); return .handled }
    }
}
