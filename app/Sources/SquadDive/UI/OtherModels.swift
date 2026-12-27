import SwiftUI

/// Settings › AI model: the user's ChatGPT plan, OpenRouter, and models on their own Mac or server. One provider at a time.
struct OtherModels: View {
    @ObservedObject private var settings = Settings.shared
    @ObservedObject private var catalog = ModelCatalog.shared
    @State private var provider: Settings.Provider
    @State private var key = ""
    @State private var address: String
    @State private var modelID = ""
    @State private var checking = false
    @State private var note: (text: String, good: Bool)?

    /// Gemini has a row of its own above, next to Claude and OpenAI.
    private static let offered = Settings.Provider.others.filter { $0 != .gemini }

    init() {
        // Opens on the one in use.
        let mine = Settings.provider(of: Settings.shared.model)
        let p = Self.offered.contains(mine) ? mine : Self.offered.first { Settings.shared.hasKey(for: $0) } ?? .chatgpt
        _provider = State(initialValue: p)
        _address = State(initialValue: p.hasOwnAddress ? ModelCatalog.shared.base(p) ?? "" : "")
    }

    var body: some View {
        let source = settings.keySource(for: provider), ready = settings.hasKey(for: provider)
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Other models")
                Picker("Other models", selection: $provider) {
                    ForEach(Self.offered, id: \.self) { p in Text(p == .custom ? "Your server (OpenAI-compatible)" : p.label).tag(p) }
                }
                .pill()
                if ready { Chip(text: "Ready", dot: DS.green) }
                Spacer()
                if let link = provider.keyLink { Link(provider == .chatgpt ? "Get Codex ↗" : "Get a key ↗", destination: URL(string: link)!).font(.system(size: 12, weight: .medium)).tint(DS.accent) }
                if ready { Button("Remove") { remove() }.help("Forget \(provider.label) in \(Brand.appName)\(provider == .chatgpt ? ". Codex stays signed in" : ", its key included")") }
            }
            HStack {
                if provider.hasOwnAddress { TextField(provider.defaultBase ?? "https://example.com/v1", text: $address).textFieldStyle(.tile) }
                if provider == .chatgpt { Hint(about); Spacer(minLength: 8) }
                else if !provider.isLocal {
                    SecureField(source.isEmpty ? (provider == .custom ? "API key, if it needs one" : "Paste a \(provider.label) API key")
                                : source == "Keychain" ? "Key stored in Keychain ✓  (paste to replace)" : "Using the key from \((source as NSString).abbreviatingWithTildeInPath)", text: $key)
                        .textFieldStyle(.tile)
                }
                if provider == .custom { TextField("Model name", text: $modelID).textFieldStyle(.tile).frame(width: 150).help("Only needed when the server doesn't list its models") }
                Button(checking ? "Checking…" : note?.good == false ? "Check again" : "Check") { check() }.disabled(checking)
            }
            .onSubmit(check)
            if let note {
                Label(note.text, systemImage: note.good ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                    .font(.system(size: 12)).foregroundStyle(note.good ? DS.green : DS.amber).fixedSize(horizontal: false, vertical: true)
            } else if !ready, provider != .chatgpt { Hint(about) }
            if provider == .ollama { GemmaOffer() }
            ModelToggles(provider: provider).id(provider)
        }
        .onChange(of: provider) { _, p in address = p.hasOwnAddress ? catalog.base(p) ?? "" : ""; key = ""; modelID = ""; note = nil }
    }

    private var about: String {
        switch provider {
        case .chatgpt: return "Uses your plan through OpenAI's Codex CLI, signed in with ChatGPT. \(Brand.appName) never sees that sign-in."
        case .openrouter: return "One key for models from many makers. Or put OPENROUTER_API_KEY=… in \(Brand.dataPath)/.env."
        case .ollama: return "Models on this Mac: free, private, no key. Pick one that can use tools."
        case .lmstudio: return "Models on this Mac: free, private, no key. Start LM Studio's server, and load the model with a context of 32k or more."
        default: return "vLLM, llama.cpp or any server that speaks OpenAI's chat completions. Outside your own network it needs https."
        }
    }

    private func check() {
        guard !checking else { return }
        checking = true; note = nil
        let p = provider, first = !settings.hasAnyKey
        Task {
            let r = await catalog.connect(p, typedKey: key, typedBase: address, modelID: modelID)
            checking = false
            guard p == provider else { return }
            switch r {
            case .success(let text):
                key = ""; modelID = ""; note = (text, true)
                if p.hasOwnAddress { address = catalog.base(p) ?? address }
                if first { settings.model = catalog.pick(0, p, preferred: settings.model) }   // the only model there is becomes the default
            case .failure(let f): note = (f.message, false)
            }
        }
    }

    private func remove() {
        catalog.remove(provider)
        // The default model goes with its provider, or that alone would keep it in use.
        if Settings.provider(of: settings.model) == provider { settings.model = "claude-opus-5-6"; settings.model = settings.resolve(settings.model) }
        key = ""; address = provider.hasOwnAddress ? provider.defaultBase ?? "" : ""
        note = (settings.hasKey(for: provider) ? "Removed. Its key is still in \((settings.keySource(for: provider) as NSString).abbreviatingWithTildeInPath)." : "Removed.", true)
    }
}

