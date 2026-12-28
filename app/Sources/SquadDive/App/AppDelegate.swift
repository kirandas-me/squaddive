import AppKit
import Carbon.HIToolbox
import Combine
import SwiftUI

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var bar: CommandBarController!
    private var started = false, links: [URL] = []
    private var hud: HUDController!
    private(set) var dock: DockController!
    private var bubble: DropBubbleController!
    /// What was under the pointer when push-to-talk began.
    private let spoken = ScreenMoment.Taking()
    private let ptt = PushToTalk()
    private(set) var statusItem: NSStatusItem!
    private var approvalKey: UInt32?
    private var cancelKey: UInt32?
    private var voiceKey: UInt32?
    private var voiceWatch: AnyCancellable?
    private var bag = Set<AnyCancellable>()

    func applicationDidFinishLaunching(_ note: Notification) {
        _ = WorldState.shared
        Settings.applyAppearance(Settings.shared.appearance)
        try? FileManager.default.createDirectory(at: Brand.dataDir, withIntermediateDirectories: true)
        Task.detached(priority: .utility) { _ = Workers.available }   // may start a login shell: not on the main thread

        Extensions.shared.reload()
        Crew.shared.load()
        if MainMenu.shared.inDock { MainMenu.shared.activate() } else { MainMenu.shared.install() }   // its menu bar is there before any window is
        ConversationStore.shared.readIndex()
        GroupChats.shared.load()
        GoogleAccount.shared.restoreIfNeeded()
        MCPHub.shared.sync()
        Task.detached { await ModelCatalog.shared.refreshAll() }
        UndoJournal.shared.start()
        Routines.shared.load()
        Task { await FileHistory.shared.backfillIfNeeded() }
        MemoryStore.shared.start()
        TaskBoard.shared.start()
        Speaker.shared.preload()
        VoiceEngine.shared.preload()

        bar = CommandBarController()
        hud = HUDController()
        hud.onOpen = { s in ChatWindowController.shared.pour(from: s.groupID.map { "group." + $0 } ?? s.agent.parentID ?? s.agent.id) { $0.show(run: s) } }
        ApprovalKeys.shared.onChange = { [weak self] in self?.crewChanged() }
        bubble = DropBubbleController()
        bubble.onRun = { [weak self] agent, target, prompt in
            CommandRouter.handle(prompt, explicitAgent: agent, viaVoice: self?.bubble.spoken == true, context: target.contextLine, attachments: target.paths, about: target.place)
        }
        bubble.onRunGroup = { members, target, prompt in
            // The box itself shows how it goes; the chat is one click away.
            GroupChats.shared.start(members: members, target: GroupTarget(target), request: prompt, show: false)
        }
        GroupChats.shared.onShow = { g in ChatWindowController.shared.showGroup(g.id) }
        dock = DockController()
        bubble.beside = { [weak self] in self?.dock.frame }
        Pour.shared.spout = { [weak self] in self?.dock.spout($0) }
        Pour.shared.dockWindow = { [weak self] in self?.dock.panel.windowNumber }
        hud.pressed = { [weak self] in self?.dock.pressed }
        AgentCursors.shared.homeOf = { [weak self] in self?.dock.orbCenter($0) }
        SquadHands.shared.dock = dock; SquadHands.shared.bubble = bubble
        dock.onTalk = { [weak self] agent in self?.bar.show(target: agent.isChief ? nil : agent) }
        dock.onDrop = { [weak self] agent, target, point in self?.bubble.open(agent: agent, target: target, at: point) }
        dock.onGroupDrop = { [weak self] members, target, point in self?.bubble.open(team: members, target: target, at: point) }
        dock.onGroupChat = { members in GroupChats.shared.start(members: members, target: nil, request: nil, show: true) }
        dock.onFilesDropped = { [weak self] agent, urls in
            let m = NSEvent.mouseLocation
            Ripple.play(at: m, tint: NSColor(DS.accent))
            self?.bubble.open(agent: agent, target: .dropped(urls), at: m, from: agent.id)
        }
        dock.onNewAgent = { Welcome.shared.show(.another) }
        dock.onDashboard = { ChatWindowController.shared.pour(from: "tool.board") { $0.go(.dashboard) } }
        dock.railFrames = { ChatWindowController.shared.railFrames }
        Welcome.shared.dockAside = { [weak self] away in self?.welcoming = away; self?.railCheck() }
        ChatWindowController.shared.onFront = { [weak self] _ in self?.railCheck() }
        ChatWindowController.shared.onCarry = { [weak self] in self?.dock.orbDragChanged($0) }
        ChatWindowController.shared.onLetGo = { [weak self] in self?.dock.orbDragEnded($0, home: $1) }
        Welcome.shared.home = { ChatWindowController.shared.railCenter($0) }
        Welcome.shared.open = { ChatWindowController.shared.show(agent: $0) }
        Welcome.shared.arrived = { ChatWindowController.shared.show(); ChatWindowController.shared.wantsFocus.toggle() }
        dock.onBoard = { ChatWindowController.shared.pour(from: "tool.tasks") { $0.go(.tasks) } }
        dock.onChat = { [weak self] agent in
            // Out of the chats button when that was clicked, or out of the agent whose menu it was.
            let button = self?.dock.pressed.flatMap { $0.at.timeIntervalSinceNow > -0.5 ? $0.id : nil }
            ChatWindowController.shared.pour(from: button ?? agent.id) { $0.show(agent: agent) }
        }
        TaskBoard.shared.onOpenBoard = { ChatWindowController.shared.go(.tasks) }
        ScreenPrivacy.shared.dockSetter = { [weak self] on in on ? self?.dock.show() : self?.dock.hide() }
        if !UserDefaults.standard.bool(forKey: "dock.hidden") { dock.show() }
        ScreenPrivacy.shared.start()

        Crew.shared.onPhaseChange = { [weak self] _, _ in self?.crewChanged() }

        // Work a crash, quit or reboot interrupted picks up where it left off (Settings › Advanced › Resume interrupted work).
        DispatchQueue.main.asyncAfter(deadline: .now() + 4) {
            let interrupted = RunLedger.shared.takeInterrupted()
            if Settings.shared.resumeInterrupted { RunLedger.shared.resume(interrupted) }
            // Then whoever was waiting for something: helpers and replies that were cut off, and waits that can go on.
            Waiters.shared.rearm(without: Expectations.shared.settleAfterRestart())
        }

        // Voice: hold Right ⌥ anywhere. If a drop bubble is open, the words go to that agent and target.
        // While Live mode is on it already hears everything, so push-to-talk stays out of its way.
        ptt.onStart = { [weak self] in guard !LiveMode.shared.isOn else { return }; self?.spoken.hear("this"); WakeWord.shared.pause(); VoiceEngine.shared.start() }
        ptt.onStop = { submit in guard !LiveMode.shared.isOn else { return }; VoiceEngine.shared.stop(submit: submit); WakeWord.shared.resume() }
        Takeover.shared.install()
        Gateway.shared.start()
        SleepWatch.shared.start()
        SleepWatch.shared.onWake.append { Heartbeat.shared.tick() }
        AlwaysOn.shared.start()
        Typing.shared.start()
        if !Welcome.isDue { StartAtLogin.shared.settle() }
        // Personal layer: dashboard widgets, reminders/alarms, people, and the proactive heartbeat.
        People.shared.load()
        Dashboard.shared.start()
        Alarms.shared.start()
        Heartbeat.shared.start()
        PersonalIndexer.shared.start()
        Proactive.shared.start()
        AwayMode.shared.start()
        // Hands-free: "Hey SquadDive" / "Hey <agent>" (Settings › Voices).
        // A new Mac is asked for the microphone in setup, with the switch for this next to it, not out of nowhere.
        if !Welcome.isDue { DispatchQueue.main.asyncAfter(deadline: .now() + 2) { WakeWord.shared.start() } }
        ptt.install()
        voiceWatch = VoiceEngine.shared.$state.receive(on: DispatchQueue.main).sink { [weak self] _ in self?.crewChanged() }
        VoiceEngine.shared.onTranscript = { [weak self] text in
            guard let self else { return }
            let moment = self.spoken.take(for: text)
            if let a = VoiceEngine.shared.partner {
                CommandRouter.handle(text, explicitAgent: a.isChief ? nil : a, viaVoice: true, moment: moment)
            } else if ChatWindowController.shared.isKey {
                let c = ChatWindowController.shared
                c.draft = c.draft.isEmpty ? text : c.draft + " " + text
                c.send()
            } else if self.bubble.isOpen {
                self.bubble.submit(text, spoken: true)
            } else {
                CommandRouter.handle(text, explicitAgent: nil, viaVoice: true, moment: moment)
            }
        }

        setUpStatusItem()
        Hotkeys.shared.register(keyCode: kVK_Space, modifiers: Int(optionKey)) { [weak self] in self?.bar.toggle() }
        Hotkeys.shared.register(keyCode: kVK_Space, modifiers: Int(optionKey | controlKey)) { [weak self] in self?.bar.toggle() }
        Hotkeys.shared.register(keyCode: kVK_ANSI_D, modifiers: Int(optionKey | controlKey)) { [weak self] in self?.dock.toggle() }
        Hotkeys.shared.register(keyCode: kVK_ANSI_H, modifiers: Int(optionKey | controlKey)) { ScreenPrivacy.shared.toggleHideFromCapture() }
        Hotkeys.shared.register(keyCode: kVK_ANSI_T, modifiers: Int(optionKey | controlKey)) { Self.toggleBoard() }
        Hotkeys.shared.register(keyCode: kVK_ANSI_B, modifiers: Int(optionKey | controlKey)) { BackgroundMode.shared.toggle() }
        Hotkeys.shared.register(keyCode: kVK_ANSI_Z, modifiers: Int(optionKey | controlKey)) { [weak self] in self?.undoLast() }
        Hotkeys.shared.register(keyCode: kVK_ANSI_F, modifiers: Int(optionKey | controlKey)) { ChatWindowController.shared.show() }
        Hotkeys.shared.register(keyCode: kVK_ANSI_W, modifiers: Int(optionKey | controlKey)) { Self.toggleTeach() }
        Hotkeys.shared.register(keyCode: kVK_ANSI_L, modifiers: Int(optionKey | controlKey)) { LiveMode.shared.toggle() }

        // Test hook: SQUADDIVE_LIVE=1 switches Live mode on a few seconds after launch.
        if ProcessInfo.processInfo.environment["SQUADDIVE_LIVE"] == "1" {
            DispatchQueue.main.asyncAfter(deadline: .now() + 3) { LiveMode.shared.start() }
        }
        // Test hook: SQUADDIVE_TEST_RUN="text" runs a command a few seconds after launch, as if typed in the command bar.
        if let t = ProcessInfo.processInfo.environment["SQUADDIVE_TEST_RUN"], !t.isEmpty {
            DispatchQueue.main.asyncAfter(deadline: .now() + 3) { CommandRouter.handle(t, explicitAgent: nil, viaVoice: false) }
        }
        Updater.shared.start()
        started = true
        for u in links { Inbound.handle(url: u, bar: bar) }
        links = []
        if Welcome.isDue { Welcome.shared.show() }
    }

    /// squaddive:// links from other apps.
    func application(_ application: NSApplication, open urls: [URL]) {
        // The one that starts the app comes before there is anybody to take it.
        guard started else { links += urls; return }
        for u in urls { Inbound.handle(url: u, bar: bar) }
    }

    /// A click on the Dock icon opens the window (or brings it back).
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        ChatWindowController.shared.show()
        return false
    }

    /// Right-click on the Dock icon.
    func applicationDockMenu(_ sender: NSApplication) -> NSMenu? {
        let m = NSMenu()
        for (title, action) in [("Ask…", #selector(openBar)), ("Go Live", #selector(toggleLive)), ("Hide Dock", #selector(toggleDock))] {
            let i = m.addItem(withTitle: title, action: action, keyEquivalent: "")
            i.target = self; _ = validateMenuItem(i)
        }
        return m
    }

    /// A recording's file can only be played once it is finished.
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        let r = ScreenRecorder.shared
        guard r.isBusy else { return .terminateNow }
        Task {
            for _ in 0..<50 where r.isBusy && !r.recording { try? await Task.sleep(nanoseconds: 100_000_000) }
            _ = await r.stop()
            sender.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }

    func applicationWillTerminate(_ notification: Notification) { MCPHub.shared.stopAll(); Gateway.shared.stopTunnel(); ConversationStore.shared.flush(); AgentBrowser.shared.quit() }

    /// Approval and stop hotkeys exist only while needed, so they never steal keystrokes otherwise.
    private func crewChanged() {
        let crew = Crew.shared
        ApprovalKeys.shared.look()
        if ApprovalKeys.shared.session != nil {
            if approvalKey == nil {
                approvalKey = Hotkeys.shared.register(keyCode: kVK_Return, modifiers: Int(optionKey)) { ApprovalKeys.shared.answer(true) }
            }
        } else if let k = approvalKey { Hotkeys.shared.unregister(k); approvalKey = nil }

        // While it's listening, Esc alone throws the words away (⌥⎋ too, for when ⌥ is held to talk).
        let listening = VoiceEngine.shared.isActive
        if listening {
            if voiceKey == nil { voiceKey = Hotkeys.shared.register(keyCode: kVK_Escape, modifiers: 0) { VoiceEngine.shared.cancel() } }
        } else if let k = voiceKey { Hotkeys.shared.unregister(k); voiceKey = nil }

        if !crew.busySessions.isEmpty || listening {
            if cancelKey == nil {
                cancelKey = Hotkeys.shared.register(keyCode: kVK_Escape, modifiers: Int(optionKey)) {
                    if VoiceEngine.shared.isActive { VoiceEngine.shared.cancel(); return }
                    if ApprovalKeys.shared.answer(false) {}
                    else if ChatWindowController.shared.isFront, ChatWindowController.shared.stopWhatShows() {}
                    else { Crew.shared.busySessions.last?.cancel() }
                }
            }
        } else if let k = cancelKey { Hotkeys.shared.unregister(k); cancelKey = nil }
        updateStatusIcon()
    }

    /// The dock steps aside for the window, which has the same rail, and for a first run.
    private var welcoming = false
    private func railCheck() { dock.setAside(welcoming || ChatWindowController.shared.isFront) }

    // MARK: Menu bar

    /// Only what is wanted while another app is in front. Everything else is in the menu bar (`MainMenu`).
    private func setUpStatusItem() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        updateStatusIcon()
        let menu = NSMenu()
        func add(_ title: String, _ action: Selector, _ key: String = "", _ mods: NSEvent.ModifierFlags = [.control, .option]) {
            let i = menu.addItem(withTitle: title, action: action, keyEquivalent: key)
            i.keyEquivalentModifierMask = mods; i.target = self
        }
        add("Open \(Brand.appName)", #selector(openChat), "f")
        add("Ask…", #selector(openBar), " ", .option)
        add("Go Live", #selector(toggleLive), "l")
        menu.addItem(.separator())
        add("Hide Dock", #selector(toggleDock), "d")
        // These three are there only while there is something to stop.
        add("Stop Everything", #selector(stopEverything))
        add("Stop Screen Recording", #selector(toggleRecording))
        add("Done Watching", #selector(watchAndLearn), "w")
        menu.addItem(.separator())
        add("Settings…", #selector(openSettings), ",", .command)
        add("Quit \(Brand.appName)", #selector(quit), "q", .command)
        menu.delegate = self
        statusItem.menu = menu
    }

    private func updateStatusIcon() {
        let crew = Crew.shared
        MainMenu.shared.badge(crew.sessions.filter { $0.phase == .awaitingApproval }.count)
        if crew.oldestAwaitingApproval != nil {
            let img = NSImage(systemSymbolName: "exclamationmark.circle.fill", accessibilityDescription: "\(Brand.appName) needs your OK")
            img?.isTemplate = true
            statusItem?.button?.image = img
        } else {
            statusItem?.button?.image = SquadDiveMark.menuBar(working: !crew.busySessions.isEmpty)
        }
    }

    @objc func openBar() { bar.show() }
    @objc func toggleLive() { LiveMode.shared.toggle() }
    @objc func talk() { VoiceEngine.shared.toggle() }
    @objc func toggleDock() { dock.toggle() }
    @objc func stopEverything() { LiveMode.shared.stopEverything() }
    @objc func toggleCapture() { ScreenPrivacy.shared.toggleHideFromCapture() }
    @objc func watchAndLearn() { Self.toggleTeach() }
    /// ⌃⌥W: start watching, or finish and name what was shown.
    static func toggleTeach() {
        if Demonstration.shared.recording { Task { _ = await Teach.shared.done(name: nil, goal: nil) } }
        else { Teach.shared.start() }
    }
    @objc func toggleRecording() {
        let r = ScreenRecorder.shared
        Task { @MainActor in
            let msg = r.recording ? await r.stop() : await r.start(kind: "screen", app: nil, window: nil, display: nil, audio: true, mic: false, seconds: nil, path: nil)
            if msg.hasPrefix("Error") || !r.recording, let file = r.file, !msg.hasPrefix("Error") { NSWorkspace.shared.activateFileViewerSelecting([file]) }
            if msg.hasPrefix("Error") { Tools.notify(title: "Screen recording", body: msg, speak: false) }
        }
    }
    @objc func toggleBackground() { BackgroundMode.shared.toggle() }

    /// ⌃⌥T: show the Tasks page, or hide the window if it is already in front.
    static func toggleBoard() {
        let c = ChatWindowController.shared
        if c.isKey, c.route == .tasks { c.close() } else { c.pour(from: "tool.tasks") { $0.go(.tasks) } }
    }
    @objc private func openChat() { ChatWindowController.shared.show() }
    @objc func undoLast() {
        // Prefer the session whose result is on screen, so its pill updates in place.
        if let s = Crew.shared.sessions.last(where: { $0.canUndo && $0.hudVisible }) { s.undo(); return }
        let r = UndoJournal.shared.undoLast()
        Crew.shared.session(for: Crew.shared.chief).showNotice(r)
    }
    @objc private func openSettings() { ChatWindowController.shared.go(.settings) }
    @objc private func quit() { NSApp.terminate(nil) }
}

extension AppDelegate: NSMenuDelegate, NSMenuItemValidation {
    func menuNeedsUpdate(_ menu: NSMenu) {
        for i in menu.items { if let shown = Self.isWanted(i.action) { i.isHidden = !shown }; _ = validateMenuItem(i) }
    }

    /// Whether an item that isn't always in the icon's menu has something to stop now. Nil for the others.
    private static func isWanted(_ action: Selector?) -> Bool? {
        switch action {
        case #selector(stopEverything): Crew.shared.anythingToStop
        case #selector(toggleRecording): ScreenRecorder.shared.recording
        case #selector(watchAndLearn): Demonstration.shared.recording
        default: nil
        }
    }

    /// The same items say the same thing in the icon's menu, the menu bar and the Dock.
    func validateMenuItem(_ i: NSMenuItem) -> Bool {
        switch i.action {
        case #selector(toggleLive): i.title = LiveMode.shared.isOn ? "Stop Live" : "Go Live"
        case #selector(talk): i.title = VoiceEngine.shared.isActive ? "Stop Talking" : "Talk"; return !LiveMode.shared.isOn
        case #selector(toggleDock): i.title = dock.isVisible ? "Hide Dock" : "Show Dock"
        case #selector(toggleRecording): i.title = ScreenRecorder.shared.recording ? "Stop Screen Recording" : "Record Screen"
        case #selector(watchAndLearn): i.title = Demonstration.shared.recording ? "Done Watching" : "Watch and Learn"
        case #selector(toggleBackground): i.state = BackgroundMode.shared.isOn ? .on : .off
        case #selector(toggleCapture): i.state = ScreenPrivacy.shared.hideFromCapture ? .on : .off
        case #selector(stopEverything): return Crew.shared.anythingToStop || LiveMode.shared.isOn
        case #selector(undoLast): return UndoJournal.shared.anythingToUndo
        default: break
        }
        return true
    }
}
