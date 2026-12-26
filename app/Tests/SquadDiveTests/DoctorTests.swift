import Foundation
import Testing
@testable import SquadDive

/// `--doctor` and "Copy diagnostics": what counts as ready, and that nothing personal gets in.
@Suite("Doctor") @MainActor
struct DoctorTests {
    private func permission(_ id: String, _ state: AccessModel.State) -> AccessModel.Permission {
        .init(id: id, name: id.uppercased(), symbol: "x", why: "why", state: state, pane: "p")
    }

    @Test func onlyWhatItNeedsMakesItNotReady() {
        #expect(Doctor.permissionCheck(permission("ax", .missing), unusualPlace: false).state == .missing)
        #expect(Doctor.permissionCheck(permission("screen", .missing), unusualPlace: false).state == .missing)
        for id in ["fda", "mic"] { #expect(Doctor.permissionCheck(permission(id, .missing), unusualPlace: false).state == .note) }
        #expect(Doctor.permissionCheck(permission("ax", .limited), unusualPlace: false).state == .note)
        #expect(Doctor.keyCheck(anthropic: false, openAI: false, onDevice: true).state == .missing)
        #expect(Doctor.keyCheck(anthropic: false, openAI: true, onDevice: false).detail == "OpenAI key saved")
    }

    @Test func everyProblemHasANextStep() {
        let checks = [Doctor.locationCheck(.diskImage), Doctor.locationCheck(.elsewhere), Doctor.signatureCheck(.unsigned),
                      Doctor.permissionCheck(permission("screen", .missing), unusualPlace: true), Doctor.keyCheck(anthropic: false, openAI: false, onDevice: false)]
        for c in checks { #expect(c.state != .ok && c.next?.isEmpty == false, "\(c.id)") }
        #expect(checks[3].next?.contains("the copy you just ran") == true)
    }

    @Test func placesAreTold() {
        let home = "/Users/someone"
        #expect(Doctor.place(of: URL(fileURLWithPath: "/Applications/SquadDive.app"), home: home) == .applications)
        #expect(Doctor.place(of: URL(fileURLWithPath: "/Users/someone/Applications/SquadDive.app"), home: home) == .applications)
        #expect(Doctor.place(of: URL(fileURLWithPath: "/Volumes/SquadDive/SquadDive.app"), home: home) == .diskImage)
        #expect(Doctor.place(of: URL(fileURLWithPath: "/private/var/folders/x/AppTranslocation/y/d/SquadDive.app"), home: home) == .diskImage)
        #expect(Doctor.place(of: URL(fileURLWithPath: "/Users/someone/Downloads/SquadDive.app"), home: home) == .elsewhere)
    }

    @Test func theDataFolderIsOnlyLookedAt() {
        let new = FileManager.default.temporaryDirectory.appendingPathComponent("doctor-\(UUID().uuidString)/deep/er")
        #expect(Doctor.dataFolder(new).state != .missing)
        #expect(!FileManager.default.fileExists(atPath: new.path))
        #expect(Doctor.dataFolder(URL(fileURLWithPath: "/System/Library/nope")).state == .missing)
    }

    @Test func theReportHoldsNothingPersonal() async throws {
        let r = await Doctor.report()
        let json = String(decoding: try JSONSerialization.data(withJSONObject: r.json), as: UTF8.self)
        for text in [r.text, json] {
            #expect(!text.contains(NSHomeDirectory()) && !text.contains(NSUserName()))
            #expect(!text.contains("/Users/"))
        }
        #expect((r.json["checks"] as? [[String: Any]])?.count == r.checks.count)
        #expect(Set(r.checks.map(\.id)).count == r.checks.count)
    }

    @Test func signaturesAreTold() throws {
        #expect(Signature.of(URL(fileURLWithPath: "/System/Applications/Calculator.app")).identifier == "com.apple.calculator")
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("sig-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        #expect(Signature.of(dir).kind == .unsigned)
        #expect(!Signature.isSameSigner(URL(fileURLWithPath: "/System/Applications/Calculator.app"), as: URL(fileURLWithPath: "/System/Applications/TextEdit.app")))
    }
}
