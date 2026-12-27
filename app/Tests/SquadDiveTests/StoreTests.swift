import Foundation
import Testing
@testable import SquadDive

/// What the user has in ~/.squaddive must survive a file that can't be read, and every update of the app.
@Suite("Stores", .serialized) @MainActor
struct StoreTests {
    init() { TestEnv.loadCrew() }

    private func folder() throws -> URL {
        let u = TestEnv.dataDir.appendingPathComponent("stores-\(UUID().uuidString.prefix(8))", isDirectory: true)
        try FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
        return u
    }

    private func names(_ dir: URL) -> [String] { ((try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []).sorted() }

    /// Runs `body` with another folder as the user's data. Nothing may await in it: other tests share the process.
    private func with<T>(data dir: URL, _ body: () throws -> T) rethrows -> T {
        setenv("SQUADDIVE_DATA_DIR", dir.path, 1)
        defer { setenv("SQUADDIVE_DATA_DIR", TestEnv.dataDir.path, 1) }
        return try body()
    }

    /// A backup from before there was a graph puts the graph back to nothing.
    @Test func restoringAnOldBackupDropsWhatCameLater() throws {
        let dir = try folder(), old = dir.appendingPathComponent("old", isDirectory: true)
        try FileManager.default.createDirectory(at: old, withIntermediateDirectories: true)
        try Data("Likes tea".utf8).write(to: old.appendingPathComponent("core.md"))
        with(data: dir) {
            let memory = MemoryStore(); memory.start()
            _ = memory.upsert(entities: [["name": "Priya", "type": "person", "summary": "A friend"]], relations: [], by: Crew.sampleChief)
            #expect(memory.nodes.contains { $0.name == "Priya" })
            _ = memory.restore(old)
            #expect(memory.nodes.isEmpty && memory.edges.isEmpty && memory.coreMemory.contains("tea"))
        }
    }

    @Test func aBrokenFileIsPutAsideAndNotWrittenOver() throws {
        let dir = try folder(), file = dir.appendingPathComponent("tasks.json"), broken = Data(#"[{"id": "t-1", "title": "Buy mi"#.utf8)
        try broken.write(to: file)
        #expect((SafeStore.list(file) as [TaskItem]).isEmpty)
        let aside = try #require(names(dir).first { $0.hasPrefix("tasks.json.corrupt-") })
        #expect(try Data(contentsOf: dir.appendingPathComponent(aside)) == broken && !FileManager.default.fileExists(atPath: file.path))
        #expect(SafeStore.write(Data("[]".utf8), to: file) && names(dir).count == 2)
    }

    @Test func oneBadRecordDoesNotTakeTheOthers() throws {
        let dir = try folder(), file = dir.appendingPathComponent("tasks.json")
        // The second has no title and the third a status nobody knows. The first is from before most fields existed.
        try Data(#"[{"id": "t-1", "title": "Milk"}, {"id": "t-2"}, {"id": "t-3", "title": "X", "status": "flying"}, "?"]"#.utf8).write(to: file)
        let tasks: [TaskItem] = SafeStore.list(file)
        #expect(tasks.map(\.id) == ["t-1"] && tasks[0].enabled && tasks[0].status == .inbox)
        #expect(names(dir).count == 2)
        // Read again before anything was saved, it isn't kept twice.
        _ = SafeStore.list(file) as [TaskItem]
        #expect(names(dir).count == 2)
    }

    @Test func aFileThatCannotBeMovedAsideIsNotSavedOver() throws {
        let dir = try folder(), file = dir.appendingPathComponent("alarms.json"), broken = Data("{".utf8)
        try broken.write(to: file)
        chmod(dir.path, 0o500)
        defer { chmod(dir.path, 0o700) }
        #expect((SafeStore.list(file) as [Alarm]).isEmpty)
        chmod(dir.path, 0o700)
        #expect(!SafeStore.write(Data("[]".utf8), to: file))
        #expect(try Data(contentsOf: file) == broken)
    }

    @Test func aPasswordThatLostItsLimitsIsNotOpenedUp() throws {
        let file = try folder().appendingPathComponent("vault.json")
        try Data(#"[{"name": "BANK", "kind": "password", "note": ""}, {"name": "SHOP", "sites": ["example.com"], "agents": ["pip"]}]"#.utf8).write(to: file)
        #expect((SafeStore.list(file) as [VaultEntry]).map(\.name) == ["SHOP"])
    }

    @Test func anAgentWithABrokenFileComesBack() throws {
        let dir = try folder()
        defer { Crew.shared.load() }   // the names that work by voice are shared
        try with(data: dir) {
            let crew = Crew()
            crew.save(AgentProfile(id: "nova", name: "Nova", color: "", icon: "", role: "", isChief: true, soul: "# Nova, Chief of Staff\n\nRuns the Mac."))
            crew.save(AgentProfile(id: "pip", name: "Mary Ann", color: "", icon: "", role: "", soul: "# Mary Ann — Researcher\n\nReads."))
            for id in ["nova", "pip"] { try Data("{\"id\"".utf8).write(to: crew.dir.appendingPathComponent("\(id)/agent.json")) }
            crew.load()
            #expect(Set(crew.agents.map(\.name)) == ["Nova", "Mary Ann"])
            #expect(crew.agents.filter(\.isChief).count == 1 && crew.agents.allSatisfy { $0.trust == TrustMode.askFirst.rawValue })
            #expect(crew.agent(named: "Mary Ann")?.soul.hasSuffix("Reads.") == true)
            crew.load()
            #expect(crew.agents.count == 2)
        }
    }

    /// `Fixtures/workspace` is the folder as version 0.1 leaves it, with made-up content. Don't update it when a type changes: add
    /// another beside it. If this fails, the app can no longer read what people already have.
    @Test func everythingFromVersion01StillLoads() throws {
        let dir = try folder().appendingPathComponent("data")
        try FileManager.default.copyItem(at: URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("Fixtures/workspace"), to: dir)
        defer { Crew.shared.load() }
        try with(data: dir) {
            let crew = Crew(); crew.load()
            #expect(crew.agents.map(\.name) == ["Nova", "Pip"] && crew.chief.spokenCall == "Hey Nova")
            #expect(crew.agents[1].tools == ["shell", "files"] && crew.agents[1].privateMemory && crew.agents[1].budgetUSD == 5 && crew.agents[1].soul.hasPrefix("# Pip"))
            let chat = try #require(ConversationStore().load("c-paper", agentID: "pip"))
            #expect(chat.meta.turns == 1 && chat.transcript.count == 2 && chat.transcript[1].steps.count == 1 && chat.transcript[1].offers?.count == 1 && chat.messages.count == 2)

            let board = TaskBoard(); board.load()
            #expect(board.tasks.map(\.id) == ["t-morning", "t-milk"] && board.tasks[0].history.count == 1 && board.tasks[0].recurrence?.weekdays?.count == 5)
            let alarms = Alarms(); alarms.load()
            #expect(alarms.alarms.count == 2 && alarms.alarms[1].agent == "nova")
            let dash = Dashboard(); dash.load()
            #expect(dash.widgets.map(\.id) == ["todo", "feed"] && dash.apiToken == "made-up-token" && dash.widgets[1].source?.every == 7200)
            #expect(Activity().items.count == 1)
            let people = People(); people.load()
            #expect(people.people.first?.handles == ["telegram": "ada"])
            #expect(Vault().entries.first?.agents == ["pip"])
            #expect(Spend().days["2026-12-20"]?["pip"]?.calls == 3)
            let gateway = Gateway(); gateway.load()
            #expect(gateway.contacts.count == 1 && gateway.pending.count == 1 && gateway.webhooks.first?.hits == 4 && gateway.publicURL == "https://hooks.example.com")
            let groups = GroupChats(); groups.load()
            #expect(groups.rooms.first?.messages.count == 2 && groups.rooms.first?.parts.first?.state == .stopped)
            let memory = MemoryStore(); memory.start()
            #expect(memory.nodes.count == 2 && memory.edges.count == 1 && memory.history.count == 1 && memory.lastDreamSummary == "Nothing new" && memory.coreMemory.contains("Sam"))
            #expect(AboutYou().details.age == 34)
            let undo = UndoJournal(); undo.start()
            #expect(undo.groups.first?.ops.count == 1)
            #expect(FileHistory().records.count == 1)
            let ideas = Proactive()
            #expect(ideas.nudges.count == 1 && ideas.digest.count == 1 && ideas.watches.count == 1)
            #expect(ModelCatalog(file: dir.appendingPathComponent("models.json")).models(.ollama).count == 1)
            let routines = Routines(); routines.load()
            #expect(routines.all.first?.steps.count == 2)
            #expect(PrivateApps.own.map(\.id) == ["com.example.diary"])
            #expect((SafeStore.list(dir.appendingPathComponent("runs.json")) as [RunLedger.Entry]).first?.sent?.count == 1)
        }
        let all = FileManager.default.enumerator(at: dir, includingPropertiesForKeys: nil)?.allObjects as? [URL] ?? []
        #expect(!all.isEmpty && !all.contains { $0.lastPathComponent.contains(".corrupt-") })
    }
}
