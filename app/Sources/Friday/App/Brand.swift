import Foundation

/// Every user-facing name and on-disk location lives here, so the product can be renamed in one place.
enum Brand {
    static let appName = "Friday"
    static let bundleID = "com.agentos.shell"
    static let keychainService = "com.agentos.shell"
    static let keychainAccount = "anthropic-api-key"
    static var dataDir: URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".friday", isDirectory: true)
    }
}
