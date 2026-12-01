import Foundation

/// The XPC interface through which the app calls the helper.
///
/// Every method with an `authorization` parameter requires it: the external form (32 bytes) of the credential
/// the app obtained through AuthorizationCopyRights, which the helper verifies really contains the required
/// right. Probe methods (helperVersion / status / queryNetwork / drainFeed) do not, because needing a
/// fingerprint just to ask "is the helper registered" would make "not registered" and "authorization failed"
/// indistinguishable. They are read-only and only expose the local network state.
///
/// Privileged replies are two values `(String?, Bool)`. The second says the failure is an authorization
/// problem: an expired authorization should show the dialog again and retry, while an operation failure
/// (say no device plugged in) will not change on retry. One merged message would force the app to match strings.
///
/// Errors are `String?` rather than NSError: passing NSError over XPC needs both ends to decode its
/// userInfo, and one non-encodable object is a runtime exception. The user only needs one sentence, so a
/// string is simple and cannot fail. nil means success.
@objc public protocol TetherKitNextHelperProtocol {
    /// Connectivity probe. Does not require authorization, or "not registered" and "not authorized" would be mixed.
    func helperVersion(reply: @escaping @Sendable (String) -> Void)

    /// Preflight of the runtime environment (root status, feth's creation-time sysctls, MTU upper limit).
    func environment(reply: @escaping @Sendable (Data?, String?) -> Void)

    /// Enumerates RNDIS devices.
    ///
    /// Enumerated by the helper rather than the app: the app could enumerate too (no root needed), but while a
    /// session runs the helper holds the device exclusively and the app reading string descriptors would only
    /// fail. Going through the helper avoids that inconsistency.
    func listDevices(reply: @escaping @Sendable (Data?, String?) -> Void)

    /// Starts an RNDIS session. Needs authorization.
    func startSession(authorization: Data, configuration: Data,
                      reply: @escaping @Sendable (String?, Bool) -> Void)

    /// Stops the session and destroys the virtual interface. Needs authorization.
    func stopSession(authorization: Data, reply: @escaping @Sendable (String?, Bool) -> Void)

    /// Takes a snapshot of the session state.
    func sessionStatus(reply: @escaping @Sendable (Data?, String?) -> Void)

    /// Applies a connectivity method (DHCP / static IP / revoke) to the interface. Needs authorization.
    ///
    /// In DHCP mode this call blocks until a lease is obtained or it times out (the library's cap is 10 seconds),
    /// so the helper must not queue it where it would serially block other requests.
    func applyNetwork(authorization: Data, interface: String, configuration: Data,
                      reply: @escaping @Sendable (String?, Bool) -> Void)

    /// Reads back the IP state the interface actually has in effect.
    func queryNetwork(interface: String, reply: @escaping @Sendable (Data?, String?) -> Void)

    /// Drains the logs and notices accumulated on the helper side.
    func drainFeed(reply: @escaping @Sendable (Data?) -> Void)

    /// Tells the helper which language to use for the text it produces. Does not require authorization: it only
    /// affects messages.
    ///
    /// The helper runs as root under launchd and cannot see the user's language preference, yet its hints
    /// ("session stopped") and libtetherkitnext's logs are shown as-is in the log card, so without this the UI
    /// and the logs would be in different languages.
    ///
    /// The parameter is the rawValue of `Language` (`"chinese"` / `"english"`). It is a string rather than an
    /// integer so that a daemon receiving an unrecognized value from a newer app ignores it instead of mapping
    /// it onto some enum case that happens to exist.
    func setLanguage(_ rawValue: String, reply: @escaping @Sendable () -> Void)

    /// Links (`install == true`) or unlinks the bundled command-line tool at
    /// HelperConstants.commandLineToolLinkPath. Requires authorization.
    ///
    /// The link target never comes from the caller: the daemon derives it from its own location inside the app
    /// bundle, so a client cannot use this call to plant an arbitrary root-owned symlink.
    func setCommandLineToolInstalled(authorization: Data, install: Bool,
                                     reply: @escaping @Sendable (String?, Bool) -> Void)
}
