import AppKit
import SwiftUI
import WebKit

extension Probes {
    /// `--canvas-probe`: pages, PDFs and other files beside the chat, in a copy of the app with a data folder of its own.
    /// With `SQUADDIVE_PRESS_PICTURES`, what is on screen is kept as pictures. No model.
    static func canvas() async {
        guard Bundle.main.bundleIdentifier != Brand.bundleID, let data = ProcessInfo.processInfo.environment["SQUADDIVE_DATA_DIR"] else { return line("needs a copy of the app with its own ID and data") }
        Crew.shared.load()
        let c = ChatWindowController.shared, folder = URL(fileURLWithPath: data).appendingPathComponent("canvas-check")
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        func wait(_ s: Double) async { try? await Task.sleep(nanoseconds: UInt64(s * 1e9)) }
        func until(_ s: Double = 5, _ ok: () -> Bool) async -> Bool {
            let end = Date().addingTimeInterval(s)
            while Date() < end { if ok() { return true }; await wait(0.05) }
            return ok()
        }
        c.show(agent: Crew.shared.chief); c.go(.chat); await wait(1)
        guard let win = NSApp.windows.first(where: { $0.isVisible && $0.contentRect(forFrameRect: $0.frame).width >= 700 }) else { return line("✗ FAILED no window") }
        func find<V: NSView>(_ t: V.Type) -> V? {
            func go(_ v: NSView) -> V? { v as? V ?? v.subviews.lazy.compactMap(go).first }
            return win.contentView.flatMap(go)
        }
        func picture(_ name: String) async {
            guard let dir = ProcessInfo.processInfo.environment["SQUADDIVE_PRESS_PICTURES"] else { return }
            try? await UIDemo.captureWindow(win.windowNumber, to: URL(fileURLWithPath: dir).appendingPathComponent("\(name).png"))
        }

        // A dropped link joins the message.
        c.draft = "Read"
        check(c.take([URL(string: "https://example.com/a?b=1")!]) && c.draft == "Read https://example.com/a?b=1 ", "a dropped link is added to the message: \(c.draft)")
        c.draft = ""

        // A page that asks, takes a file and gives one.
        let page = folder.appendingPathComponent("page.html")
        try? """
        <html><body style="margin:0;font:16px -apple-system"><style>button,input,a{display:block;height:40px;margin:10px;width:260px}</style>
        <button onclick="alert('Saved'); out.textContent = 'alerted'">Alert</button>
        <button onclick="out.textContent = confirm('Sure?') ? 'yes' : 'no'">Confirm</button>
        <button onclick="out.textContent = 'hi ' + prompt('Name?', 'Ann')">Prompt</button>
        <input id=f type=file onchange="out.textContent = f.files[0].name">
        <a href="data:text/plain,hello" download="squaddive check.txt">Download</a><p id=out>-</p></body></html>
        """.write(to: page, atomically: true, encoding: .utf8)
        CanvasModel.shared.open(page.path); c.canvasVisible = true
        guard await until(5, { find(WebPage.self)?.isLoading == false }), let web = find(WebPage.self) else { return line("✗ FAILED no page") }
        await wait(1)
        func js(_ s: String) async -> String { (try? await web.evaluateJavaScript(s)).flatMap { $0 }.map { "\($0)" } ?? "nil" }
        func click(_ row: Int) {
            let p = web.convert(NSPoint(x: 60, y: web.isFlipped ? CGFloat(row * 50 + 30) : web.bounds.height - CGFloat(row * 50 + 30)), to: nil)
            for t in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                if let e = NSEvent.mouseEvent(with: t, location: p, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: win.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: t == .leftMouseDown ? 1 : 0) { NSApp.postEvent(e, atStart: false) }
            }
        }
        func answer(_ r: NSApplication.ModalResponse, _ picture: String? = nil) async -> Bool {
            guard await until(4, { win.attachedSheet != nil }), let s = win.attachedSheet else { return false }
            await wait(0.4); if let picture { await Self.keep(picture, s) }
            win.endSheet(s, returnCode: r); s.orderOut(nil)
            _ = await until(2) { win.attachedSheet == nil }; await wait(0.4)
            return true
        }
        _ = try? await web.evaluateJavaScript("setTimeout(() => { out.textContent = String(confirm('By itself')) }, 0)"); await wait(0.8)
        let alone = await js("out.textContent")
        check(win.attachedSheet == nil && alone == "false", "a page can't ask by itself: \(alone)")
        // The first click on a window behind others only brings it forward, as in any browser.
        click(0); if await !until(1.2, { win.attachedSheet != nil }) { click(0) }
        let alerted = await answer(.alertFirstButtonReturn); let a = await js("out.textContent")
        check(alerted && a == "alerted", "an alert shows and the page goes on: \(a)")
        click(1); let asked = await answer(.alertFirstButtonReturn); let y = await js("out.textContent")
        check(asked && y == "yes", "a question gets the answer: \(y)")
        click(1); _ = await answer(.alertSecondButtonReturn); let n = await js("out.textContent")
        check(n == "no", "…and Cancel is a no: \(n)")
        click(2); let named = await answer(.alertFirstButtonReturn); let p = await js("out.textContent")
        check(named && p == "hi Ann", "a field for an answer: \(p)")
        click(3); let chose = await until(4) { win.attachedSheet is NSOpenPanel }
        check(chose, "a page can ask for a file"); (win.attachedSheet as? NSOpenPanel)?.cancel(nil); _ = await until(2) { win.attachedSheet == nil }
        var got: URL?
        let before = web.onDownload; web.onDownload = { got = $0; before?($0) }
        click(4); _ = await until(6) { got != nil }
        check((try? String(contentsOf: got ?? folder, encoding: .utf8)) == "hello", "a download arrives: \(got?.lastPathComponent ?? "none")")
        if let got, got.lastPathComponent.hasPrefix("squaddive check") { try? FileManager.default.removeItem(at: got) }

        // Files of each kind, seen as the screen shows them.
        let pdf = folder.appendingPathComponent("three pages.pdf")
        var box = CGRect(x: 0, y: 0, width: 595, height: 842)
        if let g = CGContext(pdf as CFURL, mediaBox: &box, nil) {
            for i in 1...3 {
                g.beginPDFPage(nil); NSGraphicsContext.current = NSGraphicsContext(cgContext: g, flipped: false)
                NSAttributedString(string: "Page \(i) of the check", attributes: [.font: NSFont.systemFont(ofSize: 36)]).draw(at: NSPoint(x: 60, y: 700)); g.endPDFPage()
            }
            g.closePDF()
        }
        CanvasModel.shared.open(pdf.path); await wait(1.6); await picture("pdf")
        for w in [CGFloat(760), 1080] {
            win.setContentSize(NSSize(width: w, height: 640)); await wait(0.8); await picture("canvas-\(Int(w))")
        }
        win.setContentSize(NSSize(width: 760, height: 480)); await wait(0.6); await picture("canvas-min")
        check(win.contentView.map { $0.frame.width <= 761 } == true, "the smallest window stays that small with the canvas open")
    }

    private static func keep(_ name: String, _ w: NSWindow) async {
        guard let dir = ProcessInfo.processInfo.environment["SQUADDIVE_PRESS_PICTURES"] else { return }
        try? await UIDemo.captureWindow(w.windowNumber, to: URL(fileURLWithPath: dir).appendingPathComponent("\(name).png"))
    }
}
