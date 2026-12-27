import AppKit
import SwiftUI

// MARK: Editor

struct WidgetEditor: View {
    let original: DashWidget?
    let done: () -> Void
    @State private var title = ""
    @State private var kind = "markdown"
    @State private var size = "m"
    @State private var icon = ""
    @State private var sourceType = "agent"
    @State private var prompt = ""
    @State private var script = ""
    @State private var url = ""
    @State private var path = ""
    @State private var tool = ""
    @State private var args = "{}"
    @State private var every = 60
    @State private var auto = false
    @State private var location = ""
    @State private var dataJSON = "{}"
    @State private var error = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(original == nil ? "New widget" : "Edit \(original!.title)").font(.system(size: 15, weight: .medium))
            Form {
                TextField("Title", text: $title)
                Picker("Kind", selection: $kind) { ForEach(Dashboard.kinds.keys.sorted(), id: \.self) { Text($0) } }
                Picker("Size", selection: $size) { Text("Small").tag("s"); Text("Medium").tag("m"); Text("Large").tag("l"); Text("Wide").tag("wide"); Text("Full").tag("full") }
                TextField("Icon (SF Symbol)", text: $icon)
                if kind == "weather" {
                    TextField("Location", text: $location, prompt: Text("e.g. London"))
                } else if !["activity", "reminders", "people", "notes", "checklist", "counter"].contains(kind) {
                    Picker("Data comes from", selection: $sourceType) {
                        Text("An agent").tag("agent"); Text("A script").tag("script"); Text("A URL (JSON)").tag("url"); Text("An MCP tool").tag("mcp"); Text("Push (API / webhook)").tag("push")
                    }
                    switch sourceType {
                    case "agent": TextField("What should the agent fetch or compute?", text: $prompt, axis: .vertical).lineLimit(3...8)
                    case "script": TextField("zsh — prints JSON", text: $script, axis: .vertical).lineLimit(3...8).font(.system(size: 12, design: .monospaced))
                    case "url": TextField("URL", text: $url); TextField("JSON path (optional)", text: $path, prompt: Text("e.g. data.items"))
                    case "mcp":
                        Picker("Tool", selection: $tool) {
                            Text("Choose…").tag("")
                            ForEach(MCPHub.shared.toolDefinitions().compactMap { $0["name"] as? String }, id: \.self) { Text($0).tag($0) }
                        }
                        TextField("Arguments (JSON)", text: $args).font(.system(size: 12, design: .monospaced))
                        TextField("JSON path (optional)", text: $path)
                    default: Text("Send data to POST /api/widgets/<id>/data (see Connect).").font(.system(size: 11)).foregroundStyle(DS.ink2)
                    }
                    if sourceType == "agent" { Toggle("Refresh on its own (each refresh is a model call)", isOn: $auto) }
                    if sourceType != "push", sourceType != "agent" || auto { Stepper("Refresh every \(every) min", value: $every, in: 1...1440, step: every < 15 ? 1 : 15) }
                }
                if original != nil, kind != "weather" {
                    TextField("Data (JSON)", text: $dataJSON, axis: .vertical).lineLimit(3...10).font(.system(size: 11, design: .monospaced))
                    Text(Dashboard.kinds[kind] ?? "").font(.system(size: 10.5)).foregroundStyle(DS.ink2)
                }
            }
            .formStyle(.grouped)
            if !error.isEmpty { Text(error).font(.system(size: 11)).foregroundStyle(DS.red) }
            HStack {
                Spacer()
                Button("Cancel", action: done).keyboardShortcut(.cancelAction)
                Button(original == nil ? "Add" : "Save", action: save).keyboardShortcut(.defaultAction).disabled(title.isEmpty)
            }
        }
        .padding(20)
        .frame(width: 520)
        .onAppear(perform: load)
    }

    private func load() {
        guard let w = original else { return }
        title = w.title; kind = w.kind; size = w.size; icon = w.icon ?? ""
        let d = w.dataObject
        location = d["location"] as? String ?? ""
        dataJSON = w.data
        if let s = w.source {
            sourceType = s.type; prompt = s.prompt ?? ""; script = s.script ?? ""; url = s.url ?? ""; path = s.path ?? ""
            tool = s.tool ?? ""; args = s.args ?? "{}"; every = max(1, (s.every ?? 3600) / 60); auto = (s.every ?? 0) > 0
        } else { sourceType = "push" }
    }

    private func save() {
        let d = Dashboard.shared
        var src: DashSource?
        if kind == "weather" { src = DashSource(type: "push", every: every * 60) }
        else if !["activity", "reminders", "people", "notes", "checklist", "counter"].contains(kind) {
            var s = DashSource(type: sourceType, every: sourceType == "agent" && !auto ? nil : every * 60)
            switch sourceType {
            case "agent": s.prompt = prompt
            case "script": s.script = script
            case "url": s.url = url; s.path = path.isEmpty ? nil : path
            case "mcp": s.tool = tool; s.args = args; s.path = path.isEmpty ? nil : path
            default: break
            }
            src = sourceType == "push" ? nil : s
        }
        if let w = original {
            var data: Any? = nil
            if dataJSON != w.data {
                guard let o = try? JSONSerialization.jsonObject(with: Data(dataJSON.utf8)) else { error = "Data isn't valid JSON."; return }
                data = o
            }
            d.update(w.id) { x in
                x.title = title; x.kind = kind; x.size = size; x.icon = icon.isEmpty ? nil : icon
                x.source = kind == "weather" ? x.source : src
            }
            if let data { d.setData(w.id, data) }
            if kind == "weather", location != (w.dataObject["location"] as? String ?? "") { d.patchData(w.id, ["location": location]); Task { await d.refresh(w.id) } }
        } else {
            var w = DashWidget(id: "", title: title, kind: kind, size: size, icon: icon.isEmpty ? nil : icon)
            w.source = kind == "weather" ? nil : src
            if kind == "weather" { w.data = Dashboard.json(["location": location]) }
            if kind == "checklist" { w.data = #"{"items": []}"# }
            if kind == "counter" { w.data = #"{"value": 0, "reset": "daily"}"# }
            d.add(w)
        }
        done()
    }
}

struct RecipeSheet: View {
    let recipe: Dashboard.Recipe
    let done: () -> Void
    @State private var prompt = ""
    @State private var location = ""
    @State private var auto = false
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label(recipe.title, systemImage: recipe.icon).font(.system(size: 15, weight: .medium))
            if recipe.kind == "weather" {
                TextField("City", text: $location, prompt: Text("e.g. London")).textFieldStyle(.tile)
            } else {
                Text("An agent does this and fills the widget. Change it to fit you.").font(.system(size: 12)).foregroundStyle(DS.ink2)
                TextEditor(text: $prompt).font(.system(size: 12.5)).frame(height: 150).scrollContentBackground(.hidden)
                    .padding(6).background(RoundedRectangle(cornerRadius: 8).fill(DS.board))
                Toggle("Refresh on its own every \(recipe.every / 60) minutes (each refresh is a model call)", isOn: $auto).font(.system(size: 12))
                if !recipe.extra.isEmpty { Text(recipe.extra).font(.system(size: 11)).foregroundStyle(DS.amber) }
            }
            HStack {
                Spacer()
                Button("Cancel", action: done).keyboardShortcut(.cancelAction)
                Button("Add") {
                    if recipe.kind == "weather" {
                        var r = recipe; r.data = Dashboard.json(["location": location])
                        Dashboard.shared.addRecipe(r, owner: Crew.shared.agents.isEmpty ? nil : Crew.shared.chief.id)
                    } else { Dashboard.shared.addRecipe(recipe, prompt: prompt, every: auto ? recipe.every : nil, owner: Crew.shared.agents.isEmpty ? nil : Crew.shared.chief.id) }
                    done()
                }
                .keyboardShortcut(.defaultAction)
                .disabled(recipe.kind == "weather" ? location.isEmpty : prompt.isEmpty)
            }
        }
        .padding(20).frame(width: 500)
        .onAppear { prompt = recipe.prompt }
    }
}

