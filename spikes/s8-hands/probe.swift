import AppKit
import ApplicationServices
print("AX trusted:", AXIsProcessTrusted())
print("Screen capture preflight:", CGPreflightScreenCaptureAccess())
print("Front app:", NSWorkspace.shared.frontmostApplication?.localizedName ?? "?")
print("Running GUI apps:", NSWorkspace.shared.runningApplications.filter { $0.activationPolicy == .regular }.compactMap { $0.localizedName }.joined(separator: ", "))
