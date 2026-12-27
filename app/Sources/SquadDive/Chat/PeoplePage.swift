import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// Friends and family the agents should know: who they are to the user, and details.
struct PeoplePage: View {
    @ObservedObject var controller: ChatWindowController
    @ObservedObject var people = People.shared
    @State private var editing: Person?

    var body: some View {
        PageScaffold(title: "Memory",
                     subtitle: "\(people.people.count) \(people.people.count == 1 ? "person" : "people") · details stay on this Mac",
                     actions: {
                         HStack(spacing: 8) {
                             Button { editing = Person(name: "") } label: { Label("Add person", systemImage: "plus") }
                             MemoryTabs(controller: controller)
                         }
                         .controlSize(.small)
                     }) {
            if people.people.isEmpty {
                VStack(spacing: 12) {
                    IconTile(symbol: "person.2", size: 44)
                    Text("Tell \(Crew.shared.chief.name) about the people in your life").text(.heading)
                    Text("Add friends and family with how they relate to you and anything worth knowing. Agents use it when a name comes up. You can also just tell an agent about someone.")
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
}

struct PersonAvatar: View {
    let person: Person
    var size: CGFloat = 44
    /// One just chosen, not saved yet.
    var picture: NSImage? = nil
    var body: some View {
        Group {
            if let img = picture ?? person.photos.last.flatMap({ NSImage(contentsOf: People.shared.photoURL(person, $0)) }) {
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
    @State private var picture: (url: URL, image: NSImage)?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 12) {
                PersonAvatar(person: p, size: 56, picture: picture?.image)
                Text(p.name.isEmpty ? "New person" : p.name).font(.system(size: 16, weight: .medium))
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
            if !status.isEmpty { Text(status).font(.system(size: 11.5)).foregroundStyle(DS.ink2) }
            HStack {
                Button("Choose picture…") { choosePicture() }
                if people.people.contains(where: { $0.id == p.id }) {
                    Button(role: .destructive) { people.remove(p.id); done() } label: { Text("Delete") }
                }
                Spacer()
                Button("Cancel", action: done).buttonStyle(.pill).keyboardShortcut(.cancelAction)
                Button("Save") { if commit() { done() } }.buttonStyle(.pill(.primary)).keyboardShortcut(.defaultAction).disabled(p.name.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
        .padding(20).frame(width: 520)
        .onAppear { p = original; aliases = original.aliases.joined(separator: ", ") }
    }

    /// Nothing is kept before this, so Cancel leaves everything as it was.
    private func commit() -> Bool {
        p.aliases = aliases.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        p = people.upsert(p)
        guard let picture else { return true }
        status = people.setPhoto(p.id, from: picture.url) ?? ""
        return status.isEmpty
    }

    private func choosePicture() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.image]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        guard let image = People.loadImage(url) else { status = "Couldn't read that image."; return }
        picture = (url, NSImage(cgImage: image, size: .zero)); status = ""
    }
}
