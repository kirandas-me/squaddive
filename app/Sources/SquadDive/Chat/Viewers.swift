import AppKit
import AVKit
import PDFKit
import SwiftUI

// Dedicated viewers for the canvas: spreadsheet grid (CSV/TSV/XLSX), documents (DOCX/DOC/RTF/ODT), PDF with a
// toolbar, images with zoom/info, media with info, code with line numbers + highlighting, and pretty JSON.

// MARK: - Shared chrome

struct ViewerBar<Content: View>: View {
    @ViewBuilder var content: Content
    var body: some View {
        HStack(spacing: 10) { content }
            .font(.system(size: 11.5, weight: .medium))
            .foregroundStyle(DS.ink2).lineLimit(1)
            .padding(.horizontal, 14).frame(height: 34)
            .overlay(alignment: .bottom) { Hairline() }
    }
}

enum FileInfo {
    static func size(_ url: URL) -> String {
        let b = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
        return ByteCountFormatter.string(fromByteCount: Int64(b), countStyle: .file)
    }
}

/// The start of a text file, read without taking all of a huge one into memory.
struct TextFile {
    static let cap = 600_000
    var text: String
    /// There is more in the file than what was read.
    var cut: Bool
    var shown: String { cut ? text + "\n…(the rest isn’t shown)" : text }

    static func read(_ url: URL, cap: Int = cap) -> TextFile? {
        guard let h = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? h.close() }
        guard var d = try? h.read(upToCount: cap + 1) ?? Data() else { return nil }
        let cut = d.count > cap
        if cut {
            d.removeLast()
            // Not in the middle of a letter.
            var n = 0
            while n < 3, let b = d.last, b & 0xC0 == 0x80 { d.removeLast(); n += 1 }
            if let b = d.last, b & 0xC0 == 0xC0 { d.removeLast() }
        }
        guard let t = String(data: d, encoding: .utf8) ?? String(data: d, encoding: .isoLatin1) else { return nil }
        return TextFile(text: t, cut: cut)
    }
}

struct BarIcon: View {
    let symbol: String; let help: String; let action: () -> Void
    var body: some View {
        Button(action: action) { Image(systemName: symbol) }
            .buttonStyle(.icon(24)).help(help).accessibilityLabel(help)
    }
}

// MARK: - Spreadsheets

struct Sheet: Identifiable { let id = UUID(); var name: String; var rows: [[String]] }

enum TableLoader {
    static let maxRows = 100_000

    static func load(_ url: URL) -> (sheets: [Sheet], error: String?) {
        switch url.pathExtension.lowercased() {
        case "xlsx", "xlsm": return XLSX.read(url)
        default:
            guard let data = try? Data(contentsOf: url) else { return ([], "Couldn't read the file.") }
            let text = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .isoLatin1) ?? ""
            let sep: Character = url.pathExtension.lowercased() == "tsv" ? "\t" : guessSeparator(text)
            return ([Sheet(name: url.lastPathComponent, rows: parseDelimited(text, sep: sep))], nil)
        }
    }

    static func guessSeparator(_ text: String) -> Character {
        let head = text.prefix(4000)
        let counts: [(Character, Int)] = [",", ";", "\t", "|"].map { c in (c, head.filter { $0 == c }.count) }
        return counts.max { $0.1 < $1.1 }.flatMap { $0.1 > 0 ? $0.0 : nil } ?? ","
    }

    /// RFC 4180-ish: quoted fields, doubled quotes, newlines inside quotes.
    static func parseDelimited(_ text: String, sep: Character) -> [[String]] {
        var rows: [[String]] = [], row: [String] = [], field = "", inQuotes = false
        var it = text.makeIterator()
        var pending: Character? = nil
        func next() -> Character? { if let p = pending { pending = nil; return p }; return it.next() }
        while let c = next() {
            if inQuotes {
                if c == "\"" {
                    if let n = next() { if n == "\"" { field.append("\"") } else { inQuotes = false; pending = n } } else { inQuotes = false }
                } else { field.append(c) }
            } else if c == "\"" && field.isEmpty { inQuotes = true }
            else if c == sep { row.append(field); field = "" }
            else if c == "\n" || c == "\r\n" || c == "\r" {
                row.append(field); field = ""; rows.append(row); row = []
                if rows.count >= maxRows { return rows }
            } else { field.append(c) }
        }
        if !field.isEmpty || !row.isEmpty { row.append(field); rows.append(row) }
        return rows
    }
}

/// Minimal XLSX reader: a .xlsx is a zip of XML; read it with the system unzip.
enum XLSX {
    static func entry(_ url: URL, _ path: String) -> Data? {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/unzip")
        p.arguments = ["-p", url.path, path]
        let out = Pipe(); p.standardOutput = out; p.standardError = Pipe()
        let ended = p.ended()
        do { try p.run() } catch { return nil }
        let d = out.fileHandleForReading.readDataToEndOfFile()
        ended.wait()
        return p.terminationStatus == 0 && !d.isEmpty ? d : nil
    }

    static func read(_ url: URL) -> ([Sheet], String?) {
        guard let wb = entry(url, "xl/workbook.xml") else { return ([], "Not a readable .xlsx file.") }
        let strings = entry(url, "xl/sharedStrings.xml").map { SharedStrings.parse($0) } ?? []
        let rels = entry(url, "xl/_rels/workbook.xml.rels").map { Rels.parse($0) } ?? [:]
        let sheetsMeta = WorkbookSheets.parse(wb)
        let dates = entry(url, "xl/styles.xml").map { DateStyles.parse($0, from1904: WorkbookSheets.from1904(wb)) } ?? DateStyles()
        var sheets: [Sheet] = []
        for (i, s) in sheetsMeta.enumerated() {
            var target = rels[s.rid] ?? "worksheets/sheet\(i + 1).xml"
            if target.hasPrefix("/") { target = String(target.dropFirst()) } else { target = "xl/" + target }
            guard let d = entry(url, target) else { continue }
            sheets.append(Sheet(name: s.name, rows: SheetCells.parse(d, strings: strings, dates: dates)))
        }
        return (sheets, sheets.isEmpty ? "No sheets found." : nil)
    }

