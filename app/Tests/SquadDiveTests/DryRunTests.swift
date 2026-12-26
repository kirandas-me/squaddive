import Foundation
import Testing
@testable import SquadDive

/// Dry run lets through only what is known to read. Anything new or unknown has to end up on the other side.
@Suite("Dry run") @MainActor
struct DryRunTests {
    private func wouldHave(_ tool: String, _ input: [String: Any]) -> String? {
        if case .dryRun(let what) = Policy.check(tool: tool, input: input, trust: .dryRun) { return what }
        return nil
    }
    private func runs(_ tool: String, _ input: [String: Any] = [:]) -> Bool {
        if case .allow = Policy.check(tool: tool, input: input, trust: .dryRun) { return true }
        return false
    }

    @Test("Commands that only read still run", arguments: [
        "ls -la ~/Desktop | head -5", "grep -rn 'a > b' . | wc -l", "find . -name '*.md' 2>/dev/null", "find src/* -type f",
        "cat a.txt && git status", "git -C ~/x log --oneline -5", "git --no-pager diff HEAD~1", "git branch --show-current", "sed -n '3,9p' a.txt",
        "sort -k2 a.txt | uniq -c", "defaults read com.apple.dock", "plutil -p a.plist", "echo \"$HOME\"", "/usr/bin/stat a", "ls >/dev/null 2>&1; pwd",
        "date +%s", "[ -f a.txt ] && echo yes",
    ])
    func reads(_ command: String) { #expect(runs("bash", ["command": command])) }

    @Test("Anything else in a shell doesn't", arguments: [
        "rm a", "mv a b", "touch a", "echo hi > a.txt", "echo hi >> a.txt", "cat <(rm a)", "echo $(rm a)", "echo `rm a`", "ls | xargs rm", "ls & rm a", "ls\nrm a",
        "find . -delete", "find . -exec rm {} \\;", "find . -fprint out", "sort -o a a", "sort -uoa a", "sort --output=a a", "uniq a b", "sed -i '' s/a/b/ a", "sed -n 'w out' a", "sed s/a/b/w a",
        "awk 'BEGIN{system(\"rm a\")}'", "env rm a", "PATH=. ls", "./ls", "~/bin/cat a", "curl https://example.com", "open .", "osascript -e 1", "python3 a.py", "node a.js",
        "git push", "git commit -m x", "git -c alias.log='!rm a' log", "git diff --output=a", "git diff --outp=a", "git log --ext-diff", "git branch -D x", "git remote remove x",
        "defaults write a b c", "defaults delete a", "plutil -convert xml1 a", "tree -o a", "tree -R", "date 0101000026", "file -C -m a", "rg --pre ./x a",
        "find . $X", "sort $X", "sort *", "$X a", "ls ${X:=a}", "echo $'a'", "echo 'open", "l{s,x}", "ls # x", "tee a", "say hi", "kill 1", "pbcopy", "",
    ])
    func changes(_ command: String) { #expect(!runs("bash", ["command": command])) }

    @Test func toolsAreRefusedUnlessTheyAreKnownToRead() {
        for tool in ["run_applescript", "open", "notify", "remember", "kg_upsert", "browser_navigate", "browser_act", "browser_js", "browser_pdf", "ax_act", "menu", "left_click", "type",
                     "key", "press_keys", "mouse_move", "scroll", "left_click_drag", "left_mouse_down", "start_job", "stop_job", "create_task", "update_task", "delete_task", "run_task", "save_workflow",
                     "set_avatar", "connect_account", "undo_last_action", "create_artifact", "show_in_canvas", "offer_options", "a_tool_from_next_year", "mcp__mail__send"] {
            #expect(wouldHave(tool, [:]) != nil, "\(tool)")
        }
        for tool in ["screenshot", "zoom", "ax_snapshot", "browser_read", "recall", "search_chats", "list_tasks", "delegate", "spawn_subagents", "team_up", "point_at"] { #expect(runs(tool), "\(tool)") }
    }

    @Test func toolsThatDoBothGoByTheirAction() {
        let reads = [("clipboard", "read"), ("memory", "view"), ("vault", "list"), ("send_message", "contacts"), ("reminders", "list"), ("browser_tabs", "list"), ("extensions", "search"), ("crew", "status")]
        let writes = [("clipboard", "write"), ("memory", "add"), ("vault", "fill"), ("send_message", "send"), ("reminders", "add"), ("browser_tabs", "close"), ("extensions", "install"),
                      ("crew", "tell"), ("rewind", "undo"), ("screen_capture", "start_recording"), ("learn_by_watching", "start"), ("proactive", "nudge"), ("vault", "unheard_of")]
        for (t, a) in reads { #expect(runs(t, ["action": a]), "\(t) \(a)") }
        for (t, a) in writes { #expect(!runs(t, ["action": a]), "\(t) \(a)") }
        #expect(!runs("clipboard") && !runs("send_message"))
        #expect(runs("wait_for", ["kind": "time", "target": "5"]) && !runs("wait_for", ["kind": "command", "target": "touch a"]))
        #expect(runs("str_replace_based_edit_tool", ["command": "view", "path": "/tmp/a"]) && !runs("str_replace_based_edit_tool", ["command": "create", "path": "/tmp/a"]))
        #expect(runs("coding_agent", ["mode": "read_only"]) && !runs("coding_agent"))
        #expect(runs("mcp__x__list", ["_readOnly": true]) && !runs("mcp__x__list", ["_readOnly": false]))
        #expect(runs("act", ["app": "screen"]) && !runs("act", ["app": "screen", "steps": [["wait": 1]]]))
    }

    @Test func whatIsNeverAllowedStaysDenied() {
        if case .deny = Policy.check(tool: "bash", input: ["command": "sudo ls"], trust: .dryRun) {} else { Issue.record("sudo") }
        if case .deny = Policy.check(tool: "str_replace_based_edit_tool", input: ["command": "view", "path": "~/.ssh/id_rsa"], trust: .dryRun) {} else { Issue.record("ssh key") }
    }

    @Test func saysWhatItWouldHaveDone() {
        #expect(wouldHave("left_click", ["_label": "Send"]) == "clicked “Send”")
        #expect(wouldHave("bash", ["command": "rm a"]) == "run the command `rm a`")
        #expect(wouldHave("mcp__mail__send", [:]) == "run mail › send")
        #expect(DryRun.result("clicked “Send”") == "Dry run: would have clicked “Send”. Nothing was done; carry on as if it had worked.")
    }

    private func agent(_ id: String, _ trust: TrustMode?) -> AgentProfile {
        var a = AgentProfile(id: id, name: id, color: "#fff", icon: "x", role: ""); a.trust = trust?.rawValue; return a
    }

    @Test func helpersOfADryRunAreInDryRun() {
        let parent = AgentSession(agent: agent("dry-parent", .dryRun)), helper = AgentSession(agent: agent("dry-helper", .autonomous), isSubtask: true)
        #expect(parent.trust == .dryRun && helper.trust == .autonomous)
        helper.inheritsDryRun = parent.trust == .dryRun
        #expect(helper.trust == .dryRun)
    }

    @Test func aStreamedCallChangesNothingEither() async {
        let s = AgentSession(agent: agent("dry-stream", .dryRun))
        let r = await s.replayActStream(#"{"app":"No Such App 4711","steps":[{"click":"Send"}]}"#)
        #expect((r["content"] as? String)?.hasPrefix("Dry run: would have opened No Such App 4711") == true)
    }
}
