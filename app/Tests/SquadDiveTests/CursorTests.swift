import CoreGraphics
import Foundation
import Testing
@testable import SquadDive

/// Where agents' cursors go and what their labels say.
@Suite("Cursors") @MainActor
struct CursorTests {
    private func window(_ id: Int, pid: Int32, _ r: CGRect, layer: Int = 0, title: String = "") -> [String: Any] {
        [kCGWindowName as String: title, kCGWindowNumber as String: CGWindowID(id), kCGWindowOwnerPID as String: pid, kCGWindowLayer as String: layer, kCGWindowAlpha as String: 1.0,
         kCGWindowBounds as String: ["X": r.minX, "Y": r.minY, "Width": r.width, "Height": r.height]]
    }

    @Test func noticesWhenAWindowIsCovered() {
        let list = [window(1, pid: 10, CGRect(x: 0, y: 0, width: 400, height: 400)), window(2, pid: 20, CGRect(x: 200, y: 0, width: 600, height: 400))]
        let under = WindowSight.pick(list, me: 99, pid: 20, at: CGPoint(x: 300, y: 100), window: nil)
        #expect(under.window == 2 && under.covered && under.onScreen && !under.behindSquadDive)
        #expect(!WindowSight.pick(list, me: 99, pid: 20, at: CGPoint(x: 700, y: 100), window: nil).covered)
        // SquadDive's own window in front: the dashboard already shows the agent.
        #expect(WindowSight.pick(list, me: 10, pid: 20, at: CGPoint(x: 300, y: 100), window: nil).behindSquadDive)
    }

    @Test func staysWithItsOwnWindowOfAnApp() {
        let r = CGRect(x: 0, y: 0, width: 400, height: 400), p = CGPoint(x: 50, y: 50)
        let list = [window(1, pid: 20, r, title: "Other document"), window(2, pid: 20, r, title: "Mine")]
        let mine = WindowSight.pick(list, me: 99, pid: 20, at: p, window: 2)
        #expect(mine.window == 2 && mine.covered, "another document of the same app lies over it")
        #expect(!WindowSight.pick([window(3, pid: 20, r), list[1]], me: 99, pid: 20, at: p, window: 2).covered, "a pop-over is part of it")
        #expect(!WindowSight.pick([list[0]], me: 99, pid: 20, at: p, window: 2).onScreen, "closed or elsewhere: no cursor on the other one")
    }

    @Test func appWithNoWindowHereIsOffScreen() {
        let list = [window(1, pid: 10, CGRect(x: 0, y: 0, width: 400, height: 400))]
        #expect(!WindowSight.pick(list, me: 99, pid: 20, at: CGPoint(x: 5, y: 5), window: nil).onScreen)
    }

    @Test func overlaysDoNotCountAsCover() {
        let list = [window(9, pid: 30, CGRect(x: 0, y: 0, width: 900, height: 900), layer: 101), window(2, pid: 20, CGRect(x: 0, y: 0, width: 600, height: 400))]
        #expect(!WindowSight.pick(list, me: 99, pid: 20, at: CGPoint(x: 100, y: 100), window: nil).covered)
    }

    @Test func labelsSayThingsOnce() {
        #expect(AgentCursors.tidy("Equals Equals") == "Equals")
        #expect(AgentCursors.tidy("7 Seven") == "7")
        #expect(AgentCursors.tidy("Send message") == "Send message")
    }

    @Test("What was typed is never shown")
    func typedTextStaysPrivate() {
        #expect(HandAction.type.text(label: "") == "typing")
        #expect(HandAction.key("x").text(label: "") == "typing")
        #expect(HandAction.key("shift+x").text(label: "") == "typing")
        #expect(HandAction.key("cmd+shift+s").text(label: "") == "⌘⇧S")
    }
}

@Suite struct WindowPictureTests {
    private func win(_ id: CGWindowID, _ pid: pid_t, _ r: CGRect, alpha: Double = 1, title: String = "") -> [String: Any] {
        [kCGWindowName as String: title, kCGWindowNumber as String: id, kCGWindowOwnerPID as String: pid, kCGWindowAlpha as String: alpha,
         kCGWindowBounds as String: ["X": r.minX, "Y": r.minY, "Width": r.width, "Height": r.height] as [String: CGFloat]]
    }

    /// A pop-over of the same app belongs in the picture; other apps, other documents, invisible windows and windows behind don't.
    @Test func onlyWhatLiesOverTheWindowJoinsItsPicture() {
        let main = CGRect(x: 100, y: 100, width: 800, height: 600)
        let info = [win(1, 7, CGRect(x: 700, y: 500, width: 300, height: 400)),
                    win(2, 8, main),
                    win(3, 7, main, alpha: 0),
                    win(7, 7, main, title: "Another document"),
                    win(4, 7, CGRect(x: 2000, y: 0, width: 100, height: 100)),
                    win(5, 7, main),
                    win(6, 7, main)]
        #expect(WindowPicture.attached(to: 5, pid: 7, in: info) == [1])
        #expect(WindowPicture.attached(to: 99, pid: 7, in: info).isEmpty)
    }
}

@Suite struct UserAppsTests {
    /// The hidden browser is told apart from the user's own Chrome by how it was started.
    @Test func agentBrowserIsRecognisedByItsProfile() {
        let chrome = "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome"
        #expect(UserApps.isAgentBrowser(arguments: [chrome, "--headless=new", "--remote-debugging-port=9333", "--user-data-dir=/Users/x/.squaddive/browser-profile"]))
        #expect(!UserApps.isAgentBrowser(arguments: [chrome]))
        #expect(!UserApps.isAgentBrowser(arguments: [chrome, "--remote-debugging-port=9222", "--user-data-dir=/tmp/dev"]))
    }
}
