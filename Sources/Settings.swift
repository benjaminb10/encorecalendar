// Réglages : ouverture au démarrage, agenda par défaut, notifications, fuseaux horaires, affichage.
import AppKit
import ServiceManagement
import SwiftUI

enum SettingsWindow {
    private static var window: NSWindow?
    static func show() {
        if window == nil {
            let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 520, height: 560), styleMask: [.titled, .closable], backing: .buffered, defer: false)
            w.title = "Réglages"
            w.isReleasedWhenClosed = false
            w.contentView = NSHostingView(rootView: SettingsView())
            w.center()
            window = w
        }
        window?.makeKeyAndOrderFront(nil)
        NSApp.activate()
    }
}

struct SettingsView: View {
    @State private var launchAtLogin = SMAppService.mainApp.status == .enabled
    @State private var notify = Prefs.notifyMinutes
    @State private var weekNumbers = Prefs.showWeekNumbers
    @State private var holidays = Prefs.showHolidays
    @State private var declined = Prefs.showDeclined
    @State private var menuTitle = Prefs.menuBarTitle
    @State private var sticky = Sticky.shared.enabled
    @State private var zones = Prefs.extraTimeZones
    @State private var zoneQuery = ""
    @State private var defaultCal = Store.shared.defaultCalendar?.calendarIdentifier ?? ""
    @State private var loginError: String?

    private func apply() {
        Prefs.notifyMinutes = notify
        Prefs.showWeekNumbers = weekNumbers
        Prefs.showHolidays = holidays
        Prefs.showDeclined = declined
        Prefs.menuBarTitle = menuTitle
        Prefs.extraTimeZones = zones
        AppDelegate.shared.settingsChanged()
    }

    var body: some View {
        Form {
            Section {
                Toggle("Ouvrir Encore Calendar au démarrage du Mac", isOn: $launchAtLogin)
                    .onChange(of: launchAtLogin) {
                        do {
                            if launchAtLogin { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
                            loginError = nil
                        } catch {
                            loginError = "Impossible : \(error.localizedDescription)"
                            launchAtLogin = SMAppService.mainApp.status == .enabled
                        }
                    }
                if let loginError { Text(loginError).font(.caption).foregroundStyle(.red) }
                Picker("Agenda par défaut", selection: $defaultCal) {
                    ForEach(Store.shared.calendars.filter { Store.canWrite($0) }, id: \.calendarIdentifier) { c in
                        Text("\(c.title) · \(c.source?.title ?? "")").tag(c.calendarIdentifier)
                    }
                }
                .onChange(of: defaultCal) { Store.shared.defaultCalID = defaultCal }
            }
            Section("Compte Google (invitations et liens Meet)") {
                GoogleRow()
            }
            Section("Réunions") {
                Picker("Événements sans rappel : prévenir", selection: $notify) {
                    Text("Aucune").tag(0)
                    Text("1 minute avant").tag(1)
                    Text("2 minutes avant").tag(2)
                    Text("5 minutes avant").tag(5)
                    Text("10 minutes avant").tag(10)
                }
                .onChange(of: notify) { apply() }
                Toggle("En plus des notifications, une fenêtre qui reste à l'écran", isOn: $sticky)
                    .onChange(of: sticky) { Sticky.shared.enabled = sticky }
                Button("Montrer un rappel d'essai") { Sticky.shared.test() }
                                Toggle("Prochaine réunion et compte à rebours dans la barre de menus", isOn: $menuTitle)
                    .onChange(of: menuTitle) { apply() }
            }
            Section("Affichage") {
                Toggle("Numéros de semaine", isOn: $weekNumbers).onChange(of: weekNumbers) { apply() }
                Toggle("Jours fériés français", isOn: $holidays).onChange(of: holidays) { apply() }
                Toggle("Afficher les invitations refusées (barrées)", isOn: $declined).onChange(of: declined) { apply() }
            }
            Section("Autres fuseaux horaires") {
                ForEach(zones, id: \.self) { z in
                    HStack {
                        Text(z.replacingOccurrences(of: "_", with: " "))
                        Spacer()
                        if let tz = TimeZone(identifier: z) {
                            Text(Self.offset(tz)).foregroundStyle(.secondary).monospacedDigit()
                        }
                        Button { zones.removeAll { $0 == z }; apply() } label: { Image(systemName: "minus.circle") }.buttonStyle(.plain)
                    }
                }
                TextField("Ajouter une ville (New York, Tokyo, Dubai…)", text: $zoneQuery)
                let matches = zoneQuery.count < 2 ? [] : TimeZone.knownTimeZoneIdentifiers.filter {
                    $0.replacingOccurrences(of: "_", with: " ").localizedCaseInsensitiveContains(zoneQuery) && !zones.contains($0)
                }.prefix(5)
                ForEach(Array(matches), id: \.self) { z in
                    Button(z.replacingOccurrences(of: "_", with: " ")) {
                        zones.append(z)
                        zoneQuery = ""
                        apply()
                    }
                    .buttonStyle(.link)
                }
                if zones.count > 2 { Text("Deux fuseaux en plus au maximum restent lisibles.").font(.caption).foregroundStyle(.secondary) }
            }
            Section {
                Text("Les agendas viennent de macOS (Réglages Système › Comptes Internet). Encore Calendar ne se connecte à aucun service et n'envoie rien.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .frame(width: 520, height: 560)
    }

    static func offset(_ tz: TimeZone) -> String {
        let d = tz.secondsFromGMT() - TimeZone.current.secondsFromGMT()
        let h = d / 3600, m = abs(d % 3600) / 60
        return (d >= 0 ? "+" : "−") + "\(abs(h)) h" + (m > 0 ? String(format: " %02d", m) : "")
    }
}

struct GoogleRow: View {
    @ObservedObject private var g = Google.shared
    var body: some View {
        HStack {
            if let mail = g.email, g.connected {
                Text("Connecté : \(mail)")
                Spacer()
                Button("Déconnecter") { g.disconnect() }
            } else {
                Text(g.configured ? "Pas connecté" : "Identifiant Google manquant (voir README)").foregroundStyle(.secondary)
                Spacer()
                Button(g.connecting ? "Connexion…" : "Connecter Google") { g.connect() }.disabled(g.connecting || !g.configured)
            }
        }
    }
}
