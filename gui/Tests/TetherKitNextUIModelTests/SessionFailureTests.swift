import XCTest

@testable import TetherKitNextUIModel

/// Classification of fatal session messages.
///
/// Only the libusb error name decides the cause; the surrounding context is
/// localized and must not matter.
final class SessionFailureTests: XCTestCase {

    func testLibusbErrorNamesPickTheCause() {
        XCTAssertEqual(SessionFailureCause(
            fatalMessage: "bulk IN transfer failed [libusb: LIBUSB_ERROR_NO_DEVICE(-4)]"), .disconnected)
        XCTAssertEqual(SessionFailureCause(
            fatalMessage: "failed to claim data interface [libusb: LIBUSB_ERROR_ACCESS(-3)]"), .accessDenied)
        XCTAssertEqual(SessionFailureCause(
            fatalMessage: "failed to claim data interface [libusb: LIBUSB_ERROR_BUSY(-6)]"), .busy)
        XCTAssertEqual(SessionFailureCause(
            fatalMessage: "3 consecutive keep-alive failures; treating the link as dead: "
                + "[libusb: LIBUSB_ERROR_TIMEOUT(-7)]"), .timedOut)
    }

    func testLocalizedContextDoesNotMatter() {
        XCTAssertEqual(SessionFailureCause(
            fatalMessage: "连续 3 次保活失败，判定链路已死 [libusb: LIBUSB_ERROR_NO_DEVICE(-4)]"),
            .disconnected)
    }

    func testUnplugDuringKeepAliveCountsAsDisconnected() {
        // The keep-alive context mentions a timeout in words; the error name wins.
        XCTAssertEqual(SessionFailureCause(
            fatalMessage: "keep-alive timed out [libusb: LIBUSB_ERROR_NO_DEVICE(-4)]"), .disconnected)
    }

    func testUnknownMessagesFallBackToOther() {
        XCTAssertEqual(SessionFailureCause(fatalMessage: "failed to create feth pair"), .other)
        XCTAssertEqual(SessionFailureCause(fatalMessage: ""), .other)
        // Words alone never classify: only the libusb name does.
        XCTAssertEqual(SessionFailureCause(fatalMessage: "permission denied"), .other)
    }

    func testFailureKeepsTheRawMessage() {
        let failure = SessionFailure(message: "x [libusb: LIBUSB_ERROR_BUSY(-6)]")
        XCTAssertEqual(failure.message, "x [libusb: LIBUSB_ERROR_BUSY(-6)]")
        XCTAssertEqual(failure.cause, .busy)
    }
}
