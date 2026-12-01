// La grille jour / semaine / N jours. Une seule vue AppKit dessinée en Core Graphics :
// le défilement horizontal est continu (un décalage en jours fractionnaires), sans NSScrollView,
// ce qui reste fluide à 120 images/s et ne garde en mémoire que ce qui est à l'écran.
import AppKit
import EventKit

protocol GridHost: AnyObject {
    func gridSelected(_ ev: Ev?)
    func gridOpen(_ ev: Ev)
    func gridDraft(start: Date, end: Date, allDay: Bool)
    func gridMoved()
    func gridSlotsChanged()
    func gridKey(_ e: NSEvent) -> Bool
    func gridMenu(for ev: Ev) -> NSMenu?
}

extension Days {
    /// Minutes « à l'horloge » depuis minuit du jour `day` (0…1440), justes même les jours de changement d'heure.
    static func wallMinutes(_ d: Date, day: Int) -> Double {
        let i = index(d)
        if i < day { return 0 }
        if i > day { return 1440 }
        let c = cal.dateComponents([.hour, .minute, .second], from: d)
        return Double(c.hour! * 60 + c.minute!) + Double(c.second!) / 60
    }
    static func at(_ day: Int, _ minutes: Double) -> Date {
        let m = Int(minutes.rounded())
        if m <= 0 { return date(day) }
        if m >= 1440 { return date(day + 1) }
        return cal.date(bySettingHour: m / 60, minute: m % 60, second: 0, of: date(day)) ?? date(day).addingTimeInterval(Double(m) * 60)
    }
    static func snap(_ d: Date, step: Int = 15) -> Date {
        let c = cal.dateComponents([.year, .month, .day, .hour, .minute], from: d)
        let m = Int((Double(c.minute!) / Double(step)).rounded()) * step
        var c2 = c
        c2.minute = 0
        return cal.date(from: c2)!.addingTimeInterval(Double(m) * 60)
    }
}

private struct Placed {
    let ev: Ev
    let top: Double
    let bottom: Double
    let col: Int
    let cols: Int
    let span: Int
}

private struct Banner {
    let ev: Ev
    let row: Int
    let a: Int
    let b: Int
}

/// Un événement est affiché dans la bande « toute la journée » s'il dure la journée ou plus de 24 h.
func isBanner(_ ev: Ev) -> Bool { ev.allDay || ev.end.timeIntervalSince(ev.start) >= 86400 }

final class GridView: NSView {
    weak var host: GridHost?
    let store = Store.shared

    var startDay: Double = Double(Days.weekStart(Days.today)) {
        didSet { if startDay != oldValue { moved() } }
    }
    var days = 7 { didSet { moved() } }
    var hourH: CGFloat = Prefs.hourHeight
    var scrollY: CGFloat = 0 { didSet { needsDisplay = true } }
    var zones: [TimeZone] = Prefs.extraTimeZones.compactMap(TimeZone.init(identifier:)) { didSet { needsDisplay = true } }
    var showWeekNumbers = Prefs.showWeekNumbers { didSet { needsDisplay = true } }
    var selectedKey: String? { didSet { if selectedKey != oldValue { needsDisplay = true } } }
    var draft: (start: Date, end: Date, allDay: Bool)? { didSet { needsDisplay = true } }
    var availMode = false { didSet { needsDisplay = true } }
    var slots: [(start: Date, end: Date)] = [] { didSet { needsDisplay = true; host?.gridSlotsChanged() } }

    let headerH: CGFloat = 38
    let rowH: CGFloat = 22
    let maxRows = 4
    private(set) var allDayRows = 1
    var allDayH: CGFloat { CGFloat(max(1, min(allDayRows, maxRows))) * rowH + 8 }
    var gutterW: CGFloat { 56 + CGFloat(zones.count) * 46 }
    var bodyTop: CGFloat { headerH + allDayH }
    var colW: CGFloat { max(10, (bounds.width - gutterW) / CGFloat(days)) }
    var maxScroll: CGFloat { max(0, 24 * hourH - (bounds.height - bodyTop)) }

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override var isOpaque: Bool { true }

    /// Durée du dernier dessin (ms), pour vérifier qu'on tient 120 images/s.
    private(set) var lastDrawMs: Double = 0
    private(set) var drawCount = 0
    var onFirstFullDraw: (() -> Void)?

    override init(frame: NSRect) {
        super.init(frame: frame)
        store.listen { [weak self] in self?.needsDisplay = true }
        Timer.scheduledTimer(withTimeInterval: 30, repeats: true) { [weak self] _ in self?.needsDisplay = true }
    }
    required init?(coder: NSCoder) { fatalError() }

    // MARK: Coordonnées

    var visibleRange: (Int, Int) {
        let lo = Int(floor(startDay)), hi = Int(ceil(startDay + Double(days))) - 1
        return (lo, max(lo, hi))
    }
    func x(_ day: Double) -> CGFloat { gutterW + CGFloat(day - startDay) * colW }
    func y(_ minutes: Double) -> CGFloat { bodyTop + CGFloat(minutes) / 60 * hourH - scrollY }
    func dayAt(_ px: CGFloat) -> Int { Int(floor(startDay + Double((px - gutterW) / colW))) }
    func minuteAt(_ py: CGFloat) -> Double { Double((py - bodyTop + scrollY) / hourH * 60) }

    private func moved() {
        let (lo, hi) = visibleRange
        store.ensure(lo - 1, hi + 1)
        needsDisplay = true
        host?.gridMoved()
    }

    func scrollToHour(_ h: Double) {
        scrollY = min(maxScroll, max(0, CGFloat(h) * hourH))
    }
    func scrollToNow() {
        let m = Days.wallMinutes(Date(), day: Days.today)
        scrollY = min(maxScroll, max(0, CGFloat(m) / 60 * hourH - (bounds.height - bodyTop) * 0.3))
    }
    /// Fait défiler verticalement pour montrer un événement s'il est hors de vue.
    func reveal(_ ev: Ev) {
        guard !isBanner(ev) else { return }
        let top = CGFloat(Days.wallMinutes(ev.start, day: ev.d0)) / 60 * hourH
        let visible = bounds.height - bodyTop
        if top < scrollY || top > scrollY + visible - 40 {
            scrollY = min(maxScroll, max(0, top - visible * 0.25))
        }
    }

    // MARK: Mise en page des événements

