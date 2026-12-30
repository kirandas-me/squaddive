import AppKit
import Foundation
import JavaScriptCore
import Testing
@testable import SquadDive

@Suite("Private apps")
struct PrivateAppsTests {
    private let notes = PrivateApps.App(id: "com.example.Diary", name: "My Diary", path: "/Applications/Diary Pro.app")

    @Test("Password managers and their helpers are private", arguments: [
        "com.apple.Passwords", "com.apple.passwords", "com.apple.Passwords.MenuBarExtra", "com.apple.keychainaccess",
        "com.1password.1password", "com.1password.1password.helper", "com.bitwarden.desktop", "org.keepassxc.keepassxc",
    ])
    func builtIn(_ id: String) { #expect(PrivateApps.isPrivate(id)); #expect(PrivateApps.hides(id)) }

    @Test("Other apps aren't", arguments: ["com.apple.Safari", "com.apple.PasswordsPlus", "com.apple.finder", "com.1password.1passwordish"])
    func ordinary(_ id: String) { #expect(!PrivateApps.hides(id)) }

    @Test func promptsAreHiddenButNotTheUsersChoice() {
        for id in OffLimits.promptHosts { #expect(PrivateApps.hides(id)); #expect(!PrivateApps.isPrivate(id)) }
        #expect(!PrivateApps.hides(nil))
    }

    @Test("Scripts and commands that name a private app", arguments: [
        #"tell application "My Diary" to activate"#,
        #"tell application id "com.example.Diary" to quit"#,
        #"tell application "System Events" to tell process "Diary Pro" to click button 1"#,
        #"tell application "System Events" to get windows of (first process whose name is "my diary")"#,
        "Application('My Diary').windows()",
        #"Application("System Events").processes.byName("My Diary")"#,
        "open -a 'My Diary'", "open -a My\\ Diary ~/x.txt", "open -gna \"Diary Pro\"", "open -b com.example.Diary",
        "open '/Applications/Diary Pro.app'", "/Applications/Diary\\ Pro.app/Contents/MacOS/Diary",
        "osascript -e 'tell application \"My Diary\" to activate'", "bash -c \"osascript -e 'tell app \\\"x\\\"'; open -a \\\"My Diary\\\"\"",
    ])
    func mentions(_ text: String) { #expect(PrivateApps.mention(in: text, of: [notes]) == notes) }

    @Test("Text that only happens to contain the name", arguments: [
        "echo 'My Diary' > ~/Desktop/title.txt", #"tell application "Notes" to make new note with properties {name:"My Diary"}"#,
        "open -a Notes 'My Diary.txt'", "grep com.example.Diary2 log.txt", "ls ~/Diary\\ Pro.apps",
    ])
    func innocent(_ text: String) { #expect(PrivateApps.mention(in: text, of: [notes]) == nil) }

    @Test func shellPicturesGoThroughTheTool() {
        #expect(PrivateApps.refusal(script: "/usr/sbin/screencapture -x a.png")?.contains("screen_capture") == true)
        #expect(PrivateApps.refusal(script: "cd /tmp && screencapture -x a.png") != nil)
        #expect(PrivateApps.refusal(script: "grep -r screencapturekit Sources") == nil)
        #expect(PrivateApps.refusal(script: "echo '[]' > \(PrivateApps.file.path)") != nil)
        #expect(PrivateApps.refusal(script: "ls -la") == nil)
    }

    /// However a script gets to run: the shell tool, a widget, a watch, a hook or a task's check.
    @Test func everyShellRunnerRefuses() async {
        let r = await Shell.run("open -b com.apple.keychainaccess.none; screencapture -h")
        #expect(r.exitCode == -1 && r.output.hasPrefix("Not run"))
        #expect(await TaskBoard.runCheck("screencapture -h", sandbox: .guarded).0.hasPrefix("check not run"))
        #expect(await Shell.run("echo fine").output.contains("fine"))
    }

    @Test func aPrivateWindowOnlyCountsWhereItIsOnTop() {
        func w(_ pid: pid_t, _ r: CGRect, layer: Int = 0, alpha: Double = 1) -> [String: Any] {
            [kCGWindowOwnerPID as String: pid, kCGWindowLayer as String: layer, kCGWindowAlpha as String: alpha,
             kCGWindowBounds as String: ["X": r.minX, "Y": r.minY, "Width": r.width, "Height": r.height] as [String: CGFloat]]
        }
        let full = CGRect(x: 0, y: 0, width: 1000, height: 800), small = CGRect(x: 100, y: 100, width: 300, height: 300)
        func covers(_ p: CGPoint, _ info: [[String: Any]], under: pid_t? = nil) -> Bool { PrivateApps.covers(p, in: info, hidden: { $0 == 7 }, under: { under }) }
        let inside = CGPoint(x: 200, y: 200)
        #expect(covers(inside, [w(7, small), w(5, full)]))
        #expect(covers(inside, [w(3, full, layer: 20), w(7, small), w(5, full)], under: 7))       // the Dock's overlay is in front of everything
        // The pointer has a window of its own, right where the click goes.
        #expect(covers(inside, [w(1, CGRect(x: 195, y: 195, width: 28, height: 40), layer: 2_147_483_630), w(7, small)], under: 7))
        #expect(covers(inside, [w(5, small, layer: 3), w(7, small)]))
        #expect(covers(inside, [w(5, small, alpha: 0), w(7, small)]))
        #expect(!covers(inside, [w(5, small), w(7, small)]))
        #expect(!covers(inside, [w(5, small, layer: 101), w(7, small)], under: 5))       // another app's menu is open over it
        #expect(!covers(CGPoint(x: 600, y: 600), [w(7, small), w(5, full)]))
    }

    /// A picture taken any other way could show what the user keeps private.
    @Test func onlySightAsksForPictures() throws {
        let src = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("Sources/SquadDive")
        let files = (FileManager.default.enumerator(at: src, includingPropertiesForKeys: nil)?.allObjects as? [URL] ?? []).filter { $0.pathExtension == "swift" }
        #expect(files.count > 50)
        // Probes and the demo picture SquadDive's own windows and are never run by an agent.
        let others = files.filter { $0.lastPathComponent != "Sight.swift" && !$0.lastPathComponent.hasPrefix("Probes") && $0.lastPathComponent != "UIDemo.swift" }
        for f in others {
            let text = try String(contentsOf: f, encoding: .utf8)
            #expect(text.range(of: #"SCShareableContent|SCContentFilter|SCScreenshotManager|SCStream\(|CGWindowListCreateImage|CGDisplayCreateImage|CGDisplayStream"#, options: .regularExpression) == nil,
                    "\(f.lastPathComponent) must take its pictures through Sight")
        }
    }

    // MARK: Passwords

    @MainActor @Test func passwordFieldsAreNeverRead() {
        let page = """
        var attrs=function(o){return {a:o,getAttribute:function(k){return this.a[k]===undefined?null:this.a[k];},setAttribute:function(k,v){this.a[k]=v;},hasAttribute:function(k){return this.a[k]!==undefined;}};};
        var input=function(type,value,a){var e=attrs(a||{});e.tagName='INPUT';e.type=type;e.a.type=type;e.value=value;e.innerText='';e.getBoundingClientRect=function(){return {width:9,height:9};};return e;};
        var fields=[input('password','hunter2-first'),input('text','kept-visible'),input('text','hunter2-second',{autocomplete:'current-password'}),input('password','say"so\\\\x')];
        var document={title:'Sign in',body:{innerText:'Welcome'},querySelector:function(){return null;},querySelectorAll:function(s){return s==='iframe'?[]:fields;}};
        var location={href:'https://example.com'};var getComputedStyle=function(){return {visibility:'visible',display:'block'};};
        """
        func run(_ body: String) -> String {
            let js = JSContext()!
            js.evaluateScript(page)
            return js.evaluateScript("(function(){try{var r=(function(){\(body)})();return typeof r==='string'?r:JSON.stringify(r);}catch(e){return 'JS error: '+e.message;}})()")?.toString() ?? ""
        }
        let read = run(Browser.readScript(maxChars: 500))
        #expect(read.contains("kept-visible") && read.contains("(password, filled in)"))
        #expect(!read.contains("hunter2") && !read.contains("say"))

        func own(_ code: String) -> String { run(Browser.withoutPasswords(code, awaits: false)) }
        let all = own("return fields.map(function(f){return f.value;})")
        #expect(all.contains("kept-visible") && all.contains("[password hidden]"))
        #expect(!all.contains("hunter2") && !all.contains("say"))
        #expect(!own("throw new Error(fields[0].value)").contains("hunter2"))
        #expect(!own("var v=fields[0].value;fields[0].value='';return v").contains("hunter2"))
        // The page's own button shows the password as plain text.
        #expect(!own("fields[0].type='text';return fields[0].value").contains("hunter2"))
        #expect(own("return 1+1") == "2")
        #expect(own("return {a:[1,'b']} // a comment at the end") == #"{"a":[1,"b"]}"#)
    }

    @Test func shellSandboxKeepsPrivateAppsOut() throws {
        let p = try #require(Sandbox.$home.withValue("/Users/nobody") { Sandbox.profile(.guarded, cwd: "/tmp") })
        #expect(p.contains("private-apps.json") && p.contains("/usr/sbin/screencapture"))
        #expect(p.contains(#"(appleevent-destination "com.apple.Passwords")"#))
    }
}
