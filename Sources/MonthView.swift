// Vue mois : les semaines défilent verticalement en continu, comme les jours dans la grille.
import AppKit
import EventKit

final class MonthView: NSView {
    weak var host: GridHost?
    let store = Store.shared
    /// Semaine en haut de l'écran (en semaines depuis la référence, fractionnaire pendant le défilement).
    var startWeek: Double = Double(Days.weekStart(Days.today) / 7) { didSet { if startWeek != oldValue { moved() } } }
    var selectedKey: String? { didSet { needsDisplay = true } }
    var draft: (start: Date, end: Date, allDay: Bool)? { didSet { needsDisplay = true } }
    let rows = 6
    let headerH: CGFloat = 30
    var rowH: CGFloat { max(60, (bounds.height - headerH) / CGFloat(rows)) }
    var colW: CGFloat { bounds.width / 7 }

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override var isOpaque: Bool { true }

    override init(frame: NSRect) {
        super.init(frame: frame)
        store.listen { [weak self] in self?.needsDisplay = true }
    }
    required init?(coder: NSCoder) { fatalError() }

    var visibleRange: (Int, Int) {
        let w0 = Int(floor(startWeek))
        return (w0 * 7, (w0 + rows + 1) * 7 - 1)
    }
    /// Premier jour du mois qui occupe le milieu de l'écran.
    var anchorDay: Int {
        let midWeek = Int(floor(startWeek + Double(rows) / 2 - 0.5))
        return Days.monthStart(midWeek * 7 + 3)
    }

    private func moved() {
        let (lo, hi) = visibleRange
        store.ensure(lo, hi)
        needsDisplay = true
        host?.gridMoved()
    }

    func goTo(day: Int, animated: Bool) {
        let ms = Days.monthStart(day)
        let w = Double((ms - Days.weekday(ms)) / 7)
        if animated { animate(to: w) } else { startWeek = w }
    }

    // MARK: Dessin

    private struct Hit {
        let rect: CGRect
        let ev: Ev
    }
    private var hits: [Hit] = []
    private let font = NSFont.systemFont(ofSize: 11, weight: .medium)
    private let timeFont = NSFont.monospacedDigitSystemFont(ofSize: 10.5, weight: .regular)
    private lazy var paraOne: NSMutableParagraphStyle = {
        let p = NSMutableParagraphStyle()
        p.lineBreakMode = .byTruncatingTail
        return p
    }()