    private var timedCache: [Int: [Placed]] = [:]
    private var cacheVersion = -1

    private func placed(_ d: Int) -> [Placed] {
        if cacheVersion != store.version {
            timedCache.removeAll(keepingCapacity: true)
            cacheVersion = store.version
        }
        if let p = timedCache[d] { return p }
        let p = layoutDay(d)
        timedCache[d] = p
        return p
    }

    private func layoutDay(_ d: Int) -> [Placed] {
        var items: [(Ev, Double, Double)] = store.events(on: d).compactMap { ev in
            guard !isBanner(ev) else { return nil }
            let t = Days.wallMinutes(ev.start, day: d)
            let b = Days.wallMinutes(ev.end, day: d)
            return (ev, t, max(b, t + 20))
        }
        items.sort { $0.1 != $1.1 ? $0.1 < $1.1 : $0.2 > $1.2 }
        var out: [Placed] = []
        var cluster: [(Ev, Double, Double, Int)] = []
        var colEnds: [Double] = []
        var clusterEnd = -1.0
        func flush() {
            let n = colEnds.count
            // Un événement s'étend vers la droite tant que les colonnes voisines sont libres sur sa durée.
            for c in cluster {
                var span = 1
                while c.3 + span < n, !cluster.contains(where: { $0.3 == c.3 + span && $0.1 < c.2 && $0.2 > c.1 }) { span += 1 }
                out.append(Placed(ev: c.0, top: c.1, bottom: c.2, col: c.3, cols: n, span: span))
            }
            cluster.removeAll()
            colEnds.removeAll()
        }
        for it in items {
            if it.1 >= clusterEnd { flush() }
            var col = colEnds.firstIndex(where: { $0 <= it.1 }) ?? -1
            if col < 0 { colEnds.append(it.2); col = colEnds.count - 1 } else { colEnds[col] = it.2 }
            cluster.append((it.0, it.1, it.2, col))
            clusterEnd = max(clusterEnd, it.2)
        }
        flush()
        return out
    }

    private func banners(_ lo: Int, _ hi: Int) -> [Banner] {
        var seen = Set<String>()
        var list: [Ev] = []
        for d in lo...hi {
            for ev in store.events(on: d) where isBanner(ev) && seen.insert(ev.key).inserted { list.append(ev) }
        }
        list.sort { $0.d0 != $1.d0 ? $0.d0 < $1.d0 : ($0.d1 - $0.d0) > ($1.d1 - $1.d0) }
        var rowEnds: [Int] = []
        var out: [Banner] = []
        for ev in list {
            let a = max(ev.d0, lo), b = min(ev.d1, hi)
            var r = rowEnds.firstIndex(where: { $0 < a }) ?? -1
            if r < 0 { rowEnds.append(b); r = rowEnds.count - 1 } else { rowEnds[r] = b }
            out.append(Banner(ev: ev, row: r, a: a, b: b))
        }
        allDayRows = max(1, rowEnds.count)
        return out
    }

    // MARK: Dessin

    private struct Hit {
        let rect: CGRect
        let ev: Ev
        let banner: Bool
    }
    private var hits: [Hit] = []

    private lazy var para: NSMutableParagraphStyle = {
        let p = NSMutableParagraphStyle()
        p.lineBreakMode = .byWordWrapping
        p.lineHeightMultiple = 0.95
        return p
    }()
    private lazy var paraOne: NSMutableParagraphStyle = {
        let p = NSMutableParagraphStyle()
        p.lineBreakMode = .byTruncatingTail
        return p
    }()
    private let titleFont = NSFont.systemFont(ofSize: 11.5, weight: .semibold)
    private let subFont = NSFont.monospacedDigitSystemFont(ofSize: 10.5, weight: .regular)
    private let labelFont = NSFont.monospacedDigitSystemFont(ofSize: 10, weight: .regular)

    override func draw(_ dirty: NSRect) {
        let t0 = CACurrentMediaTime()
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let th = Theme.of(effectiveAppearance)
        let b = bounds
        let (lo, hi) = visibleRange
        let now = Date()
        let today = Days.today
        hits.removeAll(keepingCapacity: true)

        th.bg.setFill()
        b.fill()

        let bans = banners(lo, hi)
        let top = bodyTop
        let cw = colW

        // Fonds de week-end, sur toute la hauteur.
        ctx.saveGState()
        ctx.clip(to: CGRect(x: gutterW, y: 0, width: b.width - gutterW, height: b.height))
        th.weekend.setFill()
        for d in lo...hi where Days.weekday(d) >= 5 {
            CGRect(x: x(Double(d)), y: 0, width: cw, height: b.height).fill()
        }
        ctx.restoreGState()

        // Corps : lignes d'heures, colonnes, événements.
        ctx.saveGState()
        ctx.clip(to: CGRect(x: gutterW, y: top, width: b.width - gutterW, height: b.height - top))
        th.lineSoft.setFill()
        for h in 0...24 {
            let yy = (y(Double(h) * 60)).rounded() - 0.5
            if yy < top - 1 || yy > b.height { continue }
            CGRect(x: gutterW, y: yy, width: b.width - gutterW, height: 1).fill()
        }
        th.line.setFill()
        for d in lo...(hi + 1) {
            CGRect(x: x(Double(d)).rounded() - 0.5, y: top, width: 1, height: b.height - top).fill()
        }
        // Créneaux de disponibilité.
        for s in slots { drawSlot(s, th) }

        let moving = movingKey
        for d in lo...hi {
            let x0 = x(Double(d))
            for p in placed(d) {
                let w = (cw - 6) / CGFloat(p.cols)
                // Notion décale légèrement les événements qui se chevauchent : ici des colonnes, plus lisibles.
                let r = CGRect(x: x0 + 1 + CGFloat(p.col) * w, y: y(p.top) + 1, width: w * CGFloat(p.span) - 1, height: max(14, y(p.bottom) - y(p.top) - 2))
                if r.maxY < top || r.minY > b.height { continue }
                let ghost = moving == p.ev.key
                drawEvent(p.ev, r, th, selected: p.ev.key == selectedKey && !ghost, faded: ghost, now: now)
                hits.append(Hit(rect: r, ev: p.ev, banner: false))
            }
        }
        drawDragPreview(th, now: now)
        if let dr = draft, !dr.allDay { drawGhostRange(dr.start, dr.end, title: "Nouvel événement", th) }

        // Ligne de l'heure actuelle.
        if today >= lo && today <= hi {
            let ny = y(Days.wallMinutes(now, day: today)).rounded()
            th.now.setFill()
            CGRect(x: x(Double(today)), y: ny - 1, width: cw, height: 2).fill()
            NSBezierPath(ovalIn: CGRect(x: x(Double(today)) - 4, y: ny - 4, width: 8, height: 8)).fill()
        }
        ctx.restoreGState()

        // Marge des heures (et fuseaux supplémentaires).
        ctx.saveGState()
        ctx.clip(to: CGRect(x: 0, y: top, width: gutterW, height: b.height - top))
        th.bg.setFill()
        CGRect(x: 0, y: top, width: gutterW, height: b.height - top).fill()
        drawGutter(th, now: now, today: today, lo: lo)
        ctx.restoreGState()

        // En-tête : jours puis bande « toute la journée ».
        ctx.saveGState()
        ctx.clip(to: CGRect(x: gutterW, y: 0, width: b.width - gutterW, height: top))
        drawHeader(th, lo: lo, hi: hi, today: today)
        drawBanners(bans, th, lo: lo, hi: hi, now: now)
        ctx.restoreGState()
        drawCorner(th, lo: lo)

        th.line.setFill()
        CGRect(x: 0, y: top - 1, width: b.width, height: 1).fill()
        CGRect(x: gutterW - 1, y: headerH, width: 1, height: b.height - headerH).fill()

        lastDrawMs = (CACurrentMediaTime() - t0) * 1000
        drawCount += 1
        if let f = onFirstFullDraw, store.isLoaded(lo, hi) {
            onFirstFullDraw = nil
            DispatchQueue.main.async { f() }
        }
    }

