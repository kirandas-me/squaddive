import AppKit
import SwiftUI

/// Block-level Markdown for chat messages and the canvas: headings, paragraphs, nested/ordered/task lists,
/// block quotes, fenced code with syntax highlighting + copy, tables, rules. Inline styling (bold, italic, `code`,
/// links, ~~strike~~) uses Foundation's Markdown parser. Tolerates half-streamed text (an unclosed ``` fence).
enum MD {
    /// A reply that is just a JSON object/array is shown as a formatted JSON code block.
    static func jsonAsCode(_ text: String) -> String {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let f = t.first, f == "{" || f == "[", t.count < 200_000,
              let obj = try? JSONSerialization.jsonObject(with: Data(t.utf8)),
              let pretty = try? JSONSerialization.data(withJSONObject: obj, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
        else { return text }
        return "```json\n" + String(decoding: pretty, as: UTF8.self) + "\n```"
    }

    /// The first part of a long Markdown reply for small surfaces (the HUD pill); never cuts inside a code block.
    static func excerpt(_ text: String, maxChars: Int = 900, maxLines: Int = 16) -> (String, Bool) {
        let lines = text.components(separatedBy: "\n")
        var out: [String] = [], count = 0, inFence = false
        for l in lines {
            if out.count >= maxLines || count + l.count > maxChars {
                if inFence { out.append("```") }
                return (out.joined(separator: "\n"), true)
            }
            if l.trimmingCharacters(in: .whitespaces).hasPrefix("```") { inFence.toggle() }
            out.append(l); count += l.count + 1
        }
        return (text, false)
    }

    enum Align { case leading, center, trailing }
    struct Item: Equatable { var indent: Int; var marker: String?; var task: Bool?; var text: String }
    enum Block: Equatable {
        case heading(Int, String)
        case paragraph(String)
        case list([Item])
        case quote(String)
        case code(lang: String, text: String, closed: Bool)
        case table(header: [String], rows: [[String]], align: [Align])
        case rule
    }

    private static let memo = Memo<[Block]>()
    private static let listRE = try! NSRegularExpression(pattern: #"^(\s*)([-*+]|\d{1,3}[.)])\s+(\[[ xX]\]\s+)?(.*)$"#)
    /// Parsed blocks for a message, memoized so redraws (hover, scrolling) don't re-parse.
    static func blocks(_ text: String) -> [Block] { memo.value(for: text) { parse(jsonAsCode(text)) } }

    static func parse(_ src: String) -> [Block] {
        var blocks: [Block] = []
        let lines = src.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")
        var para: [String] = [], quote: [String] = [], items: [Item] = []
        var i = 0
        func flushPara() { if !para.isEmpty { blocks.append(.paragraph(para.joined(separator: "\n"))); para = [] } }
        func flushQuote() { if !quote.isEmpty { blocks.append(.quote(quote.joined(separator: "\n"))); quote = [] } }
        func flushList() { if !items.isEmpty { blocks.append(.list(items)); items = [] } }
        func flushAll() { flushPara(); flushQuote(); flushList() }
        func cells(_ t: String) -> [String] {
            var s = t.trimmingCharacters(in: .whitespaces)
            if s.hasPrefix("|") { s.removeFirst() }
            if s.hasSuffix("|") { s.removeLast() }
            return s.components(separatedBy: "|").map { $0.trimmingCharacters(in: .whitespaces) }
        }
        let listRE = Self.listRE

        while i < lines.count {
            let line = lines[i]
            let t = line.trimmingCharacters(in: .whitespaces)

            // Fenced code.
            if t.hasPrefix("```") || t.hasPrefix("~~~") {
                flushAll()
                let fence = String(t.prefix(3))
                let lang = t.dropFirst(3).trimmingCharacters(in: .whitespaces).components(separatedBy: .whitespaces).first ?? ""
                var body: [String] = []
                i += 1
                var closed = false
                while i < lines.count {
                    if lines[i].trimmingCharacters(in: .whitespaces).hasPrefix(fence) { closed = true; break }
                    body.append(lines[i]); i += 1
                }
                blocks.append(.code(lang: lang, text: body.joined(separator: "\n"), closed: closed))
                i += 1
                continue
            }
            if t.isEmpty { flushAll(); i += 1; continue }

            // Headings.
            if let m = t.range(of: #"^#{1,6}\s+"#, options: .regularExpression) {
                flushAll()
                let level = t[m].filter { $0 == "#" }.count
                blocks.append(.heading(level, String(t[m.upperBound...]).trimmingCharacters(in: CharacterSet(charactersIn: " #"))))
                i += 1; continue
            }
            // Rules.
            if t.range(of: #"^([-*_])(\s*\1){2,}$"#, options: .regularExpression) != nil, para.isEmpty {
                flushAll(); blocks.append(.rule); i += 1; continue
            }
            // Tables: a pipe row followed by a separator row.
            if t.contains("|"), i + 1 < lines.count,
               lines[i + 1].trimmingCharacters(in: .whitespaces).range(of: #"^\|?\s*:?-{2,}:?\s*(\|\s*:?-{2,}:?\s*)*\|?$"#, options: .regularExpression) != nil {
                flushAll()
                let header = cells(t)
                let align: [Align] = cells(lines[i + 1]).map { c in
                    c.hasPrefix(":") && c.hasSuffix(":") ? .center : c.hasSuffix(":") ? .trailing : .leading
                }
                var rows: [[String]] = []
                i += 2
                while i < lines.count, lines[i].contains("|"), !lines[i].trimmingCharacters(in: .whitespaces).isEmpty {
                    var r = cells(lines[i])
                    if r.count < header.count { r += Array(repeating: "", count: header.count - r.count) }
                    rows.append(Array(r.prefix(header.count)))
                    i += 1
                }
                blocks.append(.table(header: header, rows: rows, align: align + Array(repeating: .leading, count: max(0, header.count - align.count))))
                continue
            }
            // Quotes.
            if t.hasPrefix(">") {
                flushPara(); flushList()
                quote.append(String(t.dropFirst()).trimmingCharacters(in: .whitespaces))
                i += 1; continue
            }
            // Lists.
            let ns = line as NSString
            if let m = listRE.firstMatch(in: line, range: NSRange(location: 0, length: ns.length)) {
                flushPara(); flushQuote()
                let indent = ns.substring(with: m.range(at: 1)).replacingOccurrences(of: "\t", with: "    ").count / 2
                let mark = ns.substring(with: m.range(at: 2))
                let task: Bool? = m.range(at: 3).location != NSNotFound ? ns.substring(with: m.range(at: 3)).lowercased().contains("x") : nil
                let ordered = mark.first?.isNumber == true
                items.append(Item(indent: min(indent, 6), marker: ordered ? mark.replacingOccurrences(of: ")", with: ".") : nil, task: task,
                                  text: ns.substring(with: m.range(at: 4))))
                i += 1; continue
            }
            // Continuation of a list item.
            if !items.isEmpty, line.hasPrefix("  ") {
                items[items.count - 1].text += " " + t
                i += 1; continue
            }
            flushQuote(); flushList()
            para.append(line.hasSuffix("  ") ? t + "  " : t)
            i += 1
        }
        flushAll()
        return blocks
    }

    /// Inline Markdown → AttributedString (keeps single newlines as line breaks).
    static func inline(_ s: String) -> AttributedString {
        var a = (try? AttributedString(markdown: s, options: .init(allowsExtendedAttributes: true, interpretedSyntax: .inlineOnlyPreservingWhitespace, failurePolicy: .returnPartiallyParsedIfPossible))) ?? AttributedString(s)
        // Give inline `code` a visible chip colour.
        for run in a.runs where run.inlinePresentationIntent?.contains(.code) == true {
            a[run.range].foregroundColor = Color(nsColor: .systemTeal)
            a[run.range].backgroundColor = DS.ink.opacity(0.07)
        }
        for run in a.runs where run.inlinePresentationIntent?.contains(.strikethrough) == true { a[run.range].foregroundColor = DS.ink3 }
        for run in a.runs where run.link != nil { a[run.range].foregroundColor = DS.accent }
        return a
    }

    static func languageName(_ fence: String) -> String {
        let aliases = ["py": "py", "python": "py", "python3": "py", "js": "js", "javascript": "js", "node": "js", "jsx": "jsx", "ts": "ts",
                       "typescript": "ts", "tsx": "tsx", "sh": "sh", "bash": "sh", "shell": "sh", "zsh": "zsh", "console": "sh",
                       "swift": "swift", "json": "json", "yaml": "yaml", "yml": "yaml", "toml": "toml", "sql": "sql", "go": "go",
                       "golang": "go", "rust": "rs", "rs": "rs", "ruby": "rb", "rb": "rb", "c": "c", "cpp": "cpp", "c++": "cpp",
                       "objc": "m", "objective-c": "m", "java": "java", "kotlin": "kt", "kt": "kt", "css": "css", "scss": "scss",
                       "html": "html", "xml": "xml", "ini": "ini", "plist": "plist"]
        guard let ext = aliases[fence.lowercased()] else { return fence.isEmpty ? "Plain text" : fence }
        return Highlighter.language(URL(fileURLWithPath: "x.\(ext)"))
    }

    /// Syntax-highlighted code as an AttributedString SwiftUI can render.
    static func highlighted(_ code: String, fence: String, size: CGFloat = 12) -> AttributedString {
        if ["", "text", "txt", "plain", "plaintext", "output", "log", "console"].contains(fence.lowercased()) {
            var a = AttributedString(code); a.font = .system(size: size, design: .monospaced); return a
        }
        let lang = languageName(fence)
        let ns = Highlighter.highlight(code, language: lang)
        var out = AttributedString()
        ns.enumerateAttributes(in: NSRange(location: 0, length: ns.length)) { attrs, range, _ in
            var piece = AttributedString(ns.attributedSubstring(from: range).string)
            piece.font = .system(size: size, design: .monospaced)
            if let c = attrs[.foregroundColor] as? NSColor { piece.foregroundColor = Color(nsColor: c) }
            out += piece
        }
        return out
    }
}

struct MarkdownView: View {
    let text: String
    var fontSize: CGFloat = 14
    /// false: hug the content (chat bubbles) instead of taking the full width.
    var fill = true
    /// Between the lines of a paragraph.
    var leading: CGFloat = 3

    var body: some View {
        let blocks = MD.blocks(text)
        let v = VStack(alignment: .leading, spacing: 10) {
            ForEach(Array(blocks.enumerated()), id: \.offset) { _, b in block(b) }
        }
        if fill { v.frame(maxWidth: .infinity, alignment: .leading) } else { v }
    }

    @ViewBuilder private func block(_ b: MD.Block) -> some View {
        switch b {
        case .heading(let level, let t):
            Text(MD.inline(t))
                .font(.system(size: fontSize + CGFloat(max(0, 4 - level)) * 2.5 + (level == 1 ? 2 : 0), weight: level <= 2 ? .bold : .semibold))
                .padding(.top, level <= 2 ? 6 : 2)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
        case .paragraph(let t):
            Text(MD.inline(t)).font(.system(size: fontSize)).lineSpacing(leading)
                .textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
        case .list(let items):
            VStack(alignment: .leading, spacing: 5) {
                ForEach(Array(items.enumerated()), id: \.offset) { _, it in
                    HStack(alignment: .firstTextBaseline, spacing: 7) {
                        Group {
                            if let done = it.task {
                                Image(systemName: done ? "checkmark.square.fill" : "square")
                                    .foregroundStyle(done ? DS.green : .secondary).font(.system(size: fontSize - 1))
                            } else if let m = it.marker {
                                Text(m).monospacedDigit().foregroundStyle(DS.ink2)
                            } else {
                                Text(it.indent % 2 == 0 ? "•" : "◦").foregroundStyle(DS.ink2)
                            }
                        }
                        .font(.system(size: fontSize))
                        .frame(minWidth: 14, alignment: .trailing)
                        Text(MD.inline(it.text)).font(.system(size: fontSize)).lineSpacing(2)
                            .strikethrough(it.task == true, color: .secondary)
                            .foregroundStyle(it.task == true ? .secondary : .primary)
                            .textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(.leading, CGFloat(it.indent) * 18)
                }
            }
        case .quote(let t):
            // The bar is as tall as the words: beside them in a stack it would take all the room there is.
            Text(MD.inline(t)).font(.system(size: fontSize)).foregroundStyle(DS.ink2)
                .textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                .padding(.leading, 12)
                .overlay(alignment: .leading) { Capsule().fill(DS.lineStrong).frame(width: 2) }
        case .code(let lang, let code, _):
            CodeBlockView(language: lang, code: code, fontSize: max(11, fontSize - 2))
        case .table(let header, let rows, let align):
            MDTable(header: header, rows: rows, align: align, fontSize: fontSize - 1)
        case .rule:
            Hairline().padding(.vertical, 6)
        }
    }
}

struct CodeBlockView: View {
    let language: String
    let code: String
    var fontSize: CGFloat = 12
    @State private var copied = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                Text(language.isEmpty ? "code" : MD.languageName(language).lowercased())
                    .font(.system(size: 10.5, weight: .medium, design: .monospaced)).foregroundStyle(DS.ink2)
                Spacer()
                Button {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(code, forType: .string)
                    copied = true
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1.4) { copied = false }
                } label: {
                    Label(copied ? "Copied" : "Copy", systemImage: copied ? "checkmark" : "doc.on.doc").font(.system(size: 10.5))
                }
                .buttonStyle(.plain).foregroundStyle(copied ? DS.green : DS.ink2)
            }
            .padding(.horizontal, 12).padding(.vertical, 7)
            .overlay(alignment: .bottom) { Hairline() }
            ScrollView(.horizontal, showsIndicators: true) {
                Text(MD.highlighted(code, fence: language, size: fontSize))
                    .lineSpacing(2)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: true, vertical: true)
                    .padding(.horizontal, 12).padding(.vertical, 10)
            }
        }
        .background(RoundedRectangle(cornerRadius: DS.rTile, style: .continuous).fill(DS.board))
        .overlay(RoundedRectangle(cornerRadius: DS.rTile, style: .continuous).strokeBorder(DS.line))
        .clipShape(RoundedRectangle(cornerRadius: DS.rTile, style: .continuous))
    }
}

