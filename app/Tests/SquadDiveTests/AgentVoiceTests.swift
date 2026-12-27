import AVFoundation
import Foundation
import Testing
@testable import SquadDive

@Suite struct AgentVoiceTests {
    typealias Member = AgentVoices.Member
    let pool = ["a", "b", "c", "d", "e", "f"]
    let squad = [Member(id: "friday", leads: true), Member(id: "maya"), Member(id: "atlas"), Member(id: "fred")]

    func assign(_ m: [Member], _ before: [String: String] = [:], pool p: [String]? = nil) -> [String: String] {
        AgentVoices.assign(m, pool: p ?? pool, standard: "a", before: before)
    }

    @Test func everyoneGetsAnotherVoiceAndTheLeadKeepsTheDefault() {
        let v = assign(squad)
        #expect(v["friday"] == "a")
        #expect(Set(v.values).count == 4 && v.count == 4)
        #expect(assign(squad) == v, "the same squad gets the same voices")
    }

    @Test func addingOrRemovingAnAgentChangesNobodyElse() {
        let v = assign(squad)
        let more = assign(squad + [Member(id: "iris")], v)
        for m in squad { #expect(more[m.id] == v[m.id]) }
        #expect(!v.values.contains(more["iris"] ?? ""))
        let fewer = assign(squad.filter { $0.id != "maya" }, v)
        #expect(fewer["atlas"] == v["atlas"] && fewer["fred"] == v["fred"] && fewer["maya"] == nil)
        // First in the list or last, a newcomer doesn't take what someone has.
        let first = assign([Member(id: "zed")] + squad, v)
        for m in squad { #expect(first[m.id] == v[m.id]) }
    }

    @Test func thePickWins() {
        let v = assign(squad)
        let wanted = v["atlas"]!
        var picked = squad
        picked[1].picked = wanted
        let now = assign(picked, v)
        #expect(now["maya"] == nil, "a picked voice isn't handed out")
        #expect(now["atlas"] != wanted && now["fred"] == v["fred"], "only the one who had it by chance moves")
        #expect(Set(now.values).count == 3 && !now.values.contains(wanted))
        picked[2].picked = wanted   // the same one twice, on purpose
        #expect(assign(picked, now) == ["friday": "a", "fred": v["fred"]!])
        picked[0].picked = "c"      // a lead with a pick leaves the default free for nobody
        #expect(!assign(picked, now).values.contains("a"))
    }

    @Test func voicesAreOfDifferentKinds() {
        let kokoro = ["af_a", "af_b", "af_c", "af_d", "am_e", "am_f", "bf_g", "bm_h"].map { "kokoro:" + $0 }
        let v = AgentVoices.assign(squad, pool: kokoro, standard: kokoro[0], before: [:])
        #expect(Set(v.values.map { $0.prefix(9) }).count == 4)
    }

    @Test func moreAgentsThanVoicesShareEvenly() {
        let many = [Member(id: "friday", leads: true)] + (1...11).map { Member(id: "agent\($0)") }
        let v = assign(many)
        #expect(v.count == 12)
        for p in pool { #expect(v.values.filter { $0 == p }.count == 2) }
        #expect(assign(many, v) == v)
        #expect(assign(squad, pool: ["a"]).values.allSatisfy { $0 == "a" }, "one voice is shared")
        #expect(assign(squad, pool: []) == ["friday": "a"])
    }

    @MainActor @Test func theLineupSurvivesARestart() throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("voices-\(UUID().uuidString)/voices.json")
        defer { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
        let first = AgentVoices(file: file)
        let v = first.lineup("phonon", of: squad, pool: pool, standard: "a")
        let other = first.lineup("kokoro", of: squad, pool: ["x", "y", "z", "w"], standard: "x")
        #expect(first.lineup("phonon", of: [], pool: pool, standard: "a").isEmpty && first.lineup("phonon", of: squad, pool: [], standard: "a").isEmpty)
        let again = AgentVoices(file: file)
        #expect(again.lineup("phonon", of: squad.reversed(), pool: pool.reversed(), standard: "a") == v, "neither order matters once given")
        #expect(again.lineup("kokoro", of: squad, pool: ["x", "y", "z", "w"], standard: "x") == other)
        let new = again.preview("phonon", for: Member(id: "iris"), joining: squad, pool: pool, standard: "a")
        #expect(new == again.lineup("phonon", of: squad + [Member(id: "iris")], pool: pool, standard: "a")["iris"])
    }

    @MainActor @Test func aProfileKeepsItsPick() throws {
        var a = AgentProfile(id: "x", name: "X", color: "#FFFFFF", icon: "globe", role: "")
        a.voice = "kokoro:bm_george"
        #expect(try JSONDecoder().decode(AgentProfile.self, from: JSONEncoder().encode(a)).voice == "kokoro:bm_george")
    }

    @MainActor @Test func languagesOfferEachSpeakerOnce() {
        for l in ["en", "fr", "zh", "de"] {
            let v = SpeechLanguage.voices(for: l)
            #expect(v.first == nil || v.allSatisfy { $0.language.hasPrefix(l) })
            #expect(Set(v.map(\.identifier)).count == v.count)
            #expect(v.count < 2 || !v.contains { $0.identifier.contains("eloquence") })
        }
    }
}

@Suite struct SpeechQueueTests {
    func line(_ s: String) -> SpeechQueue.Line { .init(text: s, voice: Voice(Voice.standard)) }

    /// Says everything it can right now.
    func drain(_ q: inout SpeechQueue, quiet: Bool = true) -> [String] {
        var out: [String] = []
        while case .say(let l, let by) = q.next(quiet: quiet) { out.append("\(by): \(l.text)") }
        return out
    }

    @Test func twoRepliesAreNeverMixed() {
        var q = SpeechQueue()
        q.add(line("1"), by: "a"); q.add(line("1"), by: "b"); q.add(line("2"), by: "a"); q.add(line("2"), by: "b")
        let r1 = drain(&q)
        #expect(r1 == ["a: 1", "a: 2"], "b waits: a is still writing")
        q.add(line("3"), by: "a")
        q.finish("b")
        let r2 = drain(&q)
        #expect(r2 == ["a: 3"])
        q.finish("a")
        let r3 = drain(&q, quiet: false)
        #expect(r3.isEmpty, "and until a has been heard")
        #expect(q.hasMore)
        let r4 = drain(&q)
        #expect(r4 == ["b: 1", "b: 2"])
        #expect(!q.hasMore)
    }

    @Test func anotherAgentWaitsAndTheSameOneReplaces() {
        var q = SpeechQueue()
        let r5 = q.replace(with: line("old"), by: "a")
        #expect(!r5)
        let r6 = q.replace(with: line("b"), by: "b")
        #expect(!r6, "someone else's reply doesn't stop the one being spoken")
        let r7 = q.replace(with: line("c, old"), by: "c")
        #expect(!r7)
        let r8 = q.replace(with: line("c"), by: "c")
        #expect(!r8, "one that is still waiting is replaced where it stands")
        let r9 = drain(&q, quiet: false)
        #expect(r9 == ["a: old"])
        let r10 = q.replace(with: line("new"), by: "a")
        #expect(r10, "its own newer reply does")
        let r11 = drain(&q)
        #expect(r11 == ["a: new", "b: b", "c: c"])
    }

    @Test func whoHasSpokenGoesToTheBack() {
        var q = SpeechQueue()
        _ = q.replace(with: line("1"), by: "b")
        let r12 = drain(&q)
        #expect(r12 == ["b: 1"])
        q.dropSpoken()
        let r13 = q.replace(with: line("1"), by: "a")
        #expect(!r13)
        let r14 = q.replace(with: line("2"), by: "b")
        #expect(!r14, "b spoke last, but a is next")
        let r15 = drain(&q)
        #expect(r15 == ["a: 1", "b: 2"])
        q.add(line("3"), by: "a"); _ = q.next(quiet: true)
        q.dropSpoken()
        q.add(line("3"), by: "b")
        let r16 = drain(&q)
        #expect(r16.isEmpty, "a pause in a reply isn't its end")
    }

    @Test func stopEmptiesItAndDropsTheRestOfTheReply() {
        var q = SpeechQueue()
        q.add(line("1"), by: "a"); _ = q.replace(with: line("x"), by: "b")
        q.clear()
        q.add(line("2"), by: "a")
        #expect(!q.hasMore)
        q.finish("a")
        q.add(line("next reply"), by: "a")
        let r17 = drain(&q)
        #expect(r17 == ["a: next reply"])
        q.add(line("3"), by: "a"); q.clear()
        _ = q.replace(with: line("whole"), by: "a")
        let r18 = drain(&q)
        #expect(r18 == ["a: whole"], "a new whole reply is heard")
    }

    @Test func aReplyThatNeverEndsDoesntBlockTheOthers() {
        var q = SpeechQueue()
        q.add(line("1"), by: "a"); _ = q.replace(with: line("x"), by: "b")
        let r19 = drain(&q)
        #expect(r19 == ["a: 1"])
        q.skipStalled()
        let r20 = drain(&q)
        #expect(r20 == ["b: x"])
    }
}

/// These change the shared settings and crew, so one at a time.
@MainActor @Suite(.serialized) struct OneVoiceTests {
    init() { TestEnv.loadCrew() }

    @Test func oneVoiceForEveryoneKeepsThePicks() {
        let s = Settings.shared, was = (s.oneVoice, s.ttsVoice)
        defer { s.oneVoice = was.0; s.ttsVoice = was.1 }
        s.ttsVoice = Voice(.system, "").id
        var a = AgentProfile(id: "picky", name: "Picky", color: "#FFFFFF", icon: "globe", role: "")
        guard let pick = SpeechLanguage.voices(for: "en").last else { return }
        a.voice = Voice(.system, pick.identifier).id
        s.oneVoice = false
        #expect(Speaker.shared.voice(of: a).name == pick.identifier)
        s.oneVoice = true
        #expect(Speaker.shared.voice(of: a) == Speaker.shared.standard && a.voice != nil)
        #expect(UserDefaults.standard.bool(forKey: "oneVoice"), "saved")
        s.oneVoice = false
        #expect(Speaker.shared.voice(of: a).name == pick.identifier)
        #expect(!UserDefaults.standard.bool(forKey: "oneVoice"))
    }
}