struct ConnectPopover: View {
    @ObservedObject var dash = Dashboard.shared
    @ObservedObject var gw = Gateway.shared
    @State private var reveal = false
    var body: some View {
        let base = "http://127.0.0.1:\(gw.port)/api"
        let exe = Bundle.main.executablePath ?? "/Applications/SquadDive.app/Contents/MacOS/SquadDive"
        VStack(alignment: .leading, spacing: 12) {
            Text("Let other agents program this dashboard").font(.system(size: 13, weight: .medium))
            row("MCP (Claude Code, Codex, Claude Desktop…)", "claude mcp add squaddive -- \"\(exe)\" --mcp")
            row("HTTP API", "curl -H 'Authorization: Bearer \(reveal ? dash.apiToken : "<token>")' \(base)/widgets")
            row("Push data to a widget (webhooks, scripts, Zapier…)", "curl -X POST -H 'Authorization: Bearer \(reveal ? dash.apiToken : "<token>")' -d '{\"data\":{\"value\":42}}' \(base)/widgets/<id>/data")
            HStack {
                Button(reveal ? "Hide token" : "Show token") { reveal.toggle() }
                Button("Copy token") { NSPasteboard.general.clearContents(); NSPasteboard.general.setString(dash.apiToken, forType: .string) }
                Button("Rotate") { dash.rotateToken() }
                Spacer()
            }
            .controlSize(.small)
            Text("Listens on this Mac only. A tunnel (Settings › Channels) makes it reachable from outside — the token is still required.")
                .font(.system(size: 10.5)).foregroundStyle(DS.ink2)
        }
        .padding(16).frame(width: 520)
    }
    private func row(_ title: String, _ cmd: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.system(size: 11)).foregroundStyle(DS.ink2)
            HStack(alignment: .top) {
                Text(cmd).font(.system(size: 11, design: .monospaced)).textSelection(.enabled).lineLimit(3)
                Spacer()
                Button { NSPasteboard.general.clearContents(); NSPasteboard.general.setString(cmd.replacingOccurrences(of: "<token>", with: dash.apiToken), forType: .string) } label: { Image(systemName: "doc.on.doc") }
                    .buttonStyle(.borderless).help("Copy")
            }
            .padding(8).background(RoundedRectangle(cornerRadius: 7).fill(DS.board))
        }
    }
}