    private func attrs(_ font: NSFont, _ color: NSColor, one: Bool, strike: Bool = false) -> [NSAttributedString.Key: Any] {
        var a: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: color, .paragraphStyle: one ? paraOne : para]
        if strike { a[.strikethroughStyle] = NSUnderlineStyle.single.rawValue }
        return a
    }

    // MARK: Texte (Core Text, mis en cache)

    private struct Rendered {
        let title: [CTLine]
        let sub: CTLine?
        let oneLine: Bool
        let strikeWidth: CGFloat
    }
    private var textCache: [String: Rendered] = [:]
    private var textCacheVersion = -1
    private let titleAscent: CGFloat = 11
    private let titleLineH: CGFloat = 14

    /// Découpe en lignes ; la dernière est tronquée avec « … » si le texte ne tient pas.
    static func wrap(_ s: NSAttributedString, width: CGFloat, maxLines: Int) -> [CTLine] {
        let ts = CTTypesetterCreateWithAttributedString(s)
        var out: [CTLine] = []
        var start = 0
        let len = s.length
        while start < len && out.count < maxLines {
            let n = CTTypesetterSuggestLineBreak(ts, start, Double(width))
            guard n > 0 else { break }
            // Jamais de coupure au milieu d'un mot : si le mot ne tient pas, on tronque avec « … ».
            let str = s.string as NSString
            let midWord = start + n < len && !CharacterSet.whitespacesAndNewlines.contains(UnicodeScalar(str.character(at: start + n - 1)) ?? " ")
                && !CharacterSet.whitespacesAndNewlines.contains(UnicodeScalar(str.character(at: start + n)) ?? " ")
                && !"-/–".contains(Character(UnicodeScalar(str.character(at: start + n - 1)) ?? " "))
            if (out.count == maxLines - 1 || midWord) && start + n < len {
                let rest = CTTypesetterCreateLine(ts, CFRange(location: start, length: len - start))
                let ell = CTLineCreateWithAttributedString(NSAttributedString(string: "…", attributes: s.attributes(at: start, effectiveRange: nil)))
                out.append(CTLineCreateTruncatedLine(rest, Double(width), .end, ell) ?? rest)
                break
            }
            out.append(CTTypesetterCreateLine(ts, CFRange(location: start, length: n)))
            start += n
        }
        return out
    }

    static func oneLine(_ s: NSAttributedString, width: CGFloat) -> CTLine {
        let line = CTLineCreateWithAttributedString(s)
        guard CTLineGetTypographicBounds(line, nil, nil, nil) > Double(width), s.length > 0 else { return line }
        let ell = CTLineCreateWithAttributedString(NSAttributedString(string: "…", attributes: s.attributes(at: 0, effectiveRange: nil)))
        return CTLineCreateTruncatedLine(line, Double(width), .end, ell) ?? line
    }

    private func drawLine(_ l: CTLine, _ ctx: CGContext, x: CGFloat, baseline: CGFloat) {
        ctx.textPosition = CGPoint(x: x, y: baseline)
        CTLineDraw(l, ctx)
    }

    private func rendered(_ ev: Ev, _ inner: CGRect, _ r: CGRect, _ c: (fill: NSColor, bar: NSColor, text: NSColor, sub: NSColor), key: String) -> Rendered {
        if textCacheVersion != store.version || textCache.count > 500 {
            textCache.removeAll(keepingCapacity: true)
            textCacheVersion = store.version
        }
        if let x = textCache[key] { return x }
        let res: Rendered
        if r.height < 30 {
            let s = NSMutableAttributedString(string: ev.title, attributes: [.font: titleFont, .foregroundColor: c.text])
            s.append(NSAttributedString(string: "  " + Fmt.time(ev.start), attributes: [.font: subFont, .foregroundColor: c.sub]))
            let l = Self.oneLine(s, width: inner.width)
            res = Rendered(title: [l], sub: nil, oneLine: true, strikeWidth: CGFloat(CTLineGetTypographicBounds(l, nil, nil, nil)))
        } else {
            let lines = max(1, Int((inner.height - 13) / titleLineH))
            let t = Self.wrap(NSAttributedString(string: ev.title, attributes: [.font: titleFont, .foregroundColor: c.text]), width: inner.width, maxLines: lines)
            var sub = "\(Fmt.time(ev.start)) – \(Fmt.time(ev.end))"
            if let loc = ev.location, !loc.isEmpty, !loc.hasPrefix("http") { sub += " · " + loc }
            else if let v = ev.video { sub += " · " + Video.service(v) }
            let sl = Self.oneLine(NSAttributedString(string: sub, attributes: [.font: subFont, .foregroundColor: c.sub]), width: inner.width)
            res = Rendered(title: t, sub: sl, oneLine: false, strikeWidth: t.first.map { CGFloat(CTLineGetTypographicBounds($0, nil, nil, nil)) } ?? 0)
        }
        textCache[key] = res
        return res
    }

    private func drawEvent(_ ev: Ev, _ r: CGRect, _ th: Theme, selected: Bool, faded: Bool, now: Date) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let past = ev.end < now
        var c = th.eventColors(ev.color, selected: selected, past: past)
        if faded {
            c.fill = c.fill.withAlphaComponent(0.35)
            c.text = c.text.withAlphaComponent(0.4)
            c.sub = c.sub.withAlphaComponent(0.4)
        }
        let path = CGPath(roundedRect: r, cornerWidth: 4, cornerHeight: 4, transform: nil)
        if (ev.pending || ev.declined) && !selected {
            ctx.setFillColor(th.bg.cgColor)
            ctx.addPath(path)
            ctx.fillPath()
            ctx.setStrokeColor((ev.pending ? c.bar.withAlphaComponent(0.8) : c.fill).cgColor)
            ctx.setLineWidth(1)
            if ev.pending { ctx.setLineDash(phase: 0, lengths: [3, 2]) }
            ctx.addPath(CGPath(roundedRect: r.insetBy(dx: 0.5, dy: 0.5), cornerWidth: 4, cornerHeight: 4, transform: nil))
            ctx.strokePath()
            ctx.setLineDash(phase: 0, lengths: [])
        } else {
            ctx.setFillColor(c.fill.cgColor)
            ctx.addPath(path)
            ctx.fillPath()
            if !selected {
                ctx.saveGState()
                ctx.addPath(path)
                ctx.clip()
                ctx.setFillColor(c.bar.cgColor)
                ctx.fill(CGRect(x: r.minX, y: r.minY, width: 3, height: r.height))
                ctx.restoreGState()
            }
        }
        let inner = CGRect(x: r.minX + 7, y: r.minY + 2.5, width: r.width - 10, height: r.height - 4)
        guard inner.width > 8 else { return }
        let key = "\(ev.key)|\(Int(r.width))|\(Int(r.height))|\(selected ? 1 : 0)\(past ? 1 : 0)\(faded ? 1 : 0)\(th.dark ? 1 : 0)"
        let t = rendered(ev, inner, r, c, key: key)
        ctx.saveGState()
        ctx.clip(to: r)
        ctx.textMatrix = CGAffineTransform(scaleX: 1, y: -1)
        if t.oneLine {
            // Centré verticalement : lisible même pour un événement de 15 min.
            drawLine(t.title[0], ctx, x: inner.minX, baseline: min(inner.minY + titleAscent - 0.5, r.midY + 4))
        } else {
            for (i, l) in t.title.enumerated() { drawLine(l, ctx, x: inner.minX, baseline: inner.minY + titleAscent + CGFloat(i) * titleLineH) }
            let subBase = inner.minY + CGFloat(t.title.count) * titleLineH + 11
            if let sl = t.sub, subBase - 9 <= r.maxY - 2 { drawLine(sl, ctx, x: inner.minX, baseline: subBase) }
        }
        if ev.declined {
            ctx.setFillColor(c.text.cgColor)
            ctx.fill(CGRect(x: inner.minX, y: inner.minY + titleAscent - 4, width: min(t.strikeWidth, inner.width), height: 1))
        }
        ctx.restoreGState()
    }

    private func drawGhostRange(_ s: Date, _ e: Date, title: String, _ th: Theme) {
        let d0 = Days.index(s)
        let d1 = max(d0, Days.index(e.addingTimeInterval(-1)))
        for d in d0...d1 {
            let t = Days.wallMinutes(s, day: d), bt = Days.wallMinutes(e, day: d)
            let r = CGRect(x: x(Double(d)) + 1, y: y(t) + 1, width: colW - 6, height: max(14, y(bt) - y(t) - 2))
            let path = NSBezierPath(roundedRect: r, xRadius: 4, yRadius: 4)
            th.eventColors(store.defaultCalendar?.color ?? .systemBlue, selected: true, past: false).fill.setFill()
            path.fill()
            let txt = "\(title)\n\(Fmt.range(s, e))"
            NSAttributedString(string: txt, attributes: attrs(titleFont, .white, one: false))
                .draw(with: r.insetBy(dx: 7, dy: 3), options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
        }
    }

    private func drawSlot(_ s: (start: Date, end: Date), _ th: Theme) {
        let d = Days.index(s.start)
        let t = Days.wallMinutes(s.start, day: d), bt = Days.wallMinutes(s.end, day: d)
        let r = CGRect(x: x(Double(d)) + 2, y: y(t) + 1, width: colW - 4, height: max(14, y(bt) - y(t) - 2))
        let path = NSBezierPath(roundedRect: r, xRadius: 5, yRadius: 5)
        th.selection.withAlphaComponent(th.dark ? 0.22 : 0.12).setFill()
        path.fill()
        th.selection.setStroke()
        path.lineWidth = 1.5
        path.setLineDash([5, 3], count: 2, phase: 0)
        path.stroke()
        NSAttributedString(string: Fmt.range(s.start, s.end), attributes: attrs(titleFont, th.selection, one: true))
            .draw(with: r.insetBy(dx: 7, dy: 3), options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
    }

    private func drawGutter(_ th: Theme, now: Date, today: Int, lo: Int) {
        let a = attrs(labelFont, th.textFaint, one: true)
        let primaryX = gutterW - 8
        let refDate = Days.date(lo)
        let local = TimeZone.current.secondsFromGMT(for: refDate)
        let nowMin = Days.wallMinutes(now, day: today)
        let nowY = y(nowMin)
        for h in 1..<24 {
            let yy = y(Double(h) * 60)
            if abs(yy - nowY) < 9 { continue }
            let s = String(format: "%02d:00", h) as NSString
            let w = s.size(withAttributes: a).width
            s.draw(at: CGPoint(x: primaryX - w, y: yy - 7), withAttributes: a)
            for (i, z) in zones.enumerated() {
                let off = z.secondsFromGMT(for: refDate) - local
                let tot = ((h * 3600 + off) % 86400 + 86400) % 86400
                let zs = String(format: "%02d:%02d", tot / 3600, (tot % 3600) / 60) as NSString
                let zx = 8 + CGFloat(i) * 46
                zs.draw(at: CGPoint(x: zx, y: yy - 7), withAttributes: attrs(labelFont, th.textFaint.withAlphaComponent(0.75), one: true))
            }
        }
        // Heure actuelle en rouge dans la marge.
        let ns = Fmt.time(now) as NSString
        let na = attrs(NSFont.monospacedDigitSystemFont(ofSize: 10, weight: .semibold), th.now, one: true)
        let w = ns.size(withAttributes: na).width
        ns.draw(at: CGPoint(x: primaryX - w, y: nowY - 7), withAttributes: na)
    }

    private func drawHeader(_ th: Theme, lo: Int, hi: Int, today: Int) {
        let wd = attrs(NSFont.systemFont(ofSize: 11.5, weight: .regular), th.textDim, one: true)
        for d in lo...hi {
            let x0 = x(Double(d))
            let date = Days.date(d)
            let name = Fmt.f("EEE").string(from: date).replacingOccurrences(of: ".", with: "")
            let num = Fmt.f("d").string(from: date)
            let isToday = d == today
            let numFont = NSFont.monospacedDigitSystemFont(ofSize: 13, weight: isToday ? .semibold : .medium)
            let na = attrs(numFont, isToday ? .white : th.text, one: true)
            let nameS = (name + " ") as NSString
            let numS = num as NSString
            let w1 = nameS.size(withAttributes: wd).width, w2 = numS.size(withAttributes: na).width
            let total = w1 + w2 + (isToday ? 13 : 0)
            let cx = colW >= 90 ? x0 + 10 : x0 + (colW - total) / 2
            let cy: CGFloat = 11
            nameS.draw(at: CGPoint(x: cx, y: cy + 1), withAttributes: wd)
            if isToday {
                let pill = CGRect(x: cx + w1 - 1, y: cy - 2, width: w2 + 12, height: 20)
                th.now.setFill()
                NSBezierPath(roundedRect: pill, xRadius: 6, yRadius: 6).fill()
                numS.draw(at: CGPoint(x: pill.minX + 6, y: cy), withAttributes: na)
            } else {
                numS.draw(at: CGPoint(x: cx + w1, y: cy), withAttributes: na)
            }
        }
        th.line.setFill()
        for d in lo...(hi + 1) {
            CGRect(x: x(Double(d)).rounded() - 0.5, y: headerH, width: 1, height: allDayH).fill()
        }
    }

    private func drawBanners(_ bans: [Banner], _ th: Theme, lo: Int, hi: Int, now: Date) {
        var overflow: [Int: Int] = [:]
        let cap = allDayRows > maxRows ? maxRows - 1 : maxRows
        for bn in bans {
            if bn.row >= cap {
                for d in bn.a...bn.b { overflow[d, default: 0] += 1 }
                continue
            }
            let r = CGRect(x: x(Double(bn.a)) + 2, y: headerH + 4 + CGFloat(bn.row) * rowH,
                           width: CGFloat(bn.b - bn.a + 1) * colW - 5, height: rowH - 3)
            let ev = bn.ev
            let sel = ev.key == selectedKey && movingKey != ev.key
            if ev.holiday {
                let a = attrs(NSFont.systemFont(ofSize: 11, weight: .medium), th.textDim, one: true)
                th.lineSoft.setFill()
                NSBezierPath(roundedRect: r, xRadius: 4, yRadius: 4).fill()
                NSAttributedString(string: ev.title, attributes: a).draw(with: r.insetBy(dx: 7, dy: 3), options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
            } else {
                let c = th.eventColors(ev.color, selected: sel, past: ev.end < now)
                c.fill.setFill()
                let p = NSBezierPath(roundedRect: r, xRadius: 4, yRadius: 4)
                p.fill()
                if !sel {
                    NSGraphicsContext.saveGraphicsState()
                    p.addClip()
                    c.bar.setFill()
                    CGRect(x: r.minX, y: r.minY, width: 3, height: r.height).fill()
                    NSGraphicsContext.restoreGraphicsState()
                }
                var title = ev.title
                if !ev.allDay { title = "\(Fmt.time(ev.start)) " + title }
                // Le titre suit le bord gauche visible quand l'événement commence avant l'écran.
                var tr = r.insetBy(dx: 7, dy: 3)
                let visibleLeft = gutterW + 4
                if tr.minX < visibleLeft { tr.size.width -= visibleLeft - tr.minX; tr.origin.x = visibleLeft }
                NSAttributedString(string: title, attributes: attrs(titleFont, c.text, one: true, strike: ev.declined))
                    .draw(with: tr, options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
            }
            hits.append(Hit(rect: r, ev: ev, banner: true))
        }
        let oa = attrs(NSFont.systemFont(ofSize: 11, weight: .medium), th.textDim, one: true)
        for (d, n) in overflow {
            let r = CGRect(x: x(Double(d)) + 8, y: headerH + 4 + CGFloat(cap) * rowH + 2, width: colW - 10, height: rowH - 4)
            NSAttributedString(string: "\(n) de plus", attributes: oa).draw(with: r, options: [.usesLineFragmentOrigin])
        }
        if let dr = draft, dr.allDay {
            let a = Days.index(dr.start), b2 = max(a, Days.index(dr.end.addingTimeInterval(-1)))
            let r = CGRect(x: x(Double(a)) + 2, y: headerH + 4, width: CGFloat(b2 - a + 1) * colW - 5, height: rowH - 3)
            th.eventColors(store.defaultCalendar?.color ?? .systemBlue, selected: true, past: false).fill.setFill()
            NSBezierPath(roundedRect: r, xRadius: 4, yRadius: 4).fill()
            NSAttributedString(string: "Nouvel événement", attributes: attrs(titleFont, .white, one: true)).draw(with: r.insetBy(dx: 7, dy: 3), options: [.usesLineFragmentOrigin])
        }
        if case let .moveAllDay(ev, _, nd0) = drag {
            let len = ev.d1 - ev.d0
            let r = CGRect(x: x(Double(nd0)) + 2, y: headerH + 4, width: CGFloat(len + 1) * colW - 5, height: rowH - 3)
            th.selection.setFill()
            NSBezierPath(roundedRect: r, xRadius: 4, yRadius: 4).fill()
            NSAttributedString(string: ev.title, attributes: attrs(titleFont, .white, one: true)).draw(with: r.insetBy(dx: 7, dy: 3), options: [.usesLineFragmentOrigin])
        }
        if case let .createAllDay(a, b2) = drag, dragMoved {
            let (p, q) = (min(a, b2), max(a, b2))
            let r = CGRect(x: x(Double(p)) + 2, y: headerH + 4, width: CGFloat(q - p + 1) * colW - 5, height: rowH - 3)
            th.selection.setFill()
            NSBezierPath(roundedRect: r, xRadius: 4, yRadius: 4).fill()
        }
    }

    private func drawCorner(_ th: Theme, lo: Int) {
        th.bg.setFill()
        CGRect(x: 0, y: 0, width: gutterW - 1, height: bodyTop - 1).fill()
        if showWeekNumbers {
            let d = Int((startDay + 0.5).rounded(.down))
            let s = "S\(Days.weekNumber(d))" as NSString
            let a = attrs(NSFont.systemFont(ofSize: 11, weight: .medium), th.textFaint, one: true)
            let w = s.size(withAttributes: a).width
            s.draw(at: CGPoint(x: gutterW - 8 - w, y: 13), withAttributes: a)
        }
        if !zones.isEmpty {
            let a = attrs(NSFont.systemFont(ofSize: 9.5, weight: .medium), th.textFaint, one: true)
            for (i, z) in zones.enumerated() {
                let name = (z.identifier.split(separator: "/").last.map(String.init) ?? z.identifier).replacingOccurrences(of: "_", with: " ")
                NSAttributedString(string: name, attributes: a).draw(with: CGRect(x: 6 + CGFloat(i) * 46, y: bodyTop - 16, width: 44, height: 13), options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
            }
            let here = (TimeZone.current.identifier.split(separator: "/").last.map(String.init) ?? "").replacingOccurrences(of: "_", with: " ")
            NSAttributedString(string: here, attributes: a).draw(with: CGRect(x: gutterW - 52, y: bodyTop - 16, width: 46, height: 13), options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
        }
    }

    // MARK: Souris

    private enum Part { case body, top, bottom }
    private enum Drag {
        case none
        case pending(ev: Ev, part: Part, banner: Bool, origin: CGPoint, dup: Bool)
        case move(ev: Ev, origin: CGPoint, dup: Bool, start: Date, end: Date)
        case resize(ev: Ev, top: Bool, start: Date, end: Date)
        case moveAllDay(ev: Ev, grab: Int, d0: Int)
        case create(day: Int, anchor: Double, cur: Double)
        case createAllDay(Int, Int)
        case slot(day: Int, anchor: Double, cur: Double)
    }
    private var drag: Drag = .none
    private var dragMoved = false
    private var dragOrigin = CGPoint.zero
    private var lastDragPoint: CGPoint?

    private var movingKey: String? {
        switch drag {
        case let .move(ev, _, dup, _, _): return dup ? nil : ev.key
        case let .resize(ev, _, _, _): return ev.key
        case let .moveAllDay(ev, _, _): return ev.key
        default: return nil
        }
    }

    private func hit(_ p: CGPoint) -> Hit? {
        if p.x < gutterW { return nil }
        if p.y >= bodyTop && availMode { return nil }
        return hits.last(where: { $0.rect.contains(p) && ($0.banner == (p.y < bodyTop)) })
    }

    func select(_ ev: Ev?) {
        selectedKey = ev?.key
        host?.gridSelected(ev)
    }

    override func mouseDown(with e: NSEvent) {
        window?.makeFirstResponder(self)
        stopAnimation()
        let p = convert(e.locationInWindow, from: nil)
        dragOrigin = p
        dragMoved = false
        let alt = e.modifierFlags.contains(.option)
        if let h = hit(p) {
            if e.clickCount >= 2 { host?.gridOpen(h.ev); return }
            select(h.ev)
            guard !h.ev.holiday, h.ev.writable || alt else { drag = .none; return }
            var part = Part.body
            if !h.banner && h.ev.writable && !alt {
                // Poignées fines (4 pt), et seulement sur un bloc assez haut : sinon on attrape pour déplacer.
                let edge: CGFloat = h.rect.height >= 28 ? 4 : 0
                if p.y - h.rect.minY < edge && Days.index(h.ev.start) == dayAt(p.x) { part = .top }
                else if h.rect.maxY - p.y < edge { part = .bottom }
            }
            drag = .pending(ev: h.ev, part: part, banner: h.banner, origin: p, dup: alt)
            return
        }
        if p.x < gutterW { return }
        let d = dayAt(p.x)
        if p.y >= bodyTop {
            let m = (minuteAt(p.y) / 15).rounded(.down) * 15
            if availMode {
                if e.clickCount == 1, let i = slots.firstIndex(where: { Days.index($0.start) == d && Days.wallMinutes($0.start, day: d) <= minuteAt(p.y) && Days.wallMinutes($0.end, day: d) > minuteAt(p.y) }) {
                    slots.remove(at: i)
                    drag = .none
                    return
                }
                drag = .slot(day: d, anchor: m, cur: m)
                return
            }
            if e.clickCount >= 2 {
                host?.gridDraft(start: Days.at(d, m), end: Days.at(d, m + 60), allDay: false)
                drag = .none
                return
            }
            if selectedKey != nil || draft != nil { select(nil) }
            drag = .create(day: d, anchor: m, cur: m)
        } else if p.y >= headerH {
            if e.clickCount >= 2 {
                host?.gridDraft(start: Days.date(d), end: Days.date(d + 1), allDay: true)
                drag = .none
                return
            }
            if selectedKey != nil || draft != nil { select(nil) }
            drag = .createAllDay(d, d)
        }
    }

    override func mouseDragged(with e: NSEvent) {
        let p = convert(e.locationInWindow, from: nil)
        lastDragPoint = p
        if !dragMoved && hypot(p.x - dragOrigin.x, p.y - dragOrigin.y) < 3 { return }
        dragMoved = true
        updateDrag(p)
        startAutoscrollIfNeeded(p)
    }

    private func updateDrag(_ p: CGPoint) {
        switch drag {
        case .none:
            return
        case let .pending(ev, part, banner, origin, dup):
            if banner { drag = .moveAllDay(ev: ev, grab: dayAt(origin.x), d0: ev.d0) }
            else if part == .top { drag = .resize(ev: ev, top: true, start: ev.start, end: ev.end) }
            else if part == .bottom { drag = .resize(ev: ev, top: false, start: ev.start, end: ev.end) }
            else { drag = .move(ev: ev, origin: origin, dup: dup, start: ev.start, end: ev.end) }
            updateDrag(p)
            return
        case let .move(ev, origin, dup, _, _):
            let dd = dayAt(p.x) - dayAt(origin.x)
            let dm = ((minuteAt(p.y) - minuteAt(origin.y)) / 15).rounded() * 15
            var s = Days.cal.date(byAdding: .day, value: dd, to: ev.start)!.addingTimeInterval(dm * 60)
            s = Days.snap(s)
            drag = .move(ev: ev, origin: origin, dup: dup, start: s, end: s.addingTimeInterval(ev.end.timeIntervalSince(ev.start)))
        case let .resize(ev, top, _, _):
            // Le curseur passe dans une autre colonne : c'est un déplacement, pas un étirement sur plusieurs jours
            // (sinon l'événement dépasse 24 h et file dans la bande « toute la journée »).
            if dayAt(p.x) != dayAt(dragOrigin.x) {
                drag = .move(ev: ev, origin: dragOrigin, dup: false, start: ev.start, end: ev.end)
                updateDrag(p)
                return
            }
            let m = (minuteAt(p.y) / 15).rounded() * 15
            if top {
                let s = min(Days.at(Days.index(ev.start), m), ev.end.addingTimeInterval(-15 * 60))
                drag = .resize(ev: ev, top: true, start: s, end: ev.end)
            } else {
                // La fin reste sur le jour où elle était (le jour du morceau attrapé).
                let en = max(Days.at(dayAt(dragOrigin.x), m), ev.start.addingTimeInterval(15 * 60))
                drag = .resize(ev: ev, top: false, start: ev.start, end: en)
            }
        case let .moveAllDay(ev, grab, _):
            drag = .moveAllDay(ev: ev, grab: grab, d0: ev.d0 + dayAt(p.x) - grab)
        case let .create(day, anchor, _):
            drag = .create(day: day, anchor: anchor, cur: max(0, min(1440, (minuteAt(p.y) / 15).rounded() * 15)))
        case let .slot(day, anchor, _):
            drag = .slot(day: day, anchor: anchor, cur: max(0, min(1440, (minuteAt(p.y) / 15).rounded() * 15)))
        case let .createAllDay(a, _):
            drag = .createAllDay(a, dayAt(p.x))
        }
        needsDisplay = true
    }

    private func drawDragPreview(_ th: Theme, now: Date) {
        switch drag {
        case let .move(ev, _, _, s, en), let .resize(ev, _, s, en):
            let d0 = Days.index(s), d1 = max(d0, Days.index(en.addingTimeInterval(-1)))
            for d in d0...d1 {
                let t = Days.wallMinutes(s, day: d), bt = Days.wallMinutes(en, day: d)
                let r = CGRect(x: x(Double(d)) + 1, y: y(t) + 1, width: colW - 6, height: max(14, y(bt) - y(t) - 2))
                let moved = Ev.preview(ev, start: s, end: en)
                drawEvent(moved, r, th, selected: true, faded: false, now: now)
            }
        case let .create(day, anchor, cur) where dragMoved:
            let a = min(anchor, cur), b = max(anchor + 15, cur)
            drawGhostRange(Days.at(day, a), Days.at(day, b), title: "Nouvel événement", th)
        case let .slot(day, anchor, cur):
            let a = min(anchor, cur), b = max(anchor + 15, cur)
            drawSlot((Days.at(day, a), Days.at(day, b)), th)
        default:
            break
        }
    }

    override func mouseUp(with e: NSEvent) {
        stopAutoscroll()
        let wasMoved = dragMoved
        let d = drag
        drag = .none
        needsDisplay = true
        switch d {
        case let .move(ev, _, dup, s, en):
            guard let ek = ev.ek, s != ev.start else { return }
            if dup {
                if let x = Ops.duplicate(ek, start: s) { select(Ev(x)) }
            } else {
                Ops.move(ek, start: s, end: en)
                reselect(ek, s)
            }
        case let .resize(ev, _, s, en):
            guard let ek = ev.ek, s != ev.start || en != ev.end else { return }
            Ops.move(ek, start: s, end: en)
            reselect(ek, s)
        case let .moveAllDay(ev, _, nd0):
            guard let ek = ev.ek, nd0 != ev.d0 else { return }
            let delta = nd0 - ev.d0
            let s = Days.cal.date(byAdding: .day, value: delta, to: ev.start)!
            let en = Days.cal.date(byAdding: .day, value: delta, to: ev.end)!
            Ops.move(ek, start: s, end: en)
            reselect(ek, s)
        case let .create(day, anchor, cur):
            guard wasMoved else { return }
            let a = min(anchor, cur), b = max(anchor + 15, cur)
            host?.gridDraft(start: Days.at(day, a), end: Days.at(day, b), allDay: false)
        case let .createAllDay(a, b):
            guard wasMoved else { return }
            host?.gridDraft(start: Days.date(min(a, b)), end: Days.date(max(a, b) + 1), allDay: true)
        case let .slot(day, anchor, cur):
            var a = min(anchor, cur), b = max(anchor + 15, cur)
            if !wasMoved { a = anchor; b = anchor + 60 }
            addSlot(Days.at(day, a), Days.at(day, b))
        default:
            break
        }
    }

    /// Garde l'événement sélectionné (et son panneau) après un déplacement.
    private func reselect(_ ek: EKEvent, _ start: Date) {
        if let id = ek.eventIdentifier, let x = store.find(id: id, start: start) { select(Ev(x)) }
    }

    private func addSlot(_ s: Date, _ e: Date) {
        var s = s, e = e
        var rest: [(start: Date, end: Date)] = []
        for x in slots {
            if x.end >= s && x.start <= e { s = min(s, x.start); e = max(e, x.end) } else { rest.append(x) }
        }
        rest.append((s, e))
        slots = rest.sorted { $0.start < $1.start }
    }

    override func rightMouseDown(with e: NSEvent) {
        let p = convert(e.locationInWindow, from: nil)
        guard let h = hit(p) else { return super.rightMouseDown(with: e) }
        select(h.ev)
        if let m = host?.gridMenu(for: h.ev) { NSMenu.popUpContextMenu(m, with: e, for: self) }
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: bounds, options: [.mouseMoved, .activeInKeyWindow, .inVisibleRect], owner: self))
    }

    override func mouseMoved(with e: NSEvent) {
        let p = convert(e.locationInWindow, from: nil)
        if let h = hit(p), !h.banner, h.ev.writable, h.rect.height >= 28, (p.y - h.rect.minY < 4 || h.rect.maxY - p.y < 4) {
            NSCursor.resizeUpDown.set()
        } else {
            NSCursor.arrow.set()
        }
    }

    // MARK: Défilement

    private var axis = 0 // 0 pas encore décidé, 1 horizontal, 2 vertical
    private var snapWork: DispatchWorkItem?
    private var link: CADisplayLink?
    private var anim: (from: Double, to: Double, t0: CFTimeInterval, dur: Double)?

    override func scrollWheel(with e: NSEvent) {
        stopAnimation(keepTarget: false)
        if !e.hasPreciseScrollingDeltas {
            // Molette de souris : vertical ; Maj ou molette horizontale : un jour par cran.
            let dx = e.scrollingDeltaX, dy = e.scrollingDeltaY
            if e.modifierFlags.contains(.shift) || abs(dx) > abs(dy) {
                let v = abs(dx) > abs(dy) ? dx : dy
                animate(to: startDay.rounded() + (v > 0 ? -1 : 1), duration: 0.18)
            } else {
                scrollY = min(maxScroll, max(0, scrollY - dy * 14))
            }
            return
        }
        if e.phase == .began || e.phase == .mayBegin { axis = 0; snapWork?.cancel() }
        if e.momentumPhase == .began { snapWork?.cancel() }
        let dx = e.scrollingDeltaX, dy = e.scrollingDeltaY
        if axis == 0 {
            if abs(dx) > abs(dy) * 1.2 && abs(dx) > 0.3 { axis = 1 } else if abs(dy) > 0.3 { axis = 2 }
        }
        if axis == 1 {
            startDay -= Double(dx / colW)
        } else if axis == 2 {
            scrollY = min(maxScroll, max(0, scrollY - dy))
        }
        // Recalage sur un jour entier 0,12 s après le dernier mouvement horizontal (doigts levés),
        // quel que soit l'appareil (certains n'envoient pas de fin de geste).
        let fingersDown = e.phase == .began || e.phase == .changed || e.phase == .mayBegin
        if axis == 1 && !fingersDown {
            snapWork?.cancel()
            let w = DispatchWorkItem { [weak self] in self?.snap() }
            snapWork = w
            DispatchQueue.main.asyncAfter(deadline: .now() + (e.momentumPhase == .ended ? 0 : 0.12), execute: w)
        }
        if e.momentumPhase == .ended || e.momentumPhase == .cancelled || (e.phase == [] && e.momentumPhase == []) {
            if e.momentumPhase != [] { axis = 0 }
        }
    }

    private func snap() {
        let target = startDay.rounded()
        if abs(target - startDay) > 0.0005 { animate(to: target, duration: 0.22) }
    }

    override func magnify(with e: NSEvent) {
        let p = convert(e.locationInWindow, from: nil)
        let m = minuteAt(p.y)
        hourH = min(160, max(22, hourH * (1 + e.magnification)))
        scrollY = min(maxScroll, max(0, CGFloat(m) / 60 * hourH - (p.y - bodyTop)))
        Prefs.hourHeight = hourH
        needsDisplay = true
    }

    /// Glissement animé vers un jour (navigation clavier, « Aujourd'hui »).
    func animate(to day: Double, duration: Double = 0.28) {
        if abs(day - startDay) > Double(days) * 6 {
            // Trop loin : on saute directement près de la cible, puis on glisse.
            startDay = day + (day > startDay ? -Double(days) : Double(days))
        }
        anim = (startDay, day, CACurrentMediaTime(), duration)
        ensureLink()
    }

    var animationTarget: Double { anim?.to ?? startDay }

    func stopAnimation(keepTarget: Bool = false) {
        if keepTarget, let a = anim { startDay = a.to }
        anim = nil
    }

    private func ensureLink() {
        if link == nil {
            let l = displayLink(target: self, selector: #selector(tick(_:)))
            l.add(to: .main, forMode: .common)
            link = l
        }
        link?.isPaused = false
    }

    private var autoscrolling = false
    private func startAutoscrollIfNeeded(_ p: CGPoint) {
        let need = p.y < bodyTop + 24 && p.y > bodyTop - 40 || p.y > bounds.height - 24 || p.x > bounds.width - 16 || (p.x < gutterW + 12 && p.x > 0)
        if need { autoscrolling = true; ensureLink() }
    }
    private func stopAutoscroll() { autoscrolling = false; lastDragPoint = nil }
    private var lastHorizontalStep: CFTimeInterval = 0

    @objc private func tick(_ l: CADisplayLink) {
        let now = CACurrentMediaTime()
        var active = false
        if let a = anim {
            let t = min(1, (now - a.t0) / a.dur)
            let k = 1 - pow(1 - t, 3)
            startDay = a.from + (a.to - a.from) * k
            if t >= 1 { anim = nil } else { active = true }
        }
        var dragging = true
        if case .none = drag { dragging = false }
        if autoscrolling, dragging, let p = lastDragPoint {
            var did = false
            if p.y > bounds.height - 24 { scrollY = min(maxScroll, scrollY + 8); did = true }
            else if p.y < bodyTop + 24 && p.y >= bodyTop - 40 { scrollY = max(0, scrollY - 8); did = true }
            if now - lastHorizontalStep > 0.45 {
                if p.x > bounds.width - 16 { startDay += 1; lastHorizontalStep = now; did = true }
                else if p.x < gutterW + 12 { startDay -= 1; lastHorizontalStep = now; did = true }
            } else if p.x > bounds.width - 16 || p.x < gutterW + 12 { did = true }
            if did { updateDrag(p); active = true } else { autoscrolling = false }
        }
        if !active { l.isPaused = true }
    }

    // MARK: Clavier

    override func keyDown(with e: NSEvent) {
        if host?.gridKey(e) != true { super.keyDown(with: e) }
    }

    override func viewDidChangeEffectiveAppearance() { needsDisplay = true }
    override func setFrameSize(_ s: NSSize) {
        super.setFrameSize(s)
        scrollY = min(maxScroll, scrollY)
    }
}

extension Ev {
    /// Copie déplacée d'un événement, pour l'aperçu pendant un glisser.
    static func preview(_ ev: Ev, start: Date, end: Date) -> Ev { ev.with(start: start, end: end) }
}
