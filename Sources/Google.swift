// Compte Google (facultatif) : seulement pour ce que macOS ne sait pas faire, c'est-à-dire inviter des participants
// (Google leur envoie l'invitation) et ajouter un lien Google Meet sans rien ouvrir. La lecture des agendas reste
// faite par macOS (EventKit).
//
// Connexion OAuth « application de bureau » : le navigateur s'ouvre une fois, Google renvoie vers un petit serveur
// local (127.0.0.1), le jeton de rafraîchissement est rangé dans le trousseau. Identifiant du client lu dans
// ~/Library/Application Support/Encore Calendar/google-oauth.json ({"client_id": …, "client_secret": …}),
// jamais dans le dépôt.
import AppKit
import CryptoKit
import EventKit
import Network

struct GoogleError: LocalizedError {
    let errorDescription: String?
    init(_ s: String) { errorDescription = s }
}

final class Google: ObservableObject {
    static let shared = Google()
    @Published private(set) var email: String? = UserDefaults.standard.string(forKey: "googleEmail")
    @Published var connecting = false

    var connected: Bool { email != nil && refreshToken != nil }
    private var accessToken: String?
    private var expiry = Date.distantPast
    private var listener: NWListener?
    private static let scope = "openid email https://www.googleapis.com/auth/calendar.events https://www.googleapis.com/auth/calendar.readonly"

    // MARK: Identifiant du client