    final class SharedStrings: NSObject, XMLParserDelegate {
        var out: [String] = [], cur = "", inT = false, inSI = false
        static func parse(_ d: Data) -> [String] { let s = SharedStrings(); let p = XMLParser(data: d); p.delegate = s; p.parse(); return s.out }
        func parser(_ p: XMLParser, didStartElement e: String, namespaceURI: String?, qualifiedName: String?, attributes: [String: String] = [:]) {
            if e == "si" { inSI = true; cur = "" } else if e == "t" { inT = true }
        }
        func parser(_ p: XMLParser, foundCharacters s: String) { if inSI && inT { cur += s } }
        func parser(_ p: XMLParser, didEndElement e: String, namespaceURI: String?, qualifiedName: String?) {
            if e == "t" { inT = false } else if e == "si" { out.append(cur); inSI = false }
        }
    }

    final class Rels: NSObject, XMLParserDelegate {
        var map: [String: String] = [:]
        static func parse(_ d: Data) -> [String: String] { let s = Rels(); let p = XMLParser(data: d); p.delegate = s; p.parse(); return s.map }
        func parser(_ p: XMLParser, didStartElement e: String, namespaceURI: String?, qualifiedName: String?, attributes a: [String: String] = [:]) {
            if e == "Relationship", let id = a["Id"], let t = a["Target"] { map[id] = t }
        }
    }

    final class WorkbookSheets: NSObject, XMLParserDelegate {
        var out: [(name: String, rid: String)] = []
        var since1904 = false
        private static func read(_ d: Data) -> WorkbookSheets { let s = WorkbookSheets(); let p = XMLParser(data: d); p.delegate = s; p.parse(); return s }
        static func parse(_ d: Data) -> [(name: String, rid: String)] { read(d).out }
        static func from1904(_ d: Data) -> Bool { read(d).since1904 }
        func parser(_ p: XMLParser, didStartElement e: String, namespaceURI: String?, qualifiedName: String?, attributes a: [String: String] = [:]) {
            if e == "workbookPr" { since1904 = ["1", "true"].contains(a["date1904"] ?? "") }
            if e == "sheet" { out.append((a["name"] ?? "Sheet", a["r:id"] ?? a.first { $0.key.hasSuffix(":id") }?.value ?? "")) }
        }
    }

    /// Which cell styles are dates or times. A date is a number of days in the file, and only its style says that it is one.
    final class DateStyles: NSObject, XMLParserDelegate {
        enum Shape { case date, time, both, spent }
        private(set) var shapes: [Shape?] = []
        var from1904 = false
        private var formats: [Int: String] = [:], inCells = false

        static func parse(_ d: Data, from1904: Bool = false) -> DateStyles {
            let s = DateStyles(); s.from1904 = from1904
            let p = XMLParser(data: d); p.delegate = s; p.parse(); return s
        }

        func parser(_ p: XMLParser, didStartElement e: String, namespaceURI: String?, qualifiedName: String?, attributes a: [String: String] = [:]) {
            switch e {
            case "numFmt": if let i = a["numFmtId"].flatMap(Int.init), let c = a["formatCode"] { formats[i] = c }
            case "cellXfs": inCells = true
            case "xf" where inCells: let i = a["numFmtId"].flatMap(Int.init) ?? 0; shapes.append(formats[i].map(Self.shape) ?? Self.builtIn(i))
            default: break
            }
        }
        func parser(_ p: XMLParser, didEndElement e: String, namespaceURI: String?, qualifiedName: String?) { if e == "cellXfs" { inCells = false } }

        static func builtIn(_ i: Int) -> Shape? {
            switch i {
            case 14...17, 27...31, 34...36, 50...58: return .date
            case 18...21, 32, 33, 45, 47: return .time
            case 22: return .both
            case 46: return .spent
            default: return nil
            }
        }

