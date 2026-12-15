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
                Text(result).font(.system(size: 12)).textSelection(.enabled)
                    .padding(12).frame(maxWidth: .infinity, alignment: .leading)
                    .background(RoundedRectangle(cornerRadius: 10).fill(Palette.accent.opacity(0.08)))
            }
            if people.people.isEmpty {
                VStack(spacing: 10) {
                    Image(systemName: "person.2.crop.square.stack").font(.system(size: 34, weight: .light)).foregroundStyle(Palette.accent)
                    Text("Tell Friday about the people in your life").font(.system(size: 15, weight: .semibold))
                    Text("Add friends and family with how they relate to you and anything worth knowing — birthdays, what they like, how to reach them. Add a few clear photos and the agents can recognise them in pictures, on screen or on camera. You can also just tell an agent: \"my sister Priya lives in Pune, here's her photo\".")
                        .font(.system(size: 12.5)).foregroundStyle(.secondary).multilineTextAlignment(.center).frame(maxWidth: 520)
                    Button { editing = Person(name: "") } label: { Label("Add person", systemImage: "plus") }.padding(.top, 4)
                }
                .frame(maxWidth: .infinity).padding(.vertical, 50)
            }
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 240), spacing: 14)], spacing: 14) {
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
                Text(String(person.name.prefix(1)).uppercased()).font(.system(size: size * 0.42, weight: .semibold))
                    .frame(maxWidth: .infinity, maxHeight: .infinity).background(Palette.accent.opacity(0.18))
            }
        }
        .frame(width: size, height: size).clipShape(Circle())
        .overlay(Circle().strokeBorder(Color.primary.opacity(0.12)))
    }
}

private struct PersonCard: View {
    let person: Person
    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            PersonAvatar(person: person, size: 52)
            VStack(alignment: .leading, spacing: 3) {
                Text(person.name).font(.system(size: 14, weight: .semibold))
                if !person.relation.isEmpty { Text(person.relation).font(.system(size: 11.5)).foregroundStyle(Palette.accent) }
                if !person.details.isEmpty { Text(person.details).font(.system(size: 11.5)).foregroundStyle(.secondary).lineLimit(3) }
                HStack(spacing: 8) {
                    Label("\(person.faces.count)", systemImage: "faceid").help("Face photos")
                    if let b = person.birthday { Label(b, systemImage: "gift") }
                }
                .font(.system(size: 10.5)).foregroundStyle(.tertiary)
            }
            Spacer(minLength: 0)
        }
        .padding(14)
        .frame(maxWidth: .infinity, minHeight: 128, maxHeight: 128, alignment: .topLeading)
        .glass(RoundedRectangle(cornerRadius: 12, style: .continuous))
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
                    Text(p.name.isEmpty ? "New person" : p.name).font(.system(size: 16, weight: .semibold))
                    Text("\(p.faces.count) face photo\(p.faces.count == 1 ? "" : "s")").font(.system(size: 11)).foregroundStyle(.secondary)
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
            if !status.isEmpty { Text(status).font(.system(size: 11.5)).foregroundStyle(.secondary) }
            HStack {
                Button { addPhotos() } label: { Label("Add face photos…", systemImage: "photo.badge.plus") }.disabled(p.name.isEmpty || busy)
                if people.people.contains(where: { $0.id == p.id }) {
                    Button(role: .destructive) { people.remove(p.id); done() } label: { Text("Delete") }
                }
                Spacer()
                Button("Cancel", action: done).keyboardShortcut(.cancelAction)
                Button("Save") { commit(); done() }.keyboardShortcut(.defaultAction).disabled(p.name.trimmingCharacters(in: .whitespaces).isEmpty)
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
