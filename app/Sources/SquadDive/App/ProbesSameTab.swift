import AppKit
import ApplicationServices

extension Probes {
    /// `SquadDive --same-tab` with a scratch SQUADDIVE_DATA_DIR and a free SQUADDIVE_BROWSER_PORT: two agents in one tab of a Chrome that is
    /// the run's own. SQUADDIVE_SAME=check has them type into one page at the same moment and reads back what arrived, without a model.
    /// SQUADDIVE_SAME=invoice has two real agents fill in one invoice, and =chess has them play each other on one board, billed to your
    /// key. SQUADDIVE_FILM=<file.mp4> records the tab, the dock and the agents' cursors, and nothing else on the screen.
    @MainActor static func sameTab() async {
        NSApp.setActivationPolicy(.accessory)
        let env = ProcessInfo.processInfo.environment, scene = env["SQUADDIVE_SAME"] ?? "check"
        guard AXIsProcessTrusted() else { check(false, "Accessibility is allowed"); return }
        guard env["SQUADDIVE_DATA_DIR"]?.isEmpty == false, env["SQUADDIVE_BROWSER_PORT"] != nil else { check(false, "a scratch SQUADDIVE_DATA_DIR and a SQUADDIVE_BROWSER_PORT are set"); return }
        func wait(_ s: Double) async { try? await Task.sleep(nanoseconds: UInt64(s * 1e9)) }
        func stamp(_ what: String) { line(String(format: "at %.2f %@", Date().timeIntervalSince1970, what)) }
        let b = AgentBrowser.shared

        Crew.shared.load()
        if Crew.shared.agents.isEmpty { for n in ["Maya", "Atlas"] { var a = Crew.shared.add(n); a.model = "claude-sonnet-5-6"; Crew.shared.save(a) }; Crew.shared.load() }
        guard let maya = Crew.shared.agent(named: "maya"), let atlas = Crew.shared.agent(named: "atlas") else { check(false, "the crew has Maya and Atlas"); return }
        Extensions.importsClaudeSkills = false; Extensions.shared.reload()
        GroupChats.shared.load(); UndoJournal.shared.start()
        let one = Crew.shared.session(for: maya).hand, two = Crew.shared.session(for: atlas).hand
        func js(_ code: String) async -> String { await Hand.$current.withValue(one) { await b.js(code).0 } }

        let before = NSWorkspace.shared.frontmostApplication
        let backdrop = UIDemo.showBackdrop([]); defer { backdrop.close(); before?.activate() }
        backdrop.level = .normal; backdrop.orderFrontRegardless()
        let dock = DockController(); dock.snap(to: .left); dock.show(); await wait(1)
        defer { dock.hide() }

        // The tab: opened by one agent, and then picked by the other from the list of tabs, as any agent can.
        let page = scene == "invoice" ? "https://www.zoho.com/invoice/free-invoice-generator.html" : scene == "chess" ? "https://lichess.org/analysis" : "about:blank"
        do { try await b.ensureRunning(visible: true) } catch { check(false, "the run's browser opened: \(error.localizedDescription)"); return }
        var shown: CGWindowID?
        await Hand.$current.withValue(one) {
            _ = await b.navigate(page)
            guard let w = await b.window(), let el = AppWindows.element(w.id, pid: w.pid) else { return }
            var o = CGPoint(x: 96, y: 62), s = scene == "chess" ? CGSize(width: 1240, height: 980) : CGSize(width: 1390, height: 980)
            for _ in 0..<2 {
                AXUIElementSetAttributeValue(el, kAXPositionAttribute as CFString, AXValueCreate(.cgPoint, &o)!)
                AXUIElementSetAttributeValue(el, kAXSizeAttribute as CFString, AXValueCreate(.cgSize, &s)!)
            }
            shown = w.id
        }
        guard let shown else { check(false, "the page's window is there"); await b.shutdown(); return }
        await Hand.$current.withValue(two) {
            let list = await b.tabs(action: "list", index: nil, url: nil).0
            let n = list.split(separator: "\n").firstIndex { $0.contains(page.contains("zoho") ? "zoho" : page.contains("lichess") ? "lichess" : "about:blank") } ?? 0
            line("    Atlas: \(await b.tabs(action: "activate", index: n + 1, url: nil).0)")
        }
        await wait(3)
        // What a person would close or scroll away first: the site's menu and its chat bubble.
        if scene == "invoice" {
            _ = await js("""
                var x=[...document.querySelectorAll('*')].find(e=>e.children.length===0&&/^[xX×]$/.test(e.textContent.trim())&&e.getBoundingClientRect().width>0&&e.getBoundingClientRect().top<80); if(x) x.click();
                var s=document.createElement('style'); s.textContent='[id^=zsiq],[class*=zsiq],[id*=siqcht]{display:none!important}'; document.head.appendChild(s);
                var f=document.querySelector('input[placeholder="Your Company"]'); window.scrollTo(0, f.getBoundingClientRect().top+scrollY-84);
                // The site's own sample line goes.
                function set(e,v){ var p=e.tagName==='TEXTAREA'?HTMLTextAreaElement.prototype:HTMLInputElement.prototype; Object.getOwnPropertyDescriptor(p,'value').set.call(e,v); ['input','change','blur'].forEach(t=>e.dispatchEvent(new Event(t,{bubbles:true}))); }
                set([...document.querySelectorAll('textarea')].find(e=>e.value==='Brochure Design'),''); set(document.querySelector('[name="itemQty.1"]'),'1'); set(document.querySelector('[name="itemRate.1"]'),'0.00'); set(document.querySelector('[name="itemTax1.1"]'),'0'); return 1
                """)
        }
        await wait(1.5)
        line("    the page is \(await js("return innerWidth + 'x' + innerHeight + ' @' + devicePixelRatio + ' at ' + scrollY + ': ' + document.title"))")

        let camera = Camera(); camera.pointer = false
        if let out = env["SQUADDIVE_FILM"] {
            await camera.start(to: URL(fileURLWithPath: out), bundles: ["com.google.Chrome"], without: [], only: [shown])
            if let p = camera.problem { check(false, p); await b.shutdown(); return }
        }
        stamp("start"); await wait(1)

        // How much of it really happened at the same time, looked at every 20 ms.
        var both = 0, any = 0, moved: [String: CGPoint] = [:], moving: [String: Date] = [:], pointers = 0
        let watch = Task { @MainActor in
            while !Task.isCancelled {
                let n = OwnHands.typing.intersection([one.key, two.key]).count
                if n > 0 { any += 1 }; if n > 1 { both += 1 }
                for h in [one, two] { if let p = AgentCursors.shared.places[h.key]?.point, moved[h.key] != p { moved[h.key] = p; moving[h.key] = Date() } }
                if [one, two].allSatisfy({ moving[$0.key].map { Date().timeIntervalSince($0) < 0.25 } ?? false }) { pointers += 1 }
                try? await Task.sleep(nanoseconds: 20_000_000)
            }
        }

        if scene == "check" {
            _ = await js("""
                document.title='Two in one tab';
                document.body.innerHTML='<style>body{font:18px sans-serif;padding:60px}input,textarea,div{display:block;margin:24px 0;width:640px;font:18px sans-serif;border:1px solid #999;padding:8px}</style><input id=a value=old><input id=b><textarea id=c>One.</textarea><div id=d contenteditable=true></div><input id=e><button id=f>0</button>';
                document.getElementById('f').onclick=function(){this.textContent=+this.textContent+1}; return 1
                """)
            let want = ["a": "Harbor Coffee, 14 Pier Road, Halifax", "b": "Autumn menu design, two rounds of changes", "c": " Payment is due within fourteen days.", "d": "Thank you for working with us this year", "e": "Northside Studio, 220 Front Street, Toronto"]
            func work(_ hand: Hand, _ ids: [String]) async {
                await Hand.$current.withValue(hand) {
                    _ = await b.read(maxChars: 400)
                    await wait(0.2)      // both have read before either acts
                    for id in ids {
                        let n = Int(await b.js("return document.getElementById('\(id)').getAttribute('data-squaddive-id')").0) ?? 0
                        let r = await b.act(id: n, action: id == "f" ? "click" : "type", value: want[id])
                        if !r.1 { line("    \(hand.name) at \(id): \(r.0)") }
                    }
                }
            }
            async let x: Void = work(one, ["a", "c", "f", "f"])
            async let y: Void = work(two, ["b", "d", "e"])
            _ = await (x, y)
            for (id, text) in want.sorted(by: { $0.key < $1.key }) {
                let got = await js("var e=document.getElementById('\(id)'); return e.value===undefined?e.textContent:e.value").replacingOccurrences(of: "\u{a0}", with: " ")
                check(got == (id == "c" ? "One." + text : text), "\(id) says “\(got)”")
            }
            check(await js("return document.getElementById('f').textContent") == "2", "two presses of a button arrived while the other typed")
            // Both in the same field: one text after the other, not mixed.
            _ = await js("document.getElementById('c').value=''; return 1")
            func into(_ hand: Hand, _ text: String) async {
                await Hand.$current.withValue(hand) {
                    let n = Int(await b.js("return document.getElementById('c').getAttribute('data-squaddive-id')").0) ?? 0
                    _ = await b.act(id: n, action: "type", value: text)
                }
            }
            async let p: Void = into(one, "First sentence here. ")
            async let q: Void = into(two, "Second sentence here. ")
            _ = await (p, q)
            let c = await js("return document.getElementById('c').value")
            check(["First sentence here. Second sentence here. ", "Second sentence here. First sentence here. "].contains(c), "the same field has both texts, whole: “\(c)”")
        } else {
            let asks = scene == "invoice" ? [
                (maya, "Type in who this invoice is from: Northside Studio, Ava Chen, 220 Front Street, Toronto ON M5J 2S1. Bill it to Harbor Coffee, 14 Pier Road, Halifax NS B3J 1S9. Invoice number INV-0418. I'm watching, so use real keystrokes."),
                (atlas, "Type in this invoice's items: Autumn menu design, 1 at 1200. Window lettering, 3 at 180. Loyalty card artwork, 1 at 340. I'm watching, so use real keystrokes."),
            ] : [
                (maya, "Play Atlas at chess on this board. You are white. Open with the Italian Game and play five moves, one at a time, waiting for each reply."),
                (atlas, "Play Maya at chess on this board. You are black. Play five moves, one at a time, waiting for Maya's move first each time."),
            ]
            let shared = "You and \(scene == "invoice" ? "another agent" : "the other player") are both working in this one tab, which is already open in your agent browser (browser \"agent\"): \(page). Stay in it, don't reload it, and leave the other's part alone."
            for (a, say) in asks { CommandRouter.handle(say, explicitAgent: a, viaVoice: false, context: shared) }
            stamp("asked")
            let t0 = Date(), end = t0.addingTimeInterval(scene == "chess" ? 240 : 150)
            await wait(1.5)
            var last = ""
            while Date() < end, !Crew.shared.busySessions.isEmpty {
                if scene == "chess" {
                    let m = await js("return [...document.querySelectorAll('.tview2 move, .tview2-column move')].map(e=>e.textContent.replace(/[^A-Za-z0-9+#=-]/g,'')).filter(Boolean).join(' ')")
                    if m != last { last = m; stamp("moves: \(m)") }
                }
                await wait(0.3)
            }
            check(Crew.shared.busySessions.isEmpty, "both finished in \(Int(Date().timeIntervalSince(t0))) s")
            for a in [maya, atlas] {
                if Crew.shared.busySessions.contains(where: { $0.agent.id == a.id }) { Crew.shared.session(for: a).cancel() }
                line("    \(a.name): \(Crew.shared.session(for: a).finalText.replacingOccurrences(of: "\n", with: " ").prefix(300))")
            }
            stamp("done"); await wait(2.5)
            if scene == "invoice" {
                line("    " + (await js("return [...document.querySelectorAll('input:not([type=hidden]),textarea')].filter(e=>e.getBoundingClientRect().width>0&&e.value).map(e=>(e.placeholder||e.name)+'='+e.value).join(' | ')")))
            }
        }
        watch.cancel()
        line("    someone typing \(String(format: "%.1f", Double(any) * 0.022)) s, both at once \(String(format: "%.1f", Double(both) * 0.022)) s; both pointers on the move \(String(format: "%.1f", Double(pointers) * 0.022)) s")
        stamp("end")
        if env["SQUADDIVE_FILM"] != nil { await camera.stop() }
        await b.shutdown()
    }
}
