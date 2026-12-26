import Foundation
import Security

/// How an app bundle is signed. macOS ties the permissions the user gave to this, so it decides what an update may be.
struct Signature: Equatable {
    /// `unsigned` also stands for a signature that no longer fits the files.
    enum Kind: String { case developerID, ownCertificate, adHoc, unsigned }

    var kind: Kind
    var identifier: String

    static func of(_ app: URL) -> Signature {
        var code: SecStaticCode?
        var info: CFDictionary?
        guard SecStaticCodeCreateWithPath(app as CFURL, [], &code) == errSecSuccess, let code,
              SecCodeCopySigningInformation(code, SecCSFlags(rawValue: kSecCSSigningInformation), &info) == errSecSuccess,
              let d = info as? [String: Any], let id = d[kSecCodeInfoIdentifier as String] as? String else { return Signature(kind: .unsigned, identifier: "") }
        guard SecStaticCodeCheckValidity(code, [], nil) == errSecSuccess else { return Signature(kind: .unsigned, identifier: id) }
        let flags = (d[kSecCodeInfoFlags as String] as? NSNumber)?.uint32Value ?? 0
        if flags & SecCodeSignatureFlags.adhoc.rawValue != 0 { return Signature(kind: .adHoc, identifier: id) }
        return Signature(kind: d[kSecCodeInfoTeamIdentifier as String] == nil ? .ownCertificate : .developerID, identifier: id)
    }

    /// Whether macOS would take `new` for the same app as `old`: it meets the requirement `old`'s signature sets, which is
    /// also what the user's permissions are tied to.
    static func isSameSigner(_ new: URL, as old: URL) -> Bool {
        var a: SecStaticCode?, b: SecStaticCode?, requirement: SecRequirement?
        guard SecStaticCodeCreateWithPath(old as CFURL, [], &a) == errSecSuccess, let a,
              SecStaticCodeCreateWithPath(new as CFURL, [], &b) == errSecSuccess, let b,
              SecCodeCopyDesignatedRequirement(a, [], &requirement) == errSecSuccess, let requirement else { return false }
        return SecStaticCodeCheckValidity(b, SecCSFlags(rawValue: kSecCSStrictValidate | kSecCSCheckNestedCode | kSecCSCheckAllArchitectures), requirement) == errSecSuccess
    }
}
