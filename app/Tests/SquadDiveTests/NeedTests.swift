import Foundation
import Testing
@testable import SquadDive

@Suite struct NeedTests {
    @Test func readsWhatAnAgentAsksFor() {
        #expect(Need.read(["service": "Linear"]).need == Need(kind: .service, what: "Linear"))
        #expect(Need.read(["key": "$VAULT_news api key", "label": "News key", "page": "https://news.example/keys"]).need == Need(kind: .key, what: "NEWS_API_KEY", label: "News key", page: "https://news.example/keys"))
        #expect(Need.read(["key": "A_KEY", "page": "javascript:alert(1)"]).error != nil)
        #expect(Need.read([:]).error != nil)
    }

    @Test func aSignInIsOnlyASignIn() {
        for s in ["gh auth login -h github.com -w", "vercel login", "gcloud auth login", "npm login --registry=https://registry.npmjs.org"] { #expect(Need.isLogin(s), "\(s)") }
        for s in ["gh auth login; rm -rf ~", "curl https://x.example/login", "bash login", "gh auth login $(id)", "gh repo delete", "/tmp/evil login", "sudo x login", "gh auth login\nrm x", "login"] { #expect(!Need.isLogin(s), "\(s)") }
    }

    @Test func olderButtonsStillWork() {
        #expect(Need(Offer.Action(label: "", kind: "sign_in", value: "linear"))?.kind == .service)
        #expect(Need(Offer.Action(label: "", kind: "settings", value: "full_disk"))?.kind == .permission)
        #expect(Need(Offer.Action(label: "", kind: "prompt", value: "yes")) == nil)
        let old = try? JSONDecoder().decode(Offer.Action.self, from: Data(#"{"id":"1","label":"Sign in","kind":"sign_in","value":"linear"}"#.utf8))
        #expect(old?.need == nil && old?.value == "linear")
    }

    @Test func aPageKeepsItselfAndWhatTheUserDid() {
        let now: [String: Any] = ["html": "<p>x</p>", "state": ["page": 3]]
        let a = Dashboard.forPage(["value": 1], kind: "html", now: now)
        #expect(a["html"] as? String == "<p>x</p>" && (a["data"] as? [String: Any])?["value"] as? Int == 1 && a["state"] != nil)
        let b = Dashboard.forPage(["html": "<p>new</p>"], kind: "html", now: now)
        #expect(b["html"] as? String == "<p>new</p>" && b["state"] != nil)
        #expect(Dashboard.forPage(["value": 1], kind: "metric", now: now)["html"] == nil)
    }

    @Test func tellsAWrongKeyFromOtherTrouble() {
        for s in ["HTTP 401", "Invalid API key", "error: API key is missing", "token expired", "You are not logged in"] { #expect(Dashboard.refused(s), "\(s)") }
        for s in ["Could not resolve host: api.example.com", "no such file", "timed out after 40 s"] { #expect(!Dashboard.refused(s), "\(s)") }
        #expect(Dashboard.lastLine("a\nTraceback\nno data\n---\n") == "no data")
        #expect(!Dashboard.lastLine("\n").isEmpty)
    }
}
