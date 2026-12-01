import Foundation
import Security

/// Obtaining the authorization credential (app side) and verifying it (helper side).
///
/// Both sides live in one file because they differ in a single flag (`.interactionAllowed`), and getting that
/// bit wrong is a security hole. Keeping them together puts the other side in view whenever one is changed.
///
/// Authorization is not root. A successful `AuthorizationCopyRights` changes nothing about the process (neither
/// uid nor euid); it only yields a credential saying the user confirmed at some moment. The privilege itself
/// comes from elsewhere, here the helper that launchd runs as root. So the flow is not "authenticate to get root,
/// then create the interface" but "a resident root helper exists, and each operation hands it a credential to verify".

/// The holder of one authorization.
///
/// The external form is a reference, not the credential: the 32 bytes from `AuthorizationMakeExternalForm`
/// contain no rights information, only a key to that authorization inside securityd. Once the app releases the
/// AuthorizationRef (especially with `.destroyRights`), the authorization is gone and the helper's
/// `AuthorizationCreateFromExternalForm` fails with `errAuthorizationDenied (-60005)`. The ref therefore has
/// to live until the XPC round trip ends, and holding it in a class that ARC frees is more reliable than
/// freeing it by hand at every call site.
///
/// `@unchecked Sendable` is safe: the token crosses actors (AppModel awaits XPC calls that complete on XPC
/// queues), both stored properties are `let`, an AuthorizationRef is thread-safe per the Authorization
/// Services documentation (the state lives in securityd), and ARC runs deinit exactly once.
public final class AuthorizationToken: @unchecked Sendable {
    /// The 32-byte external form that can be passed across processes to the helper.
    public let externalForm: Data

    private let authorization: AuthorizationRef

    init(authorization: AuthorizationRef, externalForm: Data) {
        self.authorization = authorization
        self.externalForm = externalForm
    }

    deinit {
        // With .destroyRights: the credential belongs to the app, is destroyed after use, and leaves no long-lived
        // pass in the process. The helper's verification must not carry this flag, or it would invalidate this side's
        // authorization too (see AuthorizationVerifier).
        AuthorizationFree(authorization, [.destroyRights])
    }
}

/// App side: requests authorization from the user, obtaining a credential that can be passed across processes.
public enum AuthorizationBroker {
    public enum Failure: LocalizedError {
        case userCancelled
        case denied(OSStatus)
        case internalFailure(OSStatus)

        public var errorDescription: String? {
            switch self {
            case .userCancelled:
                return L(.authorizationCancelled)
            case .denied(let status):
                return L(.authorizationDenied, Int(status))
            case .internalFailure(let status):
                return L(.authorizationSessionFailed, Int(status))
            }
        }
    }

    /// Shows the system authorization dialog and, on success, returns a token holding the authorization.
    ///
    /// Cache and reuse the token rather than fetching one per operation. The `system.privilege.admin` rule has
    /// `shared = false` and `timeout = 300`: a credential is not shared across AuthorizationRefs, so every new ref
    /// asks the user to authenticate again, while on the same ref it stays valid for 5 minutes. Reusing one
    /// token needs a single authentication per 5 minutes, as in Apple's EvenBetterAuthorizationSample. After
    /// expiry the helper's verification fails and the caller can drop the cache and fetch again.
    ///
    /// The caller must keep the token alive until the XPC round trip ends: once it is released, the authorization
    /// in securityd is gone and the helper reports `errAuthorizationDenied (-60005)` when restoring the external form.
    ///
    /// - Parameter prompt: A sentence shown in the system dialog saying what the authorization is for. Without
    ///   it the dialog only says "wants to make changes".
    ///
    /// Must be called on the main thread because it presents UI.
    public static func requestAuthorization(
        right: String = HelperConstants.privilegedRightName,
        prompt: String? = nil
    ) throws -> AuthorizationToken {
        var authorization: AuthorizationRef?
        let createStatus = AuthorizationCreate(nil, nil, [], &authorization)
        guard createStatus == errAuthorizationSuccess, let authorization else {
            throw Failure.internalFailure(createStatus)
        }
        // On the failure path release immediately; on success, ownership moves to AuthorizationToken.
        var handedOff = false
        defer {
            if !handedOff {
                AuthorizationFree(authorization, [.destroyRights])
            }
        }

        let copyStatus = copyRights(authorization, right: right, prompt: prompt)
        guard copyStatus == errAuthorizationSuccess else {
            throw copyStatus == errAuthorizationCanceled
                ? Failure.userCancelled
                : Failure.denied(copyStatus)
        }

        var external = AuthorizationExternalForm()
        let externalStatus = AuthorizationMakeExternalForm(authorization, &external)
        guard externalStatus == errAuthorizationSuccess else {
            throw Failure.internalFailure(externalStatus)
        }

        handedOff = true
        return AuthorizationToken(authorization: authorization,
                                  externalForm: withUnsafeBytes(of: &external) { Data($0) })
    }