    override func draw(_ dirty: NSRect) {
        let th = Theme.of(effectiveAppearance)
        let b = bounds
        th.bg.setFill()
        b.fill()
        hits.removeAll(keepingCapacity: true)
        let today = Days.today
        let focusMonth = Days.cal.component(.month, from: Days.date(anchorDay))
        let now = Date()
        let w0 = Int(floor(startWeek))
        let cw = colW, rh = rowH

        NSGraphicsContext.saveGraphicsState()
        NSBezierPath(rect: CGRect(x: 0, y: headerH, width: b.width, height: b.height - headerH)).addClip()
        for w in w0...(w0 + rows + 1) {
            let y0 = headerH + CGFloat(Double(w) - startWeek) * rh
            for c in 0..<7 {
                let d = w * 7 + c
                let cell = CGRect(x: CGFloat(c) * cw, y: y0, width: cw, height: rh)
                let inMonth = Days.cal.component(.month, from: Days.date(d)) == focusMonth
                if c >= 5 { th.weekend.setFill(); cell.fill() }
                if !inMonth { th.lineSoft.withAlphaComponent(0.5).setFill(); cell.fill() }
                drawCell(d, cell, th, today: today, inMonth: inMonth, now: now)
            }
            th.line.setFill()
            CGRect(x: 0, y: y0.rounded() - 0.5, width: b.width, height: 1).fill()
        }
        th.line.setFill()
        for c in 1..<7 { CGRect(x: (CGFloat(c) * cw).rounded() - 0.5, y: headerH, width: 1, height: b.height).fill() }
        NSGraphicsContext.restoreGraphicsState()

        let wa: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 11.5), .foregroundColor: th.textDim]
        for c in 0..<7 {
            let name = Fmt.f("EEE").string(from: Days.date(c)).replacingOccurrences(of: ".", with: "") as NSString
            name.draw(at: CGPoint(x: CGFloat(c) * cw + 10, y: 8), withAttributes: wa)
        }
        th.line.setFill()
        CGRect(x: 0, y: headerH - 1, width: b.width, height: 1).fill()
    }

    private func drawCell(_ d: Int, _ cell: CGRect, _ th: Theme, today: Int, inMonth: Bool, now: Date) {
        let num = Fmt.f("d").string(from: Days.date(d))
        let label = (num == "1" ? Fmt.f("d MMM").string(from: Days.date(d)).replacingOccurrences(of: ".", with: "") : num) as NSString
        let isToday = d == today
        let na: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 12, weight: isToday ? .semibold : .medium),
            .foregroundColor: isToday ? NSColor.white : (inMonth ? th.text : th.textFaint),
        ]
        let sz = label.size(withAttributes: na)
        if isToday {
            th.now.setFill()
            NSBezierPath(roundedRect: CGRect(x: cell.minX + 5, y: cell.minY + 5, width: sz.width + 10, height: 19), xRadius: 6, yRadius: 6).fill()
        }
        label.draw(at: CGPoint(x: cell.minX + 10, y: cell.minY + 7), withAttributes: na)

        var evs = store.events(on: d)
        evs.sort { a, b in
            let ba = isBanner(a), bb = isBanner(b)
            if ba != bb { return ba }
            return a.start < b.start
        }
        if let dr = draft, Days.index(dr.start) == d {
            evs.insert(Ev.draftPlaceholder(dr.start, dr.end, dr.allDay), at: 0)
        }
        let lineH: CGFloat = 18
        let maxLines = max(0, Int((cell.height - 30) / lineH))
        let shown = evs.count > maxLines ? max(0, maxLines - 1) : evs.count
        var y = cell.minY + 28
        for ev in evs.prefix(shown) {
            let r = CGRect(x: cell.minX + 4, y: y, width: cell.width - 8, height: lineH - 2)
            let sel = ev.key == selectedKey || ev.key == "brouillon"
            let past = ev.end < now
            if isBanner(ev) || sel {
                let c = th.eventColors(ev.holiday ? th.textFaint : ev.color, selected: sel, past: past)
                (ev.key == "brouillon" ? th.selection : c.fill).setFill()
                NSBezierPath(roundedRect: r, xRadius: 4, yRadius: 4).fill()
                let a: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: sel ? NSColor.white : c.text, .paragraphStyle: paraOne]
                let t = isBanner(ev) || ev.allDay ? ev.title : "\(Fmt.time(ev.start))  \(ev.title)"
                NSAttributedString(string: t, attributes: a).draw(with: r.insetBy(dx: 6, dy: 1.5), options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
            } else {
                let c = th.eventColors(ev.color, selected: false, past: past)
                c.bar.setFill()
                NSBezierPath(ovalIn: CGRect(x: r.minX + 3, y: r.midY - 3, width: 6, height: 6)).fill()
                let s = NSMutableAttributedString(string: Fmt.time(ev.start) + "  ", attributes: [.font: timeFont, .foregroundColor: past ? th.textFaint : th.textDim, .paragraphStyle: paraOne])
                var ta: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: past ? th.textDim : th.text, .paragraphStyle: paraOne]
                if ev.declined { ta[.strikethroughStyle] = NSUnderlineStyle.single.rawValue }
                s.append(NSAttributedString(string: ev.title, attributes: ta))
                s.draw(with: CGRect(x: r.minX + 13, y: r.minY + 1.5, width: r.width - 15, height: lineH - 3), options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
            }
            if ev.key != "brouillon" { hits.append(Hit(rect: r, ev: ev)) }
            y += lineH
        }
        if evs.count > shown {
            let a: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 10.5, weight: .medium), .foregroundColor: th.textDim]
            ("\(evs.count - shown) de plus" as NSString).draw(at: CGPoint(x: cell.minX + 10, y: y + 1), withAttributes: a)
        }
    }

    // MARK: Souris

    private var dragEv: Ev?
    private var dragOrigin = CGPoint.zero
    private var dragTarget: Int?

    func dayAt(_ p: CGPoint) -> Int {
        let w = Int(floor(startWeek + Double((p.y - headerH) / rowH)))
        let c = min(6, max(0, Int(p.x / colW)))
        return w * 7 + c
    }

    override func mouseDown(with e: NSEvent) {
        window?.makeFirstResponder(self)
        let p = convert(e.locationInWindow, from: nil)
        guard p.y > headerH else { return }
        dragEv = nil
        dragTarget = nil
        dragOrigin = p
        if let h = hits.last(where: { $0.rect.contains(p) }) {
            if e.clickCount >= 2 { host?.gridOpen(h.ev); return }
            host?.gridSelected(h.ev)
            if h.ev.writable { dragEv = h.ev }
            return
        }
        let d = dayAt(p)
        // Clic sur le numéro du jour : ouvre ce jour.
        let w = floor(startWeek + Double((p.y - headerH) / rowH))
        let cellTop = headerH + CGFloat(w - startWeek) * rowH
        if p.y - cellTop < 26 && p.x.truncatingRemainder(dividingBy: colW) < 44 {
            (host as? MainController)?.setDays(1)
            (host as? MainController)?.goTo(day: d)
            return
        }
        if e.clickCount >= 2 { host?.gridDraft(start: Days.date(d), end: Days.date(d + 1), allDay: true); return }
        host?.gridSelected(nil)
    }

    override func mouseDragged(with e: NSEvent) {
        guard dragEv != nil else { return }
        let p = convert(e.locationInWindow, from: nil)
        if hypot(p.x - dragOrigin.x, p.y - dragOrigin.y) < 4 { return }
        dragTarget = dayAt(p)
        NSCursor.closedHand.set()
    }

    override func mouseUp(with e: NSEvent) {
        NSCursor.arrow.set()
        defer { dragEv = nil; dragTarget = nil }
        guard let ev = dragEv, let ek = ev.ek, let t = dragTarget else { return }
        let delta = t - ev.d0
        guard delta != 0 else { return }
        let s = Days.cal.date(byAdding: .day, value: delta, to: ev.start)!
        let en = Days.cal.date(byAdding: .day, value: delta, to: ev.end)!
        Ops.move(ek, start: s, end: en)
        if let id = ek.eventIdentifier, let x = store.find(id: id, start: s) { host?.gridSelected(Ev(x)) }
    }

    override func rightMouseDown(with e: NSEvent) {
        let p = convert(e.locationInWindow, from: nil)
        guard let h = hits.last(where: { $0.rect.contains(p) }) else { return }
        host?.gridSelected(h.ev)
        if let m = host?.gridMenu(for: h.ev) { NSMenu.popUpContextMenu(m, with: e, for: self) }
    }

    // MARK: Défilement

    private var snapWork: DispatchWorkItem?
    private var link: CADisplayLink?
    private var anim: (from: Double, to: Double, t0: CFTimeInterval, dur: Double)?

    override func scrollWheel(with e: NSEvent) {
        anim = nil
        if !e.hasPreciseScrollingDeltas {
            animate(to: startWeek.rounded() + (e.scrollingDeltaY > 0 ? -1 : 1))
            return
        }
        if e.phase == .began { snapWork?.cancel() }
        if e.momentumPhase == .began { snapWork?.cancel() }
        startWeek -= Double(e.scrollingDeltaY / rowH)
        if e.phase == .ended {
            let w = DispatchWorkItem { [weak self] in self?.snap() }
            snapWork = w
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.06, execute: w)
        }
        if e.momentumPhase == .ended { snap() }
    }

    private func snap() {
        let t = startWeek.rounded()
        if abs(t - startWeek) > 0.001 { animate(to: t) }
    }

    func animate(to w: Double) {
        if abs(w - startWeek) > 30 { startWeek = w + (w > startWeek ? -6 : 6) }
        anim = (startWeek, w, CACurrentMediaTime(), 0.3)
        if link == nil {
            let l = displayLink(target: self, selector: #selector(tick(_:)))
            l.add(to: .main, forMode: .common)
            link = l
        }
        link?.isPaused = false
    }

    @objc private func tick(_ l: CADisplayLink) {
        guard let a = anim else { l.isPaused = true; return }
        let t = min(1, (CACurrentMediaTime() - a.t0) / a.dur)
        startWeek = a.from + (a.to - a.from) * (1 - pow(1 - t, 3))
        if t >= 1 { anim = nil; l.isPaused = true }
    }

    override func keyDown(with e: NSEvent) {
        if host?.gridKey(e) != true { super.keyDown(with: e) }
    }
    override func viewDidChangeEffectiveAppearance() { needsDisplay = true }
}

extension Ev {
    static func draftPlaceholder(_ s: Date, _ e: Date, _ allDay: Bool) -> Ev {
        var x = Ev(holiday: "Nouvel événement", day: Days.index(s))
        x = x.with(start: s, end: e)
        x.key = "brouillon"
        return x
    }
}
