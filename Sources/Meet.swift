// Création automatique d'un lien Google Meet, sans API Google : on ouvre meet.google.com/new dans le navigateur par
// défaut (où le compte Google est déjà connecté), on lit l'adresse de la réunion créée par AppleScript, puis on ferme
// l'onglet. Marche avec Dia, Chrome, Arc, Brave, Edge et Safari. Une autorisation macOS « contrôler <navigateur> »
// est demandée la première fois.
import AppKit

enum Meet {
    static let codeRegex = try! NSRegularExpression(pattern: #"https://meet\.google\.com/[a-z]{3,4}-[a-z]{3,4}-[a-z]{3,4}"#)

    /// Navigateur par défaut (identifiant et nom AppleScript).
    static var browser: (id: String, url: URL)? {
        guard let u = NSWorkspace.shared.urlForApplication(toOpen: URL(string: "https://meet.google.com")!),
              let b = Bundle(url: u), let id = b.bundleIdentifier else { return nil }
        return (id, u)
    }

    private static func run(_ source: String) -> (String?, String?) {
        var err: NSDictionary?
        let r = NSAppleScript(source: source)?.executeAndReturnError(&err)
        if let err { return (nil, (err[NSAppleScript.errorMessage] as? String) ?? "\(err)") }
        return (r?.stringValue, nil)
    }

    /// Adresses Meet ouvertes dans les onglets du navigateur (séparées par des retours à la ligne).
    private static func meetTabs(_ id: String) -> ([String], String?) {
        let safari = id == "com.apple.Safari"
        let src = """
        set out to ""
        tell application id "\(id)"
            repeat with w in windows
                repeat with t in tabs of w
                    set u to URL of t
                    if u contains "meet.google.com/" then set out to out & u & linefeed
                end repeat
            end repeat
        end tell
        return out
        """
        _ = safari
        let (s, e) = run(src)
        return ((s ?? "").split(separator: "\n").map(String.init), e)
    }

    private static func closeTab(_ id: String, _ url: String) {
        let src = """
        tell application id "\(id)"
            repeat with w in windows
                repeat with t in tabs of w
                    if URL of t contains "\(code(url) ?? url)" then
                        close t
                        return
                    end if
                end repeat
            end repeat
        end tell
        """
        _ = run(src)
    }

    /// Crée une réunion et rend son lien (ou une erreur lisible). Appelé sur le fil principal, ne bloque pas l'interface.
    static func create(_ done: @escaping (Result<URL, Error>) -> Void) {
        struct Fail: LocalizedError { let errorDescription: String? }
        guard let b = browser else { done(.failure(Fail(errorDescription: "Aucun navigateur par défaut trouvé."))); return }
        let (before, err) = meetTabs(b.id)
        if let err {
            done(.failure(Fail(errorDescription: "Impossible de lire les onglets du navigateur (\(err)). Autorise Encore Calendar dans Réglages Système › Confidentialité › Automatisation.")))
            return
        }
        let known = Set(before.compactMap(code))
        let cfg = NSWorkspace.OpenConfiguration()
        cfg.activates = false
        NSWorkspace.shared.open([URL(string: "https://meet.google.com/new")!], withApplicationAt: b.url, configuration: cfg) { _, _ in }
        var tries = 0
        func poll() {
            tries += 1
            let (tabs, _) = meetTabs(b.id)
            for t in tabs {
                if let c = code(t), !known.contains(c), let u = URL(string: c) {
                    closeTab(b.id, t)
                    done(.success(u))
                    return
                }
            }
            if tries > 40 {
                done(.failure(Fail(errorDescription: "Google Meet n'a pas créé de réunion à temps. Es-tu connecté à Google dans ton navigateur ?")))
                return
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5, execute: poll)
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1, execute: poll)
    }

    /// « https://meet.google.com/abc-defg-hij » extrait d'une adresse (sans paramètres).
    static func code(_ s: String) -> String? {
        let ns = s as NSString
        guard let m = codeRegex.firstMatch(in: s, range: NSRange(location: 0, length: ns.length)) else { return nil }
        return ns.substring(with: m.range)
    }
}
