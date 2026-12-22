import Foundation

/// A plain-language reading of why a session ended in failure.
///
/// The library reports failures as a chain of context strings ending in the
/// libusb error, e.g. `"... [libusb: LIBUSB_ERROR_NO_DEVICE(-4)]"`. The context
/// is localized (English or Chinese), but the libusb error *name* never is, so
/// only that name is matched: classifying by localized wording would silently
/// break whenever a message is reworded or translated.
///
/// The raw message is always kept and shown as detail; the cause only picks a
/// headline that tells the user what to do next.
public enum SessionFailureCause: Equatable, Sendable {
    /// The device went away: unplugged, tethering switched off, or the phone re-enumerated.
    case disconnected
    /// macOS refused access to the interface.
    case accessDenied
    /// Another app or driver holds the interface.
    case busy
    /// The device stopped answering.
    case timedOut
    /// Anything else; the raw message is the best explanation available.
    case other

    public init(fatalMessage: String) {
        // Most specific first: a keep-alive failure on an unplugged device
        // carries NO_DEVICE, not TIMEOUT.
        if fatalMessage.contains("LIBUSB_ERROR_NO_DEVICE") {
            self = .disconnected
        } else if fatalMessage.contains("LIBUSB_ERROR_ACCESS") {
            self = .accessDenied
        } else if fatalMessage.contains("LIBUSB_ERROR_BUSY") {
            self = .busy
        } else if fatalMessage.contains("LIBUSB_ERROR_TIMEOUT") {
            self = .timedOut
        } else {
            self = .other
        }
    }
}

/// The last session failure, kept after the daemon has moved on.
///
/// The daemon reports `.failed` exactly once and then drops the dead session
/// (the next status is `.idle`), so without this the reason would flash for a
/// single poll. It stays until the user dismisses it or starts a new session.
public struct SessionFailure: Equatable, Sendable {
    public let message: String
    public let cause: SessionFailureCause

    public init(message: String) {
        self.message = message
        cause = SessionFailureCause(fatalMessage: message)
    }
}
