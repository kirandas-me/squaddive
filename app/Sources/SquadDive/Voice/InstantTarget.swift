import AppKit

/// What "open …" names, when that is certain without a model: an app by its exact name, a standard folder, or a web
/// address. Nil when nothing matches exactly, or when several things do.
@MainActor
enum InstantTarget {
    struct Target: Equatable {
        /// What `act`'s open step gets.
        let target: String
        let name: String
    }

    static func find(_ said: String, verb: String) -> Target? {
        // One full stop from speech; an address with a query keeps the rest.
        let raw = said.replacingOccurrences(of: #"(?<=[^.!?\s])[.!]$"#, with: "", options: .regularExpression)
        guard !raw.isEmpty, raw.count <= 2000 else { return nil }
        if verb != "visit", raw.split(separator: " ").count <= 6 {
            let folder = raw.wholeMatch(of: #/(?i)(?:(?:the|my) +)?(.+?) +folder/#).map { String($0.1) }
            if folder == nil, let a = app(raw) { return a }
            if verb == "open", let f = self.folder(folder ?? raw.replacingOccurrences(of: #"(?i)^(the|my) +"#, with: "", options: .regularExpression)) { return f }
            if folder != nil { return nil }
        }
        return verb == "switch to" ? nil : address(raw)
    }

    // MARK: Apps

    struct App: Equatable {
        let path: String
        let id: String?
        /// Its names, strongest first: the file's, the ones it declares, the translated one. A translated name never
        /// wins over another app's own.
        let names: [[String]]
    }

    private static func app(_ raw: String) -> Target? {
        let bare = raw.replacingOccurrences(of: #"(?i)^the +"#, with: "", options: .regularExpression)
        for said in [raw, bare, bare.replacingOccurrences(of: #"(?i) app$"#, with: "", options: .regularExpression)] {
            let said = said.replacingOccurrences(of: #"(?i)\.app$"#, with: "", options: .regularExpression)
            // Most names are the file's, and listing folders is much cheaper than reading every app's details.
            if let a = match(said, in: files()) ?? match(said, in: catalog()) {
                // By path, an app that is running without a window opens one. SquadDive's hidden browser shares its app
                // with the user's, which only the lookup by id tells apart.
                let id = a.id ?? Bundle(path: a.path)?.bundleIdentifier
                return Target(target: id.flatMap { AgentBrowser.bundleIDs.contains($0) ? $0 : nil } ?? a.path, name: a.names.last?.last ?? said)
            }
        }
        return nil
    }

    nonisolated static func match(_ said: String, in apps: [App]) -> App? {
        let want = plain(said)
        guard !want.isEmpty else { return nil }
        for level in 0..<(apps.map(\.names.count).max() ?? 0) {
            let hits = apps.filter { $0.names.indices.contains(level) && $0.names[level].contains { plain($0) == want } }
            if !hits.isEmpty { return hits.count == 1 ? hits[0] : nil }
        }
        return nil
    }

    nonisolated static func plain(_ s: String) -> String {
        s.lowercased().split(whereSeparator: { !$0.isLetter && !$0.isNumber }).joined(separator: " ")
    }

    private static let folders = ["/Applications", "/System/Applications", "/System/Applications/Utilities", "/Applications/Utilities", NSHomeDirectory() + "/Applications"]

    private static func paths() -> [String] {
        let installed = folders.flatMap { dir in
            ((try? FileManager.default.contentsOfDirectory(atPath: dir)) ?? []).filter { $0.hasSuffix(".app") }.map { "\(dir)/\($0)" }
        }
        // Running apps can live anywhere (Finder does).
        let running = UserApps.running.filter { $0.activationPolicy == .regular }.compactMap { $0.bundleURL?.path }.filter { $0.hasSuffix(".app") }
        return installed + running.filter { !installed.contains($0) }
    }

    private static func fileName(_ path: String) -> String { String((path as NSString).lastPathComponent.dropLast(4)) }

    private static func files() -> [App] { paths().map { App(path: $0, id: nil, names: [[fileName($0)]]) } }

    private static var known: [String: App] = [:]

    private static func catalog() -> [App] {
        var seen: Set<String> = []
        return paths().map { p in
            if let a = known[p] { return a }
            let b = Bundle(path: p), info = b?.infoDictionary
            let own = [info?["CFBundleDisplayName"], info?["CFBundleName"], b?.bundleIdentifier].compactMap { $0 as? String }
            let shown = FileManager.default.displayName(atPath: p)
            let a = App(path: p, id: b?.bundleIdentifier, names: [[fileName(p)], own, [shown.hasSuffix(".app") ? String(shown.dropLast(4)) : shown]])
            known[p] = a
            return a
        }.filter { $0.id.map { seen.insert($0).inserted } ?? true }   // two copies of an app are still that app
    }

    // MARK: Folders

    private static func folder(_ said: String) -> Target? {
        let home = NSHomeDirectory()
        let standard = ["Downloads": home + "/Downloads", "Documents": home + "/Documents", "Desktop": home + "/Desktop", "Pictures": home + "/Pictures",
                        "Movies": home + "/Movies", "Music": home + "/Music", "Home": home, "Applications": "/Applications",
                        "Utilities": "/System/Applications/Utilities", "iCloud Drive": home + "/Library/Mobile Documents/com~apple~CloudDocs"]
        let want = plain(said)
        guard let hit = standard.first(where: { plain($0.key) == want || plain(FileManager.default.displayName(atPath: $0.value)) == want }),
              FileManager.default.fileExists(atPath: hit.value) else { return nil }
        return Target(target: hit.value, name: hit.key)
    }

    // MARK: Addresses

    /// "example.com", "github.com/trending", "https://…", or a mail draft with nothing but a subject and text.
    nonisolated static func address(_ said: String) -> Target? {
        var s = said.trimmingCharacters(in: .whitespaces)
        if s.lowercased().hasPrefix("mailto:") {
            guard let c = URLComponents(string: s), c.path.wholeMatch(of: #/[^\s@,]+@[^\s@,]+\.[A-Za-z]{2,}/#) != nil,
                  (c.queryItems ?? []).allSatisfy({ ["subject", "body"].contains($0.name.lowercased()) }) else { return nil }
            return Target(target: s, name: "a draft to \(c.path)")
        }
        s = s.replacingOccurrences(of: #"(?i)(?<=[a-z0-9]) dot (?=[a-z])"#, with: ".", options: .regularExpression)
        guard let m = s.wholeMatch(of: #/(?i)(https?:\/\/)?((?:[a-z0-9](?:[a-z0-9\-]{0,61}[a-z0-9])?\.)+([a-z]{2,24}))(:\d{1,5})?([\/?#]\S*)?/#) else { return nil }
        let host = m.2.lowercased(), tld = m.3.lowercased()
        // "notes.md" and "run.sh" are more likely files than sites in Moldova and Saint Helena.
        let certain = m.1 != nil || m.5 != nil || host.hasPrefix("www.")
        guard domains.contains(tld), certain || !alsoFiles.contains(tld), let url = URL(string: (m.1 == nil ? "https://" : "") + s) else { return nil }
        return Target(target: url.absoluteString, name: host)
    }

    nonisolated private static let alsoFiles: Set<String> = ["md", "py", "sh", "rs", "pl", "ps", "cc", "mm", "so", "ml", "tf", "app"]

    nonisolated private static let domains: Set<String> = Set(Locale.Region.isoRegions.map { $0.identifier.lowercased() }.filter { $0.count == 2 && $0.allSatisfy(\.isLetter) && $0 != "gb" })
        .union(["uk", "eu"])
        .union("""
        com net org edu gov mil int info biz name pro aero coop jobs mobi museum travel app dev page new tech cloud online site website web store shop blog
        news live studio design art agency digital media world life today email link club space wiki games game fun run team work works tools software systems
        network computer codes bot chat social zone academy school university education courses events tickets guide health care clinic doctor bank finance
        money fund capital insurance law legal estate house homes hotel restaurant cafe pizza bar beer wine coffee food recipes fashion style beauty fitness
        yoga sport football golf bike cars auto taxi flights holiday vacations photos photography gallery video film movie music radio audio press review reviews
        company group global international solutions services support consulting marketing ventures partners careers xyz top vip one plus earth city town land
        london paris berlin nyc tokyo amsterdam google apple youtube
        """.split(whereSeparator: \.isWhitespace).map(String.init))
}
