import AppKit
import Foundation

/// Deep control of the user's real browser (Chrome, Arc, Brave, Edge, Safari): tabs via AppleScript, and page reading /
/// acting via JavaScript run in the active tab. Uses the user's own profile, logins and open tabs.
@MainActor
enum Browser {
    struct Target { let bundleID: String; let name: String; let safari: Bool }

    static let chromium: [String: String] = [
        "com.google.Chrome": "Google Chrome", "company.thebrowser.Browser": "Arc", "com.brave.Browser": "Brave Browser",
        "com.microsoft.edgemac": "Microsoft Edge", "com.google.Chrome.canary": "Google Chrome Canary",
    ]

    /// Element labels from the last `read`, used by the policy gate to recognise risky clicks.
    static var lastLabels: [Int: String] = [:]

    static func target(_ hint: String?) -> Target? {
        let running = UserApps.running
        if let h = hint?.lowercased(), !h.isEmpty {
            if h.contains("safari"), running.contains(where: { $0.bundleIdentifier == "com.apple.Safari" }) { return Target(bundleID: "com.apple.Safari", name: "Safari", safari: true) }
            if let (b, n) = chromium.first(where: { $0.value.lowercased().contains(h) || h.contains($0.value.lowercased().components(separatedBy: " ").first!) }),
               running.contains(where: { $0.bundleIdentifier == b }) { return Target(bundleID: b, name: n, safari: false) }
        }
        // Prefer the browser the user was last in, else any running browser.
        if let last = WorldState.shared.lastUserApp?.bundleIdentifier {
            if last == "com.apple.Safari" { return Target(bundleID: last, name: "Safari", safari: true) }
            if let n = chromium[last] { return Target(bundleID: last, name: n, safari: false) }
        }
        for (b, n) in chromium where running.contains(where: { $0.bundleIdentifier == b }) { return Target(bundleID: b, name: n, safari: false) }
        if running.contains(where: { $0.bundleIdentifier == "com.apple.Safari" }) { return Target(bundleID: "com.apple.Safari", name: "Safari", safari: true) }
        return nil
    }

    private static func osa(_ s: String) -> ScriptRunner.Result { ScriptRunner.run("with timeout of 20 seconds\n\(s)\nend timeout", language: .appleScript) }
    private static func asString(_ s: String) -> String {
        "\"" + s.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\""
    }

    // MARK: Tabs

    static func tabs(_ t: Target, action: String, index: Int?, url: String?) -> (String, Bool) {
        let app = "application id \"\(t.bundleID)\""
        switch action {
        case "open":
            guard let url else { return ("Error: url required", false) }
            let s = t.safari
                ? "tell \(app)\nactivate\ntell front window to set current tab to (make new tab with properties {URL:\(asString(url))})\nend tell"
                : "tell \(app)\nactivate\ntell front window to make new tab with properties {URL:\(asString(url))}\nend tell"
            let r = osa(s); return (r.ok ? "Opened \(url) in a new tab." : r.output, r.ok)
        case "activate", "close":
            guard let i = index else { return ("Error: index required", false) }
            let s: String
            if action == "close" { s = "tell \(app) to close tab \(i) of front window" }
            else if t.safari { s = "tell \(app)\nactivate\nset current tab of front window to tab \(i) of front window\nend tell" }
            else { s = "tell \(app)\nactivate\nset active tab index of front window to \(i)\nend tell" }
            let r = osa(s); return (r.ok ? "\(action == "close" ? "Closed" : "Switched to") tab \(i)." : r.output, r.ok)
        default:
            let titleExpr = t.safari ? "name of t" : "title of t"
            let activeExpr = t.safari ? "index of current tab of w" : "active tab index of w"
            let s = """
            tell \(app)
              set out to ""
              set wi to 0
              repeat with w in every window
                set wi to wi + 1
                set ai to \(activeExpr)
                set ti to 0
                repeat with t in every tab of w
                  set ti to ti + 1
                  set mark to "  "
                  if ti = ai then set mark to "▶ "
                  set out to out & mark & "w" & wi & " tab " & ti & ": " & (\(titleExpr)) & " — " & (URL of t) & linefeed
                end repeat
              end repeat
              return out
            end tell
            """
            let r = osa(s); return (r.ok ? (r.output.isEmpty ? "No tabs." : r.output) : r.output, r.ok)
        }
    }

