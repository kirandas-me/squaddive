import AppKit

extension Tools {
    @MainActor static var launchedAppURL: URL?

    @MainActor
    static func openTarget(_ target: String, withApp: String?) -> Outcome {
        let ws = NSWorkspace.shared
        let expanded = (target as NSString).expandingTildeInPath
        let appURL: URL? = withApp.flatMap { name in
            ws.urlForApplication(withBundleIdentifier: name) ?? findApp(named: name)
        }
        if let why = PrivateApps.refusal(app: appURL) { return Outcome(content: "Error: \(why).", isError: true, summary: "Left a private app alone") }
        let cfg = NSWorkspace.OpenConfiguration(); cfg.activates = true

        if let url = URL(string: target), let scheme = url.scheme, scheme.count > 1, !target.hasPrefix("/") {
            if let appURL { ws.open([url], withApplicationAt: appURL, configuration: cfg) } else { ws.open(url) }
            return Outcome(content: "Opened \(target)", summary: "Open \(target.prefix(60))")
        }
        if FileManager.default.fileExists(atPath: expanded) {
            let f = URL(fileURLWithPath: expanded)
            if let appURL { ws.open([f], withApplicationAt: appURL, configuration: cfg) } else { ws.open(f) }
            return Outcome(content: "Opened \(expanded)", summary: "Open \((expanded as NSString).lastPathComponent)")
        }
        if let running = AX.app(named: target), running.bundleURL?.lastPathComponent.lowercased().contains(target.lowercased().replacingOccurrences(of: ".app", with: "")) ?? false || running.localizedName?.lowercased() == target.lowercased() {
            running.activate()
            return Outcome(content: "Activated \(running.localizedName ?? target)", summary: "Switch to \(running.localizedName ?? target)")
        }
        if let url = ws.urlForApplication(withBundleIdentifier: target) ?? findApp(named: target) {
            if let why = PrivateApps.refusal(app: url) { return Outcome(content: "Error: \(why).", isError: true, summary: "Left a private app alone") }
            ws.openApplication(at: url, configuration: UserApps.opening(url, activates: true))
            launchedAppURL = url
            return Outcome(content: "Launched \(url.deletingPathExtension().lastPathComponent)", summary: "Launch \(url.deletingPathExtension().lastPathComponent)")
        }
        return Outcome(content: "Error: couldn't find an app, file or URL named '\(target)'.", isError: true, summary: "Open \(target) failed")
    }

    static func findApp(named name: String) -> URL? {
        let n = name.hasSuffix(".app") ? name : name + ".app"
        for dir in ["/Applications", "/System/Applications", "/System/Applications/Utilities", "/Applications/Utilities",
                    NSHomeDirectory() + "/Applications"] {
            let u = URL(fileURLWithPath: dir).appendingPathComponent(n)
            if FileManager.default.fileExists(atPath: u.path) { return u }
        }
        // Fall back to Spotlight for apps elsewhere or with differing display names.
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/usr/bin/mdfind")
        task.arguments = ["kMDItemContentType == 'com.apple.application-bundle' && kMDItemDisplayName == '\(name.replacingOccurrences(of: "'", with: ""))*'cd"]
        let pipe = Pipe(); task.standardOutput = pipe
        guard task.runToEnd() else { return nil }
        let first = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self).split(separator: "\n").first
        return first.map { URL(fileURLWithPath: String($0)) }
    }

}
