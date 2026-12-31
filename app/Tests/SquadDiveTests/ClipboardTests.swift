import AppKit
import Testing
@testable import SquadDive

/// On a clipboard of its own, never the Mac's.
@MainActor @Suite(.serialized)
struct ClipboardTests {
    private let board = NSPasteboard(name: .init("squaddive.test.\(UUID().uuidString)"))
    private let maya = Hand(key: "clip-maya-\(UUID().uuidString)", agentID: "maya", name: "Maya", color: "teal")
    private let atlas = Hand(key: "clip-atlas-\(UUID().uuidString)", agentID: "atlas", name: "Atlas", color: "purple")

    init() { AgentClipboard.board = board; AgentClipboard.patience = 10; put("the user's") }

    private func put(_ s: String) { board.clearContents(); board.setString(s, forType: .string) }

    /// An app that takes a moment to copy, as they do.
    private func copy(_ s: String, as hand: Hand) async -> Bool {
        await Hand.$current.withValue(hand) {
            await AgentClipboard.through(.copy) { Task { @MainActor in try? await Task.sleep(nanoseconds: 40_000_000); put(s) } }.copied
        }
    }

    private func paste(as hand: Hand) async -> String? {
        await Hand.$current.withValue(hand) {
            await AgentClipboard.through(.paste) { Task { @MainActor in try? await Task.sleep(nanoseconds: 40_000_000); return board.string(forType: .string) } }.0.value
        }
    }

    @Test func eachAgentPastesWhatItCopied() async {
        async let a = copy("from Maya", as: maya)
        async let b = copy("from Atlas", as: atlas)
        let copied = await (a, b)
        #expect(copied.0 && copied.1)
        #expect(board.string(forType: .string) == "the user's")
        async let c = paste(as: maya)
        async let d = paste(as: atlas)
        let got = await (c, d)
        #expect(got.0 == "from Maya" && got.1 == "from Atlas")
        #expect(board.string(forType: .string) == "the user's")
    }

    @Test func withoutACopyOfItsOwnAnAgentPastesTheUsers() async {
        #expect(await paste(as: maya) == "the user's")
        #expect(board.string(forType: .string) == "the user's")
    }

    @Test func imagesAndFormattingComeBackWhole() async {
        let rich = Data("{\\rtf1 bold}".utf8), picture = Data([1, 2, 3])
        board.clearContents()
        let one = NSPasteboardItem(), two = NSPasteboardItem()
        one.setData(rich, forType: .rtf); one.setString("bold", forType: .string); two.setData(picture, forType: .png)
        board.writeObjects([one, two])
        #expect(await copy("mine", as: maya))
        #expect(await paste(as: maya) == "mine")
        #expect(board.pasteboardItems?.count == 2)
        #expect(board.pasteboardItems?.first?.data(forType: .rtf) == rich && board.pasteboardItems?.last?.data(forType: .png) == picture)
        #expect(board.pasteboardItems?.first?.types.contains(.init("org.nspasteboard.TransientType")) == false)
    }

    @Test func whatTheUserCopiesMeanwhileStays() async {
        #expect(await copy("mine", as: maya))
        _ = await Hand.$current.withValue(maya) { await AgentClipboard.through(.paste) { put("just now") } }
        #expect(board.string(forType: .string) == "just now")
    }

    @Test func aNewRequestMeansTheUsersNewestCopy() async {
        #expect(await copy("mine", as: maya))
        AgentClipboard.begin(hand: maya.key)
        #expect(await paste(as: maya) == "mine")
        put("newer")
        // In the middle of a request the agent's own stays.
        #expect(await paste(as: maya) == "mine")
        AgentClipboard.begin(hand: maya.key)
        #expect(await paste(as: maya) == "newer")
    }

    @Test func nothingCopiedKeepsBoth() async {
        #expect(await copy("mine", as: maya))
        AgentClipboard.patience = 1   // nothing comes, so this waits all of it
        let r = await Hand.$current.withValue(maya) { await AgentClipboard.through(.copy) {} }
        AgentClipboard.patience = 10
        #expect(!r.copied)
        #expect(await paste(as: maya) == "mine")
        #expect(board.string(forType: .string) == "the user's")
    }

    @Test func givingItToTheUser() async {
        #expect(await copy("mine", as: maya))
        await Hand.$current.withValue(maya) { await AgentClipboard.give(AgentClipboard.mine!) }
        #expect(board.string(forType: .string) == "mine")
    }

    @Test func whatCopiesAndWhatPastes() {
        #expect(AgentClipboard.move(of: "cmd+c") == .copy && AgentClipboard.move(of: "Command + X") == .copy)
        #expect(AgentClipboard.move(of: "cmd+v") == .paste && AgentClipboard.move(of: "cmd+shift+alt+v") == .paste)
        for k in ["c", "ctrl+c", "cmd+shift+c", "cmd+a", "v"] { #expect(AgentClipboard.move(of: k) == nil) }
        #expect(AgentClipboard.move(named: "Copy Link") == .copy && AgentClipboard.move(named: "Cut") == .copy)
        #expect(AgentClipboard.move(named: "Paste and Match Style") == .paste)
        for t in ["Copyright", "Cute", "Send a copy", ""] { #expect(AgentClipboard.move(named: t) == nil) }
    }
}
