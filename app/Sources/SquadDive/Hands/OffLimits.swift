import AppKit

/// Two things agents leave to the user in every trust mode: answering macOS's own permission and password prompts (an
/// agent that could would be granting itself access), and typing into password fields, which only the vault fills.
@MainActor
enum OffLimits {
    /// The system processes that show those prompts.
    nonisolated static let promptHosts: Set<String> = [
        "com.apple.usernotificationcenter", "com.apple.coreservices.uiagent", "com.apple.accessibility.universalaccessauthwarn",
        "com.apple.securityagent", "com.apple.localauthentication.uiagent", "com.apple.tcc.authorizationpromptservice", "com.apple.netauthagent",
        "com.apple.autofillpanelservice", "com.apple.security.keychain-circle-notification", "com.apple.platformsso.platformssouiagent",
    ]

    nonisolated static let promptError = "that is a macOS permission or password prompt, and only the user can answer it. Tell them what it asks and wait, or continue another way"
    nonisolated static let passwordError = "that is a password field, so nothing was typed. Fill it from the vault (`vault` action=fill), or ask the user to type it"

    nonisolated static func isPrompt(bundleID: String?) -> Bool { bundleID.map { promptHosts.contains($0.lowercased()) } ?? false }

    static func isPrompt(pid: pid_t?) -> Bool {
        pid.flatMap { NSRunningApplication(processIdentifier: $0) }.map { isPrompt(bundleID: $0.bundleIdentifier) } ?? false
    }

    /// Whether the window a real click at `p` would land on belongs to a prompt.
    static func isPrompt(at p: CGPoint) -> Bool {
        let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
        return windows.contains { w in
            guard let pid = w[kCGWindowOwnerPID as String] as? pid_t, let b = w[kCGWindowBounds as String] as? [String: Any],
                  let r = CGRect(dictionaryRepresentation: b as CFDictionary), r.contains(p) else { return false }
            return isPrompt(pid: pid)
        }
    }

    /// Why nothing may be pressed at `p`: a macOS prompt or a window the user keeps private is there.
    static func pointError(at p: CGPoint) -> String? { isPrompt(at: p) ? promptError : PrivateApps.covers(p) ? PrivateApps.coveredError : nil }

    /// The same for an element or app.
    static func appError(pid: pid_t?) -> String? {
        isPrompt(pid: pid) ? promptError : pid.flatMap { PrivateApps.refusal(NSRunningApplication(processIdentifier: $0)) }
    }

    /// Password fields are text fields with a subrole of their own.
    nonisolated static func isPassword(role: String?, subrole: String?) -> Bool { role == "AXSecureTextField" || subrole == "AXSecureTextField" }

    /// What an element holds, unless it's a password: that is never read.
    static func value(of el: AXUIElement) -> String? { isPassword(el) ? nil : AX.attr(el, kAXValueAttribute) }

    static func isPassword(_ el: AXUIElement) -> Bool {
        isPassword(role: AX.attr(el, kAXRoleAttribute), subrole: AX.attr(el, kAXSubroleAttribute))
    }

    /// Why typed text or keys mustn't go to whatever has the keyboard: in the app `pid`, or anywhere when nil.
    static func keyboardError(pid: pid_t? = nil, text: Bool) -> String? {
        let target = pid ?? NSWorkspace.shared.frontmostApplication?.processIdentifier
        if let e = appError(pid: target) { return e }
        // The screen-wide lookup knows about prompts that aren't the front app, but often doesn't answer; the app does.
        for root in [pid == nil ? AXUIElementCreateSystemWide() : nil, target.map(AXUIElementCreateApplication)].compactMap({ $0 }) {
            AXUIElementSetMessagingTimeout(root, 0.4)
            guard let el: AXUIElement = AX.attr(root, kAXFocusedUIElementAttribute) else { continue }
            if let e = appError(pid: AX.pid(of: el)) { return e }
            if text, isPassword(el) { return passwordError }
        }
        return nil
    }
}
