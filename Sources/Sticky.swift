// Suit l'heure de chaque rappel : retire du centre de notifications le rappel précédent du même événement (un seul visible),
// et, si l'option est cochée (désactivée par défaut, choix de Ben du 02/12 : notifications natives), montre une fenêtre
// en haut à droite qui reste jusqu'à ce qu'on la ferme.
import AppKit
import SwiftUI
import UserNotifications

struct StickyItem {
    let id: String
    let fire: Date
    let lead: Double
    let ev: Ev
}

final class Sticky {
    static let shared = Sticky()
    private var items: [StickyItem] = []
    private var shown = Set<String>()
    private var panels: [(key: String, end: Date, panel: NSPanel)] = []
    private var timer: Timer?

    var enabled: Bool {
        get { UserDefaults.standard.object(forKey: "stickyReminders") as? Bool ?? false }
        set { UserDefaults.standard.set(newValue, forKey: "stickyReminders") }
    }

    /// Appelé à chaque rafraîchissement avec les rappels à venir (et ceux des 5 dernières minutes, si le Mac dormait).
    func plan(_ list: [StickyItem]) {
        items = list
        fireDue()
        armTimer()
    }

    private func armTimer() {
        timer?.invalidate()
        let now = Date()
        guard let next = items.filter({ $0.fire > now && !shown.contains($0.id) }).map(\.fire).min() else { return }
        let t = Timer(fire: next, interval: 0, repeats: false) { [weak self] _ in
            self?.fireDue()
            self?.armTimer()
        }
        t.tolerance = 0
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    private func fireDue() {
        let now = Date()
        // Ferme ceux dont l'événement est fini.
        for p in panels where p.end < now { p.panel.orderOut(nil); log("RAPPEL fermé (événement fini)") }
        panels.removeAll { $0.end < now }
        for it in items where it.fire <= now.addingTimeInterval(1) && it.fire > now.addingTimeInterval(-300) && !shown.contains(it.id) && it.ev.end > now {
            shown.insert(it.id)
            // Un seul rappel visible par événement : le nouveau remplace l'ancien (notification native et fenêtre).
            let older = items.filter { $0.ev.key == it.ev.key && $0.lead > it.lead }.map(\.id)
            if !older.isEmpty { UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: older) }
            guard enabled else { continue }
            for p in panels where p.key == it.ev.key { p.panel.orderOut(nil) }
            panels.removeAll { $0.key == it.ev.key }
            show(it)
        }
        if shown.count > 500 { shown = Set(shown.suffix(200)) }
    }

    /// Montre tout de suite un rappel d'essai (Réglages, et `--sticky-test`).
    func test() {
        let s = Date().addingTimeInterval(600)
        var ev = Ev(holiday: "Essai : rappel qui reste à l'écran", day: Days.today)
        ev = ev.with(start: s, end: s.addingTimeInterval(1800))
        show(StickyItem(id: "essai-\(Date().timeIntervalSince1970)", fire: Date(), lead: 600, ev: ev))
    }

    private func show(_ it: StickyItem) {
        let size = NSSize(width: 340, height: it.ev.video != nil ? 128 : 96)
        let p = NSPanel(contentRect: NSRect(origin: .zero, size: size), styleMask: [.nonactivatingPanel, .borderless],
                        backing: .buffered, defer: false)
        p.level = .statusBar
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = true
        p.hidesOnDeactivate = false
        p.isReleasedWhenClosed = false
        let close = { [weak self, weak p] in
            guard let p else { return }
            p.orderOut(nil)
            self?.panels.removeAll { $0.panel === p }
            self?.restack()
        }
        p.contentView = NSHostingView(rootView: StickyView(item: it, close: close))
        panels.append((it.ev.key, it.ev.end, p))
        restack()
        p.orderFrontRegardless()
        log("RAPPEL affiché « \(it.ev.title) » visible=\(p.isVisible) cadre=\(p.frame)")
        NSSound(named: "Glass")?.play()
    }

    /// Empile les rappels sous la barre de menus, en haut à droite de l'écran principal.
    private func restack() {
        guard let screen = NSScreen.main ?? NSScreen.screens.first else { return }
        let vf = screen.visibleFrame
        var y = vf.maxY - 12
        for e in panels {
            let f = e.panel.frame
            y -= f.height
            e.panel.setFrameOrigin(NSPoint(x: vf.maxX - f.width - 12, y: y))
            y -= 10
        }
    }
}

struct StickyView: View {
    let item: StickyItem
    let close: () -> Void
    @State private var now = Date()
    private let tick = Timer.publish(every: 15, on: .main, in: .common).autoconnect()

    private var when: String {
        let mins = Int((item.ev.start.timeIntervalSince(now) / 60).rounded(.up))
        if mins <= 0 { return "Maintenant · " + Fmt.range(item.ev.start, item.ev.end) }
        return "Dans \(mins < 60 ? "\(mins) min" : Fmt.duration(mins)) · " + Fmt.range(item.ev.start, item.ev.end)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top, spacing: 10) {
                RoundedRectangle(cornerRadius: 2).fill(Color(nsColor: Tint.ui(item.ev.color))).frame(width: 4, height: 34)
                VStack(alignment: .leading, spacing: 3) {
                    Text(item.ev.title).font(.system(size: 13.5, weight: .semibold)).lineLimit(2)
                    Text(when).font(.system(size: 12)).foregroundStyle(Color.dim)
                }
                Spacer(minLength: 0)
                Button(action: close) {
                    Image(systemName: "xmark").font(.system(size: 11, weight: .semibold)).foregroundStyle(Color.dim)
                        .frame(width: 22, height: 22).contentShape(Rectangle())
                }
                .buttonStyle(.plain).help("Fermer")
            }
            HStack(spacing: 8) {
                if let v = item.ev.video {
                    Button { NSWorkspace.shared.open(v); close() } label: {
                        Text("Rejoindre \(Video.service(v))").font(.system(size: 12.5, weight: .semibold))
                            .frame(maxWidth: .infinity).frame(height: 28)
                            .background(RoundedRectangle(cornerRadius: 7).fill(Color.accentRed))
                            .foregroundStyle(.white)
                    }
                    .buttonStyle(.plain)
                }
                Button { AppDelegate.shared.show(item.ev.holiday ? nil : item.ev); close() } label: {
                    Text("Ouvrir").font(.system(size: 12.5, weight: .medium))
                        .frame(maxWidth: item.ev.video == nil ? .infinity : 90).frame(height: 28)
                        .background(RoundedRectangle(cornerRadius: 7).stroke(Color.line, lineWidth: 1))
                }
                .buttonStyle(.plain)
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(RoundedRectangle(cornerRadius: 12).fill(Color.surface))
        .overlay(RoundedRectangle(cornerRadius: 12).stroke(Color.line, lineWidth: 1))
        .clipShape(RoundedRectangle(cornerRadius: 12))
        .onReceive(tick) { now = $0 }
    }
}
