// Vues SwiftUI : barre du haut, barre latérale, écran d'autorisation.
import AppKit
import EventKit
import SwiftUI

extension Color {
    static let line = Color(nsColor: NSColor(name: nil) { a in
        a.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? Theme.darkTheme.line : Theme.lightTheme.line
    })
    static let dim = Color(nsColor: NSColor(name: nil) { a in
        a.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? Theme.darkTheme.textDim : Theme.lightTheme.textDim
    })
    static let faint = Color(nsColor: NSColor(name: nil) { a in
        a.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? Theme.darkTheme.textFaint : Theme.lightTheme.textFaint
    })
    static let accentRed = Color(nsColor: NSColor(name: nil) { a in
        a.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? Theme.darkTheme.now : Theme.lightTheme.now
    })
    static let panel = Color(nsColor: NSColor(name: nil) { a in
        a.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? NSColor(srgbRed: 0.13, green: 0.13, blue: 0.135, alpha: 1) : NSColor(srgbRed: 0.975, green: 0.973, blue: 0.968, alpha: 1)
    })
    static let surface = Color(nsColor: NSColor(name: nil) { a in
        a.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? Theme.darkTheme.bg : Theme.lightTheme.bg
    })
}

/// Petit bouton sobre de barre d'outils.
struct ToolButton: View {
    let symbol: String
    var label: String? = nil
    var help: String
    var active = false
    let action: () -> Void
    @State private var hover = false
    var body: some View {
        Button(action: action) {
            HStack(spacing: 5) {
                Image(systemName: symbol).font(.system(size: 12.5, weight: .medium))
                if let label { Text(label).font(.system(size: 12.5, weight: .medium)) }
            }
            .padding(.horizontal, label == nil ? 7 : 9)
            .frame(height: 26)
            .background(RoundedRectangle(cornerRadius: 6).fill(active ? Color.accentRed.opacity(0.14) : (hover ? Color.line.opacity(0.7) : .clear)))
            .foregroundStyle(active ? Color.accentRed : Color.primary.opacity(0.8))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(help)
        .onHover { hover = $0 }
    }
}

struct TopBar: View {
    @ObservedObject var state: AppState
    let ctl: MainController

    var body: some View {
        HStack(spacing: 6) {
            if !state.showSidebar {
                Spacer().frame(width: 70)
                ToolButton(symbol: "sidebar.left", help: "Afficher la barre latérale (B)") { ctl.toggleSidebar() }
            }
            Text(state.title)
                .font(.system(size: 17, weight: .semibold))
                .lineLimit(1)
                .padding(.leading, 8)
            Spacer(minLength: 8)
            ToolButton(symbol: "arrow.clockwise", help: "Actualiser maintenant (⌘R)") { ctl.refresh() }
                .rotationEffect(.degrees(state.refreshing ? 360 : 0))
                .animation(state.refreshing ? .linear(duration: 0.8) : .default, value: state.refreshing)
            ToolButton(symbol: "calendar.badge.checkmark", label: "Disponibilités", help: "Choisir des créneaux libres à envoyer (A)", active: state.availMode) {
                ctl.toggleAvailability()
            }
            ToolButton(symbol: "magnifyingglass", help: "Rechercher (/) · Commandes (⌘K)") { Palette.shared.show(ctl, mode: .search) }
            viewPicker
            Button("Aujourd'hui") { ctl.goToday() }
                .buttonStyle(.plain)
                .font(.system(size: 12.5, weight: .medium))
                .padding(.horizontal, 10).frame(height: 26)
                .background(RoundedRectangle(cornerRadius: 6).stroke(Color.line, lineWidth: 1))
                .help("Aujourd'hui (T)")
            ToolButton(symbol: "chevron.left", help: "Précédent (K ou ←)") { ctl.step(-1) }
            ToolButton(symbol: "chevron.right", help: "Suivant (J ou →)") { ctl.step(1) }
        }
        .padding(.horizontal, 12)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color.surface)
    }

    private var currentLabel: String {
        if state.layout == .month { return "Mois" }
        switch state.days {
        case 1: return "Jour"
        case 7: return state.rolling ? "7 jours" : "Semaine"
        default: return "\(state.days) jours"
        }
    }

