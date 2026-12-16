import Foundation

enum Brand {
    static let appName = "SquadDive"
    static let website = URL(string: "https://squaddive.com")!
    // This is also the signing identifier. Keep existing Keychain items and preferences accessible.
    static let bundleID = "com.agentos.shell"
    static let keychainService = ProcessInfo.processInfo.environment["SQUADDIVE_KEYCHAIN"]
        ?? ProcessInfo.processInfo.environment["FRIDAY_KEYCHAIN"] ?? bundleID
    static let keychainAccount = "anthropic-api-key"
    static let openAIKeychainAccount = "openai-api-key"

    // Older workspaces contain absolute paths in chats, schedules and browser profiles.
    // Reuse them in place. Never move, merge or overwrite either folder.
    static func workspace(in home: URL) -> URL {
        let current = home.appendingPathComponent(".squaddive", isDirectory: true)
        let previous = home.appendingPathComponent(".friday", isDirectory: true)
        let fm = FileManager.default
        if !fm.fileExists(atPath: current.path), fm.fileExists(atPath: previous.path) { return previous }
        return current
    }

    private static let defaultWorkspace = workspace(in: FileManager.default.homeDirectoryForCurrentUser)
    static var dataDir: URL {
        let env = ProcessInfo.processInfo.environment
        if let custom = env["SQUADDIVE_DATA_DIR"] ?? env["FRIDAY_DATA_DIR"], !custom.isEmpty {
            return URL(fileURLWithPath: (custom as NSString).expandingTildeInPath, isDirectory: true)
        }
        return defaultWorkspace
    }
    static var dataPath: String { (dataDir.path as NSString).abbreviatingWithTildeInPath }
}
