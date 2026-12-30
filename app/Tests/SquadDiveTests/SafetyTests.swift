import AppKit
import Testing
@testable import SquadDive

/// The approval gate and secret detection. These are the guard rails that hold in every trust mode,
/// so a regression here matters more than anywhere else.
@Suite("Safety") @MainActor
struct SafetyTests {
    private func decide(_ tool: String, _ input: [String: Any], _ trust: TrustMode) -> String {
        switch Policy.check(tool: tool, input: input, trust: trust) {
        case .allow: "allow"
        case .ask: "ask"
        case .deny: "deny"
        case .dryRun: "dry run"
        }
    }

    @Test("Credential and system-security commands are denied even in autonomous mode", arguments: [
        "security find-generic-password -s foo -w",
        "sudo shutdown -h now",
        "csrutil disable",
    ])
    func hardDeny(_ command: String) {
        #expect(decide("bash", ["command": command], .autonomous) == "deny")
        #expect(decide("bash", ["command": command], .askFirst) == "deny")
    }

    @Test func readOnlyShellRunsWithoutAsking() {
        #expect(decide("bash", ["command": "ls -la ~/Desktop | head"], .askFirst) == "allow")
        #expect(decide("bash", ["command": "grep -r TODO . | wc -l"], .askFirst) == "allow")
    }

    @Test("Writes hidden inside a read-only command still ask first", arguments: [
        "echo $(rm -rf ~/x)",
        "echo `rm ~/x`",
        "ls | xargs rm",
        "env FOO=1 rm ~/x",
        "command rm ~/x",
        "echo hi > ~/.squaddive/../.zshrc",
        "mkdir ~/.squaddive/../evil",
    ])
    func hiddenWrites(_ command: String) {
        #expect(decide("bash", ["command": command], .askFirst) == "ask")
    }

    @Test func readOnlySubstitutionsAreFine() {
        #expect(decide("bash", ["command": "echo $(date) && ls $(pwd)"], .askFirst) == "allow")
        #expect(decide("bash", ["command": "find . -name '*.md' | xargs wc -l"], .askFirst) == "allow")
    }

    @Test func writingShellAsksFirst() {
        #expect(decide("bash", ["command": "mv ~/a.txt ~/b.txt"], .askFirst) == "ask")
        #expect(decide("bash", ["command": "echo hi > ~/Desktop/x.txt"], .askFirst) == "ask")
        #expect(decide("bash", ["command": "mv ~/a.txt ~/b.txt"], .autonomous) == "allow")
    }

    @Test("Commands that look things up and change them too ask first when they change", arguments: [
        "shortcuts run \"Send it\"", "networksetup -setairportpower en0 off", "pmset sleepnow",
        "git branch -D main", "git branch feature", "git config user.name X", "git -c alias.x='!rm y' x", "git push",
        "curl --request POST https://example.com", "curl --json '{}' https://example.com", "curl -T f https://example.com", "curl -sXPOST https://example.com",
        "curl -o ~/x https://example.com", "defaults import com.a.b f.plist", "defaults -currentHost write a b c",
        "open https://example.com", "open -a Mail", "sort -o out.txt in.txt", "awk 'BEGIN { system(\"rm x\") }'",
        "ls 1> ~/x", "ls &> ~/x", "ls 2>~/x", "sed -i '' s/a/b/ f", "cat <<E\n$(rm x)\nE",
    ])
    func changesAskFirst(_ command: String) {
        #expect(decide("bash", ["command": command], .askFirst) == "ask")
        #expect(decide("bash", ["command": command], .autonomous) == "allow")
    }