    private struct Client: Decodable { let client_id: String; let client_secret: String }
    private static var configURL: URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/Encore Calendar/google-oauth.json")
    }
    private var client: Client? {
        guard let d = try? Data(contentsOf: Self.configURL) else { return nil }
        return try? JSONDecoder().decode(Client.self, from: d)
    }
    var configured: Bool { client != nil }

    // MARK: Trousseau

    private let service = "Encore Calendar Google"
    private var refreshToken: String? {
        get {
            var item: CFTypeRef?
            let q: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
                                    kSecReturnData as String: true, kSecMatchLimit as String: kSecMatchLimitOne]
            guard SecItemCopyMatching(q as CFDictionary, &item) == errSecSuccess, let d = item as? Data else { return nil }
            return String(data: d, encoding: .utf8)
        }
        set {
            let q: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service]
            SecItemDelete(q as CFDictionary)
            guard let v = newValue else { return }
            var add = q
            add[kSecValueData as String] = Data(v.utf8)
            add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
            SecItemAdd(add as CFDictionary, nil)
        }
    }

    // MARK: Connexion

    func connect() {
        guard let c = client else {
            alert("Connexion Google impossible", "Il manque l'identifiant du client Google (fichier google-oauth.json). Voir le README.")
            return
        }
        connecting = true
        let verifier = Self.randomString(64)
        let challenge = Data(SHA256.hash(data: Data(verifier.utf8))).base64URL
        let state = Self.randomString(24)
        do {
            let l = try NWListener(using: .tcp, on: .any)
            listener = l
            l.newConnectionHandler = { [weak self] conn in self?.handle(conn, client: c, verifier: verifier, state: state) }
            l.stateUpdateHandler = { [weak self] st in
                guard case .ready = st, let port = l.port?.rawValue else { return }
                var u = URLComponents(string: "https://accounts.google.com/o/oauth2/v2/auth")!
                u.queryItems = [
                    .init(name: "client_id", value: c.client_id),
                    .init(name: "redirect_uri", value: "http://127.0.0.1:\(port)"),
                    .init(name: "response_type", value: "code"),
                    .init(name: "scope", value: Self.scope),
                    .init(name: "code_challenge", value: challenge),
                    .init(name: "code_challenge_method", value: "S256"),
                    .init(name: "access_type", value: "offline"),
                    .init(name: "prompt", value: "consent"),
                    .init(name: "state", value: state),
                ]
                DispatchQueue.main.async {
                    self?.redirectPort = port
                    NSWorkspace.shared.open(u.url!)
                }
            }
            l.start(queue: .main)
        } catch {
            connecting = false
            alert("Connexion Google impossible", error.localizedDescription)
        }
    }
    private var redirectPort: UInt16 = 0

    private func handle(_ conn: NWConnection, client c: Client, verifier: String, state: String) {
        conn.start(queue: .main)
        conn.receive(minimumIncompleteLength: 1, maximumLength: 16384) { [weak self] data, _, _, _ in
            guard let self, let data, let req = String(data: data, encoding: .utf8),
                  let line = req.split(separator: "\r\n").first, line.hasPrefix("GET ") else { conn.cancel(); return }
            let path = line.split(separator: " ")[1]
            let comps = URLComponents(string: "http://127.0.0.1" + path)
            let q = Dictionary(uniqueKeysWithValues: (comps?.queryItems ?? []).map { ($0.name, $0.value ?? "") })
            guard q["code"] != nil || q["error"] != nil else {
                conn.send(content: Data("HTTP/1.1 404 Not Found\r\nContent-Length: 0\r\n\r\n".utf8), completion: .contentProcessed { _ in conn.cancel() })
                return
            }
            let ok = q["code"] != nil && q["state"] == state
            let msg = ok ? "Encore Calendar est connecté à Google. Tu peux fermer cet onglet." : "La connexion à Google a été annulée."
            let html = "<!doctype html><meta charset=utf-8><title>Encore Calendar</title><body style=\"font:16px -apple-system;margin:80px;text-align:center\"><p>\(msg)</p></body>"
            let resp = "HTTP/1.1 200 OK\r\nContent-Type: text/html; charset=utf-8\r\nContent-Length: \(Data(html.utf8).count)\r\nConnection: close\r\n\r\n" + html
            conn.send(content: Data(resp.utf8), completion: .contentProcessed { _ in conn.cancel() })
            self.listener?.cancel()
            self.listener = nil
            guard ok, let code = q["code"] else { self.connecting = false; return }
            self.exchange(code: code, client: c, verifier: verifier)
        }
    }

    private func exchange(code: String, client c: Client, verifier: String) {
        let body = ["code": code, "client_id": c.client_id, "client_secret": c.client_secret,
                    "redirect_uri": "http://127.0.0.1:\(redirectPort)", "grant_type": "authorization_code", "code_verifier": verifier]
        tokenRequest(body) { [weak self] r in
            guard let self else { return }
            self.connecting = false
            switch r {
            case let .success(j):
                if let rt = j["refresh_token"] as? String { self.refreshToken = rt }
                self.store(j)
                if let idt = j["id_token"] as? String, let mail = Self.emailFromIDToken(idt) {
                    self.email = mail
                    UserDefaults.standard.set(mail, forKey: "googleEmail")
                }
                NSApp.activate()
            case let .failure(e):
                self.alert("Connexion Google impossible", e.localizedDescription)
            }
        }
    }

    func disconnect() {
        if let t = refreshToken {
            var r = URLRequest(url: URL(string: "https://oauth2.googleapis.com/revoke?token=\(t)")!)
            r.httpMethod = "POST"
            URLSession.shared.dataTask(with: r).resume()
        }
        refreshToken = nil
        accessToken = nil
        email = nil
        UserDefaults.standard.removeObject(forKey: "googleEmail")
        calendars = [:]
    }

    private func store(_ j: [String: Any]) {
        accessToken = j["access_token"] as? String
        expiry = Date().addingTimeInterval((j["expires_in"] as? Double ?? 3600) - 60)
    }

    private func tokenRequest(_ body: [String: String], _ done: @escaping (Result<[String: Any], Error>) -> Void) {
        var r = URLRequest(url: URL(string: "https://oauth2.googleapis.com/token")!)
        r.httpMethod = "POST"
        r.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        r.httpBody = body.map { "\($0.key)=\($0.value.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? "")" }.joined(separator: "&").data(using: .utf8)
        URLSession.shared.dataTask(with: r) { d, _, e in
            DispatchQueue.main.async {
                if let e { done(.failure(e)); return }
                guard let d, let j = try? JSONSerialization.jsonObject(with: d) as? [String: Any] else { done(.failure(GoogleError("Réponse illisible de Google."))); return }
                if let err = j["error"] { done(.failure(GoogleError("Google a refusé : \(err) \(j["error_description"] ?? "")"))); return }
                done(.success(j))
            }
        }.resume()
    }

    private func token(_ done: @escaping (Result<String, Error>) -> Void) {
        if let t = accessToken, expiry > Date() { done(.success(t)); return }
        guard let c = client, let rt = refreshToken else { done(.failure(GoogleError("Compte Google non connecté."))); return }
        tokenRequest(["client_id": c.client_id, "client_secret": c.client_secret, "refresh_token": rt, "grant_type": "refresh_token"]) { [weak self] r in
            switch r {
            case let .success(j):
                self?.store(j)
                done(.success(j["access_token"] as? String ?? ""))
            case let .failure(e):
                done(.failure(e))
            }
        }
    }

    // MARK: API Google Agenda

    private func api(_ method: String, _ path: String, query: [String: String] = [:], body: [String: Any]? = nil,
                     _ done: @escaping (Result<[String: Any], Error>) -> Void) {
        token { r in
            guard case let .success(t) = r else { if case let .failure(e) = r { done(.failure(e)) }; return }
            var u = URLComponents(string: "https://www.googleapis.com/calendar/v3" + path)!
            if !query.isEmpty { u.queryItems = query.map { URLQueryItem(name: $0.key, value: $0.value) } }
            var req = URLRequest(url: u.url!)
            req.httpMethod = method
            req.setValue("Bearer \(t)", forHTTPHeaderField: "Authorization")
            if let body {
                req.setValue("application/json", forHTTPHeaderField: "Content-Type")
                req.httpBody = try? JSONSerialization.data(withJSONObject: body)
            }
            URLSession.shared.dataTask(with: req) { d, resp, e in
                DispatchQueue.main.async {
                    if let e { done(.failure(e)); return }
                    let j = d.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] } ?? [:]
                    let status = (resp as? HTTPURLResponse)?.statusCode ?? 0
                    if status >= 300 {
                        let msg = ((j["error"] as? [String: Any])?["message"] as? String) ?? "erreur \(status)"
                        done(.failure(GoogleError("Google Agenda : \(msg)")))
                        return
                    }
                    done(.success(j))
                }
            }.resume()
        }
    }

    /// Titre d'agenda → identifiant Google (« primary » pour l'agenda principal).
    private var calendars: [String: String] = [:]

    private func calendarID(for cal: EKCalendar?, _ done: @escaping (Result<String, Error>) -> Void) {
        guard let cal else { done(.failure(GoogleError("Agenda inconnu."))); return }
        let title = cal.title
        if let id = calendars[title] { done(.success(id)); return }
        api("GET", "/users/me/calendarList") { [weak self] r in
            switch r {
            case let .success(j):
                for it in j["items"] as? [[String: Any]] ?? [] {
                    if let s = it["summary"] as? String, let id = it["id"] as? String {
                        self?.calendars[s] = id
                        if it["primary"] as? Bool == true { self?.calendars[self?.email ?? ""] = id }
                    }
                }
                if let id = self?.calendars[title] { done(.success(id)) }
                else { done(.failure(GoogleError("L'agenda « \(title) » n'est pas un agenda de ce compte Google (\(self?.email ?? "")).") )) }
            case let .failure(e):
                done(.failure(e))
            }
        }
    }

    /// L'agenda appartient-il à un compte Google synchronisé par macOS ?
    static func isGoogle(_ cal: EKCalendar?) -> Bool {
        guard let s = cal?.source else { return false }
        return s.title.localizedCaseInsensitiveContains("google") || s.title.localizedCaseInsensitiveContains("gmail")
    }

    /// Ajoute des invités et/ou un lien Meet à un événement existant (Google envoie les invitations).
    func update(_ e: EKEvent, addGuests: [String], addMeet: Bool, _ done: @escaping (Result<URL?, Error>) -> Void) {
        guard let uid = e.calendarItemExternalIdentifier else { done(.failure(GoogleError("Événement pas encore synchronisé avec Google, réessaie dans un instant."))); return }
        calendarID(for: e.calendar) { [weak self] r in
            guard let self else { return }
            guard case let .success(cid) = r else { if case let .failure(err) = r { done(.failure(err)) }; return }
            let cpath = "/calendars/\(cid.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed.subtracting(CharacterSet(charactersIn: "@/"))) ?? cid)"
            self.api("GET", cpath + "/events", query: ["iCalUID": uid, "maxResults": "1"]) { r in
                guard case let .success(j) = r else { if case let .failure(err) = r { done(.failure(err)) }; return }
                guard let ev = (j["items"] as? [[String: Any]])?.first, let gid = ev["id"] as? String else {
                    done(.failure(GoogleError("Google ne trouve pas encore cet événement (synchronisation en cours). Réessaie dans quelques secondes.")))
                    return
                }
                var body: [String: Any] = [:]
                if !addGuests.isEmpty {
                    var att = ev["attendees"] as? [[String: Any]] ?? []
                    let have = Set(att.compactMap { ($0["email"] as? String)?.lowercased() })
                    for g in addGuests where !have.contains(g.lowercased()) { att.append(["email": g]) }
                    body["attendees"] = att
                }
                if addMeet { body["conferenceData"] = ["createRequest": ["requestId": UUID().uuidString, "conferenceSolutionKey": ["type": "hangoutsMeet"]]] }
                self.api("PATCH", cpath + "/events/\(gid)", query: ["conferenceDataVersion": "1", "sendUpdates": "all"], body: body) { r in
                    switch r {
                    case let .success(j):
                        Store.shared.refreshNow()
                        done(.success((j["hangoutLink"] as? String).flatMap(URL.init(string:))))
                    case let .failure(err):
                        done(.failure(err))
                    }
                }
            }
        }
    }

    /// Crée directement chez Google un nouvel événement avec invités et/ou lien Meet.
    func create(title: String, start: Date, end: Date, allDay: Bool, calendar: EKCalendar?, location: String, notes: String,
                guests: [String], meet: Bool, alarmMinutes: Int?, _ done: @escaping (Result<URL?, Error>) -> Void) {
        calendarID(for: calendar) { [weak self] r in
            guard let self else { return }
            guard case let .success(cid) = r else { if case let .failure(err) = r { done(.failure(err)) }; return }
            let cpath = "/calendars/\(cid.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed.subtracting(CharacterSet(charactersIn: "@/"))) ?? cid)"
            let tz = TimeZone.current.identifier
            func when(_ d: Date) -> [String: Any] {
                if allDay { return ["date": Fmt.f("yyyy-MM-dd").string(from: d)] }
                let f = ISO8601DateFormatter()
                f.timeZone = .current
                return ["dateTime": f.string(from: d), "timeZone": tz]
            }
            var body: [String: Any] = ["summary": title, "start": when(start), "end": when(end)]
            if !location.isEmpty { body["location"] = location }
            if !notes.isEmpty { body["description"] = notes }
            if !guests.isEmpty { body["attendees"] = guests.map { ["email": $0] } }
            if meet { body["conferenceData"] = ["createRequest": ["requestId": UUID().uuidString, "conferenceSolutionKey": ["type": "hangoutsMeet"]]] }
            if let m = alarmMinutes { body["reminders"] = ["useDefault": false, "overrides": [["method": "popup", "minutes": m]]] }
            self.api("POST", cpath + "/events", query: ["conferenceDataVersion": "1", "sendUpdates": "all"], body: body) { r in
                switch r {
                case let .success(j):
                    Store.shared.refreshNow()
                    done(.success((j["hangoutLink"] as? String).flatMap(URL.init(string:))))
                case let .failure(err):
                    done(.failure(err))
                }
            }
        }
    }

    // MARK: Outils

    private func alert(_ t: String, _ m: String) {
        let a = NSAlert()
        a.messageText = t
        a.informativeText = m
        a.runModal()
    }

    private static func randomString(_ n: Int) -> String {
        let chars = Array("abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-._~")
        return String((0..<n).map { _ in chars.randomElement()! })
    }

    private static func emailFromIDToken(_ t: String) -> String? {
        let parts = t.split(separator: ".")
        guard parts.count > 1 else { return nil }
        var s = String(parts[1]).replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        while s.count % 4 != 0 { s += "=" }
        guard let d = Data(base64Encoded: s), let j = try? JSONSerialization.jsonObject(with: d) as? [String: Any] else { return nil }
        return j["email"] as? String
    }
}

extension Data {
    var base64URL: String {
        base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
    }
}
