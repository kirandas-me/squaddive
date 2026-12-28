import Foundation
import Testing
@testable import SquadDive

/// Updates: what counts as newer, what is read from a release, and what a download must be before it replaces the app.
@Suite("Updates")
struct UpdateTests {
    private func v(_ s: String) throws -> AppVersion { try #require(AppVersion(s)) }

    @Test func versionsAreComparedByNumber() throws {
        let inOrder = ["0.1.0-alpha", "0.1.0-alpha.1", "0.1.0-alpha.beta", "0.1.0-beta.2", "0.1.0-beta.11", "0.1.0", "0.1.1", "0.2", "0.10.0", "v1.0.0", "1.0.0.1", "2"]
        for (a, b) in zip(inOrder, inOrder.dropFirst()) {
            #expect(try v(a) < v(b), "\(a) < \(b)")
            #expect(try !(v(b) < v(a)), "\(b) < \(a)")
        }
        #expect(try v("1.0") == v("v1.0.0") && v("1.2.3+5") == v("1.2.3"))
    }

    @Test func oddTagsAreRefused() {
        for t in ["", "latest", "v", "1..2", "1.x", "1.0/../../evil", "1.0-a b", "-1", "99999999999999999999999"] { #expect(AppVersion(t) == nil, "\(t)") }
    }

    @Test func onlyANewerReleaseIsOffered() throws {
        let r = Release(version: try v("0.2.0"), tag: "v0.2.0", notes: "")
        #expect(Updater.newer(r, than: "0.1.9") == r)
        for current in ["0.2.0", "0.2", "0.10.0", "1.0.0"] { #expect(Updater.newer(r, than: current) == nil, "\(current)") }
        #expect(Updater.newer(nil, than: "0.1.0") == nil)
    }

    @Test func checksAreADayApart() {
        let now = Date()
        #expect(Updater.isDue(last: nil, now: now) && Updater.isDue(last: now.addingTimeInterval(-86_400), now: now))
        #expect(!Updater.isDue(last: now.addingTimeInterval(-86_000), now: now))
        #expect(Updater.isDue(last: now.addingTimeInterval(500), now: now))
    }

    @Test func aReleaseNeedsBothFiles() throws {
        func json(_ tag: String, _ files: [String]) throws -> Data {
            try JSONSerialization.data(withJSONObject: ["tag_name": tag, "body": "- One\r\n- Two", "assets": files.map { ["name": $0, "browser_download_url": "https://example.com/\($0)"] }])
        }
        let r = try #require(try UpdateInstaller.release(from: json("v0.2.0", ["SquadDive.dmg", "SHA256SUMS", "other"])))
        #expect(r.tag == "v0.2.0" && r.version.description == "0.2.0" && r.notes == "- One\n- Two")
        #expect(try UpdateInstaller.release(from: json("v0.2.0", ["SquadDive.dmg"])) == nil)
        #expect(throws: UpdateInstaller.Failure.self) { try UpdateInstaller.release(from: json("../x", ["SquadDive.dmg", "SHA256SUMS"])) }
        #expect(throws: UpdateInstaller.Failure.self) { try UpdateInstaller.release(from: Data("<html>".utf8)) }
    }

    @Test func onlyAServerOnThisMacCanStandInForGitHub() throws {
        for bad in [nil, "", "https://example.com", "http://example.com", "http://127.0.0.1.example.com", "http://localhost@example.com", "http://x@localhost:1", "file:///tmp", "http://10.0.0.2"] {
            #expect(UpdateInstaller.testServer(bad) == nil, "\(bad ?? "nil")")
        }
        let local = try #require(UpdateInstaller.testServer("http://127.0.0.1:9000"))
        #expect(UpdateInstaller.fileURL("SquadDive.dmg", tag: "v1", server: local).absoluteString == "http://127.0.0.1:9000/kiran-firedrill/squaddive/releases/download/v1/SquadDive.dmg")
        #expect(UpdateInstaller.latestURL(nil).absoluteString == "https://api.github.com/repos/kiran-firedrill/squaddive/releases/latest")
        #expect(UpdateInstaller.fileURL("SHA256SUMS", tag: "v0.2.0", server: nil).absoluteString == "https://github.com/kiran-firedrill/squaddive/releases/download/v0.2.0/SHA256SUMS")
    }

    @Test func theChecksumIsTheOneForTheDiskImage() {
        let a = String(repeating: "a", count: 64), b = String(repeating: "B", count: 64)
        #expect(UpdateInstaller.checksum(in: "\(a)  Other.dmg\n\(b)  SquadDive.dmg\n") == b.lowercased())
        #expect(UpdateInstaller.checksum(in: "\(a) *SquadDive.dmg") == a)
        for bad in ["", "\(a)  NotSquadDive.dmg", "abc  SquadDive.dmg", a] { #expect(UpdateInstaller.checksum(in: bad) == nil, "\(bad)") }
    }

    @Test func aFileIsHashedWhole() throws {
        let f = FileManager.default.temporaryDirectory.appendingPathComponent("sum-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: f) }
        try Data("abc".utf8).write(to: f)
        #expect(try UpdateInstaller.sha256(f) == "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
    }

    @Test func swappingTradesPlacesAndAFailedSwapChangesNothing() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("swap-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let app = dir.appendingPathComponent("A.app"), new = dir.appendingPathComponent(".new.app")
        for (u, text) in [(app, "old"), (new, "new")] {
            try FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
            try text.write(to: u.appendingPathComponent("v"), atomically: true, encoding: .utf8)
        }
        try UpdateInstaller.swap(new, with: app)
        #expect(try String(contentsOf: app.appendingPathComponent("v"), encoding: .utf8) == "new")
        #expect(try String(contentsOf: new.appendingPathComponent("v"), encoding: .utf8) == "old")
        #expect(throws: UpdateInstaller.Failure.self) { try UpdateInstaller.swap(dir.appendingPathComponent("gone"), with: app) }
        #expect(try String(contentsOf: app.appendingPathComponent("v"), encoding: .utf8) == "new")
    }

    @Test func aRestartKeepsSettingsButNoKeys() {
        let env = ["SQUADDIVE_DATA_DIR": "/tmp/x", "SQUADDIVE_ANTHROPIC_KEY": "a", "SQUADDIVE_GEMINI_KEY": "b", "SQUADDIVE_API_TOKEN": "c", "OPENAI_API_KEY": "d", "HOME": "/"]
        #expect(UpdateInstaller.carriedOver(env) == ["SQUADDIVE_DATA_DIR": "/tmp/x"])
    }

    @Test func anotherAppIsRefused() throws {
        let other = URL(fileURLWithPath: "/System/Applications/Calculator.app")
        #expect(throws: UpdateInstaller.Failure("The download isn't SquadDive, so nothing was installed.")) { try UpdateInstaller.check(other, version: v("1.0"), against: other) }
    }
}
