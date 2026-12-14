import Foundation
import TetherKitNextIPC

/// Authorizes privileged daemon calls with the least prompting the system allows: Touch ID (or the login
/// password) on team-signed builds, then a cached administrator credential, then the administrator dialog.
@MainActor
final class PrivilegedAuthorization {
    enum Outcome: Equatable {
        case completed
        case cancelled
        case failed(String)
    }

    /// The cached authorization token. nil means the next privileged operation shows the dialog.
    ///
    /// There is no expiry time of our own: the system timeout comes from the authorization database (an
    /// administrator can change it), so a local copy could only disagree. The helper's verification result decides.
    private var cachedAuthorization: AuthorizationToken?

    /// The daemon refused a Touch ID-confirmed request (the user is not an administrator). The administrator
    /// dialog is used for the rest of this run.
    private var presenceRejected = false

    /// Drops the cached credential, e.g. after the background component was removed.
    func forget() {
        cachedAuthorization = nil
    }

    /// Executes a privileged operation with an authorization credential, showing the system dialog only when
    /// necessary.
    ///
    /// The token is cached because `system.privilege.admin` has `shared = false` and `timeout = 300`:
    /// a credential is not shared across AuthorizationRefs, so a fresh ref per operation would make the user
    /// authenticate again ("connect, configure network, disconnect" would prompt three times), while the
    /// credential on one ref stays valid for 5 minutes. The first operation prompts; later ones within 5
    /// minutes do not. After expiry the helper's verification fails and says it is an authorization problem;
    /// we then drop the cache, prompt again and retry, so the user sees a dialog before the operation instead
    /// of an inexplicable failure.
    ///
    /// The token has to be kept alive rather than only its external form: the external form is a key into the
    /// authorization in securityd, and once the AuthorizationRef is released the helper reports -60005 when
    /// restoring it. `cachedAuthorization` holds the token and `withExtendedLifetime` keeps it alive until the
    /// XPC round trip ends.
    ///
    /// Cancelling is normal and is reported as `.cancelled`, not as a failure.
    func run(prompt: String, reason: String,
             _ body: @escaping (Data) async throws -> Void) async -> Outcome {
        // Team-signed builds: Touch ID (or the login password) instead of the administrator dialog, with no
        // authorization data at all (see UserPresence for why that is safe). The daemon still refuses it for
        // non-admin users; then we fall through to the admin dialog below and stop trying for the rest of this run.
        if UserPresence.isAvailable && !presenceRejected {
            do {
                try await UserPresence.confirm(reason: reason)
                try await body(Data())
                return .completed
            } catch UserPresence.Failure.cancelled {
                return .cancelled
            } catch UserPresence.Failure.unavailable {
                // No Touch ID and no password fallback: use the admin dialog.
            } catch let failure as HelperClient.Failure where failure.isAuthorizationProblem {
                presenceRejected = true
            } catch {
                return .failed(error.localizedDescription)
            }
        }

        // First pass: use the cache if there is one, without disturbing the user.
        if let cached = cachedAuthorization {
            // withExtendedLifetime cannot take an async closure, so defer pins the token until the end of scope. A
            // local let is not enough: ARC may release it right after the last read of externalForm, before the XPC
            // round trip returns.
            defer { withExtendedLifetime(cached) {} }
            do {
                try await body(cached.externalForm)
                return .completed
            } catch let failure as HelperClient.Failure where failure.isAuthorizationProblem {
                // The credential expired. Drop the cache and fall through to "re-authorize + retry".
                cachedAuthorization = nil
            } catch {
                return .failed(error.localizedDescription)
            }
        }

        // Second pass: show the dialog to get a new credential, then execute (or retry).
        do {
            let token = try AuthorizationBroker.requestAuthorization(prompt: prompt)
            defer { withExtendedLifetime(token) {} }
            cachedAuthorization = token
            try await body(token.externalForm)
            return .completed
        } catch AuthorizationBroker.Failure.userCancelled {
            return .cancelled
        } catch {
            return .failed(error.localizedDescription)
        }
    }
}
