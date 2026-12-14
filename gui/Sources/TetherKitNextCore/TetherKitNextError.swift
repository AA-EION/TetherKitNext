import CTetherKitNext
import TetherKitNextIPC
import Foundation

/// An error from the C ABI.
///
/// `message` is already text that can be shown directly to the user (the library was written to this standard),
/// so the UI need not translate it again.
public struct TetherKitNextError: LocalizedError, Sendable {
    public let message: String

    public var errorDescription: String? { message }

    init(result: Int32, error: tk_error_t) {
        let text = String(fixedCArray: error.message)
        // Some argument checks on the C side (such as a null pointer) return without a message; a fallback
        // sentence is better than an empty error box.
        self.message = text.isEmpty ? L(.libraryGenericFailure, Int(result)) : text
    }

    public init(message: String) {
        self.message = message
    }
}

/// Translates C's return code + error struct into a Swift throw.
func check(_ result: tk_result_t, _ error: tk_error_t) throws {
    guard result != TK_OK else { return }
    throw TetherKitNextError(result: result.rawValue, error: error)
}
