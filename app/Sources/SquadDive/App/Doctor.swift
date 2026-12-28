import AppKit
import FluidAudio

/// `SquadDive --doctor` (add `--json` for other programs): what is ready on this Mac and what isn't, each with the next
/// step. The same report is behind "Copy diagnostics" in Settings › Mac permissions. It only looks: nothing is changed and macOS is
/// never made to ask anything. There is nothing personal in it: no names, paths, keys or chats.
@MainActor
enum Doctor {
    enum State: String { case ok, note, missing }

    struct Check: Equatable {
        let id: String, title: String
        /// `missing` is something SquadDive can't work without; `note` is optional or worth knowing.
        let state: State
        let detail: String
        var next: String? = nil
    }

    struct Report {
        let version: String, macOS: String, chip: String
        let checks: [Check]
        var ready: Bool { !checks.contains { $0.state == .missing } }

        var text: String {
            let width = checks.map(\.title.count).max() ?? 0
            var lines = ["\(Brand.appName) \(version) · macOS \(macOS) · \(chip)", ""]
            for c in checks {
                lines.append("\(c.state == .ok ? "✓" : c.state == .note ? "–" : "✗") \(c.title.padding(toLength: width, withPad: " ", startingAt: 0))  \(c.detail)")
                if let n = c.next { lines.append(String(repeating: " ", count: width + 4) + "→ \(n)") }
            }
            let missing = checks.filter { $0.state == .missing }.map(\.title)
            return (lines + ["", ready ? "Ready to work." : "Not ready yet: \(missing.joined(separator: ", "))."]).joined(separator: "\n")
        }

        var json: [String: Any] {
            ["ready": ready, "version": version, "macos": macOS, "chip": chip, "checks": checks.map { c in
                var o: [String: Any] = ["id": c.id, "title": c.title, "state": c.state.rawValue, "detail": c.detail]
                if let n = c.next { o["next"] = n }
                return o
            }]
        }
    }

    // MARK: Command line