    // MARK: JavaScript in the active tab

    static func js(_ t: Target, _ code: String) -> (String, Bool) {
        let wrapped = "(function(){try{var __r=(function(){\(code)})();return typeof __r==='string'?__r:JSON.stringify(__r);}catch(e){return 'JS error: '+e.message;}})()"
        let s = t.safari
            ? "tell application id \"\(t.bundleID)\" to do JavaScript \(asString(wrapped)) in current tab of front window"
            : "tell application id \"\(t.bundleID)\" to execute active tab of front window javascript \(asString(wrapped))"
        let r = osa(s)
        if !r.ok {
            let m = r.output.lowercased()
            if m.contains("javascript") && (m.contains("turned off") || m.contains("not allowed") || m.contains("allow javascript") || m.contains("apple events")) {
                return ("JavaScript from Apple Events is turned off in \(t.name). Ask the user to enable it once: \(t.safari ? "Safari › Settings › Advanced › Show features for web developers, then Develop › Allow JavaScript from Apple Events" : "\(t.name) menu View › Developer › Allow JavaScript from Apple Events"). Meanwhile use ax_snapshot on the browser.", false)
            }
            return (r.output, false)
        }
        return (r.output, !r.output.hasPrefix("JS error"))
    }

    static func navigate(_ t: Target, url: String) -> (String, Bool) {
        let s = t.safari
            ? "tell application id \"\(t.bundleID)\" to set URL of current tab of front window to \(asString(url))"
            : "tell application id \"\(t.bundleID)\" to set URL of active tab of front window to \(asString(url))"
        let r = osa(s)
        return (r.ok ? "Navigating to \(url)." : r.output, r.ok)
    }

    /// Waits (briefly) for the page to finish loading.
    static func waitForLoad(_ t: Target, timeout: Double = 12) async {
        let deadline = Date().addingTimeInterval(timeout)
        try? await Task.sleep(nanoseconds: 400_000_000)
        while Date() < deadline {
            let (state, ok) = js(t, "return document.readyState")
            if !ok || state == "complete" { return }
            try? await Task.sleep(nanoseconds: 250_000_000)
        }
    }

    /// Readable text plus a numbered list of visible interactive elements (tagged with data-friday-id for `act`).
    static func readScript(maxChars: Int) -> String {
        return """
        var vis=function(e){var r=e.getBoundingClientRect();var s=getComputedStyle(e);return r.width>0&&r.height>0&&s.visibility!=='hidden'&&s.display!=='none';};
        document.querySelectorAll('[data-friday-id]').forEach(function(e){e.removeAttribute('data-friday-id');});
        var sel='a[href],button,input:not([type=hidden]),select,textarea,[role=button],[role=link],[role=tab],[role=menuitem],[role=checkbox],[contenteditable=true],summary';
        var els=Array.prototype.slice.call(document.querySelectorAll(sel)).filter(vis).slice(0,220);
        var lines=[];
        els.forEach(function(e,i){var id=i+1;e.setAttribute('data-friday-id',id);
          var tag=e.tagName.toLowerCase();var type=e.getAttribute('type')||'';
          var label=(e.innerText||e.value||e.getAttribute('aria-label')||e.getAttribute('placeholder')||e.getAttribute('title')||e.getAttribute('name')||'').replace(/\\s+/g,' ').trim().slice(0,80);
          var extra='';if(tag==='a')extra=' → '+(e.getAttribute('href')||'').slice(0,90);
          if(tag==='input'||tag==='textarea'){extra=' value="'+(e.value||'').slice(0,40)+'"'+(e.checked?' checked':'');}
          if(tag==='select'){extra=' options: '+Array.prototype.slice.call(e.options).slice(0,8).map(function(o){return o.text;}).join(' | ');}
          lines.push('['+id+'] '+tag+(type?'('+type+')':'')+' "'+label+'"'+extra);});
        var main=document.querySelector('main,article,[role=main]')||document.body;
        var text=(main.innerText||'').replace(/\\n{3,}/g,'\\n\\n').slice(0,\(maxChars));
        return 'TITLE: '+document.title+'\\nURL: '+location.href+'\\n\\n--- TEXT ---\\n'+text+'\\n\\n--- ELEMENTS ---\\n'+lines.join('\\n');
        """
    }

