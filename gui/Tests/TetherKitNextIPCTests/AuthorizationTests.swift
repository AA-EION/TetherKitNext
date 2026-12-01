import Security
import XCTest

@testable import TetherKitNextIPC

/// Regression tests of the authorization credential lifecycle.
///
/// Invariant: the 32 bytes produced by `AuthorizationMakeExternalForm` are not the credential itself, only a
/// key to that authorization in securityd. If the app releases the AuthorizationRef early (especially with
/// `.destroyRights`), the external form is invalidated and the helper's restore fails with `-60005`, which
/// gives no hint that we destroyed it ourselves.
///
/// These cases do not show an authorization dialog: they only call `AuthorizationCreate` (creating an empty
/// authorization session) and never `AuthorizationCopyRights`, so they need no user interaction and can run in CI.
final class AuthorizationTests: XCTestCase {
    /// Externalizes an AuthorizationRef.
    private func externalForm(of authorization: AuthorizationRef) throws -> Data {
        var external = AuthorizationExternalForm()
        let status = AuthorizationMakeExternalForm(authorization, &external)
        try XCTSkipUnless(status == errAuthorizationSuccess,
                          "AuthorizationMakeExternalForm failed (\(status)); skipping")
        return withUnsafeBytes(of: &external) { Data($0) }
    }

    /// Simulates the restore on the helper side, returning the status code.
    private func restore(_ data: Data) -> OSStatus {
        var external = AuthorizationExternalForm()
        _ = withUnsafeMutableBytes(of: &external) { destination in
            data.copyBytes(to: destination.bindMemory(to: UInt8.self))
        }
        var restored: AuthorizationRef?
        let status = AuthorizationCreateFromExternalForm(&external, &restored)
        if let restored {
            AuthorizationFree(restored, [])
        }
        return status
    }

    /// While the token is alive, the other side can restore it. This is the normal path.
    func testExternalFormRestorableWhileTokenAlive() throws {
        var authorization: AuthorizationRef?
        XCTAssertEqual(AuthorizationCreate(nil, nil, [], &authorization), errAuthorizationSuccess)
        let reference = try XCTUnwrap(authorization)

        let token = AuthorizationToken(authorization: reference,
                                       externalForm: try externalForm(of: reference))

        XCTAssertEqual(restore(token.externalForm), errAuthorizationSuccess,
                       "while the token is alive, the helper side must be able to restore the credential")

        withExtendedLifetime(token) {}
    }

    /// After the token is released it can no longer be restored, which is the cause of -60005.
    ///
    /// If this case turns red, releasing early has become harmless, and the whole AuthorizationToken layer has no
    /// reason to exist; find out what changed in system behavior before touching it.
    func testExternalFormUnusableAfterTokenReleased() throws {
        var authorization: AuthorizationRef?
        XCTAssertEqual(AuthorizationCreate(nil, nil, [], &authorization), errAuthorizationSuccess)
        let reference = try XCTUnwrap(authorization)

        let capturedForm: Data
        do {
            let token = AuthorizationToken(authorization: reference,
                                           externalForm: try externalForm(of: reference))
            capturedForm = token.externalForm
        }  // token is destroyed here, together with the rights

        XCTAssertEqual(restore(capturedForm), errAuthorizationDenied,
                       "once the token is released the external form must stop working; this caused -60005")
    }
}
