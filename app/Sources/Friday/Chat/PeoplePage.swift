import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// Friends and family the agents should know: who they are to the user, details, and faces to recognise.
struct PeoplePage: View {
    @ObservedObject var people = People.shared
    @State private var editing: Person?
    @State private var result = ""
    @State private var identifying = false

    var body: some View {
        PageScaffold(title: "People",
                     subtitle: "\(people.people.count) \(people.people.count == 1 ? "person" : "people") · faces and details stay on this Mac",
                     actions: {
                         HStack(spacing: 8) {
                             Menu {
                                 Button("A photo…") { identifyFile() }
                                 Button("What's on screen") { identify("screen") }
                                 Button("The camera") { identify("camera") }
                             } label: { Label(identifying ? "Looking…" : "Who's this?", systemImage: "faceid") }
                             .fixedSize().disabled(identifying || people.people.isEmpty)
                             Button { editing = Person(name: "") } label: { Label("Add person", systemImage: "plus") }
                         }
                         .controlSize(.small)
                     }) {
            if !result.isEmpty {
                HStack(alignment: .top, spacing: 10) {
                    IconTile(symbol: "faceid", tint: DS.accent, size: 28)
                    Text(result).text(.body).textSelection(.enabled)
                }
                .board(padding: 14)
                .transition(.blurFade)
            }
            if people.people.isEmpty {
                VStack(spacing: 12) {
                    IconTile(symbol: "person.2", size: 44)
                    Text("Tell Friday about the people in your life").text(.heading)
                    Text("Add friends and family with how they relate to you and anything worth knowing — birthdays, what they like, how to reach them. Add a few clear photos and the agents can recognise them in pictures, on screen or on camera. You can also just tell an agent: \"my sister Priya lives in Pune, here's her photo\".")
                        .font(.system(size: 12.5)).foregroundStyle(DS.ink2).multilineTextAlignment(.center).frame(maxWidth: 520)
                    Button { editing = Person(name: "") } label: { Label("Add person", systemImage: "plus") }.buttonStyle(.pill(.primary)).padding(.top, 4)
                }
                .frame(maxWidth: .infinity).padding(.vertical, 50)
            }
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 240), spacing: 12)], spacing: 12) {
                ForEach(people.people) { p in
                    Button { editing = p } label: { PersonCard(person: p) }.buttonStyle(.plain)
                }
            }
        }
        .sheet(item: $editing) { p in PersonEditor(original: p) { editing = nil } }
    }

    private func identifyFile() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.image]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        identify(nil, path: url.path)
    }

    private func identify(_ source: String?, path: String? = nil) {
        identifying = true
        Task {
            var input: [String: Any] = ["action": "identify"]
            if let source { input["source"] = source }
            if let path { input["path"] = path }
            let r = await Tools.runPeople(input, ctx: nil)
            result = r.content as? String ?? ""
            identifying = false
        }
    }
}

struct PersonAvatar: View {
    let person: Person
    var size: CGFloat = 44
    var body: some View {
        Group {
            if let f = person.photos.first, let img = NSImage(contentsOf: People.shared.photoURL(person, f)) {
                Image(nsImage: img).resizable().scaledToFill()
            } else {
                Text(String(person.name.prefix(1)).uppercased()).font(.system(size: size * 0.4, weight: .medium)).foregroundStyle(DS.ink2)
                    .frame(maxWidth: .infinity, maxHeight: .infinity).background(DS.tile)
            }
        }
        .frame(width: size, height: size).clipShape(Circle())
        .overlay(Circle().strokeBorder(DS.lineStrong))
    }
}

