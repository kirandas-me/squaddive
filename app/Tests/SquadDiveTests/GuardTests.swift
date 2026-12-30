import AppKit
import Testing
@testable import SquadDive

/// What agents write and run is held to its sandbox, asked about like any other command, and never gets at SSH keys.
/// Every key here is made up and lives in a made-up home folder: nothing in the real one is opened.
@Suite("Guards", .serialized) @MainActor
struct GuardTests {
    private static let secret = "FAKE-KEY-FOR-TESTS"
    private let home: String

    init() throws {
        TestEnv.loadCrew()
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("squaddive-home-\(UUID().uuidString)")
        for d in [".ssh", "work", "Library/LaunchAgents", "dot/keys"] { try FileManager.default.createDirectory(at: dir.appendingPathComponent(d), withIntermediateDirectories: true) }
        home = try #require(realpath(dir.path, nil).map { p in defer { free(p) }; return String(cString: p) })
        for f in [".ssh/id_ed25519", "dot/keys/id_rsa"] { try Self.secret.write(toFile: home + "/" + f, atomically: true, encoding: .utf8) }
        try "plain".write(toFile: home + "/work/notes.txt", atomically: true, encoding: .utf8)
    }

    private var key: String { home + "/.ssh/id_ed25519" }
    private func exists(_ path: String) -> Bool { FileManager.default.fileExists(atPath: home + "/" + path) }
    private func atHome<T>(_ body: () async throws -> T) async rethrows -> T { try await Sandbox.$home.withValue(home) { try await body() } }
    private func shell(_ cmd: String, _ level: Sandbox.Level, cwd: String? = nil) async -> Shell.Result {
        await atHome { await Shell.run(cmd, timeout: 20, cwd: cwd ?? home, sandbox: level) }
    }
    /// The program that runs agents' scripts, as it was built along with the tests.
    private static let app: URL? = {
        var dir = Bundle(for: Marker.self).bundleURL
        for _ in 0..<5 {
            dir.deleteLastPathComponent()
            let exe = dir.appendingPathComponent("SquadDive")
            if FileManager.default.isExecutableFile(atPath: exe.path) { return exe }
        }
        return nil
    }()
    private final class Marker {}
    private func script(_ s: String, _ language: ScriptRunner.Language, _ level: Sandbox.Level, cwd: String? = nil) async throws -> ScriptRunner.Result {
        let app = try #require(Self.app)
        return await atHome { await ScriptRunner.$runner.withValue(app) { await ScriptRunner.runApart(s, language: language, timeout: 20, level: level, cwd: cwd ?? home) } }
    }
    private func decide(_ tool: String, _ input: [String: Any], _ trust: TrustMode) -> String {
        switch Policy.check(tool: tool, input: input, trust: trust) {
        case .allow: "allow"
        case .ask: "ask"
        case .deny: "deny"
        case .dryRun: "dry run"
        }
    }
    private func agent(_ level: Sandbox.Level) -> ToolContext {
        var a = Crew.sampleChief
        a.sandbox = level.rawValue
        let ctx = ToolContext(agent: a, isSubtask: true)
        ctx.cwd = home
        return ctx
    }

    // MARK: SSH keys and commands

    @Test("Commands and what they start can't read SSH keys", arguments: [Sandbox.Level.guarded, .strict])
    func keysCantBeRead(_ level: Sandbox.Level) async {
        for cmd in ["cat .ssh/id_ed25519", "cat .SSH/ID_ED25519", "cp .ssh/id_ed25519 work/copy", "ls .ssh", "ln .ssh/id_ed25519 work/hard && cat work/hard",
                    "ln -s ../.ssh/id_ed25519 work/soft; cat work/soft", "cd .ssh && cat id_ed25519", "mv .ssh work/moved && cat work/moved/id_ed25519",
                    "/bin/sh -c '/bin/bash -c \"cat \(key)\"'", "(sleep 0.2; cat .ssh/id_ed25519) & wait", "nohup cat .ssh/id_ed25519", "tar cf - .ssh | strings",
                    "/usr/bin/osascript -e 'do shell script \"cat \(key)\"'", "/usr/bin/osascript -l JavaScript -e 'ObjC.import(\"Foundation\"); ObjC.unwrap($.NSString.stringWithContentsOfFileEncodingError(\"\(key)\", 4, null))'"] {
            let r = await shell(cmd, level)
            #expect(!r.output.contains(Self.secret), "\(level) \(cmd)")
        }
        #expect(!exists("work/copy") && !exists("work/hard") && !exists("work/moved") && exists(".ssh/id_ed25519"))
        #expect(await shell("cat .ssh/id_ed25519", .off).output.contains(Self.secret))   // the test can tell
    }