        /// "d mmm yyyy" is a date, "h:mm" a time, "[h]:mm" time spent. Words in quotes and colours say nothing about it.
        static func shape(_ code: String) -> Shape? {
            var c = (code.components(separatedBy: ";").first ?? "").lowercased()
            if c.range(of: #"\[(h+|m+|s+)\]"#, options: .regularExpression) != nil { return .spent }
            c = c.replacingOccurrences(of: #""[^"]*"|\\.|_.|\*.|\[[^\]]*\]|general|am/pm|a/p"#, with: "", options: .regularExpression)
            let day = c.contains("y") || c.contains("d"), hour = c.contains("h") || c.contains("s")
            if day { return hour ? .both : .date }
            return hour ? .time : c.contains("m") ? .date : nil
        }

        /// What a cell shows, in a form that also sorts right.
        func text(_ v: Double, style: Int) -> String? {
            guard shapes.indices.contains(style), let shape = shapes[style], v >= 0, v < 2_958_466 else { return nil }
            let secs = Int((v * 86_400).rounded()), day = secs / 86_400, s = secs % 86_400
            let clock = String(format: s % 60 == 0 ? "%02d:%02d" : "%02d:%02d:%02d", s / 3600, s / 60 % 60, s % 60)
            if shape == .spent { return String(format: s % 60 == 0 ? "%d:%02d" : "%d:%02d:%02d", secs / 3600, s / 60 % 60, s % 60) }
            if shape == .time || day == 0 && !from1904 { return clock }
            // The first days of 1900 count one further: the format has a 29 February that never was.
            var cal = Calendar(identifier: .gregorian); cal.timeZone = .gmt
            guard let start = cal.date(from: from1904 ? DateComponents(year: 1904, month: 1, day: 1) : DateComponents(year: 1899, month: 12, day: day < 60 ? 31 : 30)),
                  let d = cal.date(byAdding: .day, value: day, to: start) else { return nil }
            let c = cal.dateComponents([.year, .month, .day], from: d)
            let date = String(format: "%04d-%02d-%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0)
            return shape == .date || s == 0 ? date : date + " " + clock
        }
    }

    final class SheetCells: NSObject, XMLParserDelegate {
        let strings: [String]
        let dates: DateStyles
        var style = 0
        var cells: [Int: [Int: String]] = [:]
        var maxCol = 0, rowIdx = 0, colIdx = 0, type = "", buf = "", inV = false, inT = false
        init(strings: [String], dates: DateStyles) { self.strings = strings; self.dates = dates }

        static func parse(_ d: Data, strings: [String], dates: DateStyles = DateStyles()) -> [[String]] {
            let s = SheetCells(strings: strings, dates: dates); let p = XMLParser(data: d); p.delegate = s; p.parse()
            guard let last = s.cells.keys.max() else { return [] }
            return (0...min(last, TableLoader.maxRows)).map { r in (0...s.maxCol).map { s.cells[r]?[$0] ?? "" } }
        }
        static func column(_ ref: String) -> Int {
            var n = 0
            for ch in ref.uppercased() { guard let a = ch.asciiValue, a >= 65, a <= 90 else { break }; n = n * 26 + Int(a - 64) }
            return max(n - 1, 0)
        }
        func parser(_ p: XMLParser, didStartElement e: String, namespaceURI: String?, qualifiedName: String?, attributes a: [String: String] = [:]) {
            switch e {
            case "row": if let r = a["r"], let n = Int(r) { rowIdx = n - 1 } else { rowIdx += 1 }; colIdx = -1
            case "c":
                if let r = a["r"] { colIdx = Self.column(r) } else { colIdx += 1 }
                type = a["t"] ?? ""; buf = ""; style = a["s"].flatMap(Int.init) ?? 0
            case "v": inV = true
            case "t": inT = true
            default: break
            }
        }
        func parser(_ p: XMLParser, foundCharacters s: String) { if inV || inT { buf += s } }
        func parser(_ p: XMLParser, didEndElement e: String, namespaceURI: String?, qualifiedName: String?) {
            if e == "v" { inV = false } else if e == "t" { inT = false }
            else if e == "c" {
                var v = buf
                if type == "s", let i = Int(buf), i < strings.count { v = strings[i] }
                else if type == "b" { v = buf == "1" ? "TRUE" : "FALSE" }
                else if type.isEmpty || type == "n", let t = Double(buf).flatMap({ dates.text($0, style: style) }) { v = t }
                else if type == "d", buf.hasSuffix("T00:00:00") { v = String(buf.dropLast(9)) }
                else if type.isEmpty || type == "n", let d = Double(buf), buf.contains(".") || buf.contains("E") {
                    v = d.rounded() == d && abs(d) < 1e15 ? String(Int(d)) : String(format: "%.10g", d)
                }
                if !v.isEmpty { cells[rowIdx, default: [:]][colIdx] = v; maxCol = max(maxCol, colIdx) }
            }
        }
    }
}

struct TableFileViewer: View {
    let url: URL
    @State private var sheets: [Sheet] = []
    @State private var error: String?
    @State private var sheetIndex = 0
    @State private var query = ""
    @State private var headerRow = true
    @State private var selectedColumn: Int?
    @State private var loading = true

    var body: some View {
        VStack(spacing: 0) {
            ViewerBar {
                Image(systemName: "tablecells").foregroundStyle(DS.ink2)
                if let s = current {
                    Text("\(max(s.rows.count - (headerRow ? 1 : 0), 0).formatted()) rows × \(columnCount) columns").foregroundStyle(DS.ink2)
                }
                Text(FileInfo.size(url)).foregroundStyle(DS.ink3)
                Spacer()
                Toggle("Header row", isOn: $headerRow).toggleStyle(.checkbox).controlSize(.small)
                TextField("Filter rows", text: $query).textFieldStyle(.tile).controlSize(.small).frame(width: 170)
            }
            if loading { ProgressView().controlSize(.small).frame(maxWidth: .infinity, maxHeight: .infinity) }
            else if let error, sheets.isEmpty { Text(error).foregroundStyle(DS.ink2).frame(maxWidth: .infinity, maxHeight: .infinity) }
            else if let s = current {
                GridTable(rows: s.rows, header: headerRow, query: query, selectedColumn: $selectedColumn).id("\(sheetIndex)-\(headerRow)")
                footer(s)
            }
        }
        .task(id: url) {
            let u = url
            let r = await Task.detached { TableLoader.load(u) }.value
            sheets = r.sheets; error = r.error; loading = false
        }
    }

    private var current: Sheet? { sheets.indices.contains(sheetIndex) ? sheets[sheetIndex] : nil }
    private var columnCount: Int { current?.rows.map(\.count).max() ?? 0 }

    @ViewBuilder private func footer(_ s: Sheet) -> some View {
        HStack(spacing: 4) {
            if sheets.count > 1 {
                ForEach(Array(sheets.enumerated()), id: \.offset) { i, sh in
                    Button(sh.name) { sheetIndex = i; selectedColumn = nil }
                        .buttonStyle(.plain).font(.system(size: 11, weight: i == sheetIndex ? .semibold : .regular))
                        .padding(.horizontal, 9).padding(.vertical, 4)
                        .background(RoundedRectangle(cornerRadius: 6).fill(i == sheetIndex ? Color.primary.opacity(0.1) : .clear))
                }
            }
            Spacer()
            if let c = selectedColumn { Text(stats(s, column: c)).font(.system(size: 11, design: .monospaced)).foregroundStyle(DS.ink2) }
        }
        .padding(.horizontal, 10).frame(height: 30)
        .background(Color.primary.opacity(0.035))
    }

    private func stats(_ s: Sheet, column c: Int) -> String {
        let body = headerRow ? Array(s.rows.dropFirst()) : s.rows
        let vals = body.compactMap { $0.indices.contains(c) ? $0[c] : nil }.filter { !$0.isEmpty }
        let name = headerRow ? (s.rows.first.flatMap { $0.indices.contains(c) ? $0[c] : nil } ?? "") : GridTable.letters(c)
        let nums = vals.compactMap { Double($0.replacingOccurrences(of: ",", with: "").replacingOccurrences(of: "$", with: "")) }
        if nums.count >= max(1, vals.count / 2) {
            let sum: Double = nums.reduce(0, +)
            let avg: Double = sum / Double(nums.count)
            let parts: [String] = ["count \(nums.count)", "sum \(sum.formatted())", "avg \(avg.formatted(.number.precision(.fractionLength(0...2))))",
                                   "min \((nums.min() ?? 0).formatted())", "max \((nums.max() ?? 0).formatted())"]
            return name + ": " + parts.joined(separator: " · ")
        }
        return "\(name): \(vals.count) values · \(Set(vals).count) distinct"
    }
}

/// NSTableView-backed grid: fast for large files, sortable columns, row numbers, filtering.
struct GridTable: NSViewRepresentable {
    let rows: [[String]]
    let header: Bool
    let query: String
    @Binding var selectedColumn: Int?

    static func letters(_ i: Int) -> String {
        var n = i + 1, s = ""
        while n > 0 { let r = (n - 1) % 26; s = String(UnicodeScalar(65 + r)!) + s; n = (n - 1) / 26 }
        return s
    }

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true; scroll.hasHorizontalScroller = true; scroll.drawsBackground = false
        let table = NSTableView()
        table.usesAlternatingRowBackgroundColors = true
        table.gridStyleMask = [.solidVerticalGridLineMask]
        table.columnAutoresizingStyle = .noColumnAutoresizing
        table.allowsColumnReordering = false
        table.rowHeight = 20
        table.style = .plain
        table.intercellSpacing = NSSize(width: 6, height: 2)
        table.dataSource = context.coordinator
        table.delegate = context.coordinator
        let c = context.coordinator
        c.table = table
        let width = rows.prefix(200).map(\.count).max() ?? 0
        let num = NSTableColumn(identifier: .init("#")); num.title = "#"; num.width = 46
        table.addTableColumn(num)
        for i in 0..<width {
            let col = NSTableColumn(identifier: .init("\(i)"))
            col.title = header ? (rows.first.flatMap { $0.indices.contains(i) ? $0[i] : nil }?.ifEmpty(Self.letters(i)) ?? Self.letters(i)) : Self.letters(i)
            let sample = rows.prefix(60).map { $0.indices.contains(i) ? $0[i].count : 0 }.max() ?? 8
            col.width = CGFloat(min(max(max(sample, col.title.count) * 7 + 16, 60), 340))
            col.sortDescriptorPrototype = NSSortDescriptor(key: "\(i)", ascending: true)
            table.addTableColumn(col)
        }
        c.reload()
        scroll.documentView = table
        return scroll
    }

    func updateNSView(_ v: NSScrollView, context: Context) {
        let c = context.coordinator
        c.parent = self
        if c.lastQuery != query { c.reload() }
    }

    final class Coordinator: NSObject, NSTableViewDataSource, NSTableViewDelegate {
        var parent: GridTable
        weak var table: NSTableView?
        var view: [Int] = []          // indices into rows, after header/filter/sort
        var lastQuery = ""
        var sort: NSSortDescriptor?
        init(_ p: GridTable) { parent = p }

        func reload() {
            let start = parent.header ? 1 : 0
            let q = parent.query.lowercased()
            lastQuery = parent.query
            var idx = Array(start..<max(parent.rows.count, start))
            if !q.isEmpty { idx = idx.filter { parent.rows[$0].contains { $0.lowercased().contains(q) } } }
            if let s = sort, let c = Int(s.key ?? "") {
                let rows = parent.rows
                func cell(_ r: Int) -> String { rows[r].indices.contains(c) ? rows[r][c] : "" }
                idx.sort { a, b in
                    let x = cell(a), y = cell(b)
                    let less: Bool
                    if let dx = Double(x), let dy = Double(y) { less = dx < dy } else { less = x.localizedStandardCompare(y) == .orderedAscending }
                    return s.ascending ? less : !less && x != y
                }
            }
            view = idx
            table?.reloadData()
        }

        func numberOfRows(in tableView: NSTableView) -> Int { view.count }

        func tableView(_ tableView: NSTableView, viewFor col: NSTableColumn?, row: Int) -> NSView? {
            guard let col else { return nil }
            let id = col.identifier
            let cell = (tableView.makeView(withIdentifier: id, owner: nil) as? NSTextField) ?? {
                let t = NSTextField(labelWithString: ""); t.identifier = id; t.lineBreakMode = .byTruncatingTail
                t.font = .systemFont(ofSize: 12); return t
            }()
            let r = view[row]
            if id.rawValue == "#" {
                cell.stringValue = "\(r + 1)"; cell.textColor = .tertiaryLabelColor; cell.alignment = .right
                cell.font = .monospacedDigitSystemFont(ofSize: 11, weight: .regular)
            } else if let c = Int(id.rawValue) {
                let v = parent.rows[r].indices.contains(c) ? parent.rows[r][c] : ""
                cell.stringValue = v; cell.textColor = .labelColor; cell.toolTip = v.count > 40 ? v : nil
                let numeric = Double(v) != nil
                cell.alignment = numeric ? .right : .left
                cell.font = numeric ? .monospacedDigitSystemFont(ofSize: 12, weight: .regular) : .systemFont(ofSize: 12)
            }
            return cell
        }

        func tableView(_ tableView: NSTableView, sortDescriptorsDidChange oldDescriptors: [NSSortDescriptor]) {
            sort = tableView.sortDescriptors.first; reload()
        }

        func tableView(_ tableView: NSTableView, didClick col: NSTableColumn) {
            if let c = Int(col.identifier.rawValue) { DispatchQueue.main.async { self.parent.selectedColumn = c } }
        }
    }
}

// MARK: - Documents (DOCX, DOC, RTF, ODT)

struct DocumentViewer: View {
    let url: URL
    @State private var text: NSAttributedString?
    @State private var failed = false
    @State private var zoom: CGFloat = 1