    private var viewPicker: some View {
        Menu {
            Button("Jour  (D)") { ctl.setDays(1) }
            Button("Semaine  (W)") { ctl.setDays(7, rolling: false) }
            Button("Mois  (M)") { ctl.setMonth() }
            Divider()
            ForEach(2...6, id: \.self) { n in Button("\(n) jours  (\(n))") { ctl.setDays(n) } }
            Button("7 jours glissants  (R)") { ctl.setDays(7, rolling: true) }
        } label: {
            Text(currentLabel).font(.system(size: 12.5, weight: .medium))
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
        .padding(.horizontal, 8).frame(height: 26)
        .background(RoundedRectangle(cornerRadius: 6).stroke(Color.line, lineWidth: 1))
        .help("Changer de vue")
    }
}

// MARK: Barre latérale

struct Sidebar: View {
    @ObservedObject var state: AppState
    let ctl: MainController

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Spacer()
                ToolButton(symbol: "sidebar.left", help: "Masquer la barre latérale (B)") { ctl.toggleSidebar() }
            }
            .frame(height: 44)
            .padding(.trailing, 8)
            MiniMonth(state: state, ctl: ctl)
                .padding(.horizontal, 12)
            NextUp(ctl: ctl)
                .padding(.horizontal, 12)
                .padding(.top, 14)
            ScrollView {
                CalendarList(state: state)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 12)
            }
            Spacer(minLength: 0)
            HStack(spacing: 2) {
                ToolButton(symbol: "command", help: "Commandes (⌘K)") { Palette.shared.show(ctl, mode: .command) }
                ToolButton(symbol: "keyboard", help: "Raccourcis clavier (?)") { HelpPanel.toggle(over: ctl.window) }
                Spacer()
                ToolButton(symbol: "gearshape", help: "Réglages (⌘,)") { SettingsWindow.show() }
            }
            .padding(10)
        }
        .background(Color.panel)
        .overlay(alignment: .trailing) { Rectangle().fill(Color.line).frame(width: 1) }
    }
}

struct MiniMonth: View {
    @ObservedObject var state: AppState
    let ctl: MainController
    @State private var offset = 0
    @State private var hoverDay: Int?

    var body: some View {
        let first = Days.addMonths(Days.monthStart(state.visible.0 + 3), offset)
        let gridStart = Days.weekStart(first)
        let month = Days.cal.component(.month, from: Days.date(first))
        let today = Days.today
        VStack(spacing: 4) {
            HStack {
                Text(Fmt.monthYear(Days.date(first))).font(.system(size: 13, weight: .semibold))
                Spacer()
                Button { offset -= 1 } label: { Image(systemName: "chevron.left").font(.system(size: 11, weight: .semibold)) }
                    .buttonStyle(.plain).foregroundStyle(Color.dim).frame(width: 20)
                Button { offset += 1 } label: { Image(systemName: "chevron.right").font(.system(size: 11, weight: .semibold)) }
                    .buttonStyle(.plain).foregroundStyle(Color.dim).frame(width: 20)
            }
            .padding(.bottom, 4)
            HStack(spacing: 0) {
                ForEach(["L", "M", "M", "J", "V", "S", "D"].indices, id: \.self) { i in
                    Text(["L", "M", "M", "J", "V", "S", "D"][i]).font(.system(size: 10.5, weight: .medium)).foregroundStyle(Color.faint).frame(maxWidth: .infinity)
                }
            }
            ForEach(0..<6, id: \.self) { w in
                HStack(spacing: 0) {
                    ForEach(0..<7, id: \.self) { c in
                        let d = gridStart + w * 7 + c
                        let inVisible = d >= state.visible.0 && d <= state.visible.1 && state.layout != .month
                        let inMonth = Days.cal.component(.month, from: Days.date(d)) == month
                        Text(Fmt.f("d").string(from: Days.date(d)))
                            .font(.system(size: 11.5, weight: d == today ? .bold : .regular).monospacedDigit())
                            .foregroundStyle(d == today ? Color.white : (inMonth ? Color.primary : Color.faint))
                            .frame(maxWidth: .infinity, minHeight: 24)
                            .background(
                                ZStack {
                                    if inVisible { Rectangle().fill(Color.line.opacity(0.75)) }
                                    if d == today { Circle().fill(Color.accentRed).frame(width: 22, height: 22) }
                                    else if hoverDay == d { Circle().fill(Color.line).frame(width: 22, height: 22) }
                                }
                            )
                            .contentShape(Rectangle())
                            .onHover { hoverDay = $0 ? d : (hoverDay == d ? nil : hoverDay) }
                            .onTapGesture { offset = 0; ctl.goTo(day: d) }
                    }
                }
            }
        }
        .onChange(of: state.visible.0) { offset = 0 }
    }
}

/// Prochaine réunion, avec le bouton « Rejoindre ».
struct NextUp: View {
    let ctl: MainController
    @ObservedObject private var bar = MenuBar.shared

    var body: some View {
        if let ev = bar.next {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 6) {
                    Circle().fill(Color(nsColor: Tint.ui(ev.color))).frame(width: 7, height: 7)
                    Text(bar.countdown(ev)).font(.system(size: 11, weight: .medium)).foregroundStyle(Color.dim)
                }
                Text(ev.title).font(.system(size: 12.5, weight: .semibold)).lineLimit(2)
                    .onTapGesture { ctl.goTo(day: ev.d0, select: ev) }
                if let v = ev.video {
                    Button { NSWorkspace.shared.open(v) } label: {
                        Text("Rejoindre \(Video.service(v))").font(.system(size: 12, weight: .semibold))
                            .frame(maxWidth: .infinity).frame(height: 26)
                            .background(RoundedRectangle(cornerRadius: 6).fill(Color.accentRed))
                            .foregroundStyle(.white)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 8).fill(Color.surface))
            .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color.line, lineWidth: 1))
        }
    }
}

