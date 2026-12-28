import AVFoundation
import Foundation
import Testing
@testable import SquadDive

@MainActor
@Suite("Whose turn it is to talk")
struct VoiceTurnTests {
    private typealias V = VoiceConversation
    private let reply = "Your next meeting is at three with the design team."

    @Test("Talking over a reply is a request only in a conversation")
    func talkingOver() {
        func heard(_ s: String, talking: Bool = true, invited: String?? = nil, conversation: Bool) -> V.Verdict {
            V.verdict(s, talking: talking, spoken: reply, partner: "Maya", invited: invited, conversation: conversation)
        }
        #expect(heard("move it to four o'clock", conversation: true) == .followUp(agent: "Maya"))
        #expect(heard("move it to four o'clock", conversation: false) == .none)
        // "Stop" works either way, and so does telling its own voice apart.
        #expect(heard("stop", conversation: false) == .stop && heard("cancel that", conversation: false) == .cancel)
        #expect(heard("next meeting is at three with the design", conversation: true) == .echo)
        // Its turn is over: only whoever was invited to answer.
        #expect(heard("move it to four o'clock", talking: false, conversation: true) == .none)
        #expect(heard("move it to four o'clock", talking: false, invited: .some("Atlas"), conversation: true) == .followUp(agent: "Atlas"))
    }

    @Test("“Stop” silences first, then stops the work; “cancel” stops everybody's")
    func endings() {
        #expect(V.ending("Stop.", talking: true) == .speech && V.ending("Stop.", talking: false) == .work)
        #expect(V.ending("stop", talking: true, named: true) == .work)
        for s in ["Cancel", "cancel that", "Stop everything."] { #expect(V.ending(s, talking: true) == .everything && V.ending(s, talking: false) == .everything) }
        for s in ["Thanks", "got it", "never mind"] { #expect(V.ending(s, talking: false) == .speech) }
        #expect(V.ending("stop the music in Spotify please", talking: false) == nil && V.ending("find the invoice", talking: true) == nil)
    }

    @Test("A long request arrives in pieces that put together are all of it")
    func pieces() throws {
        let rate = 16_000.0, tap = WakeTap()
        var got: [WakeTap.Utterance] = []
        tap.onUtterance = { got.append($0) }
        tap.configure(rate: rate); tap.enabled = true
        let f = try #require(AVAudioFormat(standardFormatWithSampleRate: rate, channels: 1))
        func feed(_ seconds: Double, _ level: Float) throws {
            for _ in 0..<Int(seconds * rate / 1600) {
                let b = try #require(AVAudioPCMBuffer(pcmFormat: f, frameCapacity: 1600))
                b.frameLength = 1600
                for i in 0..<1600 { b.floatChannelData![0][i] = i % 2 == 0 ? level : -level }
                tap.process(b)
            }
        }
        try feed(1, 0.001); try feed(30, 0.2); try feed(1, 0.001)
        #expect(got.map(\.goesOn) == [true, true, false] && got.map(\.continues) == [false, true, true])
        let whole = got.dropFirst().reduce(got[0]) { $0.joined($1) }
        #expect(whole.seconds > 30 && whole.seconds < 32 && !whole.goesOn && !whole.continues && whole.started == got[0].started)
        // The next thing said is something new.
        try feed(2, 0.2); try feed(1, 0.001)
        #expect(got.count == 4 && got[3].continues == false && got[3].goesOn == false)
    }

    @Test("A long spoken reply ends with a sentence")
    func cut() {
        let s = String(repeating: "This sentence has exactly some words in it. ", count: 30)
        let out = Speaker.speakable(s)
        #expect(out.count <= 600 && out.count > 500 && out.hasSuffix("in it."))
        #expect(Speaker.cut("Short.", to: 600) == "Short.")
        let words = String(repeating: "word ", count: 200)
        #expect(Speaker.cut(words, to: 601).hasSuffix("word") && Speaker.cut(words, to: 603).hasSuffix("word"))
        #expect(Speaker.cut(String(repeating: "あ", count: 700), to: 600).count == 600)
        #expect(Speaker.cut(String(repeating: "これは文です。", count: 100), to: 600).hasSuffix("。"))
    }

    @Test("What Gemini hears and says is counted")
    func gemini() throws {
        let day = Date(timeIntervalSince1970: 1_798_000_000), later = Date(timeIntervalSince1970: 1_800_000_000)   // late 2026, early 2027
        let told = GeminiVoice.usage(["total_input_tokens": 1500, "total_output_tokens": 175], model: GeminiVoice.hearingModel, seconds: 60)
        #expect(abs(try #require(told["cost_usd"] as? Double) - 0.0031875) < 1e-9)
        // Without numbers it goes by the length: a minute heard is about $0.003.
        #expect(GeminiVoice.usage(nil, model: GeminiVoice.hearingModel, seconds: 60)["cost_usd"] as? Double == told["cost_usd"] as? Double)
        let said = GeminiVoice.usage(nil, model: GeminiVoice.speakingModel, seconds: 10, text: "", on: day)
        #expect(said["output_tokens"] as? Int == 250)
        #expect(abs(try #require(said["cost_usd"] as? Double) - 0.00225) < 1e-5)
        #expect(GeminiVoice.prices(GeminiVoice.speakingModel, on: later) == (1, 18))
        let last = #"data: {"event_type":"interaction.completed","interaction":{"usage":{"total_input_tokens":12,"total_output_tokens":250}}}"#
        #expect(GeminiVoice.counted(last)?["total_output_tokens"] as? Int == 250 && GeminiVoice.counted("data: {}") == nil)
    }
}
