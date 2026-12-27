import AppKit
import SwiftUI

// First-run setup: a key, the Mac permissions, and how to call SquadDive. It opens by itself while there is no key or
// no Accessibility permission, and again from Settings › General › Run setup again.

/// Asks a provider whether a key works, with its free "list models" call.
enum KeyCheck {
    enum Result: Equatable {
        case ok, rejected
        case failed(String)
    }

    /// Anthropic keys start with "sk-ant-", OpenRouter's with "sk-or-", OpenAI's with "sk-", and Google's with "AIza" or, since
    /// 2026, "AQ.".
    static func provider(of key: String) -> Settings.Provider? {
        let k = key.trimmingCharacters(in: .whitespacesAndNewlines)
        if k.hasPrefix("sk-ant-") { return .anthropic }
        if k.hasPrefix("sk-or-") { return .openrouter }
        if k.hasPrefix("AIza") || k.hasPrefix("AQ.") { return .gemini }
        return k.hasPrefix("sk-") ? .openai : nil
    }

    static func run(_ key: String, for p: Settings.Provider) async -> Result {
        let k = key.trimmingCharacters(in: .whitespacesAndNewlines)
        // A header with a line break or a non-ASCII character in it can't be a key.
        guard !k.isEmpty, k.allSatisfy({ $0.isASCII && !$0.isWhitespace }) else { return .rejected }
        var r = URLRequest(url: URL(string: p == .anthropic ? "https://api.anthropic.com/v1/models" : "https://api.openai.com/v1/models")!, timeoutInterval: 15)
        if p == .anthropic {
            r.setValue(k, forHTTPHeaderField: "x-api-key")
            r.setValue("2023-06-01", forHTTPHeaderField: "anthropic-version")
        } else {
            r.setValue("Bearer \(k)", forHTTPHeaderField: "Authorization")
        }
        do {
            let (_, resp) = try await URLSession.shared.data(for: r)
            switch (resp as? HTTPURLResponse)?.statusCode ?? 0 {
            case 200..<300: return .ok
            case 401, 403: return .rejected
            case let c: return .failed("\(p.label) answered with error \(c). Try again in a minute.")
            }
        } catch { return .failed("Couldn't reach \(p.label): \(error.localizedDescription)") }
    }
}

@MainActor
final class SetupWindow: NSObject, NSWindowDelegate {
    static let shared = SetupWindow()
    private(set) var window: NSWindow?

    /// Without a key only plain commands work, so setup comes back at every launch until there is one. A missing permission only
    /// brings it up the first time: some people choose to go without.
    static var isDue: Bool {
        !Settings.shared.hasAnyKey || (!UserDefaults.standard.bool(forKey: "setupDone") && !AXIsProcessTrusted())
    }

    func show(step: Int = 0) {
        if let window { window.close() }
        let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 600, height: 650),
                         styleMask: [.titled, .closable, .fullSizeContentView], backing: .buffered, defer: false)
        w.titlebarAppearsTransparent = true
        w.titleVisibility = .hidden
        w.title = "Set up \(Brand.appName)"
        w.isReleasedWhenClosed = false
        w.isMovableByWindowBackground = true
        w.backgroundColor = DS.pageNS
        w.delegate = self
        w.contentView = NSHostingView(rootView: SetupView(step: step) { [weak self] in self?.finish() })
        w.center()
        window = w
        MainMenu.shared.activate()
        w.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        AccessModel.shared.start()
    }

    private func finish() {
        window?.close()
        ChatWindowController.shared.show()
    }

    func windowWillClose(_ notification: Notification) {
        UserDefaults.standard.set(true, forKey: "setupDone")
        AccessModel.shared.stop()
        WakeWord.shared.start()   // does nothing when it's off or already listening
        window = nil
    }
}

struct SetupView: View {
    @State var step = 0
    var done: () -> Void
    @ObservedObject private var settings = Settings.shared
    @ObservedObject private var access = AccessModel.shared
    @AppStorage("wakeWord") private var wakeWord = true
    @ObservedObject private var crew = Crew.shared
    /// What the user calls each ready-made role; the ones with a name join when the crew step is done.
    @State var names: [String: String] = [:]
    @State private var key = ""
    @State private var checking = false
    @State private var note: (text: String, good: Bool)?
    @State private var triedPlan = false
    /// A model server found running on this Mac.
    @State private var local: (provider: Settings.Provider, model: ModelCatalog.Model)?

