import SwiftUI

/// Which question ⌥↩ and ⌥⎋ answer: the one the user is looking at. That is the chat in front, and without a question there the
/// first pill that has one. Only that card shows the keys, and nothing out of view is ever answered.
@MainActor
final class ApprovalKeys: ObservableObject {
    static let shared = ApprovalKeys()
    @Published private(set) var session: AgentSession?
    /// Called when the keys go to another card, or to none.
    var onChange: (() -> Void)?

    /// `front`: the runs of the chat in front, in the order they show. `pills`: those with a pill, from the top.
    static func pick(front: [AgentSession], pills: [AgentSession]) -> AgentSession? {
        front.first { $0.approval != nil } ?? pills.first { $0.approval != nil }
    }

    private var now: AgentSession? {
        let chat = ChatWindowController.shared
        let front = chat.group.map { g in g.members.compactMap { g.liveSession($0.id) } } ?? [chat.side ?? Crew.shared.mainSession(of: chat.agentID)].compactMap { $0 }
        return Self.pick(front: front.filter(chat.isShowing), pills: HUDController.shownSessions)
    }

    func look() {
        let s = now
        guard s !== session else { return }
        session = s
        onChange?()
    }

    /// Answers the card with the keys on it. One that has only just come in view is shown first. False when there is none.
    @discardableResult
    func answer(_ ok: Bool) -> Bool {
        guard let s = session, s === now, s.approval != nil else { look(); return session != nil }
        s.resolveApproval(ok)
        look()
        return true
    }
}

/// The key on a button of a question, while that question has the keys.
private struct KeyHint: ViewModifier {
    @ObservedObject private var keys = ApprovalKeys.shared
    let key: String
    let session: AgentSession
    func body(content: Content) -> some View { content.help(keys.session === session ? key : "") }
}

extension View {
    func keyHint(_ key: String, _ session: AgentSession) -> some View { modifier(KeyHint(key: key, session: session)) }
}