    /// Requests rights, showing a dialog if necessary.
    ///
    /// Separate because building the environment items needs several nested `withUnsafe*` calls whose buffers
    /// must live until `AuthorizationCopyRights` returns; inlined in the main flow, a later "tidy-up" could
    /// turn them into dangling pointers.
    private static func copyRights(_ authorization: AuthorizationRef,
                                   right: String,
                                   prompt: String?) -> OSStatus {
        var name = Array(right.utf8CString)
        var promptKey = Array(kAuthorizationEnvironmentPrompt.utf8CString)
        var promptValue = Array(prompt?.utf8 ?? "".utf8)

        return name.withUnsafeMutableBufferPointer { nameBuffer in
            var rightItem = AuthorizationItem(name: nameBuffer.baseAddress!, valueLength: 0,
                                              value: nil, flags: 0)
            return withUnsafeMutablePointer(to: &rightItem) { rightPointer in
                var rights = AuthorizationRights(count: 1, items: rightPointer)

                // The app side carries .interactionAllowed because showing the dialog is the point. .preAuthorize
                // grants
                // the right on the spot rather than at actual use, so the credential enters this ref's cache and later
                // operations can reuse it.
                let flags: AuthorizationFlags = [.extendRights, .interactionAllowed, .preAuthorize]

                guard prompt != nil else {
                    return AuthorizationCopyRights(authorization, &rights, nil, flags, nil)
                }
                return promptKey.withUnsafeMutableBufferPointer { keyBuffer in
                    promptValue.withUnsafeMutableBufferPointer { valueBuffer in
                        var promptItem = AuthorizationItem(
                            name: keyBuffer.baseAddress!,
                            valueLength: valueBuffer.count,
                            value: valueBuffer.baseAddress,
                            flags: 0)
                        return withUnsafeMutablePointer(to: &promptItem) { promptPointer in
                            var environment = AuthorizationEnvironment(count: 1,
                                                                       items: promptPointer)
                            return AuthorizationCopyRights(authorization, &rights, &environment,
                                                           flags, nil)
                        }
                    }
                }
            }
        }
    }
}

/// Helper side: verifies the credential handed over by the caller.
public enum AuthorizationVerifier {
    public enum Failure: LocalizedError {
        case malformedCredential
        case restoreFailed(OSStatus)
        case rightNotHeld(OSStatus)

        public var errorDescription: String? {
            switch self {
            case .malformedCredential:
                return L(.authorizationBlobMalformed)
            case .restoreFailed(let status):
                return L(.authorizationRestoreFailed, Int(status))
            case .rightNotHeld(let status):
                return L(.authorizationRightMissing, Int(status))
            }
        }
    }

    /// Verifies that the credential really contains the specified right. Throws if it does not.
    ///
    /// 1. Never carry `.interactionAllowed`. The daemon has no UI session, and if it could show a dialog, any
    ///    process able to connect to the Mach service could trigger authorization dialogs at will. This step only
    ///    checks that the credential already contains the right and acquires nothing.
    /// 2. `AuthorizationFree` must not carry `.destroyRights`. The credential belongs to the app and the helper
    ///    only borrows it; the flag would invalidate the app's authorization too.
    /// 3. Verify on every privileged call. The helper's root comes from launchd and has nothing to do with the
    ///    user's fingerprint, and any process able to connect to the Mach service can send requests, so only
    ///    the helper itself can answer "who is calling".
    public static func verify(externalForm data: Data,
                              right: String = HelperConstants.privilegedRightName) throws {
        guard data.count == MemoryLayout<AuthorizationExternalForm>.size else {
            throw Failure.malformedCredential
        }

        var external = AuthorizationExternalForm()
        _ = withUnsafeMutableBytes(of: &external) { destination in
            data.copyBytes(to: destination.bindMemory(to: UInt8.self))
        }

        var authorization: AuthorizationRef?
        let restoreStatus = AuthorizationCreateFromExternalForm(&external, &authorization)
        guard restoreStatus == errAuthorizationSuccess, let authorization else {
            throw Failure.restoreFailed(restoreStatus)
        }
        // Without .destroyRights; see item 2 above.
        defer { AuthorizationFree(authorization, []) }

        var name = Array(right.utf8CString)
        let checkStatus: OSStatus = name.withUnsafeMutableBufferPointer { buffer in
            var item = AuthorizationItem(name: buffer.baseAddress!, valueLength: 0,
                                         value: nil, flags: 0)
            return withUnsafeMutablePointer(to: &item) { itemPointer in
                var rights = AuthorizationRights(count: 1, items: itemPointer)
                // Only .extendRights, without .interactionAllowed; see item 1 above.
                return AuthorizationCopyRights(authorization, &rights, nil, [.extendRights], nil)
            }
        }
        guard checkStatus == errAuthorizationSuccess else {
            throw Failure.rightNotHeld(checkStatus)
        }
    }
}