    var body: some View {
        VStack(spacing: 0) {
            ViewerBar {
                Image(systemName: "doc.text").foregroundStyle(DS.ink2)
                if let t = text {
                    let words = t.string.split { $0.isWhitespace || $0.isNewline }.count
                    Text("\(words.formatted()) words · ~\(max(1, words / 230)) min read").foregroundStyle(DS.ink2)
                }
                Text(FileInfo.size(url)).foregroundStyle(DS.ink3)
                Spacer()
                BarIcon(symbol: "minus.magnifyingglass", help: "Smaller") { zoom = max(0.6, zoom - 0.1) }
                Text("\(Int(zoom * 100))%").font(.system(size: 11, design: .monospaced)).foregroundStyle(DS.ink2).frame(width: 38)
                BarIcon(symbol: "plus.magnifyingglass", help: "Larger") { zoom = min(2.5, zoom + 0.1) }
            }
            if let t = text { PageText(text: t, zoom: zoom) }
            else if failed { QuickLookViewer(url: url) }
            else { ProgressView().controlSize(.small).frame(maxWidth: .infinity, maxHeight: .infinity) }
        }
        .task(id: url) {
            let u = url
            /// NSAttributedString isn't Sendable; it's built off the main thread and only read after it's handed back.
            struct Loaded: @unchecked Sendable { let text: NSAttributedString? }
            let r: NSAttributedString? = await Task.detached { () -> Loaded in
                let ext = u.pathExtension.lowercased()
                var opts: [NSAttributedString.DocumentReadingOptionKey: Any] = [:]
                switch ext {
                case "docx": opts[.documentType] = NSAttributedString.DocumentType.officeOpenXML
                case "doc": opts[.documentType] = NSAttributedString.DocumentType.docFormat
                case "odt": opts[.documentType] = NSAttributedString.DocumentType.openDocument
                case "rtf": opts[.documentType] = NSAttributedString.DocumentType.rtf
                case "rtfd": opts[.documentType] = NSAttributedString.DocumentType.rtfd
                default: break
                }
                return Loaded(text: try? NSAttributedString(url: u, options: opts, documentAttributes: nil))
            }.value.text
            if let r, !r.string.isEmpty { text = r } else { failed = true }
        }
    }
}

/// A white "page" with the document's own formatting, centered, like a word processor.
struct PageText: NSViewRepresentable {
    let text: NSAttributedString
    let zoom: CGFloat

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSTextView.scrollableTextView()
        let tv = scroll.documentView as! NSTextView
        tv.isEditable = false; tv.isSelectable = true
        tv.drawsBackground = true; tv.backgroundColor = .white
        tv.textContainerInset = NSSize(width: 56, height: 48)
        tv.textStorage?.setAttributedString(text)
        tv.appearance = NSAppearance(named: .aqua)   // documents keep their own (dark-on-white) colors
        scroll.drawsBackground = true; scroll.backgroundColor = .adaptive(light: NSColor(white: 0.86, alpha: 1), dark: NSColor(white: 0.16, alpha: 1))
        scroll.allowsMagnification = true; scroll.minMagnification = 0.5; scroll.maxMagnification = 3
        return scroll
    }
    func updateNSView(_ v: NSScrollView, context: Context) { if abs(v.magnification - zoom) > 0.01 { v.magnification = zoom } }
}

// MARK: - PDF

final class PDFState: ObservableObject {
    weak var view: PDFView?
    @Published var page = 1
    @Published var pages = 0
    @Published var thumbs = false
    @Published var matches: [PDFSelection] = []
    @Published var matchIndex = 0
    /// What was looked for last.
    @Published var searched: String?