    /// Prints the report. The exit code is 0 when SquadDive can work and 1 when something it needs is missing.
    static func main(json: Bool) async -> Never {
        let r = await report()
        if json, let d = try? JSONSerialization.data(withJSONObject: r.json, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]) {
            print(String(decoding: d, as: UTF8.self))
        } else { print(r.text) }
        fflush(stdout)
        exit(r.ready ? 0 : 1)
    }

    private nonisolated static let asItself = "SQUADDIVE_DOCTOR_CHILD"

    /// macOS counts a program started in a terminal as part of the terminal and would answer with the terminal's permissions.
    /// So the check runs in a copy of this process that answers for itself. Returns only if that copy couldn't be started.
    nonisolated static func answerForItself() {
        guard getenv(asItself) == nil, let path = Bundle.main.executablePath,
              let f = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "responsibility_spawnattrs_setdisclaim") else { return }
        typealias Disclaim = @convention(c) (UnsafeMutablePointer<posix_spawnattr_t?>, Int32) -> Int32
        var attr: posix_spawnattr_t?
        posix_spawnattr_init(&attr)
        defer { posix_spawnattr_destroy(&attr) }
        guard unsafeBitCast(f, to: Disclaim.self)(&attr, 1) == 0 else { return }
        setenv(asItself, "1", 1)
        var argv = ([path] + CommandLine.arguments.dropFirst()).map { strdup($0) } + [nil]
        defer { argv.forEach { free($0) } }
        var pid: pid_t = 0, status: Int32 = 0
        guard posix_spawn(&pid, path, nil, &attr, &argv, environ) == 0 else { return }
        while waitpid(pid, &status, 0) < 0, errno == EINTR {}
        exit(status & 0x7F == 0 ? (status >> 8) & 0xFF : 1)
    }

    // MARK: The checks

    static func report() async -> Report {
        let app = Bundle.main.bundleURL
        async let signature = Task.detached { Signature.of(app) }.value
        async let api = localAPI()
        let v = ProcessInfo.processInfo.operatingSystemVersion
        let access = AccessModel.shared
        access.refreshPermissions()
        let place = place(of: app)
        let checks = [locationCheck(place), signatureCheck(await signature.kind)]
            + access.permissions.map { permissionCheck($0, unusualPlace: place != .applications) }
            + [keyCheck(anthropic: Settings.shared.hasAPIKey, openAI: Settings.shared.hasOpenAIKey, gemini: Settings.shared.hasKey(for: .gemini),
                        others: Settings.Provider.others.filter { $0 != .gemini && Settings.shared.hasKey(for: $0) }.map(\.label), onDevice: LocalModel.available),
               microphone(), speechModel(), speechEngines(await AppleHearing.status(SpeechLanguage.picked)?.installed ?? false), dataFolder(), await api]
        return Report(version: Brand.version, macOS: "\(v.majorVersion).\(v.minorVersion)" + (v.patchVersion > 0 ? ".\(v.patchVersion)" : ""), chip: chip, checks: checks)
    }

    private static var chip: String {
        var size = 0
        sysctlbyname("machdep.cpu.brand_string", nil, &size, nil, 0)
        var name = [UInt8](repeating: 0, count: max(size, 1))
        sysctlbyname("machdep.cpu.brand_string", &name, &size, nil, 0)
        return String(decoding: name.prefix { $0 != 0 }, as: UTF8.self)
    }

    enum Place { case applications, diskImage, elsewhere }

    nonisolated static func place(of app: URL, home: String = NSHomeDirectory()) -> Place {
        let p = app.standardizedFileURL.path
        if p.hasPrefix("/Applications/") || p.hasPrefix(home + "/Applications/") { return .applications }
        return p.hasPrefix("/Volumes/") || p.contains("/AppTranslocation/") ? .diskImage : .elsewhere
    }

    static func locationCheck(_ p: Place) -> Check {
        switch p {
        case .applications: Check(id: "location", title: "App", state: .ok, detail: "In the Applications folder")
        case .diskImage: Check(id: "location", title: "App", state: .note, detail: "Running from a disk image or a download",
                               next: "Drag \(Brand.appName) into Applications and open it from there.")
        case .elsewhere: Check(id: "location", title: "App", state: .note, detail: "Outside the Applications folder",
                               next: "The permissions below are for this copy. Another copy of \(Brand.appName) can have different ones.")
        }
    }

    static func signatureCheck(_ k: Signature.Kind) -> Check {
        switch k {
        case .developerID: Check(id: "signature", title: "Signature", state: .ok, detail: "Developer ID")
        case .ownCertificate: Check(id: "signature", title: "Signature", state: .ok, detail: "Own certificate, permissions stay after an update")
        case .adHoc: Check(id: "signature", title: "Signature", state: .note, detail: "Ad hoc, so macOS asks for permissions again after each update")
        case .unsigned: Check(id: "signature", title: "Signature", state: .note, detail: "Not signed, or changed since it was signed",
                              next: "Install \(Brand.appName) again, or macOS may not keep its permissions.")
        }
    }

    static func permissionCheck(_ p: AccessModel.Permission, unusualPlace: Bool) -> Check {
        let page = "System Settings › Privacy & Security › \(p.name)"
        let needed = p.id == "ax" || p.id == "screen"
        switch p.state {
        case .granted: return Check(id: p.id, title: p.name, state: .ok, detail: "Allowed")
        case .limited: return Check(id: p.id, title: p.name, state: .note, detail: "Allowed for some apps only", next: p.why)
        default:
            let how = p.id == "ax" ? ControlPermission.steps() : nil
            return Check(id: p.id, title: p.name, state: needed ? .missing : .note, detail: p.state == .notAsked ? "Not asked yet" : "Not allowed",
                         next: (how ?? (p.state == .notAsked ? "macOS asks when you first use it." : "Turn on \(Brand.appName) in \(page).")) + (unusualPlace ? " This is for the copy you just ran." : ""))
        }
    }

    static func keyCheck(anthropic: Bool, openAI: Bool, gemini: Bool = false, others: [String] = [], onDevice: Bool) -> Check {
        let have = [anthropic ? "Anthropic" : nil, openAI ? "OpenAI" : nil, gemini ? "Gemini" : nil].compactMap { $0 }
        guard have.isEmpty else { return Check(id: "key", title: "Model", state: .ok, detail: "\(have.formatted(.list(type: .and).locale(Locale(identifier: "en_GB")))) key saved") }
        guard others.isEmpty else { return Check(id: "key", title: "Model", state: .ok, detail: "\(others.joined(separator: ", ")) set up") }
        return Check(id: "key", title: "Model", state: .missing, detail: onDevice ? "No API key, only simple questions work" : "No API key",
                     next: "Add an Anthropic, OpenAI or Gemini key in \(Brand.appName) › Settings › AI model.")
    }

    private static func microphone() -> Check {
        VoiceEngine.defaultInputName() != nil
            ? Check(id: "microphone", title: "Microphone device", state: .ok, detail: "Connected")
            : Check(id: "microphone", title: "Microphone device", state: .note, detail: "None found", next: "Connect one to use your voice, or choose it in System Settings › Sound › Input.")
    }

    private static func speechModel() -> Check {
        AsrModels.modelsExist(at: AsrModels.defaultCacheDirectory(for: .v3), version: .v3)
            ? Check(id: "speech", title: "Speech model", state: .ok, detail: "Downloaded")
            : Check(id: "speech", title: "Speech model", state: .note, detail: "Not downloaded yet", next: "Open \(Brand.appName) and stay online for a few minutes. It is about 0.5 GB, once.")
    }

    /// What listens and speaks, by the choice in Settings, and whether each is here.
    private static func speechEngines(_ appleReady: Bool) -> Check {
        let hear = Settings.shared.hearingEngine, voice = Voice(Settings.shared.ttsVoice), google = Settings.shared.hasKey(for: .gemini)
        let hearReady = switch hear { case .parakeet: true; case .apple: appleReady; case .qwen: QwenHearing.supported && QwenHearing.installed() && QwenHearing.helper != nil; case .gemini: google }
        let sayReady = switch voice.engine { case .phonon, .system: true; case .kokoro: Speaker.shared.state(of: .kokoro) == .ready; case .gemini: google }
        let missing = [hearReady ? nil : hear.name, sayReady ? nil : voice.engine.name].compactMap { $0 }
        return Check(id: "speech-engines", title: "Listening, speaking", state: missing.isEmpty ? .ok : .note, detail: "\(hear.name), \(voice.label)",
                     next: missing.isEmpty ? nil : "\(missing.joined(separator: " and ")) can't be used yet, so another one steps in. Look under \(Brand.appName) › Settings › Advanced › Speech engines.")
    }

    /// Looks at the folder, or at the closest one above it that exists, since the app makes it when it first runs.
    static func dataFolder(_ dir: URL = Brand.dataDir) -> Check {
        var d = dir
        let exists = FileManager.default.fileExists(atPath: d.path)
        while !FileManager.default.fileExists(atPath: d.path), d.path != "/" { d.deleteLastPathComponent() }
        guard access(d.path, W_OK) == 0 else {
            return Check(id: "data", title: "Data folder", state: .missing, detail: "Can't be written to", next: "Check the permissions and free space of the .squaddive folder in your home folder.")
        }
        if UpdateInstaller.freeSpace(at: d) < 1_000_000_000 { return Check(id: "data", title: "Data folder", state: .note, detail: "Less than 1 GB free on this Mac", next: "Free up some space.") }
        return Check(id: "data", title: "Data folder", state: .ok, detail: exists ? "Writable" : "Made when \(Brand.appName) first opens")
    }

    private static func localAPI() async -> Check {
        let port = ((try? JSONSerialization.jsonObject(with: Data(contentsOf: Brand.dataDir.appendingPathComponent("gateway.json")))) as? [String: Any])?["port"] as? Int ?? 8765
        let c = URLSessionConfiguration.ephemeral
        c.timeoutIntervalForRequest = 2
        let url = URL(string: "http://127.0.0.1:\(port)/health")!
        do {
            let (d, _) = try await URLSession(configuration: c).data(from: url)
            let app = ((try? JSONSerialization.jsonObject(with: d)) as? [String: Any])?["app"] as? String
            if app == Brand.appName { return Check(id: "api", title: "Local API", state: .ok, detail: "Answering on port \(port)") }
            return Check(id: "api", title: "Local API", state: .note, detail: "Another program uses port \(port)", next: "Quit that program, then open \(Brand.appName) again.")
        } catch {
            return Check(id: "api", title: "Local API", state: .note, detail: "Not answering on port \(port)", next: "Open \(Brand.appName). Other agents reach it only while it is open.")
        }
    }
}