/// The way out for a widget that can't show anything: the one click that signs in, allows or installs, or its agent to sort it out.
struct WidgetFix: View {
    let widget: DashWidget
    let error: String
    /// Only the buttons: the tile already says what is wrong.
    var plain = false
    @State private var busy = false
    @State private var note = ""

    private var server: String? {
        guard let t = widget.source?.tool, t.hasPrefix("mcp__") else { return nil }
        return t.dropFirst(5).components(separatedBy: "__").first
    }

    private struct Step { var label: String; var act: @MainActor () async -> String }

    private var direct: Step? {
        let none = Offer(title: "", actions: [])
        if let fix = widget.fix, let a = fix.actions.first {
            return Step(label: a.label) {
                let r = await Offers.perform(a, offer: fix, session: nil)
                _ = await Dashboard.shared.refresh(widget.id)
                return r
            }
        }
        if let server, error.contains("sign-in") || error.lowercased().contains("unauthorized") {
            return Step(label: "Sign in to \(server)") {
                let r = await Offers.perform(Offer.Action(label: "", kind: "sign_in", value: server), offer: none, session: nil)
                _ = await Dashboard.shared.refresh(widget.id)
                return r
            }
        }
        if let server, error.contains("isn't installed") {
            return Step(label: "Install \(server)") { await Offers.perform(Offer.Action(label: "", kind: "install", value: server), offer: none, session: nil) }
        }
        if let o = Offers.fromError(tool: widget.source?.tool ?? "", text: error), let a = o.actions.first {
            return Step(label: a.label) { await Offers.perform(a, offer: o, session: nil) }
        }
        return nil
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if !plain { Text(error).font(.system(size: 13)).foregroundStyle(DS.ink).fixedSize(horizontal: false, vertical: true) }
            if !note.isEmpty { BoardNote(note) }
            HStack(spacing: 7) {
                if let direct { TileButton(label: direct.label, primary: true) { go(direct) } }
                if !Crew.shared.agents.isEmpty {
                    let who = widget.keepers.first ?? Crew.shared.chief
                    TileButton(label: "Ask \(who.name)", primary: direct == nil) { go(Step(label: "") { ask(who) }) }
                        .help("\(who.name) sorts it out and fills the widget")
                }
            }
            .disabled(busy)
        }
    }

    private func go(_ s: Step) {
        guard !busy else { return }
        busy = true
        Task { note = await s.act(); busy = false }
    }

    private func ask(_ who: AgentProfile) -> String {
        let brief = "The dashboard widget “\(widget.title)” (id \(widget.id)) can't show real data yet: \(error). Fix it end to end: install or sign in to what it needs (use offer_options if I have to click something) or repair its source. Then refresh it and confirm it shows data."
        let s = Crew.shared.session(for: who)
        if s.isBusy { s.steer(brief) } else { s.run(brief, origin: "Dashboard", keepThread: true, display: "Fix “\(widget.title)” on my board") }
        return "\(who.name) is on it"
    }
}
