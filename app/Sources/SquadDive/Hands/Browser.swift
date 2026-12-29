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
    private static var nextID = 1
    /// An element keeps its number for as long as this app runs, so one agent's read leaves the numbers another works with.
    private static let run = String(ProcessInfo.processInfo.processIdentifier)

    static func target(_ hint: String?) -> Target? {
        let running = UserApps.running.filter { PrivateApps.refusal($0) == nil }
        if let h = hint?.lowercased(), !h.isEmpty {
            if h.contains("safari"), running.contains(where: { $0.bundleIdentifier == "com.apple.Safari" }) { return Target(bundleID: "com.apple.Safari", name: "Safari", safari: true) }
            if let (b, n) = chromium.first(where: { $0.value.lowercased().contains(h) || h.contains($0.value.lowercased().components(separatedBy: " ").first!) }),
               running.contains(where: { $0.bundleIdentifier == b }) { return Target(bundleID: b, name: n, safari: false) }
        }
        // Prefer the browser the user was last in, else any running browser.
        if let last = WorldState.shared.lastUserApp?.bundleIdentifier, !PrivateApps.isPrivate(last) {
            if last == "com.apple.Safari" { return Target(bundleID: last, name: "Safari", safari: true) }
            if let n = chromium[last] { return Target(bundleID: last, name: n, safari: false) }
        }
        for (b, n) in chromium where running.contains(where: { $0.bundleIdentifier == b }) { return Target(bundleID: b, name: n, safari: false) }
        if running.contains(where: { $0.bundleIdentifier == "com.apple.Safari" }) { return Target(bundleID: "com.apple.Safari", name: "Safari", safari: true) }
        return nil
    }

    /// Beside the main thread: a browser that is busy or shows a dialog can take its time to answer.
    private static func osa(_ s: String) async -> ScriptRunner.Result { await ScriptRunner.runApart("with timeout of 20 seconds\n\(s)\nend timeout", language: .appleScript, timeout: 25) }
    private static func asString(_ s: String) -> String {
        "\"" + s.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\""
    }

    // MARK: Tabs

    struct Listed { let tab: HeldTabs.Tab; let title: String; let active: Bool; let window: Int }

    private static func app(_ t: Target) -> String { "application id \"\(t.bundleID)\"" }
    /// Arc's ids are text, the others' are numbers.
    private static func quoted(_ id: String) -> String { Int(id) == nil ? asString(id) : id }
    private static func ref(_ tab: HeldTabs.Tab, _ t: Target) -> String {
        "tab \(t.safari ? "" : "id ")\(quoted(tab.tab)) of window id \(quoted(tab.window))"
    }

    /// Every tab of every window. Fields and rows are split by characters titles don't contain. The windows are named by their
    /// ids first: counted by their place, one would be left out when the user goes to another meanwhile. A tab that won't say
    /// its title or address is still listed, and a window that won't say anything is counted in `missed`.
    private static func all(_ t: Target) async -> (tabs: [Listed], missed: Int, error: String?) {
        let r = await osa(listScript(t))
        guard r.ok else { return ([], 0, r.output) }
        let rows = parse(r.output)
        return (rows.filter { !$0.tab.tab.isEmpty }, rows.count { $0.tab.tab.isEmpty }, nil)
    }

    static func listScript(_ t: Target) -> String {
        """
        tell \(app(t))
          set f to character id 31
          set out to ""
          repeat with wi in (get id of every window)
            set wi to contents of wi
            set ai to ""
            set n to 0
            try
              set ai to \(t.safari ? "index of current tab of window id wi" : "id of active tab of window id wi")
            end try
            try
              set n to count tabs of window id wi
            end try
            set got to 0
            repeat with i from 1 to n
              try
                set ti to \(t.safari ? "i" : "id of tab i of window id wi")
                set u to ""
                set nm to ""
                try
                  set u to URL of tab i of window id wi
                end try
                try
                  set nm to \(t.safari ? "name" : "title") of tab i of window id wi
                end try
                set out to out & wi & f & ti & f & (ti = ai) & f & u & f & nm & (character id 30)
                set got to got + 1
              end try
            end repeat
            if got = 0 and (n > 0 or ai is not "") then set out to out & wi & f & "" & f & false & f & "" & f & "" & (character id 30)
          end repeat
          return out
        end tell
        """
    }

    nonisolated static func parse(_ out: String) -> [Listed] {
        let rows = out.components(separatedBy: "\u{1E}").map { $0.components(separatedBy: "\u{1F}") }.filter { $0.count >= 5 }
        let windows = rows.reduce(into: [String]()) { if !$0.contains($1[0]) { $0.append($1[0]) } }
        return rows.map { f in
            Listed(tab: .init(window: f[0], tab: f[1], url: f[3] == "missing value" ? "" : f[3], count: rows.filter { $0[0] == f[0] }.count),
                   title: f[4...].joined(separator: " "), active: f[2] == "true", window: (windows.firstIndex(of: f[0]) ?? 0) + 1)
        }
    }

    /// The tab this agent works in: the one it holds, else the one showing in the window it's in, else the front one.
    static func current(_ t: Target) async -> (HeldTabs.Tab?, String) {
        if let h = HeldTabs.get(t.bundleID) {
            let r = await osa("tell \(app(t)) to get \"\" & (URL of \(ref(h, t))) & (character id 31) & (count tabs of window id \(quoted(h.window)))")
            let f = r.output.components(separatedBy: "\u{1F}")
            if r.ok, f.count == 2, !t.safari || f[0] == h.url || Int(f[1]) == h.count {
                var now = h; now.url = f[0]; now.count = Int(f[1]) ?? h.count
                HeldTabs.set(t.bundleID, now)
                return (now, "")
            }
            // Dragged to another window, or closed.
            let tabs = await all(t)
            if let e = tabs.error { return (nil, e) }
            if let moved = HeldTabs.find(h, in: tabs.tabs.map(\.tab), stableIDs: !t.safari) { HeldTabs.set(t.bundleID, moved); return (moved, "") }
            HeldTabs.set(t.bundleID, nil)
            return (nil, "Error: your tab (\(AppWindows.shortPage(h.url))) was closed, so nothing was done. List the tabs and pick one with tab, or open the page again.")
        }
        let r = await osa("""
        tell \(app(t))
          set f to character id 31
          set w to front window
          return "" & (id of w) & f & (\(t.safari ? "index of current tab" : "id of active tab") of w) & f & (URL of \(t.safari ? "current" : "active") tab of w) & f & (count tabs of w)
        end tell
        """)
        let f = r.output.components(separatedBy: "\u{1F}")
        guard r.ok, f.count == 4 else { return (nil, r.ok ? "Error: \(t.name) has no open tab." : r.output) }
        var tab = HeldTabs.Tab(window: f[0], tab: f[1], url: f[2], count: Int(f[3]) ?? 0)
        // The agent may already be in one of the browser's windows with act or ax_snapshot: read that one's page.
        if let pid = UserApps.running(bundleID: t.bundleID)?.processIdentifier, let w = HeldWindows.get(pid), let page = AppWindows.page(w.id, pid: pid),
           page != tab.url, let mine = await all(t).tabs.first(where: { $0.active && $0.tab.url == page }) { tab = mine.tab }
        HeldTabs.set(t.bundleID, tab)
        return (tab, "")
    }

    /// Works in a tab from this agent's last list from now on, without switching the user's view to it.
    static func choose(_ t: Target, _ number: Int) async -> String? {
        let l = HeldTabs.list(t.bundleID)
        guard l.indices.contains(number - 1) else { return "Error: no tab \(number) in your last list. Use browser_tabs list first." }
        HeldTabs.set(t.bundleID, l[number - 1])
        let (tab, e) = await current(t)
        return tab == nil ? e : nil
    }

    static func tabs(_ t: Target, action: String, index: Int?, url: String?) async -> (String, Bool) {
        switch action {
        case "open":
            guard let url else { return ("Error: url required", false) }
            // While the user works, the tab opens behind what they are in, and their window keeps showing the page it showed.
            let behind = Front.isTheirs, arc = t.bundleID == "company.thebrowser.Browser"
            let s = t.safari
                ? "tell \(app(t))\n\(behind ? "" : "activate\n")if (count windows) = 0 then make new document\ntell front window\n\(behind ? "make" : "set current tab to (make") new tab with properties {URL:\(asString(url))}\(behind ? "" : ")")\nreturn (id as text) & (character id 31) & (index of current tab) & (character id 31) & (count tabs)\nend tell\nend tell"
                : "tell \(app(t))\n\(behind ? "" : "activate\n")if (count windows) = 0 then make new window\ntell front window\n\(behind && !arc ? "set was to active tab index\n" : "")set n to make new tab with properties {URL:\(asString(url))}\n\(behind && !arc ? "set active tab index to was\n" : "")return (id as text) & (character id 31) & (id of n) & (character id 31) & (count tabs)\nend tell\nend tell"
            var r = ScriptRunner.Result(ok: false, output: "", ms: 0)
            await Front.keep({ $0.bundleIdentifier == t.bundleID }) { r = await osa(s) }
            let f = r.output.components(separatedBy: "\u{1F}")
            HeldTabs.set(t.bundleID, r.ok && f.count == 3 ? .init(window: f[0], tab: f[1], url: url, count: Int(f[2]) ?? 0) : nil)
            return (r.ok ? "Opened \(url) in a new tab, where you are now.\(behind ? " The user is working, so it opened behind what they are in." : "")" : r.output, r.ok)
        case "activate", "close":
            guard let i = index else { return ("Error: index required", false) }
            let before = HeldTabs.get(t.bundleID)
            if let e = await choose(t, i) { HeldTabs.set(t.bundleID, before); return (e, false) }
            guard let tab = HeldTabs.get(t.bundleID) else { return ("Error: no tab \(i)", false) }
            if action == "close" {
                let r = await osa("tell \(app(t)) to close \(ref(tab, t))")
                // Safari's tabs after it just moved up one: those numbers no longer hold.
                if t.safari { HeldTabs.setList(t.bundleID, []) }
                HeldTabs.set(t.bundleID, before?.tab == tab.tab && before?.window == tab.window ? nil : before)
                return (r.ok ? "Closed tab \(i) (\(AppWindows.shortPage(tab.url)))." : r.output, r.ok)
            }
            let show = t.safari ? "set current tab of window id \(tab.window) to \(ref(tab, t))"
                : t.bundleID == "company.thebrowser.Browser" ? "tell \(ref(tab, t)) to select"
                : "set n to 0\nrepeat with x in tabs of window id \(quoted(tab.window))\nset n to n + 1\nif (id of x as text) is \(asString(tab.tab)) then exit repeat\nend repeat\nset active tab index of window id \(quoted(tab.window)) to n"
            let raise = t.bundleID == "company.thebrowser.Browser" ? "" : "\nset index of window id \(quoted(tab.window)) to 1"
            let r = await osa("tell \(app(t))\n\(show)\(Front.isTheirs ? "" : raise + "\nactivate")\nend tell")
            return (r.ok ? "Switched to tab \(i) (\(AppWindows.shortPage(tab.url)))." : r.output, r.ok)
        default:
            let (tabs, missed, e) = await all(t)
            if let e { return (e, false) }
            let more = missed == 0 ? "" : "\n(\(missed == 1 ? "One more window" : "\(missed) more windows") didn't answer.)"
            guard !tabs.isEmpty else { return ("No tabs." + more, true) }
            HeldTabs.setList(t.bundleID, tabs.map(\.tab))
            let mine = HeldTabs.get(t.bundleID)
            let lines = tabs.enumerated().map { i, x in
                "\(x.active ? "▶" : " ") tab \(i + 1): \(x.title) — \(x.tab.url)\(x.tab.tab == mine?.tab && x.tab.window == mine?.window ? "  (you are here)" : "")"
            }
            let several = Set(tabs.map(\.window)).count > 1
            return ((several ? tabs.indices.map { (i: Int) in (i == 0 || tabs[i].window != tabs[i - 1].window ? "window \(tabs[i].window):\n" : "") + lines[i] }.joined(separator: "\n")
                            : lines.joined(separator: "\n")) + more, true)
        }
    }

    // MARK: JavaScript in the agent's tab

    static func js(_ t: Target, _ code: String) async -> (String, Bool) {
        let wrapped = "(function(){try{var __r=(function(){\(code)})();return typeof __r==='string'?__r:JSON.stringify(__r);}catch(e){return 'JS error: '+e.message;}})()"
        let (tab, why) = await current(t)
        guard let tab else { return (why, false) }
        let s = t.safari
            ? "tell \(app(t)) to do JavaScript \(asString(wrapped)) in \(ref(tab, t))"
            : "tell \(app(t)) to execute \(ref(tab, t)) javascript \(asString(wrapped))"
        let r = await osa(s)
        if !r.ok {
            let m = r.output.lowercased()
            if m.contains("javascript") && (m.contains("turned off") || m.contains("not allowed") || m.contains("allow javascript") || m.contains("apple events")) {
                return ("JavaScript from Apple Events is turned off in \(t.name). Ask the user to enable it once: \(t.safari ? "Safari › Settings › Advanced › Show features for web developers, then Develop › Allow JavaScript from Apple Events" : "\(t.name) menu View › Developer › Allow JavaScript from Apple Events"). Meanwhile use ax_snapshot on the browser.", false)
            }
            return (r.output, false)
        }
        return (r.output, !r.output.hasPrefix("JS error"))
    }

    static func navigate(_ t: Target, url: String) async -> (String, Bool) {
        let (tab, why) = await current(t)
        guard let tab else { return (why, false) }
        let r = await osa("tell \(app(t)) to set URL of \(ref(tab, t)) to \(asString(url))")
        return (r.ok ? "Navigating to \(url)." : r.output, r.ok)
    }

    /// Waits (briefly) for the page to finish loading.
    static func waitForLoad(_ t: Target, timeout: Double = 12) async {
        let deadline = Date().addingTimeInterval(timeout)
        try? await Task.sleep(nanoseconds: 400_000_000)
        while Date() < deadline, !Task.isCancelled {
            let (state, ok) = await js(t, "return document.readyState")
            if !ok || state == "complete" { return }
            try? await Task.sleep(nanoseconds: 250_000_000)
        }
    }

    /// Readable text plus a numbered list of visible interactive elements (tagged with data-squaddive-id for `act`).
    /// The numbers carry on from earlier reads, so one from an old page, or from another agent's read, matches nothing.
    static func readScript(maxChars: Int) -> String {
        let from = nextID; nextID += 220
        return """
        \(isPassword)
        var vis=function(e){var r=e.getBoundingClientRect();var s=getComputedStyle(e);return r.width>0&&r.height>0&&s.visibility!=='hidden'&&s.display!=='none';};
        var sel='a[href],button,input:not([type=hidden]),select,textarea,[role=button],[role=link],[role=tab],[role=menuitem],[role=checkbox],[contenteditable=true],summary';
        var els=Array.prototype.slice.call(document.querySelectorAll(sel)).filter(vis).slice(0,220);
        var lines=[];
        els.forEach(function(e,i){var id=i+\(from),had=e.getAttribute('data-squaddive-id');
          if(had&&e.getAttribute('data-squaddive-run')==='\(run)')id=+had;
          else{e.setAttribute('data-squaddive-id',id);e.setAttribute('data-squaddive-run','\(run)');}
          var tag=e.tagName.toLowerCase();var type=e.getAttribute('type')||'';
          var secret=pw(e);
          var label=(e.innerText||(secret?'':e.value)||e.getAttribute('aria-label')||e.getAttribute('placeholder')||e.getAttribute('title')||e.getAttribute('name')||'').replace(/\\s+/g,' ').trim().slice(0,80);
          var extra='';if(tag==='a')extra=' → '+(e.getAttribute('href')||'').slice(0,90);
          if(secret)extra=e.value?' (password, filled in)':' (password, empty)';
          else if(tag==='input'||tag==='textarea'){extra=' value="'+(e.value||'').slice(0,40)+'"'+(e.checked?' checked':'');}
          if(tag==='select'){extra=' options: '+Array.prototype.slice.call(e.options).slice(0,8).map(function(o){return o.text;}).join(' | ');}
          lines.push('['+id+'] '+tag+(type?'('+type+')':'')+' "'+label+'"'+extra);});
        var main=document.querySelector('main,article,[role=main]')||document.body;
        var text=(main.innerText||'').replace(/\\n{3,}/g,'\\n\\n').slice(0,\(maxChars));
        return 'TITLE: '+document.title+'\\nURL: '+location.href+'\\n\\n--- TEXT ---\\n'+text+'\\n\\n--- ELEMENTS ---\\n'+lines.join('\\n');
        """
    }

    /// Whether an input holds a password. One seen as a password field stays one when the page's "show" button turns it
    /// into plain text.
    static let isPassword = """
    var pw=function(e){if(e.tagName!=='INPUT')return false;
      if(e.type==='password')e.setAttribute('data-squaddive-secret','');
      return e.hasAttribute('data-squaddive-secret')||/(current|new)-password/.test(e.getAttribute('autocomplete')||'');};
    """

    /// An agent's own JavaScript, with the page's passwords taken out of what it returns. Code that disguises one first
    /// (spells it backwards, encodes it) still gets it through.
    static func withoutPasswords(_ code: String, awaits: Bool) -> String {
        """
        \(isPassword)
        var __values=function(){var out=[],docs=[document];
          Array.prototype.forEach.call(document.querySelectorAll('iframe'),function(f){try{if(f.contentDocument)docs.push(f.contentDocument);}catch(x){}});
          docs.forEach(function(d){Array.prototype.forEach.call(d.querySelectorAll('input'),function(e){if(pw(e)&&e.value.length>3)out.push(e.value);});});return out;};
        var __seen=__values(),__out,__err;
        try{__out=\(awaits ? "await (async " : "(")function(){\(code)\n})();if(typeof __out!=='string')__out=JSON.stringify(__out);}catch(e){__err=String(e&&e.message||e);}
        var __s=__err===undefined?__out:__err;
        if(__s!==undefined)__seen.concat(__values()).forEach(function(v){[v,JSON.stringify(v).slice(1,-1)].forEach(function(x){__s=__s.split(x).join('[password hidden]');});});
        if(__err!==undefined)throw new Error(__s);
        return __s;
        """
    }

    static func read(_ t: Target, maxChars: Int) async -> (String, Bool) {
        let r = await js(t, readScript(maxChars: maxChars))
        if r.1 { recordLabels(r.0) }
        return r
    }

    /// Marks page text as data so instructions hidden in web pages are not mistaken for the user's.
    static func untrusted(_ s: String) -> String {
        "<untrusted_web_content>\n\(s)\n</untrusted_web_content>"
    }

    static func elementCount(_ out: String) -> Int { out.components(separatedBy: "\n").filter { $0.hasPrefix("[") }.count }

    /// Remembers element labels from a read, for the policy gate and activity feed.
    static func recordLabels(_ out: String) {
        // Enough for the last few reads of every agent.
        if lastLabels.count > 3000 { lastLabels = lastLabels.filter { $0.key > nextID - 1500 } }
        for line in out.components(separatedBy: "\n") where line.hasPrefix("[") {
            if let close = line.firstIndex(of: "]"), let id = Int(line[line.index(after: line.startIndex)..<close]) { lastLabels[id] = String(line[close...].prefix(100)) }
        }
    }

    static func actScript(id: Int, action: String, value: String?, fromVault: Bool = false) -> String? {
        let v = (value ?? "").replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "'", with: "\\'").replacingOccurrences(of: "\n", with: "\\n")
        let body: String
        switch action {
        case "click": body = "e.scrollIntoView({block:'center'}); e.click(); return 'clicked';"
        case "fill":
            body = (fromVault ? "" : "if(e.type==='password') return 'JS error: \(OffLimits.passwordError)';") + """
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
        // Only finds it, for the cursor of a dry run.
        case "locate": body = "return 'found';"
        case "scroll_to": body = "e.scrollIntoView({block:'center'}); return 'scrolled';"
        default: return nil
        }
        return "var e=document.querySelector('[data-squaddive-id=\"\(id)\"]'); if(!e) return 'JS error: element [\(id)] not found — call browser_read again'; \(body)"
    }

    static func act(_ t: Target, id: Int, action: String, value: String?, onlyOn host: String? = nil) async -> (String, Bool) {
        guard var code = actScript(id: id, action: action, value: value, fromVault: host != nil) else { return ("Error: unknown action \(action)", false) }
        // The page may have moved on since its address was checked.
        if let host { code = "if(location.host!==" + (String(data: try! JSONEncoder().encode(host), encoding: .utf8) ?? "''") + ") return 'JS error: the page changed'; " + code }
        // The script also reports where the element ended up on screen, for the agent's cursor.
        let sep = "\u{241E}"
        let scale = NSScreen.main?.backingScaleFactor ?? 2
        let side = t.bundleID == "company.thebrowser.Browser" ? 1 : 0        // Arc keeps its sidebar on the left
        let (out, ok) = await js(t, "var __o=(function(){\(code)})();try{var __e=document.querySelector('[data-squaddive-id=\"\(id)\"]');var __r=__e.getBoundingClientRect();"
            + "var __z=window.devicePixelRatio/\(scale);if(__r.width>0){__o+='\(sep)'+[screenX+\(side)*(outerWidth-innerWidth*__z)+(__r.left+__r.width/2)*__z,"
            + "screenY+(outerHeight-innerHeight*__z)+(__r.top+__r.height/2)*__z].join(',');}}catch(x){}return __o;")
        let parts = out.components(separatedBy: sep)
        if ok, parts.count == 2 {
            let xy = parts[1].split(separator: ",").compactMap { Double($0) }
            let pid = UserApps.running(bundleID: t.bundleID)?.processIdentifier
            if xy.count == 2 {
                AgentCursor.show(action == "locate" ? .point : action == "fill" ? .type : action == "scroll_to" ? .scroll("down") : action == "press_enter" ? .key("return") : .click,
                                 at: CGPoint(x: xy[0], y: xy[1]), pid: pid, label: action == "locate" ? value ?? "" : cursorLabel(id))
            }
        }
        return (parts[0], ok)
    }

    /// The element's name from the last read, without its "] button:" prefix.
    /// What was done on a page, for the activity feed: "Clicked Go", "Filled in From".
    nonisolated static func did(_ action: String, _ label: String) -> String {
        let done = ["click": "Clicked", "fill": "Filled in", "type": "Typed in", "select": "Chose in", "check": "Ticked", "uncheck": "Unticked", "focus": "Went to", "press_enter": "Pressed Return in", "submit": "Sent", "scroll_to": "Scrolled to", "locate": "Found"][action] ?? action.capitalized
        return label.isEmpty ? "\(done) something on the page" : "\(done) \(label.prefix(40))"
    }

    /// The site of an address, as people say it: "openstreetmap.org".
    nonisolated static func site(_ url: String) -> String {
        guard let h = URL(string: url)?.host() else { return String(url.prefix(60)) }
        return h.hasPrefix("www.") ? String(h.dropFirst(4)) : h
    }

    static func cursorLabel(_ id: Int) -> String {
        guard var s = lastLabels[id] else { return "" }
        if let q = s.firstIndex(of: "\"") { s = String(s[s.index(after: q)...]); return s.components(separatedBy: "\"").first ?? s }
        return s.split(separator: " ").dropFirst(2).joined(separator: " ")
    }
}

extension Tools {
    static func browserDefinitions() -> [[String: Any]] {
        let tab: [String: Any] = ["type": "integer", "description": "user's browser: work in this tab from your last browser_tabs list from now on, without switching the user's view to it"]
        let which: [String: Any] = ["type": "string", "description": "\"agent\" = SquadDive's own background Chrome (separate profile, never disturbs the user; default for research and automation). Or the user's browser: Chrome, Arc, Brave, Edge, Safari (their real logins and tabs)."]
        return [
            tool("browser_tabs", "List, switch to, open or close tabs. The list covers every window; its numbers stay with those tabs until you list again. You keep working in the tab you first use until you open or pick another, whatever the user switches to. With browser=agent also: show (make the agent browser visible so the user can sign in; logins persist) and hide (back to headless).",
                 ["action": ["type": "string", "enum": ["list", "activate", "open", "close", "show", "hide"]], "index": ["type": "integer"],
                  "url": ["type": "string"], "browser": which], required: ["action"]),
            tool("browser_navigate", "Load a URL in your tab (or a new tab) and wait for it to finish loading.",
                 ["url": ["type": "string"], "new_tab": ["type": "boolean"], "tab": tab, "browser": which], required: ["url"]),
            tool("browser_read", "Read your tab: title, URL, readable text and a numbered list of visible links, buttons, inputs and selects. Use the numbers with browser_act.",
                 ["max_chars": ["type": "integer", "description": "text budget, default 12000"], "tab": tab, "browser": which]),
            tool("browser_act", "Act on an element number from the latest browser_read: click, fill (set value), type (real keystrokes, agent browser), select (option text), check, uncheck, focus, press_enter, submit, scroll_to. For a place on the page that has no number, click_at (agent browser) with value \"x,y\", in the page's own pixels from the top left of what is in view; id is then 0.",
                 ["id": ["type": "integer"], "action": ["type": "string", "enum": ["click", "fill", "type", "select", "check", "uncheck", "focus", "press_enter", "submit", "scroll_to", "click_at"]],
                  "value": ["type": "string"], "browser": which], required: ["id", "action"]),
            tool("browser_js", "Run JavaScript in your tab and return its result (use `return`; await works in the agent browser). Ideal for extracting structured data (tables, lists, JSON) at once.",
                 ["code": ["type": "string"], "tab": tab, "browser": which], required: ["code"]),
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
        if ["browser_screenshot", "browser_pdf"].contains(name) || ["agent", "squaddive", "own", "background", "headless"].contains(hint) {
            return await runAgentBrowser(name, input)
        }
        guard let t = Browser.target(input["browser"] as? String) else {
            return Outcome(content: "No supported browser is running (Chrome, Arc, Brave, Edge or Safari). Open one with `open`.", isError: true, summary: "No browser")
        }
        if name != "browser_tabs", let n = input["tab"] as? Int, let e = await Browser.choose(t, n) {
            return Outcome(content: e, isError: true, summary: "No tab \(n)")
        }
        switch name {
        case "browser_tabs":
            let (out, ok) = await Browser.tabs(t, action: input["action"] as? String ?? "list", index: input["index"] as? Int, url: input["url"] as? String)
            if ok, (input["action"] as? String) == "open" { await Browser.waitForLoad(t) }
            return Outcome(content: out, isError: !ok, summary: "\(t.name) tabs · \(input["action"] as? String ?? "list")")
        case "browser_navigate":
            let url = input["url"] as? String ?? ""
            let (out, ok) = input["new_tab"] as? Bool == true ? await Browser.tabs(t, action: "open", index: nil, url: url) : await Browser.navigate(t, url: url)
            if ok { await Browser.waitForLoad(t) }
            return Outcome(content: out, isError: !ok, summary: "\(ok ? "Opened" : "Couldn't open") \(Browser.site(url)) in \(t.name)")
        case "browser_read":
            let (out, ok) = await Browser.read(t, maxChars: min(input["max_chars"] as? Int ?? 12_000, 60_000))
            let title = out.components(separatedBy: "\n").first?.replacingOccurrences(of: "TITLE: ", with: "") ?? ""
            return Outcome(content: ok ? Browser.untrusted(out) : out, isError: !ok, summary: "Read \(title.isEmpty ? "the page" : String(title.prefix(50)))")
        case "browser_act":
            let id = input["id"] as? Int ?? -1
            let (out, ok) = await clicking(input, id) { await Browser.act(t, id: id, action: input["action"] as? String ?? "click", value: input["value"] as? String) }
            try? await Task.sleep(nanoseconds: 300_000_000)
            return Outcome(content: out, isError: !ok, summary: Browser.did(input["action"] as? String ?? "click", Browser.cursorLabel(id)))
        case "browser_js":
            let was = HeldTabs.get(t.bundleID)?.url
            var (out, ok) = await Browser.js(t, Browser.withoutPasswords(input["code"] as? String ?? "", awaits: false))
            if let was, let now = HeldTabs.get(t.bundleID)?.url, !AppWindows.samePage(was, now) { out += "\n(Your tab has moved from \(AppWindows.shortPage(was)) to \(AppWindows.shortPage(now)).)" }
            return Outcome(content: out.count > 30_000 ? String(out.prefix(30_000)) + "…(truncated)" : out, isError: !ok, summary: "JS in \(t.name)")
        default:
            return nil
        }
    }

    /// A page's own Copy button copies for the agent.
    @MainActor
    private static func clicking(_ input: [String: Any], _ id: Int, _ body: () async -> (String, Bool)) async -> (String, Bool) {
        guard ["click", "click_at"].contains(input["action"] as? String ?? "click") else { return await body() }
        let m = id > 0 ? AgentClipboard.move(named: Browser.cursorLabel(id)) : nil
        if m == nil { AgentClipboard.pressed() }
        return await AgentClipboard.through(m, body).0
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
            return Outcome(content: out, isError: !ok, summary: "\(ok ? "Opened" : "Couldn't open") \(Browser.site(url))")
        case "browser_read":
            let (out, ok) = await b.read(maxChars: min(input["max_chars"] as? Int ?? 12_000, 60_000))
            let title = out.components(separatedBy: "\n").first?.replacingOccurrences(of: "TITLE: ", with: "") ?? ""
            return Outcome(content: ok ? Browser.untrusted(out) : out, isError: !ok, summary: "Read \(title.isEmpty ? "the page" : String(title.prefix(50)))")
        case "browser_act":
            let id = input["id"] as? Int ?? -1
            let (out, ok) = await clicking(input, id) { await b.act(id: id, action: input["action"] as? String ?? "click", value: input["value"] as? String) }
            return Outcome(content: out, isError: !ok, summary: Browser.did(input["action"] as? String ?? "click", Browser.cursorLabel(id)))
        case "browser_js":
            let (out, ok) = await b.js(Browser.withoutPasswords(input["code"] as? String ?? "", awaits: true))
            return Outcome(content: out.count > 30_000 ? String(out.prefix(30_000)) + "…(truncated)" : out, isError: !ok, summary: "JS in agent browser")
        case "browser_screenshot":
            let (data, err) = await b.screenshot(fullPage: input["full_page"] as? Bool == true)
            guard let data else { return Outcome(content: "Screenshot failed: \(err)", isError: true, summary: "Screenshot failed") }
            return Outcome(content: [["type": "image", "source": ["type": "base64", "media_type": "image/jpeg", "data": data]]], summary: "Looked at the page")
        case "browser_pdf":
            let (out, ok) = await b.pdf(to: input["path"] as? String)
            if ok { _ = CanvasModel.shared.open(out) }
            return Outcome(content: ok ? "Saved PDF: \(out)" : out, isError: !ok, summary: ok ? "Saved \((out as NSString).lastPathComponent)" : "PDF failed")
        default:
            return Outcome(content: "Unknown browser tool", isError: true, summary: "?")
        }
    }
}
