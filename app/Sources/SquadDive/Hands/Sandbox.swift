import Foundation

/// macOS Seatbelt profiles for agent shell commands (`sandbox-exec`). The kernel enforces them on the command and
/// everything it spawns, so a prompt-injected or careless command can't get around them the way it could a regex.
enum Sandbox {
    enum Level: String, CaseIterable, Identifiable {
        /// No sandbox.
        case off
        /// Full autonomy with guard rails: everything allowed except reading credential stores and installing
        /// things that persist (login items, SSH keys, SquadDive's own rules and vault).
        case guarded
        /// Guarded, plus writes only inside the working folder, temp and ~/.squaddive, and no internet.
        case strict

        var id: String { rawValue }
        var label: String {
            switch self {
            case .off: return "Off"
            case .guarded: return "Guarded — protect credentials and login items"
            case .strict: return "Strict — working folder only, no internet"
            }
        }
    }

    static let available = FileManager.default.isExecutableFile(atPath: "/usr/bin/sandbox-exec")

    private static func q(_ s: String) -> String {
        "\"" + s.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\""
    }

    static func profile(_ level: Level, cwd: String) -> String? {
        guard level != .off else { return nil }
        let home = NSHomeDirectory()
        let data = Brand.dataDir.path
        var p = """
        (version 1)
        (allow default)
        ; credential stores agents never need to read directly (use the Vault instead)
        (deny file-read* file-write*
          (subpath \(q(home + "/Library/Keychains")))
          (subpath \(q(home + "/Library/Cookies")))
          (subpath \(q(home + "/Library/Messages")))
          (subpath \(q(home + "/Library/Application Support/Google/Chrome/Default/Login Data")))
          (regex #"^\(home)/Library/Application Support/[^/]+/[^/]+/(Login Data|Cookies)(-journal)?$")
          (regex #"^\(home)/Library/Application Support/Firefox/Profiles/[^/]+/(logins\\.json|key4\\.db|cookies\\.sqlite)$")
          (literal \(q(data + "/vault.json")))
          (literal \(q(data + "/dashboard.json"))))
        ; persistence and tampering
        (deny file-write*
          (subpath \(q(home + "/Library/LaunchAgents")))
          (subpath "/Library/LaunchAgents")
          (subpath "/Library/LaunchDaemons")
          (subpath \(q(home + "/.ssh")))
          (literal \(q(PrivateApps.file.path)))
          (regex #"^\(data)/agents/[^/]+/SOUL\\.md$"))
        ; apps the user keeps private: no pictures around `Sight`, no scripting them, no starting their programs
        (deny process-exec (literal "/usr/sbin/screencapture"))
        \(PrivateApps.all.map { "(deny process-exec (subpath \(q($0.path))))\n(deny appleevent-send (appleevent-destination \(q($0.id))))" }.joined(separator: "\n"))
        """
        if level == .strict {
            p += """

            (deny file-write*)
            (allow file-write*
              (subpath \(q(cwd)))
              (subpath "/private/tmp")
              (subpath "/private/var/folders")
              (subpath \(q(data)))
              (regex #"^/dev/"))
            (deny file-write* (literal \(q(data + "/vault.json"))) (literal \(q(PrivateApps.file.path))) (regex #"^\(data)/agents/[^/]+/SOUL\\.md$"))
            (deny network-outbound)
            (allow network-outbound (remote unix-socket) (remote ip "localhost:*"))
            """
        }
        return p
    }

    /// Executable and arguments that run `zsh -lc command` under the given level.
    static func command(_ command: String, level: Level, cwd: String) -> (URL, [String]) {
        guard available, let prof = profile(level, cwd: cwd) else {
            return (URL(fileURLWithPath: "/bin/zsh"), ["-lc", command])
        }
        return (URL(fileURLWithPath: "/usr/bin/sandbox-exec"), ["-p", prof, "/bin/zsh", "-lc", command])
    }

    @MainActor
    static func level(for agent: AgentProfile) -> Level {
        agent.sandbox.flatMap(Level.init(rawValue:)) ?? Settings.shared.sandbox
    }
}
