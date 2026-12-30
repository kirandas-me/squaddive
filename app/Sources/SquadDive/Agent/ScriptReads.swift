import Foundation

/// Whether an AppleScript or JXA script is known to only look, which is what lets it run without asking in ask-first mode.
/// Like `DryRun` for shell commands it goes by what it knows: every word has to be one of the language's own, a common
/// property, or a name the script itself gives. Whatever it can't follow counts as a change.
enum ScriptReads {
    static func onlyReads(_ script: String, _ language: ScriptRunner.Language) -> Bool {
        guard script.count < 20_000, let code = bare(script, language)?.code, !code.contains("\\") else { return false }
        return language == .appleScript ? appleScript(code) : javaScript(code)
    }

    /// Whether a script can run shell commands or start programs, in either language.
    static func runsCommands(_ s: String) -> Bool {
        ["do shell script", "doshellscript", "nstask", "nsuserunixtask", "launchpath", "executableurl", "do script", "doscript", "$.system", "popen", "posix_spawn"]
            .contains { s.range(of: $0, options: .caseInsensitive) != nil }
    }

    /// The text between the script's quotes.
    static func strings(in script: String, _ language: ScriptRunner.Language) -> [String] { bare(script, language)?.strings ?? quoted(script) }

    /// For a script whose quotes don't close, or that builds text in a way not followed here.
    private static func quoted(_ s: String) -> [String] { s.components(separatedBy: CharacterSet(charactersIn: "\"'`\n")) }

    /// The script without its comments, and with every string emptied. Nil when it isn't clear where one ends.
    private static func bare(_ script: String, _ language: ScriptRunner.Language) -> (code: String, strings: [String])? {
        let c = Array(script), js = language == .javaScript
        var code = "", strings: [String] = [], i = 0
        func at(_ s: String) -> Bool { let s = Array(s); return i + s.count <= c.count && Array(c[i..<(i + s.count)]) == s }
        while i < c.count {
            if js ? at("//") : at("--") || at("#") {
                while i < c.count, c[i] != "\n", c[i] != "\r" { i += 1 }
                continue
            }
            if at(js ? "/*" : "(*") {
                // AppleScript's comments nest, so one inside another isn't followed.
                let close = js ? "*/" : "*)"
                i += 2
                while i < c.count, !at(close) { if !js, at("(*") { return nil }; i += 1 }
                guard i < c.count else { return nil }
                i += 2; code += " "; continue
            }
            if c[i] == "\"" || js && c[i] == "'" {
                let q = c[i]
                var s = ""
                i += 1
                while i < c.count, c[i] != q {
                    if c[i] == "\\", i + 1 < c.count { i += 1; s.append(c[i] == "n" ? "\n" : c[i]) } else { s.append(c[i]) }
                    i += 1
                }
                guard i < c.count else { return nil }
                strings.append(s); code += "\"\""; i += 1; continue
            }
            // Text with code in it, and a slash that may begin a pattern.
            if js, c[i] == "`" || c[i] == "/" { return nil }
            code.append(c[i]); i += 1
        }
        return (code, strings)
    }

    // MARK: AppleScript

    private static func set(_ s: String) -> Set<String> { Set(s.split(whereSeparator: \.isWhitespace).map(String.init)) }

    /// What things are called, in the apps people script most. None of these is a command that changes something.
    private static let nouns = set("""
    name names title titles id url index bounds position size visible content contents text plain subject sender address addresses body
    window windows tab tabs document documents message messages mailbox mailboxes account accounts inbox unread note notes reminder reminders
    due completed priority flagged calendar calendars event events start summary location description attendee attendees track tracks playlist
    playlists artist album duration player state person people phone phones email emails label process processes background only frontmost ui
    element elements button buttons group groups static file files folder folders alias disk disks home desktop item items paragraph paragraphs
    word words character characters selection selected current active modified creation modification owner kind type types version length reverse rest
    """)
    private static let grammar = set("""
    tell application of to get return count number the a an every first second third last some middle front back whose where it its me my is are not
    and or as in from through thru before after beginning end if then else repeat with times while until exit exists exist string integer real list
    record boolean date time today true false missing value class contains contain does start starts begins with ends equal equals greater less than
    considering ignoring case try on error timeout seconds linefeed tab space quote posix path div mod set activate launch delay by
    """)
    /// Names of variables that no app has for a property of its own: setting a property looks the same as setting a variable.
    private static let variable = #"[A-Za-z]|out|tmp|acc|str|txt|[A-Za-z]+[0-9_][A-Za-z0-9_]*|(?:the|my|all|out|cur)(?!me|mes|day)[A-Z][a-z]{2,}[A-Za-z]*"#