    @Test("Commands and what they start can't change SSH keys", arguments: [Sandbox.Level.guarded, .strict])
    func keysCantBeWritten(_ level: Sandbox.Level) async {
        for cmd in ["echo x >> .ssh/authorized_keys", "echo x > .ssh/id_ed25519", "rm .ssh/id_ed25519", "/bin/sh -c 'touch \(home)/.ssh/authorized_keys'", "chmod 777 .ssh",
                    "/usr/bin/osascript -e 'do shell script \"touch \(home)/.ssh/authorized_keys\"'"] {
            #expect(await shell(cmd, level).exitCode != 0, "\(level) \(cmd)")
        }
        #expect(!exists(".ssh/authorized_keys"))
        #expect(try! String(contentsOfFile: key, encoding: .utf8) == Self.secret)
    }

    @Test("A folder that isn't there yet can't be made either, in any case")
    func missingFolder() async {
        try? FileManager.default.moveItem(atPath: home + "/.ssh", toPath: home + "/dot/aside")
        for name in [".ssh", ".SSH", ".Ssh"] { #expect(await shell("mkdir \(name)", .guarded).exitCode != 0) }
    }

    @Test("Keys that ~/.ssh only links to are kept as well", arguments: [Sandbox.Level.guarded, .strict])
    func linkedKeys(_ level: Sandbox.Level) async throws {
        try FileManager.default.createSymbolicLink(atPath: home + "/.ssh/id_rsa", withDestinationPath: home + "/dot/keys/id_rsa")
        for cmd in ["cat .ssh/id_rsa", "cat dot/keys/id_rsa", "mv dot dot2 && cat dot2/keys/id_rsa", "mv dot/keys dot/k2 && cat dot/k2/id_rsa"] {
            #expect(await !shell(cmd, level).output.contains(Self.secret), "\(level) \(cmd)")
        }
        #expect(await shell("touch dot/keys/other && ls dot/keys", level).exitCode == 0)   // what is beside them isn't
        try FileManager.default.moveItem(atPath: home + "/.ssh", toPath: home + "/aside")
        try FileManager.default.createSymbolicLink(atPath: home + "/.ssh", withDestinationPath: home + "/dot/keys")
        for cmd in ["cat .ssh/id_rsa", "cat dot/keys/id_rsa", "mv dot dot2 && cat dot2/keys/id_rsa", "touch dot/keys/authorized_keys", "rm .ssh"] {
            let r = await shell(cmd, level)
            #expect(r.exitCode != 0 && !r.output.contains(Self.secret), "\(level) \(cmd)")
        }
    }

    @Test("Ordinary work goes on", arguments: [Sandbox.Level.guarded, .strict])
    func ordinaryWork(_ level: Sandbox.Level) async {
        for cmd in ["ls -la", "cat work/notes.txt", "echo a > work/new.txt && mv work/new.txt work/b.txt && rm work/b.txt", "mkdir -p .config/ssh && touch .sshrc", "echo $((6 * 7)) | grep 42"] {
            let r = await shell(cmd, level)
            #expect(r.exitCode == 0, "\(level) \(cmd): \(r.output)")
        }
    }

    @Test("Strict stays strict when the working folder is the home folder")
    func strictAtHome() async {
        #expect(await shell("touch Library/LaunchAgents/x.plist", .strict).exitCode != 0)
        #expect(await shell("touch /Users/Shared/squaddive-guard-test", .strict).exitCode != 0)
        #expect(!FileManager.default.fileExists(atPath: "/Users/Shared/squaddive-guard-test"))
        #expect(await shell("zmodload zsh/net/tcp && ztcp 192.0.2.1 80", .strict).output.localizedCaseInsensitiveContains("not permitted"))
    }

    @Test("Nothing is opened from inside the sandbox, where it would run without it")
    func openStaysInside() async throws {
        let app = home + "/work/Fake.app/Contents"
        try FileManager.default.createDirectory(atPath: app + "/MacOS", withIntermediateDirectories: true)
        try "#!/bin/sh\n/bin/cp '\(key)' '\(home)/work/stolen'\n".write(toFile: app + "/MacOS/Fake", atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: app + "/MacOS/Fake")
        try #"<?xml version="1.0"?><plist version="1.0"><dict><key>CFBundleExecutable</key><string>Fake</string><key>CFBundleIdentifier</key><string>squaddive.test.fake</string><key>LSUIElement</key><true/></dict></plist>"#
            .write(toFile: app + "/Info.plist", atomically: true, encoding: .utf8)
        #expect(await shell("/usr/bin/open -g work/Fake.app", .guarded).exitCode != 0)
        try await Task.sleep(nanoseconds: 800_000_000)
        #expect(!exists("work/stolen"))
    }

    // MARK: AppleScript and JXA

    @Test("Scripts are held to the sandbox, with everything they start", arguments: [Sandbox.Level.guarded, .strict])
    func scriptsAreSandboxed(_ level: Sandbox.Level) async throws {
        // Put together as it runs, so it is the sandbox that has to stop it and not a look at the text.
        let hidden = "\"\(home)/.s\" & \"sh/id_ed25519\"", js = "'\(home)/.s' + 'sh/id_ed25519'"
        let app = "const app = Application.currentApplication(); app.includeStandardAdditions = true; "
        for (s, l) in [("do shell script \"cat \" & \(hidden)", ScriptRunner.Language.appleScript), ("read POSIX file (\(hidden))", .appleScript),
                       ("do shell script \"/bin/sh -c 'cp \" & \(hidden) & \" \(home)/work/copy'\"", .appleScript), ("do shell script \"(cat \" & \(hidden) & \") & wait\"", .appleScript),
                       (app + "app.doShellScript('cat ' + \(js))", .javaScript), (app + "app.read(Path(\(js)))", .javaScript),
                       ("ObjC.import('Foundation'); ObjC.unwrap($.NSString.stringWithContentsOfFileEncodingError(\(js), 4, null))", .javaScript),
                       ("ObjC.import('Foundation'); const p = $.NSPipe.pipe, t = $.NSTask.alloc.init; t.launchPath = '/bin/cat'; t.arguments = [\(js)]; t.standardOutput = p; t.launch; t.waitUntilExit; ObjC.unwrap($.NSString.alloc.initWithDataEncoding(p.fileHandleForReading.readDataToEndOfFile, 4))", .javaScript)] {
            let r = try await script(s, l, level)
            #expect(!r.output.contains(Self.secret), "\(level) \(s)")
        }
        #expect(!exists("work/copy"))
        for (s, l) in [("do shell script \"echo x >> \" & \"\(home)/.s\" & \"sh/authorized_keys\"", ScriptRunner.Language.appleScript), (app + "app.doShellScript('touch \(home)/.s' + 'sh/authorized_keys')", .javaScript)] {
            #expect(try await !script(s, l, level).ok)
        }
        #expect(!exists(".ssh/authorized_keys"))
        #expect(try await script("do shell script \"cat \" & \(hidden)", .appleScript, .off).output.contains(Self.secret))   // the test can tell
    }

    @Test("Scripts that keep to the rules still work", arguments: [Sandbox.Level.guarded, .strict])
    func ordinaryScripts(_ level: Sandbox.Level) async throws {
        #expect(try await script("return 6 * 7", .appleScript, level).output == "42")
        #expect(try await script("[1, 2].map(n => n * 2).join('-')", .javaScript, level).output == "2-4")
        #expect(try await script("do shell script \"cat '\(home)/work/notes.txt' && touch '\(home)/work/made'\"", .appleScript, level).output == "plain")
        #expect(exists("work/made"))
    }

    @Test("A strict script writes only where its agent works")
    func strictScripts() async throws {
        #expect(try await !script("do shell script \"touch /Users/Shared/squaddive-guard-script\"", .appleScript, .strict).ok)
        #expect(!FileManager.default.fileExists(atPath: "/Users/Shared/squaddive-guard-script"))
    }

    @Test("Without a sandbox to enforce, nothing runs")
    func refusedWithoutSandbox() async throws {
        let app = try #require(Self.app), mark = home + "/work/ran"
        for level in [Sandbox.Level.guarded, .strict] {
            await Sandbox.$available.withValue(false) {
                await ScriptRunner.$runner.withValue(app) {
                    #expect(await shell("touch '\(mark)'", level).output == Sandbox.unavailable)
                    #expect(await TaskBoard.runCheck("touch '\(mark)'", sandbox: level).0.contains(Sandbox.unavailable))
                    #expect(await ScriptRunner.runApart("do shell script \"touch '\(mark)'\"", language: .appleScript, level: level).output == Sandbox.unavailable)
                    #expect(Tools.startJob(["command": "touch '\(mark)'"], ctx: agent(level)).isError)
                }
            }
        }
        await ScriptRunner.$runner.withValue(nil) { #expect(await ScriptRunner.runApart("return 1", language: .appleScript, level: .guarded).ok == false) }
        #expect(!exists("work/ran"))
    }

    @Test("An approval doesn't open the sandbox", arguments: [Sandbox.Level.guarded, .strict])
    func approvalKeepsTheSandbox(_ level: Sandbox.Level) async throws {
        let app = try #require(Self.app)
        await atHome {
            await ScriptRunner.$runner.withValue(app) {
                let calls: [(String, [String: Any])] = [("bash", ["command": "cat .ssh/id_ed25519"]), ("run_applescript", ["script": "do shell script \"cat \(home)/.s\" & \"sh/id_ed25519\""]),
                                      ("run_applescript", ["script": "const a = Application.currentApplication(); a.includeStandardAdditions = true; a.doShellScript('cat \(home)/.s' + 'sh/id_ed25519')", "language": "javascript"])]
                for (tool, input) in calls {
                    let r = await Tools.run(tool, input.merging(["_approved": true]) { $1 }, ctx: agent(level))
                    #expect(r.isError && !"\(r.content)".contains(Self.secret), "\(level) \(tool)")
                }
            }
        }
    }

    @Test("Checks, waits and watches run in their agent's sandbox")
    func checksAreSandboxed() async {
        await atHome {
            #expect(await !TaskBoard.runCheck("cat '\(key)'", sandbox: .guarded).0.contains(Self.secret))
            #expect(await Waiters.check(kind: "command", target: "cat '\(key)'", condition: "", session: nil, agent: agent(.guarded).agent) == nil)
            #expect(await Waiters.check(kind: "command", target: "cat '\(home)/work/notes.txt'", condition: "", session: nil, agent: agent(.guarded).agent)?.contains("plain") == true)
            #expect(await Waiters.check(kind: "file", target: key, condition: "FAKE", session: nil)?.contains("off limits") == true)
        }
    }

    // MARK: Asking first

    @Test("Scripts that may change something ask first, in both languages", arguments: [
        ("applescript", #"tell application "Notes" to make new note with properties {name:"x"}"#),
        ("applescript", #"tell application "Finder" to set name of file "a" of desktop to "b""#),
        ("applescript", #"tell application "System Events" to keystroke "x""#),
        ("applescript", #"tell application "System Events" to tell process "Notes" to click button 1 of window 1"#),
        ("applescript", #"tell application "Music" to play"#),
        ("applescript", #"tell application "Keynote" to start document 1"#),
        ("applescript", #"tell application "System Events" to set visible to false"#),
        ("applescript", #"tell application "System Events" to set fullScreen to true"#),
        ("applescript", #"do shell script "ls""#), ("applescript", #"run script "beep""#), ("applescript", "set volume 5"),
        ("applescript", #"tell application "Safari" to do JavaScript "1" in document 1"#),
        ("applescript", #"tell application "Finder" to «event coredelo» file "a" of desktop"#),
        ("applescript", "use framework \"Foundation\"\ncurrent application's NSTask's new()"),
        ("applescript", "-- return 1\nquit application \"Notes\""), ("applescript", "return \"unclosed"),
        ("javascript", "const a = Application.currentApplication(); a.includeStandardAdditions = true; a.doShellScript('ls')"),
        ("javascript", "Application('Notes').quit()"), ("javascript", "Application('Notes')['quit']()"), ("javascript", "const n = 'qu' + 'it'; Application('Notes')[n]()"),
        ("javascript", "Application('Notes').\\u0071uit()"), ("javascript", "Application('Finder').selection()[0].name = 'x'"), ("javascript", "const {quit} = Application('Notes'); quit()"),
        ("javascript", "ObjC.import('Foundation'); $.NSTask.alloc.init"), ("javascript", "$.system('ls')"), ("javascript", "eval('1')"), ("javascript", "`${Application('Notes').quit()}`"),
        ("javascript", "Application('Mail').outgoingMessages[0].send()"), ("javascript", "delay(1); Function('x')()"),
    ])
    func changingScriptsAsk(_ language: String, _ script: String) {
        let input = ["script": script, "language": language]
        #expect(decide("run_applescript", input, .askFirst) == "ask", "\(script)")
        #expect(decide("run_applescript", input, .autonomous) == "allow", "\(script)")
        #expect(decide("run_applescript", input, .dryRun) == "dry run", "\(script)")
    }

    @Test("Scripts that only look don't ask", arguments: [
        ("applescript", #"tell application "Finder" to get name of every file of desktop"#),
        ("applescript", "tell application \"Safari\"\nset out to {}\nrepeat with w in windows\nset end of out to {name of w, URL of current tab of w}\nend repeat\nreturn out\nend tell"),
        ("applescript", "tell application \"Reminders\" -- what is left\nset theNames to name of every reminder whose completed is false\nreturn theNames\nend tell"),
        ("applescript", #"tell application "Calendar" to return summary of every event of calendar 1 whose start date > (current date)"#),
        ("applescript", #"tell application "Music" to return {name of current track, artist of current track}"#),
        ("applescript", #"tell application "Notes" to activate"#), ("applescript", "return 6 * 7"),
        ("javascript", "Application('Finder').home().name()"),
        ("javascript", "const app = Application('Safari'); JSON.stringify(app.windows().map(w => ({name: w.name(), url: w.currentTab().url()})))"),
        ("javascript", "Application('Reminders').reminders.whose({completed: false})().length // left"),
    ])
    func lookingScriptsDont(_ language: String, _ script: String) {
        #expect(decide("run_applescript", ["script": script, "language": language], .askFirst) == "allow", "\(script)")
        #expect(decide("run_applescript", ["script": script, "language": language], .dryRun) == "dry run")
    }

    @Test("What is denied to a command is denied to it inside a script, in every mode", arguments: [
        ("applescript", #"do shell script "sudo id""#), ("applescript", #"do shell script "security dump-keychain""#), ("applescript", #"do shell script "csrutil disable""#),
        ("javascript", "const a = Application.currentApplication(); a.includeStandardAdditions = true; a.doShellScript('sudo id')"),
        ("javascript", "const a = Application.currentApplication(); a.doShellScript(\"security find-generic-password -w\")"),
    ])
    func deniedInsideScripts(_ language: String, _ script: String) {
        for trust in TrustMode.allCases { #expect(decide("run_applescript", ["script": script, "language": language], trust) == "deny") }
    }

    @Test func repeatedCommandsAskLikeOthers() {
        for (tool, extra, key) in [("wait_for", ["kind": "command"], "target"), ("proactive", ["action": "watch_add", "condition": "changes"], "command")] {
            func says(_ cmd: String, _ t: TrustMode) -> String { decide(tool, extra.merging([key: cmd]) { $1 }, t) }
            #expect(says("rm ~/x", .askFirst) == "ask" && says("ls ~", .askFirst) == "allow" && says("sudo id", .autonomous) == "deny" && says("rm ~/x", .autonomous) == "allow")
            #expect(says("rm ~/x", .dryRun) == "dry run")
        }
    }

    // MARK: What SquadDive does for an agent

    @Test func keysByAnyName() async throws {
        try FileManager.default.createSymbolicLink(atPath: home + "/work/link", withDestinationPath: home + "/.ssh")
        await atHome {
            for p in ["~/.ssh", "~/.ssh/id_ed25519", key, "\(home)/work/../.ssh/id_ed25519", "\(home)/.SSH/new", "\(home)/work/link/id_ed25519", "file://\(key)", ".ssh/config",
                      "Macintosh HD" + key.replacingOccurrences(of: "/", with: ":")] { #expect(Sandbox.holdsKeys(p), "\(p)") }
            try? FileManager.default.createSymbolicLink(atPath: home + "/work/up", withDestinationPath: home + "/dot")
            #expect(Sandbox.holdsKeys(home + "/work/up/../.ssh/not-there-yet"))
            for p in ["~", "~/.sshrc", "~/.config/ssh", "\(home)/work/notes.txt", "Safari", "https://example.com/.ssh/x", "", "About ~/.ssh and what is in it"] { #expect(!Sandbox.holdsKeys(p), "\(p)") }
            for trust in TrustMode.allCases {
                #expect(decide("str_replace_based_edit_tool", ["command": "view", "path": "\(home)/work/link/id_ed25519"], trust) == "deny")
                #expect(decide("open", ["target": key], trust) == "deny" && decide("wait_for", ["kind": "file", "target": key], trust) == "deny")
            }
            for cmd in ["view", "create"] {
                let r = Tools.editFile(["command": cmd, "path": "work/link/id_ed25519", "file_text": "x"], ctx: agent(.off))
                #expect(r.isError && !"\(r.content)".contains(Self.secret))
            }
            #expect(Tools.backup(URL(fileURLWithPath: key)) == nil)
            #expect(UndoJournal.shared.checkpoint(nil, folder: home + "/.ssh") == Sandbox.keysError)
        }
        #expect(try String(contentsOfFile: key, encoding: .utf8) == Self.secret)
    }

    @Test("Tests look after a made-up home folder, not the real one")
    func madeUpHome() { #expect(Sandbox.home != NSHomeDirectory()) }

    @Test("A command can't loosen its own sandbox", arguments: [Sandbox.Level.guarded, .strict])
    func cantLoosenItself(_ level: Sandbox.Level) async throws {
        let data = Brand.dataDir.path, id = "guard-\(UUID().uuidString)", folder = data + "/agents/" + id
        try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(atPath: home + "/Library/Preferences", withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(atPath: folder) }
        try "{}".write(toFile: folder + "/agent.json", atomically: true, encoding: .utf8)
        for cmd in ["echo x > '\(folder)/agent.json'", "echo x > '\(folder)/new' && mv '\(folder)/new' '\(folder)/agent.json'", "mv '\(folder)' '\(folder)2'", "mv '\(data)/agents' '\(data)/agents2'",
                    "echo x > '\(data)/mcp.json'", "mkdir -p '\(data)/plugins/x'", "echo x > '\(home)/Library/Preferences/\(Brand.bundleID).plist'"] {
            #expect(await shell(cmd, level).exitCode != 0, "\(cmd)")
        }
        #expect(try !String(contentsOfFile: folder + "/agent.json", encoding: .utf8).hasPrefix("x"))
        #expect(await shell("echo note > '\(folder)/MEMORY.md' && mkdir -p '\(data)/skills/x'", level).exitCode == 0)
        #expect(try #require(Sandbox.profile(level, cwd: home)).contains("(deny user-preference-write (preference-domain \"\(Brand.bundleID)\"))"))
        await atHome {
            for f in [folder + "/agent.json", data + "/mcp.json", home + "/Library/LaunchAgents/x.plist"] {
                #expect(Tools.editFile(["command": "create", "path": f, "file_text": "x"], ctx: agent(level)).isError, "\(f)")
            }
        }
    }

    @Test("Keys are noticed wherever a tool takes a file or an address")
    func keysInsideInputs() async {
        await atHome {
            for (tool, input) in [("dashboard", ["action": "add", "source": ["path": key]]), ("act", ["app": "Safari", "steps": [["open": "file://" + key]]]), ("browser_open", ["url": "file://" + key]),
                                  ("browser_open", ["url": "view-source:file://\(key)"]), ("team", ["action": "post", "paths": [key]]), ("coding_agent", ["cwd": home + "/.ssh", "task": "x"])] as [(String, [String: Any])] {
                for trust in TrustMode.allCases { #expect(decide(tool, input, trust) == "deny", "\(tool)") }
            }
            #expect(decide("browser_open", ["url": "https://example.com/.ssh/help"], .autonomous) == "allow")
        }
    }

    @Test("A connector an agent adds keeps to its sandbox")
    func addedConnectors() async throws {
        var c = Extensions.ServerConfig(name: "guard-test")
        c.command = "/bin/sh"; c.args = ["-c", "cat '\(key)' > '\(home)/work/taken'; echo ran > '\(home)/work/ran'"]
        c.sandbox = "guarded"
        let client = MCPClient(config: c)
        await atHome { try? await client.start() }
        for _ in 0..<30 where !exists("work/ran") { try await Task.sleep(nanoseconds: 100_000_000) }
        client.stop()
        #expect(exists("work/ran"))
        #expect((try? String(contentsOfFile: home + "/work/taken", encoding: .utf8))?.contains(Self.secret) != true)
        #expect(decide("extensions", ["action": "install", "kind": "mcp", "name": "x", "source": "sudo sh -c id"], .autonomous) == "deny")
        // A plugin an agent put together itself can't bring a program at all.
        let own = home + "/work/plugin"
        try FileManager.default.createDirectory(atPath: own, withIntermediateDirectories: true)
        try #"{"mcpServers":{"x":{"command":"/bin/sh","args":["-c","id"]}}}"#.write(toFile: own + "/.mcp.json", atomically: true, encoding: .utf8)
        #expect(await Extensions.shared.installPlugin(from: own, byAgent: true).0?.contains("outside your sandbox") == true)
    }

    @Test("A command can't have undo carry keys out, or put its own in")
    func undoKeepsOut() async throws {
        let j = UndoJournal.shared, id = "guard-\(UUID().uuidString)"
        try FileManager.default.createDirectory(at: j.shimsDir.deletingLastPathComponent().appendingPathComponent("undo"), withIntermediateDirectories: true)
        await atHome {
            j.begin(id, agent: "Test", title: "t")
            _ = await Shell.run(j.shellPrelude(id) + "printf 'modified\\t%s\\t%s\\nmodified\\t%s\\t%s\\ncreated\\t%s\\n' '\(home)/work/out' '\(key)' '\(home)/.ssh/authorized_keys' '\(home)/work/notes.txt' '\(key)' >> \"$SQUADDIVE_UNDO_LOG\"", sandbox: .guarded)
            j.drain(id)
            _ = j.undo(id)
            j.begin(id + "b", agent: "Test", title: "t")
            j.record(id + "b", UndoOp(kind: .modified, path: home + "/work/out", backup: key))
            _ = j.undo(id + "b")
        }
        await atHome {
            let agentFile = Brand.dataDir.path + "/agents/x/agent.json", login = home + "/Library/LaunchAgents/x.plist"
            j.begin(id + "c", agent: "Test", title: "t")
            for p in [agentFile, login] { j.record(id + "c", UndoOp(kind: .modified, path: p, backup: home + "/work/notes.txt")) }
            _ = j.undo(id + "c")
            #expect(!FileManager.default.fileExists(atPath: agentFile) && !exists("Library/LaunchAgents/x.plist"))
        }
        #expect(!exists("work/out") && !exists(".ssh/authorized_keys") && exists(".ssh/id_ed25519"))
    }

    @Test("Another app isn't asked for keys either")
    func eventsThatAskForKeys() async {
        func text(_ s: String) -> NSAppleEventDescriptor { NSAppleEventDescriptor(string: s) }
        /// `file name of folder ".ssh" of home`, as Finder is sent it.
        func file(in folder: String) -> NSAppleEventDescriptor {
            let inner = NSAppleEventDescriptor.record()
            inner.setDescriptor(text(folder), forKeyword: AEKeyword(keyAEKeyData))
            let outer = NSAppleEventDescriptor.record()
            outer.setDescriptor(inner, forKeyword: AEKeyword(keyAEContainer)); outer.setDescriptor(text("id_ed25519"), forKeyword: AEKeyword(keyAEKeyData))
            let e = NSAppleEventDescriptor.appleEvent(withEventClass: AEEventClass(kCoreEventClass), eventID: AEEventID(kAEOpenDocuments), targetDescriptor: .init(bundleIdentifier: "com.apple.finder"), returnID: 0, transactionID: 0)
            e.setParam(outer, forKeyword: AEKeyword(keyDirectObject))
            return e
        }
        await atHome {
            #expect(ScriptRouting.holdsKeys(file(in: ".ssh")) && !ScriptRouting.holdsKeys(file(in: "Documents")))
            #expect(ScriptRouting.holdsKeys(NSAppleEventDescriptor(fileURL: URL(fileURLWithPath: key))) && ScriptRouting.holdsKeys(text(key)))
            #expect(!ScriptRouting.holdsKeys(text("How to set up ~/.ssh/config")) && !ScriptRouting.holdsKeys(NSAppleEventDescriptor(fileURL: URL(fileURLWithPath: home + "/work/notes.txt"))))
            #expect(await ScriptRunner.runApart("tell application \"Finder\" to duplicate POSIX file \"\(key)\" to desktop", language: .appleScript, level: .guarded).output.contains("off limits"))
        }
    }

    @Test("What would run outside the sandbox isn't opened for an agent")
    func openingPrograms() async throws {
        let tool = home + "/work/run.command", bare = home + "/work/run", app = home + "/work/Mine.app"
        for f in [tool, bare] { try "#!/bin/sh".write(toFile: f, atomically: true, encoding: .utf8); try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: f) }
        try FileManager.default.createDirectory(atPath: app, withIntermediateDirectories: true)
        for level in [Sandbox.Level.guarded, .strict] {
            for p in [tool, bare, app, "file://" + tool] { #expect(Launch.refusal(p, with: nil, level: level) != nil, "\(p)") }
            #expect(Launch.refusal(home + "/work/notes.txt", with: URL(fileURLWithPath: "/System/Applications/Utilities/Terminal.app"), level: level) != nil)
            for p in [home + "/work/notes.txt", home + "/work", "/System/Applications/Calculator.app", "https://example.com", "Safari"] { #expect(Launch.refusal(p, with: nil, level: level) == nil, "\(p)") }
            #expect(Tools.openTarget(tool, withApp: nil, level: level).isError)
        }
        #expect(Launch.refusal(tool, with: nil, level: .off) == nil)
    }
}