    /// Looks for something, or goes on to the next place where it is.
    func find(_ query: String, in doc: PDFDocument) {
        if searched == query, !matches.isEmpty { matchIndex = (matchIndex + 1) % matches.count; return }
        searched = query; matchIndex = 0
        matches = doc.findString(query, withOptions: .caseInsensitive)
    }

    func clear() {
        guard searched != nil else { return }
        searched = nil; matches = []; matchIndex = 0
        view?.highlightedSelections = nil; view?.clearSelection()
    }
}

struct PDFFileViewer: View {
    let url: URL
    @StateObject private var state = PDFState()
    @State private var query = ""

    var body: some View {
        VStack(spacing: 0) {
            ViewerBar {
                BarIcon(symbol: "sidebar.left", help: "Thumbnails") { state.thumbs.toggle() }
                BarIcon(symbol: "chevron.up", help: "Previous page") { state.view?.goToPreviousPage(nil) }
                BarIcon(symbol: "chevron.down", help: "Next page") { state.view?.goToNextPage(nil) }
                Text("Page \(state.page) of \(state.pages)").fixedSize().foregroundStyle(DS.ink2).monospacedDigit()
                ViewThatFits(in: .horizontal) { Text(FileInfo.size(url)).fixedSize().foregroundStyle(DS.ink3); Color.clear.frame(width: 0, height: 1) }
                Spacer()
                BarIcon(symbol: "minus.magnifyingglass", help: "Zoom out") { state.view?.zoomOut(nil) }
                BarIcon(symbol: "arrow.up.left.and.down.right.magnifyingglass", help: "Fit") { state.view?.autoScales = true }
                BarIcon(symbol: "plus.magnifyingglass", help: "Zoom in") { state.view?.zoomIn(nil) }
                TextField("Find", text: $query).textFieldStyle(.tile).controlSize(.small).frame(width: 140)
                    .onSubmit { find() }
                    .onChange(of: query) { _, _ in state.clear() }
                if state.searched != nil { Text(state.matches.isEmpty ? "No match" : "\(state.matchIndex + 1)/\(state.matches.count)").foregroundStyle(DS.ink2).monospacedDigit().fixedSize() }
            }
            HStack(spacing: 0) {
                if state.thumbs { PDFThumbs(state: state).frame(width: 120) ; Divider() }
                PDFKitView(url: url, state: state)
            }
        }
    }

    private func find() {
        guard let v = state.view, let doc = v.document, !query.isEmpty else { return }
        state.find(query, in: doc)
        guard state.matches.indices.contains(state.matchIndex) else { return }
        let m = state.matches[state.matchIndex]
        v.highlightedSelections = state.matches
        v.setCurrentSelection(m, animate: true); v.go(to: m)
    }
}

/// Holds a NotificationCenter observer and removes it when the view goes away.
final class ObserverBag { var tokens: [NSObjectProtocol] = []; deinit { tokens.forEach(NotificationCenter.default.removeObserver) } }

struct PDFKitView: NSViewRepresentable {
    let url: URL
    @ObservedObject var state: PDFState
    func makeCoordinator() -> ObserverBag { ObserverBag() }
    func makeNSView(context: Context) -> PDFView {
        let v = PDFView()
        v.autoScales = true; v.displayMode = .singlePageContinuous; v.backgroundColor = .clear
        v.document = PDFDocument(url: url)
        let pages = v.document?.pageCount ?? 0
        let state = state
        DispatchQueue.main.async { state.view = v; state.pages = pages }   // not while SwiftUI is building views
        context.coordinator.tokens.append(NotificationCenter.default.addObserver(forName: .PDFViewPageChanged, object: v, queue: .main) { [weak state, weak v] _ in
            guard let state, let v, let p = v.currentPage, let d = v.document else { return }
            MainActor.assumeIsolated { state.page = d.index(for: p) + 1 }
        })
        return v
    }
    func updateNSView(_ v: PDFView, context: Context) {}
    static func dismantleNSView(_ v: PDFView, coordinator: ObserverBag) { coordinator.tokens.forEach(NotificationCenter.default.removeObserver); coordinator.tokens = [] }
}

struct PDFThumbs: NSViewRepresentable {
    @ObservedObject var state: PDFState
    func makeNSView(context: Context) -> PDFThumbnailView {
        let t = PDFThumbnailView()
        t.pdfView = state.view
        t.thumbnailSize = NSSize(width: 84, height: 110)
        t.backgroundColor = .clear
        return t
    }
    func updateNSView(_ v: PDFThumbnailView, context: Context) { if v.pdfView !== state.view { v.pdfView = state.view } }
}

// MARK: - Images

final class ZoomState: ObservableObject { weak var scroll: NSScrollView?; @Published var mag: CGFloat = 1 }

struct ImageFileViewer: View {
    let url: URL
    @StateObject private var zoom = ZoomState()
    @State private var info = ""
    @State private var checker = false
    /// A see-through picture gets paper behind it, or dark lines on it would be lost in dark mode.
    @State private var paper = false