    private var titles: [(String, String)] {
        [("Give \(Brand.appName) a brain", "Paste a key from Anthropic, OpenAI or Google. One is enough, and you can add the others any time."),
         ("Let it use your Mac", "Each one is your choice. \(Brand.appName) works with what you allow."),
         ("Name your squad", "\(Crew.chiefName) leads it. Give a name to anyone you want beside them, and add more any time."),
         ("You're set", "Four things to try first.")]
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                SquadDiveMarkView(size: 34)
                Spacer()
                HStack(spacing: 6) {
                    ForEach(0..<4, id: \.self) { i in
                        Capsule().fill(i == step ? DS.accent : DS.ink.opacity(0.12)).frame(width: i == step ? 20 : 6, height: 6)
                    }
                }
                .accessibilityElement().accessibilityLabel("Step \(step + 1) of 4")
            }
            Text(titles[step].0).font(.system(size: 26, weight: .medium)).tracking(-0.5).foregroundStyle(DS.ink).padding(.top, 22)
            Text(titles[step].1).font(.system(size: 13.5)).foregroundStyle(DS.ink2).padding(.top, 5)
                .fixedSize(horizontal: false, vertical: true)
            Group {
                switch step {
                case 0: keyStep
                case 1: permissionStep
                case 2: crewStep
                default: readyStep
                }
            }
            .padding(.top, 20)
            Spacer(minLength: 12)
            HStack {
                if step > 0 { Button("Back") { move(-1) }.buttonStyle(.pill(.ghost)) }
                Spacer()
                if step == 0, !settings.hasAnyKey { Button("Not now") { move(1) }.buttonStyle(.pill(.quiet)) }
                Button(step == 3 ? "Open \(Brand.appName)" : "Continue") { step == 3 ? done() : move(1) }
                    .buttonStyle(.pill(.primary)).keyboardShortcut(key.isEmpty ? .defaultAction : nil)
                    .disabled(step == 0 && !settings.hasAnyKey || step == 2 && nameProblem != nil)
            }
        }
        .padding(.horizontal, 36).padding(.top, 44).padding(.bottom, 26)
        .frame(width: 600, height: 650)
        .background(DS.page)
        .ignoresSafeArea()
    }

    private func move(_ by: Int) {
        if step == 2, by > 0 {
            for r in Crew.roles where !named(r).isEmpty { crew.hire(r, name: named(r)) }
            names = [:]
        }
        withAnimation(Motion.snap) { step += by }
    }

    // MARK: 1 · Key

    private var keyStep: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                provider(.anthropic, "Claude", "Opus 5.6, Sonnet 5.6, Haiku 5.5", "https://platform.claude.com/settings/keys")
                provider(.openai, "OpenAI", "GPT-6 Astra, Sol, Terra, Luna", "https://platform.openai.com/api-keys")
                provider(.gemini, "Gemini", "Gemini 4 Carbon, Neon, Hydrogen", Settings.Provider.gemini.keyLink!)
            }
            .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 8) {
                SecureField("Paste your key from any of the three", text: $key).textFieldStyle(.tile).onSubmit(save)
                Button(checking ? "Checking…" : "Save", action: save)
                    .buttonStyle(.pill(.primary)).disabled(checking || key.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
            if let note {
                Label(note.text, systemImage: note.good ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                    .font(.system(size: 12)).foregroundStyle(note.good ? DS.green : DS.amber).fixedSize(horizontal: false, vertical: true)
            }
            Hint("Your key is stored in this Mac's Keychain and is sent only to the provider it belongs to. You pay that provider for what your agents use; \(Brand.appName) itself is free.")
            plan
            otherModels
            Hint("No key yet? Plain commands work without one: press ⌥Space or hold Right ⌥, then \u{201C}scroll down\u{201D}, \u{201C}next tab\u{201D} or \u{201C}open Safari\u{201D}.")
            if Self.needsMove {
                Label("Drag \(Brand.appName) into your Applications folder and open it from there, so macOS remembers its permissions.", systemImage: "folder")
                    .font(.system(size: 12)).foregroundStyle(DS.amber).fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    /// Running from the disk image, or from the read-only copy macOS makes of an app opened where it was downloaded.
    private static let needsMove = ["/Volumes/", "/AppTranslocation/"].contains { Bundle.main.bundlePath.contains($0) }

    private func provider(_ p: Settings.Provider, _ name: String, _ models: String, _ link: String) -> some View {
        let on = settings.hasKey(for: p)
        return VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(name).font(.system(size: 14, weight: .medium)).foregroundStyle(DS.ink)
                Spacer()
                if on { Chip(text: "Ready", dot: DS.green) }
            }
            .frame(height: 21)
            Text(models).font(.system(size: 12)).foregroundStyle(DS.ink2).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            Link(on ? "Manage keys ↗" : "Get a key ↗", destination: URL(string: link)!).font(.system(size: 12, weight: .medium)).tint(DS.accent).padding(.top, 6)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .board(padding: 14)
    }

    private func save() {
        let k = key.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !checking, !k.isEmpty else { return }
        guard let p = KeyCheck.provider(of: k) else {
            note = ("That doesn't look like a key. Anthropic keys start with sk-ant-, OpenAI keys with sk-, Google's with AIza or AQ.", false); return
        }
        checking = true; note = nil
        if p.isOther { connect(p, key: k); return }
        Task {
            let r = await KeyCheck.run(k, for: p)
            checking = false
            switch r {
            case .ok:
                guard p == .anthropic ? settings.saveAPIKey(k) : settings.saveOpenAIKey(k) else {
                    note = ("The key works, but the Keychain wouldn't store it. Unlock the login keychain and try again.", false); return
                }
                settings.model = settings.resolve(settings.model)   // an OpenAI-only setup starts on an OpenAI model
                key = ""; note = ("\(p.label) key saved. It works.", true)
            case .rejected: note = ("\(p.label) didn't accept this key. Copy it again, or make a new one.", false)
            case .failed(let why): note = (why, false)
            }
        }
    }

    /// The ChatGPT plan, Gemini, OpenRouter or a local server: checked and listed by the catalog. A "Use it" button makes it
    /// the default model; a pasted key only does when nothing else is set up.
    private func connect(_ p: Settings.Provider, key k: String = "") {
        checking = true; note = nil
        Task {
            let first = k.isEmpty || !settings.hasAnyKey
            switch await ModelCatalog.shared.connect(p, typedKey: k) {
            case .success(let text):
                if first { settings.model = ModelCatalog.shared.pick(0, p, preferred: settings.model) }
                key = ""; note = ("\(p.label): \(text)", true)
            case .failure(let f): note = (f.message, false)
            }
            checking = false
        }
    }

    /// The ChatGPT plan, through the Codex CLI. Codex is started only by the button.
    private var plan: some View {
        HStack(spacing: 8) {
            let ready = settings.hasKey(for: .chatgpt)
            Hint(ready ? "Your ChatGPT plan is connected." : "Have a ChatGPT plan? Use it through OpenAI's Codex CLI, without an API key.")
            Spacer(minLength: 0)
            if !ready { Button(triedPlan ? "Check again" : "Use it") { triedPlan = true; connect(.chatgpt) }.buttonStyle(.pill(.secondary, small: true)).disabled(checking) }
        }
    }

    /// For everyone who wants none of the three: a model on this Mac, or another provider.
    private var otherModels: some View {
        VStack(alignment: .leading, spacing: 10) {
            if !settings.hasAnyKey { GemmaOffer(brief: true) }
            others
        }
    }

    private var others: some View {
        HStack(spacing: 8) {
            if let local, !settings.hasKey(for: local.provider) {
                Hint("\(local.provider.label) is running on this Mac with \(ModelCatalog.name(local.model)). It's free and private, and weaker than the cloud models\(local.model.tools == false ? ". This model can chat but can't use your Mac." : ".")")
                Spacer(minLength: 0)
                Button("Use it") { connect(local.provider) }.buttonStyle(.pill(.secondary, small: true)).disabled(checking)
            } else {
                Hint("Prefer OpenRouter, LM Studio or your own server? Add it in Settings.")
                Spacer(minLength: 0)
                Button("Open Settings") { SetupWindow.shared.window?.close(); ChatWindowController.shared.go(.settings, settingsTab: .general) }
                    .buttonStyle(.pill(.quiet, small: true))
            }
        }
        .task { local = await ModelCatalog.findLocal() }
    }

    // MARK: 2 · Permissions

    private var permissionStep: some View {
        VStack(spacing: 8) {
            ForEach(access.permissions) { p in
                HStack(spacing: 12) {
                    Image(systemName: p.symbol).font(.system(size: 15)).foregroundStyle(DS.ink2).frame(width: 24)
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 6) {
                            Text(p.name).font(.system(size: 13, weight: .medium)).foregroundStyle(DS.ink)
                            Text(p.id == "ax" ? "Needed" : p.id == "screen" ? "Recommended" : "Optional").font(.system(size: 11)).foregroundStyle(DS.ink3)
                        }
                        Text(p.why).font(.system(size: 12)).foregroundStyle(DS.ink2).fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 8)
                    if p.state == .granted { Chip(text: "Allowed", dot: DS.green) }
                    else { Button("Allow") { access.grant(p) }.buttonStyle(.pill(.secondary, small: true)).accessibilityLabel("Allow \(p.name)") }
                }
                .padding(12).tile()
            }
            Hint("Screen recording and full disk access start working after you quit and reopen \(Brand.appName).")
                .frame(maxWidth: .infinity, alignment: .leading).padding(.top, 4)
        }
    }

    // MARK: 3 · Crew

    private var crewStep: some View {
        VStack(spacing: 8) {
            crewRow(crew.chief.name, crew.chief.role) { AgentAvatar(agent: crew.chief, size: 34) } trailing: { Chip(text: "Leads", dot: DS.green) }
            ForEach(Crew.roles) { r in
                let typed = named(r)
                if let a = crew.agents.first(where: { $0.role == r.does }) {
                    crewRow(a.name, a.role) { AgentAvatar(agent: a, size: 34) } trailing: { Chip(text: "In your squad", dot: DS.green) }
                } else {
                    crewRow(typed.isEmpty ? r.title : typed, typed.isEmpty ? r.work : r.does) {
                        if typed.isEmpty {
                            Image(systemName: r.icon).font(.system(size: 14, weight: .medium)).foregroundStyle(DS.ink2).frame(width: 34, height: 34)
                                .overlay(Circle().strokeBorder(DS.ink.opacity(0.22), style: StrokeStyle(lineWidth: 1, dash: [3, 3])))
                        } else {
                            AgentAvatar(agent: r.profile(named: typed, id: r.id), size: 34)
                        }
                    } trailing: {
                        TextField("Name", text: Binding(get: { names[r.id] ?? "" }, set: { names[r.id] = $0 }))
                            .textFieldStyle(.tile).frame(width: 130).accessibilityLabel("Name for the \(r.title)")
                    }
                }
            }
            Hint(nameProblem ?? "Leave a name empty to skip that one.").frame(maxWidth: .infinity, alignment: .leading).padding(.top, 4)
        }
    }

    private func crewRow(_ title: String, _ detail: String, @ViewBuilder avatar: () -> some View, @ViewBuilder trailing: () -> some View) -> some View {
        HStack(spacing: 12) {
            avatar()
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.system(size: 13, weight: .medium)).foregroundStyle(DS.ink)
                Text(detail).font(.system(size: 12)).foregroundStyle(DS.ink2).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 8)
            trailing()
        }
        .padding(12).tile()
    }

    private func named(_ r: Crew.Role) -> String { (names[r.id] ?? "").trimmingCharacters(in: .whitespaces) }

    /// The first thing wrong with the names typed so far.
    private var nameProblem: String? {
        var before: [String] = []
        for n in Crew.roles.map(named) where !n.isEmpty {
            if let why = crew.problem(withName: n, besides: before) { return why }
            before.append(n)
        }
        return nil
    }

    // MARK: 4 · Ready

    private var readyStep: some View {
        VStack(alignment: .leading, spacing: 8) {
            tip("⌥ Space", "Ask from anywhere", "\u{201C}Summarize this\u{201D} means what you're looking at.")
            tip("Right ⌥", "Hold it and talk", "Speech is recognized on this Mac.")
            tip("Drag", "Drop an agent on a file, folder or window", "Hold ⇧ while you drag to gather a group first.")
            tip("⌃⌥ Z", "Undo what an agent did to your files", "File changes are backed up first, so you can take them back.")
            Toggle(isOn: $wakeWord) {
                VStack(alignment: .leading, spacing: 1) {
                    Text("Listen for \u{201C}Hey \(Crew.chiefName)\u{201D}").font(.system(size: 13, weight: .medium)).foregroundStyle(DS.ink)
                    Text("Keeps the microphone on. Speech is recognized on this Mac.").font(.system(size: 12)).foregroundStyle(DS.ink2)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .toggleStyle(.switch).controlSize(.small).padding(.horizontal, 12).padding(.vertical, 9).tile()
            VStack(alignment: .leading, spacing: 8) {
                Text("How much should \(Brand.appName) ask you?").font(.system(size: 13, weight: .medium)).foregroundStyle(DS.ink)
                PillTabs(selection: $settings.trust, options: [(.autonomous, "Work on its own"), (.askFirst, "Ask before it sends, deletes or buys")])
                Hint("You can change this in Settings. Passwords and system security stay off limits either way.")
            }
            .padding(.top, 10)
        }
    }

    private func tip(_ keys: String, _ title: String, _ detail: String) -> some View {
        HStack(spacing: 14) {
            Text(keys).font(.system(size: 12, weight: .medium)).foregroundStyle(DS.ink).frame(width: 72, height: 26)
                .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(DS.ink.opacity(0.06)))
            VStack(alignment: .leading, spacing: 1) {
                Text(title).font(.system(size: 13, weight: .medium)).foregroundStyle(DS.ink)
                Text(detail).font(.system(size: 12)).foregroundStyle(DS.ink2)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 12).padding(.vertical, 9).tile()
    }
}
