import Foundation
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
        let path = NSHomeDirectory() + "/.ssh/id_ed25519"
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
}
