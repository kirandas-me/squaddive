import Foundation
import Testing
@testable import SquadDive

/// One chat per agent, whichever conversations it is kept in.
@Suite struct ThreadTests {
    private func said(_ ids: String...) -> [ChatItem] { ids.map { ChatItem(id: $0, role: .user, text: $0) } }

    @Test func aMessageIsShownOnceWhileTheSessionTakesItsTalkBack() {
        #expect(ChatThread.joined(said("a", "b", "c"), said("b", "c", "d")).map(\.id) == ["a", "b", "c", "d"])
        #expect(ChatThread.joined(said("a"), []).map(\.id) == ["a"])
        #expect(ChatThread.joined([], said("a")).map(\.id) == ["a"])
    }

    @Test func whatCameBeforeStaysWhenTheTalkGoesOn() {
        #expect(ChatThread.above(said("b", "c", "d"), in: said("a", "b", "c"))?.map(\.id) == ["a"])
        #expect(ChatThread.above(said("a", "b"), in: said("a"))?.isEmpty == true)
    }

    @Test func anOlderTalkOrAnotherOneIsNotItsEnd() {
        #expect(ChatThread.above(said("a", "x"), in: said("a", "b", "c")) == nil)
        #expect(ChatThread.above(said("x"), in: said("a", "b")) == nil)
        #expect(ChatThread.above([], in: said("a")) == nil)
        #expect(ChatThread.above(said("a"), in: []) == nil)
    }

    @MainActor @Test func anAnswerThatSaidAndDidNothingIsNotDrawn() {
        let worked = ChatItem(role: .assistant, text: "", steps: [.init(icon: "doc", title: "Read", ok: true, ms: nil)])
        #expect(ChatThread.rows([ChatItem(role: .assistant, text: "")]).isEmpty)
        #expect(ChatThread.rows([ChatItem(role: .assistant, text: ""), worked]).compactMap(\.item?.id) == [worked.id])
        #expect(!ChatItem(role: .user, text: "").isEmpty)
    }
}
