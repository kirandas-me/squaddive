import SwiftUI

/// Settings › General › Brain: the user's ChatGPT plan, Gemini, OpenRouter, and models on their own Mac or server. One provider at a time.
struct OtherModels: View {
    @ObservedObject private var settings = Settings.shared
    @ObservedObject private var catalog = ModelCatalog.shared
    @State private var provider: Settings.Provider
    @State private var key = ""
    @State private var address: String
    @State private var modelID = ""
    @State private var search = ""
    @State private var checking = false
    @State private var note: (text: String, good: Bool)?

    init() {
        // Opens on the one in use.
        let mine = Settings.provider(of: Settings.shared.model)
        let p = mine.isOther ? mine : Settings.Provider.others.first { Settings.shared.hasKey(for: $0) } ?? .chatgpt
        _provider = State(initialValue: p)
        _address = State(initialValue: p.hasOwnAddress ? ModelCatalog.shared.base(p) ?? "" : "")
    }

    var body: some View {
        let source = settings.keySource(for: provider), ready = settings.hasKey(for: provider)
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Other models")
                Picker("Other models", selection: $provider) {
                    ForEach(Settings.Provider.others, id: \.self) { p in Text(p == .custom ? "Your server (OpenAI-compatible)" : p.label).tag(p) }
                }
                .labelsHidden().frame(width: 230)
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
            models
        }
        .onChange(of: provider) { _, p in address = p.hasOwnAddress ? catalog.base(p) ?? "" : ""; key = ""; modelID = ""; search = ""; note = nil }
    }

    private var about: String {
        switch provider {
        case .chatgpt: return "Uses your plan through OpenAI's Codex CLI, signed in with ChatGPT. \(Brand.appName) never sees that sign-in."
        case .gemini: return "Google's models. Or put GEMINI_API_KEY=… in \(Brand.dataPath)/.env."
        case .openrouter: return "One key for models from many makers. Or put OPENROUTER_API_KEY=… in \(Brand.dataPath)/.env."
        case .ollama: return "Models on this Mac: free, private, no key. Pick one that can use tools."
        case .lmstudio: return "Models on this Mac: free, private, no key. Start LM Studio's server, and load the model with a context of 32k or more."
        default: return "vLLM, llama.cpp or any server that speaks OpenAI's chat completions. Outside your own network it needs https."
        }
    }

    /// What was found, with a switch for each: ticked ones are in the model menus.
    @ViewBuilder private var models: some View {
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
        if Settings.provider(of: settings.model) == provider { settings.model = "claude-opus-5-5"; settings.model = settings.resolve(settings.model) }
        key = ""; address = provider.hasOwnAddress ? provider.defaultBase ?? "" : ""
        note = (settings.hasKey(for: provider) ? "Removed. Its key is still in \((settings.keySource(for: provider) as NSString).abbreviatingWithTildeInPath)." : "Removed.", true)
    }
}