/// The models a provider offers, with a switch for each: ticked ones are in the model menus.
struct ModelToggles: View {
    var provider: Settings.Provider
    @ObservedObject private var catalog = ModelCatalog.shared
    @State private var search = ""

    @ViewBuilder var body: some View {
        let all = catalog.models(provider)
        let hits = search.isEmpty ? all.sorted { $0.shown && !$1.shown } : all.filter { $0.id.localizedCaseInsensitiveContains(search) || ($0.name ?? "").localizedCaseInsensitiveContains(search) }
        if !all.isEmpty {
            if all.count > 12 { TextField("Search \(all.count) models to add them to the menus", text: $search).textFieldStyle(.tile) }
            VStack(alignment: .leading, spacing: 6) {
                ForEach(hits.prefix(12)) { m in
                    HStack(spacing: 8) {
                        Toggle(ModelCatalog.name(m), isOn: Binding(get: { m.shown }, set: { catalog.show(m.id, provider, $0) }))
                            .toggleStyle(.checkbox).lineLimit(1).help("Show \(m.id) in the model menus")
                        Spacer(minLength: 8)
                        Text(facts(m)).font(.system(size: 11.5)).foregroundStyle(m.tools == false ? DS.amber : DS.ink3).lineLimit(1)
                    }
                }
                if hits.isEmpty { Hint("No model with that name.") }
                else if hits.count > 12 { Hint("\(hits.count - 12) more. Search to find them.") }
            }
            .padding(12).tile()
        }
    }

    private func facts(_ m: ModelCatalog.Model) -> String {
        var out: [String] = []
        if m.tools == false { out.append("Can chat, can't use tools") }
        if m.vision == false { out.append("no pictures") }
        if let c = m.context { out.append((c < ModelCatalog.smallContext ? "small context, " : "") + "\(c >= 1_000_000 ? "\(c / 1_000_000)M" : "\(c / 1000)k") tokens") }
        let full = "\(provider.rawValue)/\(m.id)"
        if provider == .chatgpt { out.append("included in your plan") }
        else if m.hosted == true { out.append("runs on Ollama's servers") }
        else if let (i, o, _) = catalog.price(full) { out.append(i == 0 && o == 0 ? "free" : String(format: "$%.2f in, $%.2f out per 1M", i, o)) }
        else { out.append("price unknown") }
        return out.joined(separator: " · ")
    }
}

/// Claude's or OpenAI's key: checked before it is kept, and where the one in use comes from.
struct ProviderKey: View {
    let provider: Settings.Provider
    /// Said while there is no key.
    let hint: String
    @ObservedObject private var settings = Settings.shared
    @StateObject private var setup = BrainSetup()

    var body: some View {
        let source = settings.keySource(for: provider), stored = settings.isStored(provider), checking = setup.checking != nil
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                SecureField(stored ? "\(provider.label) key stored in Keychain ✓  (paste to replace)" : "Paste an \(provider.label) API key", text: $setup.key)
                    .textFieldStyle(.tile).onSubmit(setup.save)
                Button(checking ? "Checking…" : "Save", action: setup.save).disabled(checking || setup.key.isEmpty)
            }
            if let note = setup.note {
                Label(note.text, systemImage: note.good ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                    .font(.system(size: 12)).foregroundStyle(note.good ? DS.green : DS.amber).fixedSize(horizontal: false, vertical: true)
            }
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(source.isEmpty ? hint : "Using the \(provider.label) key from \(source == "Keychain" ? "the Keychain" : (source as NSString).abbreviatingWithTildeInPath).")
                    .font(.system(size: 11)).foregroundStyle(DS.ink2).fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                if stored { Button("Remove") { setup.remove(provider) }.disabled(checking).help("Forget the \(provider.label) key in \(Brand.appName)") }
            }
        }
    }
}

/// Settings › AI model: the Gemini key, beside the Anthropic and OpenAI ones.
struct GeminiKey: View {
    @ObservedObject private var settings = Settings.shared
    @ObservedObject private var catalog = ModelCatalog.shared
    @State private var key = ""
    @State private var checking = false
    @State private var listed = false
    @State private var note: (text: String, good: Bool)?

