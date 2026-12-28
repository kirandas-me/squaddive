import Foundation

enum Brand {
    static let appName = "SquadDive"
    static let website = URL(string: "https://squaddive.com")!
    // This is also the signing identifier. Keep existing Keychain items and preferences accessible.
    static let bundleID = "com.agentos.shell"
    /// The app itself, not a bare build or a copy of it under test: only that one may ask macOS to show notifications.
    static let isTheApp = Bundle.main.bundlePath.hasSuffix(".app") && Bundle.main.bundleIdentifier == bundleID
    /// The version in the app's Info.plist (0 when run outside an app, as in tests).
    static let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0"
    static let keychainService = ProcessInfo.processInfo.environment["SQUADDIVE_KEYCHAIN"] ?? bundleID
    static let keychainAccount = "anthropic-api-key"
    static let openAIKeychainAccount = "openai-api-key"

    static func workspace(in home: URL) -> URL { home.appendingPathComponent(".squaddive", isDirectory: true) }

    private static let defaultWorkspace = workspace(in: FileManager.default.homeDirectoryForCurrentUser)
    static var dataDir: URL {
        let env = ProcessInfo.processInfo.environment
        if let custom = env["SQUADDIVE_DATA_DIR"], !custom.isEmpty {
            return URL(fileURLWithPath: (custom as NSString).expandingTildeInPath, isDirectory: true)
        }
        return defaultWorkspace
    }
    static var dataPath: String { (dataDir.path as NSString).abbreviatingWithTildeInPath }
}