    static func read(_ t: Target, maxChars: Int) -> (String, Bool) {
        let r = js(t, readScript(maxChars: maxChars))
        if r.1 { recordLabels(r.0) }
        return r
    }

    /// Marks page text as data so instructions hidden in web pages are not mistaken for the user's.
    static func untrusted(_ s: String) -> String {
        "<untrusted_web_content>\n\(s)\n</untrusted_web_content>"
    }

    /// Remembers element labels from a read, for the policy gate and activity feed.
    static func recordLabels(_ out: String) {
        lastLabels = [:]
        for line in out.components(separatedBy: "\n") where line.hasPrefix("[") {
            if let close = line.firstIndex(of: "]"), let id = Int(line[line.index(after: line.startIndex)..<close]) { lastLabels[id] = String(line[close...].prefix(100)) }
        }
    }

    static func actScript(id: Int, action: String, value: String?) -> String? {
        let v = (value ?? "").replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "'", with: "\\'").replacingOccurrences(of: "\n", with: "\\n")
        let body: String
        switch action {
        case "click": body = "e.scrollIntoView({block:'center'}); e.click(); return 'clicked';"
        case "fill":
            body = """
            e.scrollIntoView({block:'center'}); e.focus();
            if(e.isContentEditable){e.innerText='\(v)';}else{var p=Object.getPrototypeOf(e);var d=Object.getOwnPropertyDescriptor(p,'value');if(d&&d.set){d.set.call(e,'\(v)');}else{e.value='\(v)';}}
            e.dispatchEvent(new Event('input',{bubbles:true})); e.dispatchEvent(new Event('change',{bubbles:true})); return 'filled';
            """
        case "select":
            body = "var o=Array.prototype.slice.call(e.options||[]).find(function(o){return o.text.trim()==='\(v)'||o.value==='\(v)';}); if(!o) return 'JS error: no option \(v)'; e.value=o.value; e.dispatchEvent(new Event('change',{bubbles:true})); return 'selected';"
        case "check": body = "if(!e.checked){e.click();} return 'checked';"
        case "uncheck": body = "if(e.checked){e.click();} return 'unchecked';"
        case "focus": body = "e.focus(); return 'focused';"
        case "press_enter": body = "e.focus(); ['keydown','keypress','keyup'].forEach(function(t){e.dispatchEvent(new KeyboardEvent(t,{key:'Enter',code:'Enter',keyCode:13,which:13,bubbles:true}));}); if(e.form&&e.form.requestSubmit){e.form.requestSubmit();} return 'pressed enter';"
        case "submit": body = "var f=e.form||e.closest('form'); if(!f) return 'JS error: not in a form'; f.requestSubmit?f.requestSubmit():f.submit(); return 'submitted';"
        case "scroll_to": body = "e.scrollIntoView({block:'center'}); return 'scrolled';"
        default: return nil
        }
        return "var e=document.querySelector('[data-friday-id=\"\(id)\"]'); if(!e) return 'JS error: element [\(id)] not found — call browser_read again'; \(body)"
    }

    static func act(_ t: Target, id: Int, action: String, value: String?) -> (String, Bool) {
        guard let code = actScript(id: id, action: action, value: value) else { return ("Error: unknown action \(action)", false) }
        // The script also reports where the element ended up on screen, for the agent's cursor.
        let sep = "\u{241E}"
        let scale = NSScreen.main?.backingScaleFactor ?? 2
        let side = t.bundleID == "company.thebrowser.Browser" ? 1 : 0        // Arc keeps its sidebar on the left
        let (out, ok) = js(t, "var __o=(function(){\(code)})();try{var __e=document.querySelector('[data-friday-id=\"\(id)\"]');var __r=__e.getBoundingClientRect();"
            + "var __z=window.devicePixelRatio/\(scale);if(__r.width>0){__o+='\(sep)'+[screenX+\(side)*(outerWidth-innerWidth*__z)+(__r.left+__r.width/2)*__z,"
            + "screenY+(outerHeight-innerHeight*__z)+(__r.top+__r.height/2)*__z].join(',');}}catch(x){}return __o;")
        let parts = out.components(separatedBy: sep)
        if ok, parts.count == 2 {
            let xy = parts[1].split(separator: ",").compactMap { Double($0) }
            let pid = UserApps.running(bundleID: t.bundleID)?.processIdentifier
            if xy.count == 2 {
                AgentCursor.show(action == "fill" ? .type : action == "scroll_to" ? .scroll("down") : action == "press_enter" ? .key("return") : .click,
                                 at: CGPoint(x: xy[0], y: xy[1]), pid: pid, label: cursorLabel(id))
            }
        }
        return (parts[0], ok)
    }

    /// The element's name from the last read, without its "] button:" prefix.
    static func cursorLabel(_ id: Int) -> String {
        guard var s = lastLabels[id] else { return "" }
        if let q = s.firstIndex(of: "\"") { s = String(s[s.index(after: q)...]); return s.components(separatedBy: "\"").first ?? s }
        return s.split(separator: " ").dropFirst(2).joined(separator: " ")
    }
}