private struct PersonCard: View {
    let person: Person
    @State private var hover = false
    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            PersonAvatar(person: person, size: 52)
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(person.name).text(.headline)
                    if !person.relation.isEmpty { Chip(text: person.relation) }
                }
                if !person.details.isEmpty { Text(person.details).text(.caption, DS.ink2).lineLimit(3).padding(.top, 2) }
                Spacer(minLength: 0)
                HStack(spacing: 10) {
                    Label("\(person.faces.count)", systemImage: "faceid").help("Face photos")
                    if let b = person.birthday { Label(b, systemImage: "gift") }
                }
                .font(.system(size: 10.5, weight: .medium)).monospacedDigit().foregroundStyle(DS.ink3)
            }
            Spacer(minLength: 0)
        }
        .padding(14)
        .frame(maxWidth: .infinity, minHeight: 128, maxHeight: 128, alignment: .topLeading)
        .background(RoundedRectangle(cornerRadius: DS.rBoard, style: .continuous).fill(hover ? DS.boardHover : DS.board))
        .contentShape(RoundedRectangle(cornerRadius: DS.rBoard, style: .continuous))
        .onHover { hover = $0 }
        .animation(Motion.snap, value: hover)
    }
}

private struct PersonEditor: View {
    let original: Person
    let done: () -> Void
    @ObservedObject var people = People.shared
    @State private var p = Person(name: "")
    @State private var aliases = ""
    @State private var status = ""
    @State private var busy = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 12) {
                PersonAvatar(person: p, size: 56)
                VStack(alignment: .leading) {
                    Text(p.name.isEmpty ? "New person" : p.name).font(.system(size: 16, weight: .medium))
                    Text("\(p.faces.count) face photo\(p.faces.count == 1 ? "" : "s")").font(.system(size: 11)).foregroundStyle(DS.ink2)
                }
            }
            Form {
                TextField("Name", text: $p.name)
                TextField("Relation to you", text: $p.relation, prompt: Text("sister, best friend, manager…"))
                TextField("Also called", text: $aliases, prompt: Text("nicknames, comma-separated"))
                TextField("Birthday", text: Binding(get: { p.birthday ?? "" }, set: { p.birthday = $0.isEmpty ? nil : $0 }), prompt: Text("1994-03-12"))
                TextField("Phone", text: Binding(get: { p.phone ?? "" }, set: { p.phone = $0.isEmpty ? nil : $0 }))
                TextField("Email", text: Binding(get: { p.email ?? "" }, set: { p.email = $0.isEmpty ? nil : $0 }))
                TextField("Details", text: $p.details, prompt: Text("Anything the agents should know"), axis: .vertical).lineLimit(3...8)
            }
            .formStyle(.grouped)
            if !p.photos.isEmpty {
                ScrollView(.horizontal) {
                    HStack(spacing: 8) {
                        ForEach(p.photos, id: \.self) { f in
                            if let img = NSImage(contentsOf: people.photoURL(p, f)) {
                                Image(nsImage: img).resizable().scaledToFill().frame(width: 54, height: 54).clipShape(RoundedRectangle(cornerRadius: 8))
                            }
                        }
                    }
                }
            }
            if !status.isEmpty { Text(status).font(.system(size: 11.5)).foregroundStyle(DS.ink2) }
            HStack {
                Button { addPhotos() } label: { Label("Add face photos…", systemImage: "photo.badge.plus") }.disabled(p.name.isEmpty || busy)
                if people.people.contains(where: { $0.id == p.id }) {
                    Button(role: .destructive) { people.remove(p.id); done() } label: { Text("Delete") }
                }
                Spacer()
                Button("Cancel", action: done).buttonStyle(.pill).keyboardShortcut(.cancelAction)
                Button("Save") { commit(); done() }.buttonStyle(.pill(.primary)).keyboardShortcut(.defaultAction).disabled(p.name.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
        .padding(20).frame(width: 520)
        .onAppear { p = original; aliases = original.aliases.joined(separator: ", ") }
    }

    private func commit() {
        p.aliases = aliases.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        p = people.upsert(p)
    }

    private func addPhotos() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.image]
        panel.allowsMultipleSelection = true
        guard panel.runModal() == .OK else { return }
        commit()
        busy = true
        Task {
            var msgs: [String] = []
            for u in panel.urls { msgs.append(await people.addPhoto(p.id, from: u)) }
            if let fresh = people.people.first(where: { $0.id == p.id }) { p = fresh }
            status = msgs.joined(separator: "\n")
            busy = false
        }
    }
}