    private static func appleScript(_ raw: String) -> Bool {
        let code = raw.replacingOccurrences(of: "¬", with: " ").replacingOccurrences(of: "≤", with: " ").replacingOccurrences(of: "≥", with: " ").replacingOccurrences(of: "≠", with: " ")
        guard code.range(of: #"^[A-Za-z0-9_\s"(){},.&=<>+*/^'’:-]*$"#, options: .regularExpression) != nil else { return false }
        var own = Set<String>()
        func collect(_ pattern: String) { for v in matches(pattern, code) { own.insert(v.lowercased()) } }
        collect(#"\brepeat with (\#(variable))\b"#); collect(#"\bon error (\#(variable))\b"#); collect(#"\bset (?:end of )?(\#(variable)) to\b"#)
        // Every `set` is one of those.
        guard matches(#"(\bset\b)"#, code).count == matches(#"(\bset (?:end of )?(?:\#(variable)) to\b)"#, code).count else { return false }
        // `start` alone begins something (a slideshow, a timer); a start date is a property.
        guard matches(#"(\bstart\b)"#, code).count == matches(#"(\bstart date\b)"#, code).count else { return false }
        return matches(#"([A-Za-z_][A-Za-z0-9_]*)"#, code).allSatisfy { let w = $0.lowercased(); return own.contains(w) || grammar.contains(w) || nouns.contains(w) }
    }

    // MARK: JavaScript for Automation

    private static let js = set("Application const let var return if else for of in true false null undefined typeof JSON Math String Number")
    private static let methods = set("""
    whose length map filter forEach join slice concat includes indexOf startsWith endsWith toString toLowerCase toUpperCase trim split stringify push some every find
    round floor max min currentTab activeTab readStatus dateReceived dateSent startDate endDate dueDate plaintext firstName lastName entireContents uiElements
    menuBars properties running activate at byId byName
    """)

    private static func javaScript(_ code: String) -> Bool {
        var own = Set(matches(#"\b(?:const|let|var)\s+([A-Za-z_][A-Za-z0-9_]*)\s*(?==|\bof\b|\bin\b|;)"#, code))
        own.formUnion(matches(#"\b([A-Za-z_][A-Za-z0-9_]*)\s*=>"#, code))
        for list in matches(#"\(([A-Za-z0-9_,\s]*)\)\s*=>"#, code) { own.formUnion(list.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }) }
        guard own.isDisjoint(with: js) else { return false }
        // Only a new name may be given a value: anything else could be a property of an app.
        guard matches(#"((?<![=!<>])=(?![=>]))"#, code).count == matches(#"(\b(?:const|let|var)\s+[A-Za-z_][A-Za-z0-9_]*\s*=(?![=>]))"#, code).count,
              code.range(of: #"[$@#~]|\+\+|--|[-+*%&|^]="#, options: .regularExpression) == nil else { return false }
        // Reaching for a member by a name made up as it runs.
        guard code.range(of: #"[A-Za-z0-9_)\]"]\s*\[(?!\s*[0-9]+\s*\])"#, options: .regularExpression) == nil else { return false }
        let members = matches(#"\.\s*([A-Za-z_][A-Za-z0-9_]*)"#, code)
        guard members.allSatisfy({ methods.contains($0) || nouns.contains($0) }) else { return false }
        return matches(#"(?<![A-Za-z0-9_.])([A-Za-z_][A-Za-z0-9_]*)"#, code.replacingOccurrences(of: #"\.\s+"#, with: ".", options: .regularExpression))
            .allSatisfy { own.contains($0) || js.contains($0) || nouns.contains($0) }
    }

    private static func matches(_ pattern: String, _ s: String) -> [String] {
        guard let re = try? NSRegularExpression(pattern: pattern) else { return [] }
        return re.matches(in: s, range: NSRange(s.startIndex..., in: s)).compactMap { Range($0.range(at: 1), in: s).map { String(s[$0]) } }
    }
}