    var body: some View {
        let source = settings.keySource(for: .gemini), ready = settings.hasKey(for: .gemini)
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                SecureField(source == "Keychain" ? "Gemini key stored in Keychain ✓  (paste to replace)" : "Paste a Gemini API key", text: $key)
                    .textFieldStyle(.tile).onSubmit(save)
                Button(checking ? "Checking…" : "Save", action: save).disabled(checking || key.isEmpty && !ready)
            }
            if let note {
                Label(note.text, systemImage: note.good ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                    .font(.system(size: 12)).foregroundStyle(note.good ? DS.green : DS.amber).fixedSize(horizontal: false, vertical: true)
            }
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(source.isEmpty ? "Or put GEMINI_API_KEY=… in \(Brand.dataPath)/.env. \(Self.billing)"
                     : "Using the Gemini key from \(source == "Keychain" ? "the Keychain" : (source as NSString).abbreviatingWithTildeInPath). \(Self.billing)")
                    .font(.system(size: 11)).foregroundStyle(DS.ink2).fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                if ready, !catalog.models(.gemini).isEmpty { Button(listed ? "Hide models" : "Models") { withAnimation(Motion.snap) { listed.toggle() } } }
                if ready { Button("Remove", action: remove).help("Forget the Gemini key in \(Brand.appName)") }
            }
            if listed, ready { ModelToggles(provider: .gemini) }
        }
    }

    static let billing = "Carbon and Neon need billing turned on in Google AI Studio. The others also work on its free tier, where Google may use what you send to improve its products."

    private func save() {
        guard !checking else { return }
        checking = true; note = nil
        let first = !settings.hasAnyKey
        Task {
            switch await catalog.connect(.gemini, typedKey: key) {
            case .success(let text):
                key = ""; note = (text, true)
                if first { settings.model = catalog.pick(0, .gemini, preferred: settings.model) }
            case .failure(let f): note = (f.message, false)
            }
            checking = false
            SpeechEngines.shared.refresh()
        }
    }

    private func remove() {
        catalog.remove(.gemini)
        if Settings.provider(of: settings.model) == .gemini { settings.model = "claude-opus-5-6"; settings.model = settings.resolve(settings.model) }
        listed = false
        note = (settings.hasKey(for: .gemini) ? "Removed. Its key is still in \((settings.keySource(for: .gemini) as NSString).abbreviatingWithTildeInPath)." : "Removed.", true)
        SpeechEngines.shared.refresh()
    }
}

/// Google's Gemma through Ollama: the size that suits this Mac, and its download.
struct GemmaOffer: View {
    /// In setup there is room for one line only.
    var brief = false
    @ObservedObject private var gemma = Gemma.shared
    @ObservedObject private var settings = Settings.shared
    @State private var pick = Gemma.fitting(memoryGB: Gemma.memoryGB)

    var body: some View {
        HStack(alignment: .center, spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).text(.bodyMedium)
                Text(detail).text(.caption, failed ? DS.amber : DS.ink2).fixedSize(horizontal: false, vertical: true)
                if case .fetching(_, let f) = gemma.state { SegmentMeter(fraction: f ?? 0, height: 4).padding(.top, 5) }
            }
            Spacer(minLength: 8)
            action.buttonStyle(.pill(.secondary, small: true))
        }
        .padding(12).tile()
        .animation(Motion.soft, value: gemma.state)
        .task { await gemma.look() }
    }

    private var failed: Bool { if case .failed = gemma.state { return true }; return false }
    private var fetching: Gemma.Size? { if case .fetching(let tag, _) = gemma.state { return Gemma.sizes.first { $0.tag == tag } }; return nil }
    private var here: Bool { gemma.installed.contains(pick.tag) }

    private var title: String {
        switch gemma.state {
        case .fetching(let tag, _): return "Downloading \(fetching?.name ?? tag)"
        default: return here ? pick.name : "Gemma on this Mac"
        }
    }

    private var detail: String {
        switch gemma.state {
        case .looking: return "Looking for Ollama…"
        case .missing where brief: return "Google's open model, free and private. Needs Ollama."
        case .stopped where brief: return "Google's open model, free and private. Ollama isn't running."
        case .ready where brief && !here: return "\(pick.name) suits this Mac. Free and private, but weaker than the cloud models."
        case .missing: return "Google's open model, free and private. It runs in Ollama, which isn't installed."
        case .stopped: return "Google's open model, free and private. Ollama is installed but isn't running."
        case .failed(let why): return why
        case .fetching(_, let f): return f.map { "\(Int($0 * 100))% of \(fetching?.size ?? pick.size)" } ?? "Starting…"
        case .ready:
            if here { return settings.model == "ollama/\(pick.tag)" ? "Your default model. Free, and nothing leaves this Mac." : "Downloaded. Free, and nothing leaves this Mac." }
            return "Google's open model, free and private. \(pick.name) suits this Mac's \(Gemma.memoryGB) GB of memory. Weaker than the cloud models."
        }
    }

    @ViewBuilder private var action: some View {
        switch gemma.state {
        case .looking: EmptyView()
        case .missing: Link("Get Ollama ↗", destination: URL(string: "https://ollama.com/download")!).font(.system(size: 12, weight: .medium)).tint(DS.accent)
        case .stopped: Button("Start Ollama") { gemma.start() }
        case .fetching: Button("Cancel") { gemma.cancel() }
        case .failed: Button("Try again") { gemma.dismiss() }
        case .ready:
            if !brief {
                Picker("Size", selection: $pick) {
                    ForEach(Gemma.sizes.filter { $0.needsGB <= max(8, Gemma.memoryGB) }) { Text("\($0.name), \($0.size)").tag($0) }
                }
                .pill()
            }
            if !here { Button("Download \(pick.size)") { gemma.get(pick.tag, bytes: pick.bytes) } }
            else if settings.model != "ollama/\(pick.tag)" { Button("Use it") { gemma.get(pick.tag, bytes: 0) } }
        }
    }
}