struct MDTable: View {
    let header: [String]
    let rows: [[String]]
    let align: [MD.Align]
    var fontSize: CGFloat = 13

    private func a(_ i: Int) -> Alignment {
        switch i < align.count ? align[i] : .leading { case .leading: return .leading; case .center: return .center; case .trailing: return .trailing }
    }

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            Grid(alignment: .leading, horizontalSpacing: 0, verticalSpacing: 0) {
                GridRow {
                    ForEach(header.indices, id: \.self) { c in
                        Text(MD.inline(header[c])).font(.system(size: fontSize - 1, weight: .medium)).foregroundStyle(DS.ink2)
                            .padding(.horizontal, 12).padding(.vertical, 7)
                            .frame(maxWidth: .infinity, alignment: a(c))
                            .background(DS.board)
                    }
                }
                ForEach(rows.indices, id: \.self) { r in
                    GridRow {
                        ForEach(header.indices, id: \.self) { c in
                            Text(MD.inline(c < rows[r].count ? rows[r][c] : "")).font(.system(size: fontSize))
                                .textSelection(.enabled)
                                .padding(.horizontal, 12).padding(.vertical, 7)
                                .frame(maxWidth: .infinity, alignment: a(c))
                                .background(DS.tile)
                        }
                    }
                    if r < rows.count - 1 { Hairline().gridCellUnsizedAxes(.horizontal) }
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: DS.rTile, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: DS.rTile, style: .continuous).strokeBorder(DS.line))
        }
    }
}

/// The canvas's Markdown document view.
struct MarkdownDocView: View {
    let url: URL
    @State private var text = ""
    @State private var raw = false
    var body: some View {
        VStack(spacing: 0) {
            ViewerBar {
                Image(systemName: "doc.richtext").foregroundStyle(DS.ink2)
                Text("Markdown · \(FileInfo.size(url))").foregroundStyle(DS.ink2)
                Spacer()
                PillTabs(selection: $raw, options: [(false, "Preview"), (true, "Source")], small: true)
            }
            if raw { CodeText(url: url, wrap: true, pretty: false) }
            else {
                ScrollView {
                    MarkdownView(text: text, fontSize: 14.5)
                        .frame(maxWidth: 780, alignment: .leading)
                        .padding(.horizontal, 26).padding(.vertical, 22)
                        .frame(maxWidth: .infinity)
                }
            }
        }
        .task(id: url) {
            let u = url
            text = await Task.detached { TextFile.read(u)?.shown ?? "" }.value
        }
    }
}