    var body: some View {
        VStack(spacing: 0) {
            ViewerBar {
                Image(systemName: "photo").foregroundStyle(DS.ink2)
                Text(info).foregroundStyle(DS.ink2)
                Spacer()
                BarIcon(symbol: "checkerboard.rectangle", help: "Transparency background") { checker.toggle() }
                BarIcon(symbol: "minus.magnifyingglass", help: "Zoom out") { set(zoom.mag / 1.25) }
                Button("Fit") { fit() }.buttonStyle(.borderless)
                Button("100%") { set(1) }.buttonStyle(.borderless)
                BarIcon(symbol: "plus.magnifyingglass", help: "Zoom in") { set(zoom.mag * 1.25) }
                Text("\(Int(zoom.mag * 100))%").font(.system(size: 11, design: .monospaced)).foregroundStyle(DS.ink2).frame(width: 44)
            }
            ImageScroll(url: url, zoom: zoom, checker: checker, paper: paper)
        }
        .onAppear {
            if let rep = NSImageRep(contentsOf: url) {
                paper = rep.hasAlpha
                let frames = (NSImage(contentsOf: url)?.representations.first as? NSBitmapImageRep)?.value(forProperty: .frameCount) as? Int ?? 1
                info = "\(rep.pixelsWide) × \(rep.pixelsHigh) px · \(url.pathExtension.uppercased())\(frames > 1 ? " · \(frames) frames" : "") · \(FileInfo.size(url))"
            } else { info = FileInfo.size(url) }
        }
    }

    private func set(_ m: CGFloat) { guard let s = zoom.scroll else { return }; let v = min(max(m, s.minMagnification), s.maxMagnification); s.animator().magnification = v; zoom.mag = v }
    private func fit() {
        guard let s = zoom.scroll, let d = s.documentView else { return }
        set(min(s.bounds.width / max(d.frame.width, 1), s.bounds.height / max(d.frame.height, 1)))
    }
}

struct ImageScroll: NSViewRepresentable {
    let url: URL
    @ObservedObject var zoom: ZoomState
    let checker: Bool
    var paper = false
    func makeCoordinator() -> ObserverBag { ObserverBag() }
    static func dismantleNSView(_ v: NSScrollView, coordinator: ObserverBag) { coordinator.tokens.forEach(NotificationCenter.default.removeObserver); coordinator.tokens = [] }
    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSScrollView()
        scroll.allowsMagnification = true; scroll.minMagnification = 0.05; scroll.maxMagnification = 16
        scroll.hasVerticalScroller = true; scroll.hasHorizontalScroller = true; scroll.drawsBackground = false
        let iv = NSImageView()
        iv.image = NSImage(contentsOf: url); iv.imageScaling = .scaleProportionallyUpOrDown; iv.animates = true
        let size = iv.image?.size ?? NSSize(width: 400, height: 300)
        iv.frame = NSRect(origin: .zero, size: size)
        iv.wantsLayer = true
        scroll.documentView = iv
        zoom.scroll = scroll
        context.coordinator.tokens.append(NotificationCenter.default.addObserver(forName: NSScrollView.didEndLiveMagnifyNotification, object: scroll, queue: .main) { [weak zoom, weak scroll] _ in
            guard let scroll else { return }
            MainActor.assumeIsolated { zoom?.mag = scroll.magnification }
        })
        DispatchQueue.main.async {
            let fit = min(scroll.bounds.width / max(size.width, 1), scroll.bounds.height / max(size.height, 1), 1)
            scroll.magnification = max(fit, 0.05); zoom.mag = scroll.magnification
        }
        return scroll
    }
    func updateNSView(_ v: NSScrollView, context: Context) {
        v.documentView?.layer?.backgroundColor = checker ? NSColor(patternImage: Self.checkerImage).cgColor : paper ? NSColor.white.cgColor : NSColor.clear.cgColor
    }
    static let checkerImage: NSImage = {
        let img = NSImage(size: NSSize(width: 16, height: 16))
        img.lockFocus()
        NSColor(white: 0.85, alpha: 1).setFill(); NSRect(x: 0, y: 0, width: 16, height: 16).fill()
        NSColor(white: 0.65, alpha: 1).setFill(); NSRect(x: 0, y: 0, width: 8, height: 8).fill(); NSRect(x: 8, y: 8, width: 8, height: 8).fill()
        img.unlockFocus()
        return img
    }()
}

// MARK: - Video / audio

