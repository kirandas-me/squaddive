import Foundation
import Testing
@testable import SquadDive

@Suite struct HeartbeatTests {
    @Test func aListIsReadAsPlainLines() {
        #expect(Pulse.items(in: "# Keeping an eye on\n\n- The invoice from Acme\n* Rain today\n- [ ] Build\n\n<!-- x -->\n---\n") == ["The invoice from Acme", "Rain today", "Build"])
        #expect(Pulse.items(in: "# Only a heading\n").isEmpty)
    }

    @Test func aRowShowsTheNameOnly() {
        #expect(Pulse.name(of: "Order 1182: read /tmp/order.txt: tell the user") == "Order 1182")
        #expect(Pulse.name(of: "Rain today") == "Rain today")
        #expect(Pulse.name(of: String(repeating: "a", count: 90)).count == 59)
    }

    @Test func paceAndDue() {
        var p = Pulse(); let now = Date()
        #expect(p.isDue(now, everyone: 30))
        p.last = now.addingTimeInterval(-29 * 60); #expect(!p.isDue(now, everyone: 30))
        p.last = now.addingTimeInterval(-30 * 60); #expect(p.isDue(now, everyone: 30))
        p.every = 0; #expect(!p.isDue(now, everyone: 30))
        p.every = 1; #expect(p.minutes(30) == 5)
        p.every = 60; #expect(!p.isDue(now, everyone: 30))
    }

    @Test func onlyWhatNeedsTheAgentWakesIt() {
        #expect(Pulse.read("<verdict>quiet</verdict><seen>All quiet</seen>") == ("", "All quiet"))
        #expect(Pulse.read("<verdict>quiet</verdict><needs_you>Nothing new calls for action.</needs_you><seen>x</seen>").needs.isEmpty)
        #expect(Pulse.read("<verdict>act</verdict><needs_you>The invoice is there</needs_you>\n<seen>paid: no</seen>") == ("The invoice is there", "paid: no"))
        #expect(Pulse.read("<needs_you>No verdict at all</needs_you>").needs.isEmpty)
        #expect(Pulse.read("I looked and all is well.").needs.isEmpty)
    }

    @Test func oldAndPartFilesStillLoad() throws {
        #expect(try JSONDecoder().decode(Pulse.self, from: Data("{\"every\": 15}".utf8)).every == 15)
        #expect(try JSONDecoder().decode(Pulse.self, from: Data("{}".utf8)) == Pulse())
    }

    @Test func theMacStaysAwakeOnPowerOrForWork() {
        #expect(AlwaysOn.holds(wanted: true, onPower: true, working: false))
        #expect(!AlwaysOn.holds(wanted: true, onPower: false, working: false))
        #expect(AlwaysOn.holds(wanted: false, onPower: false, working: true))
        #expect(!AlwaysOn.holds(wanted: false, onPower: true, working: false))
    }

    @Test @MainActor func aCheckNeverOpensAtLogin() { #expect(!StartAtLogin.mayAsk) }
}