struct CalendarList: View {
    @ObservedObject var state: AppState

    /// Noms de comptes fournis par macOS en anglais.
    static func sourceName(_ s: String) -> String {
        switch s {
        case "Default": return "Sur ce Mac"
        case "Other": return "Autres"
        case "Subscribed Calendars": return "Abonnements"
        case "Birthdays": return "Anniversaires"
        default: return s
        }
    }

    var body: some View {
        let _ = state.calVersion
        let store = Store.shared
        let groups = Dictionary(grouping: store.calendars, by: { $0.source?.title ?? "Autres" })
        let defaultID = store.defaultCalendar?.calendarIdentifier
        VStack(alignment: .leading, spacing: 12) {
            ForEach(groups.keys.sorted(), id: \.self) { src in
                VStack(alignment: .leading, spacing: 2) {
                    Text(Self.sourceName(src)).font(.system(size: 11, weight: .semibold)).foregroundStyle(Color.faint).padding(.bottom, 2)
                    ForEach(groups[src]!, id: \.calendarIdentifier) { c in
                        CalendarRow(cal: c, isDefault: c.calendarIdentifier == defaultID)
                    }
                }
            }
            if Prefs.showHolidays {
                HStack(spacing: 8) {
                    RoundedRectangle(cornerRadius: 3).fill(Color.faint.opacity(0.5)).frame(width: 13, height: 13)
                    Text("Jours fériés (France)").font(.system(size: 12.5)).foregroundStyle(Color.dim)
                }
                .padding(.vertical, 3)
            }
        }
    }
}

struct CalendarRow: View {
    let cal: EKCalendar
    let isDefault: Bool
    @State private var hover = false

    var body: some View {
        let store = Store.shared
        let visible = !store.hidden.contains(cal.calendarIdentifier)
        let color = Color(nsColor: Tint.ui(cal.color ?? .systemBlue))
        HStack(spacing: 8) {
            ZStack {
                RoundedRectangle(cornerRadius: 3.5).fill(visible ? color : .clear).frame(width: 13, height: 13)
                RoundedRectangle(cornerRadius: 3.5).stroke(color, lineWidth: 1.5).frame(width: 13, height: 13)
                if visible { Image(systemName: "checkmark").font(.system(size: 8, weight: .heavy)).foregroundStyle(.white) }
            }
            Text(cal.title).font(.system(size: 12.5)).lineLimit(1).foregroundStyle(visible ? Color.primary : Color.dim)
            Spacer(minLength: 0)
            if isDefault { Text("par défaut").font(.system(size: 10)).foregroundStyle(Color.faint) }
            else if !cal.allowsContentModifications { Image(systemName: "lock").font(.system(size: 9)).foregroundStyle(Color.faint) }
        }
        .padding(.vertical, 3).padding(.horizontal, 4)
        .background(RoundedRectangle(cornerRadius: 5).fill(hover ? Color.line.opacity(0.6) : .clear))
        .contentShape(Rectangle())
        .onHover { hover = $0 }
        .onTapGesture {
            if visible { store.hidden.insert(cal.calendarIdentifier) } else { store.hidden.remove(cal.calendarIdentifier) }
        }
        .contextMenu {
            Button("Afficher uniquement cet agenda") {
                store.hidden = Set(store.calendars.map(\.calendarIdentifier)).subtracting([cal.calendarIdentifier])
            }
            Button("Tout afficher") { store.hidden = [] }
            if Store.canWrite(cal) {
                Button("Agenda par défaut pour les nouveaux événements") { store.defaultCalID = cal.calendarIdentifier }
            }
        }
    }
}

// MARK: Accès refusé ou pas encore demandé

struct NoAccessView: View {
    let ctl: MainController
    var body: some View {
        VStack(spacing: 14) {
            Image(systemName: "calendar").font(.system(size: 40, weight: .light)).foregroundStyle(Color.dim)
            Text("Accès aux agendas").font(.system(size: 20, weight: .semibold))
            Text("Encore Calendar lit les agendas déjà synchronisés par macOS (Google, iCloud, Exchange…).\nAucun compte à connecter, rien ne quitte ce Mac.")
                .multilineTextAlignment(.center).foregroundStyle(Color.dim).font(.system(size: 13))
            if Store.status == .notDetermined {
                Button("Autoriser l'accès") {
                    Store.shared.requestAccess { _ in AppDelegate.shared.accessChanged() }
                }
                .controlSize(.large).keyboardShortcut(.defaultAction)
            } else {
                Text("L'accès a été refusé. Ouvre Réglages Système › Confidentialité › Calendriers et coche Encore Calendar.")
                    .multilineTextAlignment(.center).font(.system(size: 12.5))
                Button("Ouvrir les réglages") {
                    NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Calendars")!)
                }
                .controlSize(.large)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color.surface)
    }
}
