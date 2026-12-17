import Foundation
import OSAKit

/// Runs AppleScript / JXA *in process* (no `osascript` spawn: ~ms instead of ~150 ms–2.5 s).
/// OSA is not thread-safe, so every call happens on the main thread.
enum ScriptRunner {
    enum Language: String { case appleScript = "applescript", javaScript = "javascript" }

    struct Result { let ok: Bool; let output: String; let ms: Int }

    @MainActor
    static func run(_ source: String, language: Language) -> Result {
        let t0 = Date()
        let lang = OSALanguage(forName: language == .appleScript ? "AppleScript" : "JavaScript")
        let script = language == .appleScript && ScriptRouting.appleScript != nil
            ? OSAScript(source: source, from: nil, languageInstance: ScriptRouting.appleScript!, using: [])
            : OSAScript(source: source, language: lang)
        var err: NSDictionary?
        let desc = script.executeAndReturnError(&err)
        let ms = Int(Date().timeIntervalSince(t0) * 1000)
        if let err {
            let msg = (err[OSAScriptErrorMessageKey] as? String) ?? (err[OSAScriptErrorBriefMessageKey] as? String) ?? "\(err)"
            let num = err[OSAScriptErrorNumberKey].map { " (\($0))" } ?? ""
            return Result(ok: false, output: "Script error\(num): \(msg)", ms: ms)
        }
        return Result(ok: true, output: render(desc), ms: ms)
    }

    /// Turn an Apple event descriptor into readable text (lists, records, strings, numbers).
    private static func render(_ d: NSAppleEventDescriptor?) -> String {
        guard let d else { return "" }
        if d.numberOfItems > 0, d.descriptorType == typeAEList {
            return (1...d.numberOfItems).map { render(d.atIndex($0)) }.joined(separator: ", ")
        }
        if d.descriptorType == typeAERecord {
            return d.stringValue ?? "(record)"
        }
        return d.stringValue ?? ""
    }
}