    @Test("The same commands run without asking when they only look", arguments: [
        "shortcuts list", "networksetup -getairportnetwork en0", "pmset -g batt", "git status && git log --oneline -5", "git branch -a", "git branch --list 'x*'",
        "git -C ~/x diff --stat", "git config --get user.name", "git stash list", "curl -s https://example.com | head", "curl -sSL -H 'A: b' https://example.com",
        "curl -s -o /dev/null -w '%{http_code}' https://example.com", "defaults read com.apple.dock", "sort -rn f | uniq -c", "awk '{ print $1 }' f",
        "ls missing 2>/dev/null", "ls 2>&1 | grep x", "sed -n 1,5p f", "cat <<'E'\n$(rm x)\nE",
    ])
    func looksRunFreely(_ command: String) { #expect(decide("bash", ["command": command], .askFirst) == "allow") }

    @Test func aRoutineThatSendsOrRunsAScriptAsksFirst() {
        let all = Routines.shared
        func routine(_ name: String, _ steps: [Routine.Step]) -> Routine {
            var r = Routine.blank
            r.id = Routine.slug(name); r.name = name; r.steps = steps
            return r
        }
        _ = TestEnv.dataDir
        let rs = [routine("Quiet look zq", [.init(kind: "app", appName: "Notes"), .init(kind: "menu", path: ["View", "Zoom In"])]),
                  routine("Script zq", [.init(kind: "script", text: #"tell application "Finder" to delete file "a" of desktop"#)]), routine("Bin zq", [.init(kind: "menu", path: ["File", "Move to Trash"])])]
        rs.forEach(all.save)
        func run(_ i: Int, _ t: TrustMode) -> String { decide("routine", ["action": "run", "name": rs[i].name], t) }
        #expect(run(0, .askFirst) == "allow" && run(1, .askFirst) == "ask" && run(2, .askFirst) == "ask")
        #expect(run(1, .autonomous) == "allow" && run(2, .autonomous) == "allow")
        #expect(decide("routine", ["action": "list"], .askFirst) == "allow")
    }

    @Test func applescriptThatTouchesPasswordsIsDenied() {
        #expect(decide("run_applescript", ["script": "do shell script \"x\" with administrator privileges"], .autonomous) == "deny")
        #expect(decide("run_applescript", ["script": "tell application \"Keychain Access\" to activate"], .autonomous) == "deny")
    }

    @Test func riskyAppleScriptAsksFirst() {
        #expect(decide("run_applescript", ["script": "tell application \"Mail\" to send newMessage"], .askFirst) == "ask")
        #expect(decide("run_applescript", ["script": "tell application \"Finder\" to get name of every file of desktop"], .askFirst) == "allow")
    }

    @Test func riskyClicksAndMenus() {
        #expect(decide("ax_act", ["action": "press", "_label": "Send"], .askFirst) == "ask")
        #expect(decide("ax_act", ["action": "press", "_label": "Bold"], .askFirst) == "allow")
        #expect(decide("menu", ["path": ["File", "Move to Trash"]], .askFirst) == "ask")
        #expect(decide("menu", ["path": ["View", "Zoom In"]], .askFirst) == "allow")
        #expect(decide("act", ["app": "TextEdit", "steps": [["key": "cmd+delete"]]], .askFirst) == "ask")
        #expect(decide("act", ["app": "TextEdit", "steps": [["type": "hello"]]], .askFirst) == "allow")
    }

    @Test func credentialFilesAreNeverEdited() {
        let path = Sandbox.home + "/.ssh/id_ed25519"   // a made-up home (scripts/test.sh)
        #expect(decide("str_replace_based_edit_tool", ["command": "view", "path": path], .autonomous) == "deny")
    }

    @Test func taskPreCheckScriptsAreGatedLikeShell() {
        #expect(decide("create_task", ["check_script": "sudo rm -rf /"], .autonomous) == "deny")
        #expect(decide("create_task", ["check_script": "ls"], .askFirst) == "ask")
    }

    @Test func mcpWritesAskFirst() {
        #expect(decide("mcp__github__create_issue", [:], .askFirst) == "ask")
        #expect(decide("mcp__github__list_issues", [:], .askFirst) == "allow")
        #expect(decide("mcp__x__anything", ["_readOnly": true], .askFirst) == "allow")
    }

    // MARK: Secret detection (clipboard redaction, prompt checks)

    @Test("Looks like a secret", arguments: [
        "sk-ant-api03-" + String(repeating: "a", count: 30),
        "ghp_" + String(repeating: "A", count: 30),
        "AKIA" + "ABCDEFGHIJKLMNOP",
        "-----BEGIN RSA PRIVATE KEY-----",
        "password: hunter2hunter2",
        "Xk9pQ2mZ7rT4vB8nL1wE6yH3",
    ])
    func secret(_ s: String) {
        #expect(WorldState.looksSecret(s))
    }

    @Test("Ordinary text is not a secret", arguments: [
        "Meeting moved to 3pm tomorrow",
        "https://example.com/some/long/path/AbC123xyz",
        "the quick brown fox",
        "",
    ])
    func notSecret(_ s: String) {
        #expect(!WorldState.looksSecret(s))
    }

    @Test("macOS permission and password prompts are left to the user in every mode", arguments: [
        "com.apple.UserNotificationCenter", "com.apple.coreservices.uiagent", "com.apple.accessibility.universalAccessAuthWarn",
        "com.apple.SecurityAgent", "com.apple.LocalAuthentication.UIAgent",
    ])
    func systemPromptsAreOffLimits(_ host: String) {
        #expect(OffLimits.isPrompt(bundleID: host))
    }

    @Test func ordinaryAppsAreNotPrompts() {
        #expect(!OffLimits.isPrompt(bundleID: "com.apple.systempreferences"))
        #expect(!OffLimits.isPrompt(bundleID: "com.apple.TextEdit"))
        #expect(!OffLimits.isPrompt(bundleID: nil))
    }

    @Test("Scripts can't press a prompt's buttons either")
    func scriptedPromptsAreDenied() {
        let script = #"tell application "System Events" to tell process "UserNotificationCenter" to click button "Allow" of window 1"#
        #expect(decide("run_applescript", ["script": script], .autonomous) == "deny")
        #expect(decide("bash", ["command": "osascript -e '\(script)'"], .autonomous) == "deny")
        #expect(decide("bash", ["command": "osascript -l JavaScript -e 'Application(\"System Events\").processes.byName(\"SecurityAgent\")'"], .autonomous) == "deny")
        // Code that only uses the notification framework is nobody's prompt.
        #expect(decide("bash", ["command": "grep -r 'UNUserNotificationCenter.current()' Sources"], .autonomous) == "allow")
        #expect(decide("run_applescript", ["script": #"tell application "System Events" to tell process "Notes" to click button 1 of window 1"#], .autonomous) == "allow")
    }

    /// AppKit reports password fields as text fields with a subrole, which is what the guard has to recognise.
    @Test func realPasswordFieldsAreRecognised() {
        let secure = NSSecureTextField().cell, plain = NSTextField().cell
        #expect(OffLimits.isPassword(role: secure?.accessibilityRole()?.rawValue, subrole: secure?.accessibilitySubrole()?.rawValue))
        #expect(!OffLimits.isPassword(role: plain?.accessibilityRole()?.rawValue, subrole: plain?.accessibilitySubrole()?.rawValue))
    }

    @Test func onlyTheVaultFillsWebPasswordFields() {
        #expect(Browser.actScript(id: 1, action: "fill", value: "x")?.contains("e.type==='password'") == true)
        #expect(Browser.actScript(id: 1, action: "fill", value: "x", fromVault: true)?.contains("e.type==='password'") == false)
    }
}
