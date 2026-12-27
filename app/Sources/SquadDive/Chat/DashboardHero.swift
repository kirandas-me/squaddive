import AppKit
import SwiftUI

/// What the board says at the top.
enum DashboardGreeting {
    /// Screenshot runs use a placeholder name instead of the real account name.
    nonisolated(unsafe) static var nameOverride: String?

    @MainActor static func greeting(_ d: Date) -> String {
        let h = Calendar.current.component(.hour, from: d)
        let part = h < 5 ? "Good night" : h < 12 ? "Good morning" : h < 17 ? "Good afternoon" : "Good evening"
        // The name set in Settings › Advanced › Personality ("Call me"), else the first name on the Mac account.
        let callMe = Personality.shared.callMe.trimmingCharacters(in: .whitespacesAndNewlines)
        let name = nameOverride ?? (callMe.isEmpty ? NSFullUserName().split(separator: " ").first.map(String.init) ?? "" : callMe)
        return name.isEmpty ? part : "\(part), \(name)"
    }
}
