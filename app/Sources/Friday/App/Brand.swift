import Foundation

/// Every user-facing name and on-disk location lives here, so the product can be renamed in one place.
enum Brand {
    static let appName = "Friday"
    static let bundleID = "com.agentos.shell"
    /// FRIDAY_KEYCHAIN points tests of the first-run setup at their own, empty Keychain entry.
    static let keychainService = ProcessInfo.processInfo.environment["FRIDAY_KEYCHAIN"] ?? "com.agentos.shell"
    static let keychainAccount = "anthropic-api-key"
    static let openAIKeychainAccount = "openai-api-key"
    /// ~/.friday by default; FRIDAY_DATA_DIR points tests at an isolated folder.
    static var dataDir: URL {
        if let custom = ProcessInfo.processInfo.environment["FRIDAY_DATA_DIR"], !custom.isEmpty {
            return URL(fileURLWithPath: (custom as NSString).expandingTildeInPath, isDirectory: true)
        }
        return FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".friday", isDirectory: true)
    }
}