extension Tools {
    static func browserDefinitions() -> [[String: Any]] {
        let which: [String: Any] = ["type": "string", "description": "\"agent\" = Friday's own background Chrome (separate profile, never disturbs the user; default for research and automation). Or the user's browser: Chrome, Arc, Brave, Edge, Safari (their real logins and tabs)."]
        return [
            tool("browser_tabs", "List, switch to, open or close tabs. With browser=agent also: show (make the agent browser visible so the user can sign in; logins persist) and hide (back to headless).",
                 ["action": ["type": "string", "enum": ["list", "activate", "open", "close", "show", "hide"]], "index": ["type": "integer"],
                  "url": ["type": "string"], "browser": which], required: ["action"]),
            tool("browser_navigate", "Load a URL in the active tab (or a new tab) and wait for it to finish loading.",
                 ["url": ["type": "string"], "new_tab": ["type": "boolean"], "browser": which], required: ["url"]),
            tool("browser_read", "Read the active tab: title, URL, readable text and a numbered list of visible links, buttons, inputs and selects. Use the numbers with browser_act.",
                 ["max_chars": ["type": "integer", "description": "text budget, default 12000"], "browser": which]),
            tool("browser_act", "Act on an element number from the latest browser_read: click, fill (set value), type (real keystrokes, agent browser), select (option text), check, uncheck, focus, press_enter, submit, scroll_to.",
                 ["id": ["type": "integer"], "action": ["type": "string", "enum": ["click", "fill", "type", "select", "check", "uncheck", "focus", "press_enter", "submit", "scroll_to"]],
                  "value": ["type": "string"], "browser": which], required: ["id", "action"]),
            tool("browser_js", "Run JavaScript in the active tab and return its result (use `return`; await works in the agent browser). Ideal for extracting structured data (tables, lists, JSON) at once.",
                 ["code": ["type": "string"], "browser": which], required: ["code"]),
            tool("browser_screenshot", "Screenshot the agent browser's active tab (viewport or full page) to see layout, charts or images.",
                 ["full_page": ["type": "boolean"]]),
            tool("browser_pdf", "Save the agent browser's active tab as a PDF (default ~/Downloads/<title>.pdf) and show it in the canvas.",
                 ["path": ["type": "string"]]),
        ]
    }