struct MediaFileViewer: View {
    let url: URL
    let audio: Bool
    @State private var info = ""
    @State private var plays: Bool?
    var body: some View {
        VStack(spacing: 0) {
            ViewerBar {
                Image(systemName: audio ? "waveform" : "play.rectangle").foregroundStyle(DS.ink2)
                Text(info).foregroundStyle(DS.ink2)
                Spacer()
            }
            ZStack {
                if audio {
                    VStack(spacing: 10) {
                        Image(systemName: "music.note").font(.system(size: 54, weight: .light)).foregroundStyle(DS.ink2)
                        Text(url.deletingPathExtension().lastPathComponent).font(.system(size: 15, weight: .medium))
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
                if plays == false {
                    let app = NSWorkspace.shared.urlForApplication(toOpen: url)
                    VStack(spacing: 12) {
                        Text("This \(audio ? "sound" : "video") can’t be played here").font(.system(size: 13)).foregroundStyle(DS.ink2)
                        if let app { Button("Open in \(FileManager.default.displayName(atPath: app.path).replacingOccurrences(of: ".app", with: ""))") { NSWorkspace.shared.open(url) }.buttonStyle(.pill(.primary)) }
                        else { Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([url]) }.buttonStyle(.pill) }
                    }
                    .padding(.bottom, audio ? 24 : 0)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: audio ? .bottom : .center)
                } else if plays == true { MediaViewer(url: url).frame(maxHeight: audio ? 90 : .infinity).frame(maxHeight: .infinity, alignment: .bottom) }
            }
        }
        .task(id: url) {
            let asset = AVURLAsset(url: url)
            plays = (try? await asset.load(.isPlayable)) ?? false
            var parts: [String] = []
            if let d = try? await asset.load(.duration), d.seconds.isFinite {
                let s = Int(d.seconds); parts.append(s >= 3600 ? String(format: "%d:%02d:%02d", s / 3600, s / 60 % 60, s % 60) : String(format: "%d:%02d", s / 60, s % 60))
            }
            if !audio, let track = try? await asset.loadTracks(withMediaType: .video).first,
               let size = try? await track.load(.naturalSize), let fps = try? await track.load(.nominalFrameRate) {
                parts.append("\(Int(abs(size.width))) × \(Int(abs(size.height)))"); if fps > 0 { parts.append("\(Int(fps.rounded())) fps") }
            }
            parts.append(url.pathExtension.uppercased()); parts.append(FileInfo.size(url))
            info = parts.joined(separator: " · ")
        }
    }
}

// MARK: - Code / JSON / text

struct CodeFileViewer: View {
    let url: URL
    @State private var wrap = false
    @State private var pretty = true
    @State private var lines = ""

    private var isJSON: Bool { url.pathExtension.lowercased() == "json" }

    var body: some View {
        VStack(spacing: 0) {
            ViewerBar {
                Image(systemName: isJSON ? "curlybraces" : "chevron.left.forwardslash.chevron.right").foregroundStyle(DS.ink2)
                Text("\(Highlighter.language(url)) · \(lines)\(FileInfo.size(url))").foregroundStyle(DS.ink2)
                Spacer()
                if isJSON { Toggle("Pretty", isOn: $pretty).toggleStyle(.checkbox).controlSize(.small) }
                Toggle("Wrap", isOn: $wrap).toggleStyle(.checkbox).controlSize(.small)
            }
            CodeText(url: url, wrap: wrap, pretty: isJSON && pretty) { lines = $0 }
        }
    }
}

/// A file with line numbers and colours, read and coloured beside the main thread.
struct CodeText: View {
    let url: URL
    let wrap: Bool
    let pretty: Bool
    /// Hears how long it is, as "120 lines · ".
    var counted: (String) -> Void = { _ in }
    @State private var ready: Ready?

    /// NSAttributedString isn't Sendable; it's built off the main thread and only read after it's handed back.
    struct Ready: @unchecked Sendable {
        let id = UUID()
        let text: NSAttributedString
        /// Where each line starts.
        let starts: [Int]
        let cut: Bool
    }

    var body: some View {
        Group {
            if let r = ready { CodeLines(ready: r, wrap: wrap).id("\(r.id)\(wrap)") }
            else { ProgressView().controlSize(.small).frame(maxWidth: .infinity, maxHeight: .infinity) }
        }
        .task(id: "\(url)\(pretty)") {
            let u = url, p = pretty
            let r = await Task.detached { Self.load(u, pretty: p) }.value
            guard !Task.isCancelled else { return }
            ready = r
            counted("\(r.starts.count.formatted())\(r.cut ? "+" : "") lines · ")
        }
    }

    nonisolated static func load(_ url: URL, pretty: Bool) -> Ready {
        // Only a whole JSON file can be laid out, so it may be longer than what is shown of it.
        var file = TextFile.read(url, cap: pretty ? 8_000_000 : TextFile.cap) ?? TextFile(text: "(not a text file)", cut: false)
        if pretty, !file.cut, let d = file.text.data(using: .utf8), let obj = try? JSONSerialization.jsonObject(with: d, options: [.fragmentsAllowed]),
           let p = try? JSONSerialization.data(withJSONObject: obj, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]),
           let s = String(data: p, encoding: .utf8) { file.text = s }
        if file.text.utf8.count > TextFile.cap { file = TextFile(text: String(file.text.prefix(TextFile.cap)), cut: true) }
        return Ready(text: Highlighter.highlight(file.shown, language: Highlighter.language(url)), starts: lineStarts(file.text as NSString), cut: file.cut)
    }

    nonisolated static func lineStarts(_ s: NSString) -> [Int] {
        var out = [0], at = 0
        while at < s.length {
            var next = 0, end = 0
            s.getLineStart(nil, end: &next, contentsEnd: &end, for: NSRange(location: at, length: 0))
            if next > end { out.append(next) }
            at = next
        }
        return out
    }
}

private struct CodeLines: NSViewRepresentable {
    let ready: CodeText.Ready
    let wrap: Bool

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSTextView.scrollableTextView()
        let tv = scroll.documentView as! NSTextView
        tv.isEditable = false; tv.isSelectable = true; tv.drawsBackground = false
        tv.textContainerInset = NSSize(width: 6, height: 10)
        tv.isRichText = false
        if !wrap {
            tv.isHorizontallyResizable = true
            tv.textContainer?.widthTracksTextView = false
            tv.textContainer?.containerSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
            scroll.hasHorizontalScroller = true
        }
        // Only what is in view is laid out, so a long file opens at once.
        tv.layoutManager?.allowsNonContiguousLayout = true
        tv.textStorage?.setAttributedString(ready.text)
        scroll.drawsBackground = false
        let ruler = LineNumberRuler(textView: tv, starts: ready.starts)
        scroll.verticalRulerView = ruler; scroll.hasVerticalRuler = true; scroll.rulersVisible = true
        return scroll
    }
    func updateNSView(_ v: NSScrollView, context: Context) {}
}

