import Foundation
import Testing
@testable import SquadDive

/// What a command is about to change must be found before it runs, or its changes can't be undone.
@Suite struct UndoTests {
    init() { _ = TestEnv.dataDir }      // copies go to a throwaway folder

    /// Runs a command in a fresh folder, undoes what was recorded, and says whether every file is back as it was.
    private func undoes(_ cmd: (String) -> String, sourceLocation: SourceLocation = #_sourceLocation) throws {
        let fm = FileManager.default
        let dir = fm.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent("undo-\(UUID().uuidString)")
        defer { try? fm.removeItem(at: dir) }
        try fm.createDirectory(at: dir.appendingPathComponent("my notes"), withIntermediateDirectories: true)
        for f in ["draft.txt", "b.txt", "my notes/c.txt"] { try "hello".write(to: dir.appendingPathComponent(f), atomically: true, encoding: .utf8) }
        func state() -> [String: String] {
            var out: [String: String] = [:]
            for case let f as String in fm.enumerator(atPath: dir.path)! { out[f] = try? String(contentsOf: dir.appendingPathComponent(f), encoding: .utf8) }
            return out
        }
        let was = state(), command = cmd(dir.path)
        let watch = ShellWatch(command, cwd: NSHomeDirectory())
        let p = Process(); p.executableURL = URL(fileURLWithPath: "/bin/zsh"); p.arguments = ["-c", "cd ~; \(command)"]
        try p.run(); p.waitUntilExit()
        #expect(state() != was, "the command should change something: \(command)", sourceLocation: sourceLocation)
        for op in watch.changes(seen: []) {
            switch op.kind {
            case .modified: try fm.removeItem(atPath: op.path); try fm.copyItem(atPath: op.backup!, toPath: op.path)
            case .trashed: try fm.moveItem(atPath: op.path, toPath: op.from!)
            case .created: try fm.removeItem(atPath: op.path)
            default: Issue.record("unexpected \(op.kind)")
            }
        }
        #expect(state() == was, "undone: \(command)", sourceLocation: sourceLocation)
    }

    @Test func editsAreFoundHoweverTheCommandNamesTheFile() throws {
        try undoes { "cd '\($0)' && sed -i '' 's/hello/goodbye/' draft.txt" }
        try undoes { "sed -i '' 's/hello/goodbye/' \($0)/draft.txt" }
        try undoes { "cd \"\($0)\"; cd 'my notes' && echo more >> c.txt" }
        try undoes { "cd \($0) && echo more >my\\ notes/c.txt" }
        try undoes { "cd \($0) && perl -pi -e 's/hello/bye/' *.txt" }
        try undoes { "cd \($0) && echo x | tee new.txt" }
        try undoes { "perl -e \"open(F, '>', '\($0)/draft.txt'); print F 'bye'\"" }
        try undoes { "cd \($0) && perl -e 'unlink \"b.txt\"'" }
    }

    @Test func unchangedFilesAreNotRecorded() throws {
        let f = FileManager.default.temporaryDirectory.appendingPathComponent("same-\(UUID().uuidString).txt")
        try "x".write(to: f, atomically: true, encoding: .utf8); defer { try? FileManager.default.removeItem(at: f) }
        #expect(ShellWatch("touch \(f.path)", cwd: "/").changes(seen: []).isEmpty)
    }
}