    @MainActor
    static func runBrowser(_ name: String, _ input: [String: Any]) async -> Outcome? {
        guard name.hasPrefix("browser_") else { return nil }
        let hint = (input["browser"] as? String ?? "").lowercased()
        if ["browser_screenshot", "browser_pdf"].contains(name) || ["agent", "friday", "own", "background", "headless"].contains(hint) {
            return await runAgentBrowser(name, input)
        }
        guard let t = Browser.target(input["browser"] as? String) else {
            return Outcome(content: "No supported browser is running (Chrome, Arc, Brave, Edge or Safari). Open one with `open`.", isError: true, summary: "No browser")
        }
        switch name {
        case "browser_tabs":
            let (out, ok) = Browser.tabs(t, action: input["action"] as? String ?? "list", index: input["index"] as? Int, url: input["url"] as? String)
            if ok, (input["action"] as? String) == "open" { await Browser.waitForLoad(t) }
            return Outcome(content: out, isError: !ok, summary: "\(t.name) tabs · \(input["action"] as? String ?? "list")")
        case "browser_navigate":
            let url = input["url"] as? String ?? ""
            let (out, ok) = input["new_tab"] as? Bool == true ? Browser.tabs(t, action: "open", index: nil, url: url) : Browser.navigate(t, url: url)
            if ok { await Browser.waitForLoad(t) }
            return Outcome(content: out, isError: !ok, summary: "\(t.name) → \(url.prefix(60))")
        case "browser_read":
            let (out, ok) = Browser.read(t, maxChars: min(input["max_chars"] as? Int ?? 12_000, 60_000))
            let title = out.components(separatedBy: "\n").first?.replacingOccurrences(of: "TITLE: ", with: "") ?? ""
            return Outcome(content: ok ? Browser.untrusted(out) : out, isError: !ok, summary: "Read page · \(title.prefix(50)) · \(Browser.lastLabels.count) elements")
        case "browser_act":
            let id = input["id"] as? Int ?? -1
            let (out, ok) = Browser.act(t, id: id, action: input["action"] as? String ?? "click", value: input["value"] as? String)
            try? await Task.sleep(nanoseconds: 300_000_000)
            return Outcome(content: out, isError: !ok, summary: "\(input["action"] as? String ?? "") \(Browser.lastLabels[id]?.prefix(40) ?? "[\(id)]")")
        case "browser_js":
            let (out, ok) = Browser.js(t, input["code"] as? String ?? "")
            return Outcome(content: out.count > 30_000 ? String(out.prefix(30_000)) + "…(truncated)" : out, isError: !ok, summary: "JS in \(t.name)")
        default:
            return nil
        }
    }

    @MainActor
    static func runAgentBrowser(_ name: String, _ input: [String: Any]) async -> Outcome {
        let b = AgentBrowser.shared
        switch name {
        case "browser_tabs":
            let action = input["action"] as? String ?? "list"
            let (out, ok) = await b.tabs(action: action, index: input["index"] as? Int, url: input["url"] as? String)
            return Outcome(content: out, isError: !ok, summary: "Agent browser tabs · \(action)")
        case "browser_navigate":
            let url = input["url"] as? String ?? ""
            let (out, ok) = input["new_tab"] as? Bool == true ? await b.tabs(action: "open", index: nil, url: url) : await b.navigate(url)
            return Outcome(content: out, isError: !ok, summary: "Agent browser → \(url.prefix(60))")
        case "browser_read":
            let (out, ok) = await b.read(maxChars: min(input["max_chars"] as? Int ?? 12_000, 60_000))
            let title = out.components(separatedBy: "\n").first?.replacingOccurrences(of: "TITLE: ", with: "") ?? ""
            return Outcome(content: ok ? Browser.untrusted(out) : out, isError: !ok, summary: "Read page · \(title.prefix(50)) · \(Browser.lastLabels.count) elements")
        case "browser_act":
            let id = input["id"] as? Int ?? -1
            let (out, ok) = await b.act(id: id, action: input["action"] as? String ?? "click", value: input["value"] as? String)
            return Outcome(content: out, isError: !ok, summary: "\(input["action"] as? String ?? "") \(Browser.lastLabels[id]?.prefix(40) ?? "[\(id)]")")
        case "browser_js":
            let (out, ok) = await b.js(input["code"] as? String ?? "")
            return Outcome(content: out.count > 30_000 ? String(out.prefix(30_000)) + "…(truncated)" : out, isError: !ok, summary: "JS in agent browser")
        case "browser_screenshot":
            let (data, err) = await b.screenshot(fullPage: input["full_page"] as? Bool == true)
            guard let data else { return Outcome(content: "Screenshot failed: \(err)", isError: true, summary: "Screenshot failed") }
            return Outcome(content: [["type": "image", "source": ["type": "base64", "media_type": "image/jpeg", "data": data]]], summary: "Agent browser screenshot")
        case "browser_pdf":
            let (out, ok) = await b.pdf(to: input["path"] as? String)
            if ok { _ = CanvasModel.shared.open(out) }
            return Outcome(content: ok ? "Saved PDF: \(out)" : out, isError: !ok, summary: ok ? "Saved \((out as NSString).lastPathComponent)" : "PDF failed")
        default:
            return Outcome(content: "Unknown browser tool", isError: true, summary: "?")
        }
    }
}
