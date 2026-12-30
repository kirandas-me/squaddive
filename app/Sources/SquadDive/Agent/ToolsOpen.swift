import AppKit

extension Tools {
    @MainActor static var launchedAppURL: URL?

    @MainActor
    static func openTarget(_ target: String, withApp: String?, behind: Bool = false, level: Sandbox.Level) -> Outcome {
        let ws = NSWorkspace.shared
        let expanded = (target as NSString).expandingTildeInPath
        let appURL = withApp.flatMap(Self.appURL)
        if let why = PrivateApps.refusal(app: appURL) { return Outcome(content: "Error: \(why).", isError: true, summary: "Left a private app alone") }
        func refused(_ why: String) -> Outcome { Outcome(content: "Error: \(why).", isError: true, summary: "Not opened") }
        if Sandbox.holdsKeys(target) { return refused(Sandbox.keysError) }
        if let why = Launch.refusal(target, with: appURL, level: level) { return refused(why) }
        let cfg = NSWorkspace.OpenConfiguration(); cfg.activates = !behind

        if let url = URL(string: target), let scheme = url.scheme, scheme.count > 1, !target.hasPrefix("/") {
            if let appURL { ws.open([url], withApplicationAt: appURL, configuration: cfg) } else { ws.open(url, configuration: cfg) }
            return Outcome(content: "Opened \(target)", summary: "Open \(target.prefix(60))")
        }
        if FileManager.default.fileExists(atPath: expanded) {
            let f = URL(fileURLWithPath: expanded)
            if let appURL { ws.open([f], withApplicationAt: appURL, configuration: cfg) } else { ws.open(f, configuration: cfg) }
            return Outcome(content: "Opened \(expanded)", summary: "Open \((expanded as NSString).lastPathComponent)")
        }
        if let running = AX.app(named: target), running.bundleURL?.lastPathComponent.lowercased().contains(target.lowercased().replacingOccurrences(of: ".app", with: "")) ?? false || running.localizedName?.lowercased() == target.lowercased() {
            if !behind { running.activate() }
            return Outcome(content: "\(behind ? "Already running:" : "Activated") \(running.localizedName ?? target)", summary: "Switch to \(running.localizedName ?? target)")
        }
        if let url = ws.urlForApplication(withBundleIdentifier: target) ?? findApp(named: target) {
            if let why = PrivateApps.refusal(app: url) { return Outcome(content: "Error: \(why).", isError: true, summary: "Left a private app alone") }
            if let why = Launch.refusal(app: url, level: level) { return refused(why) }
            ws.openApplication(at: url, configuration: UserApps.opening(url, activates: !behind))
            launchedAppURL = url
            return Outcome(content: "Launched \(url.deletingPathExtension().lastPathComponent)", summary: "Launch \(url.deletingPathExtension().lastPathComponent)")
        }
        return Outcome(content: "Error: couldn't find an app, file or URL named '\(target)'.", isError: true, summary: "Open \(target) failed")
    }

    static func appURL(_ name: String) -> URL? { NSWorkspace.shared.urlForApplication(withBundleIdentifier: name) ?? findApp(named: name) }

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
        return task.output(limit: 3)?.split(separator: "\n").first.map { URL(fileURLWithPath: String($0)) }
    }

}