final class LineNumberRuler: NSRulerView {
    private weak var tv: NSTextView?
    private let starts: [Int]
    init(textView: NSTextView, starts: [Int]) {
        tv = textView; self.starts = starts
        super.init(scrollView: textView.enclosingScrollView, orientation: .verticalRuler)
        ruleThickness = 44
        NotificationCenter.default.addObserver(forName: NSView.boundsDidChangeNotification, object: textView.enclosingScrollView?.contentView, queue: .main) { [weak self] _ in self?.needsDisplay = true }
        textView.enclosingScrollView?.contentView.postsBoundsChangedNotifications = true
    }
    required init(coder: NSCoder) { fatalError() }

    /// The number of the line a character is on.
    static func line(at i: Int, in starts: [Int]) -> Int {
        var lo = 0, hi = starts.count
        while lo < hi { let mid = (lo + hi) / 2; if starts[mid] <= i { lo = mid + 1 } else { hi = mid } }
        return max(1, lo)
    }

    override func drawHashMarksAndLabels(in rect: NSRect) {
        guard let tv, let lm = tv.layoutManager, let tc = tv.textContainer else { return }
        let text = tv.string as NSString
        let visible = tv.visibleRect
        let glyphs = lm.glyphRange(forBoundingRect: visible, in: tc)
        let chars = lm.characterRange(forGlyphRange: glyphs, actualGlyphRange: nil)
        var line = Self.line(at: chars.location, in: starts)
        let attrs: [NSAttributedString.Key: Any] = [.font: NSFont.monospacedDigitSystemFont(ofSize: 10.5, weight: .regular), .foregroundColor: NSColor.tertiaryLabelColor]
        var idx = chars.location
        while idx < NSMaxRange(chars) {
            let lineRange = text.lineRange(for: NSRange(location: idx, length: 0))
            let g = lm.glyphIndexForCharacter(at: lineRange.location)
            var r = lm.lineFragmentRect(forGlyphAt: g, effectiveRange: nil)
            r.origin.y += tv.textContainerInset.height - visible.origin.y
            let s = "\(line)" as NSString
            let size = s.size(withAttributes: attrs)
            s.draw(at: NSPoint(x: ruleThickness - size.width - 8, y: r.minY + (r.height - size.height) / 2), withAttributes: attrs)
            idx = NSMaxRange(lineRange); line += 1
        }
    }
}

enum Highlighter {
    static func language(_ url: URL) -> String {
        let map: [String: String] = ["swift": "Swift", "py": "Python", "js": "JavaScript", "jsx": "JavaScript", "ts": "TypeScript", "tsx": "TypeScript",
                   "rb": "Ruby", "go": "Go", "rs": "Rust", "c": "C", "h": "C", "cpp": "C++", "m": "Objective-C", "java": "Java",
                   "kt": "Kotlin", "css": "CSS", "scss": "SCSS", "sql": "SQL", "sh": "Shell", "zsh": "Shell", "json": "JSON",
                   "yaml": "YAML", "yml": "YAML", "toml": "TOML", "xml": "XML", "plist": "Property list", "html": "HTML", "ini": "INI"]
        return map[url.pathExtension.lowercased()] ?? "Plain text"
    }

    static let keywords: Set<String> = ["func", "let", "var", "if", "else", "for", "while", "return", "import", "class", "struct", "enum",
        "case", "switch", "guard", "in", "def", "from", "as", "const", "function", "export", "default", "async", "await", "try", "catch",
        "throw", "throws", "new", "this", "self", "true", "false", "nil", "null", "None", "True", "False", "public", "private", "static",
        "extension", "protocol", "interface", "type", "package", "fn", "pub", "impl", "use", "mod", "match", "elif", "lambda", "yield",
        "with", "pass", "break", "continue", "do", "select", "where", "and", "or", "not", "SELECT", "FROM", "WHERE", "JOIN", "INSERT",
        "UPDATE", "DELETE", "CREATE", "TABLE", "echo", "then", "fi", "done", "local", "override", "init", "some", "any", "final", "lazy", "weak"]

    static func highlight(_ text: String, language: String) -> NSAttributedString {
        let font = NSFont.monospacedSystemFont(ofSize: 12, weight: .regular)
        let out = NSMutableAttributedString(string: text, attributes: [.font: font, .foregroundColor: NSColor.labelColor])
        guard text.utf16.count < 300_000, language != "Plain text" else { return out }
        let ns = text as NSString
        func paint(_ pattern: String, _ color: NSColor, options: NSRegularExpression.Options = []) {
            guard let re = try? NSRegularExpression(pattern: pattern, options: options) else { return }
            for m in re.matches(in: text, range: NSRange(location: 0, length: ns.length)) { out.addAttribute(.foregroundColor, value: color, range: m.range) }
        }
        let kw = NSColor.systemPink, str = NSColor.systemOrange, num = NSColor.systemPurple, com = NSColor.secondaryLabelColor, key = NSColor.systemTeal
        if language == "JSON" {
            paint(#"-?\b\d+(\.\d+)?([eE][+-]?\d+)?\b"#, num)
            paint(#"\b(true|false|null)\b"#, kw)
            paint(#""(?:[^"\\]|\\.)*""#, str)
            paint(#""(?:[^"\\]|\\.)*"(?=\s*:)"#, key)
            return out
        }
        paint(#"\b\d+(\.\d+)?\b"#, num)
        if let re = try? NSRegularExpression(pattern: #"\b[A-Za-z_]+\b"#) {
            for m in re.matches(in: text, range: NSRange(location: 0, length: ns.length)) where keywords.contains(ns.substring(with: m.range)) {
                out.addAttribute(.foregroundColor, value: kw, range: m.range)
            }
        }
        paint(#"\b[A-Z][A-Za-z0-9_]+\b"#, key)
        paint(#""(?:[^"\\\n]|\\.)*"|'(?:[^'\\\n]|\\.)*'|`[^`]*`"#, str)
        let hashComments = ["Python", "Ruby", "Shell", "YAML", "TOML", "INI"].contains(language)
        paint(hashComments ? #"#[^\n]*"# : #"//[^\n]*"#, com)
        paint(#"/\*[\s\S]*?\*/"#, com)
        return out
    }
}
