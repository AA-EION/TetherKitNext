import XCTest

@testable import TetherKitNextUIModel

/// The auto-connect rules. A wrong answer here takes over a Mac that is
/// already online, or loops on Touch ID prompts, so each rule is pinned.
final class AutoConnectPolicyTests: XCTestCase {

    private func inputs(_ devices: [String], enabled: Bool = true, idle: Bool = true,
                        network: Bool?, now: TimeInterval, preferred: String? = nil)
        -> AutoConnectPolicy.Inputs {
        .init(enabled: enabled, deviceIDs: devices, preferredDeviceID: preferred,
              idle: idle, hasOtherNetwork: network, now: now)
    }

    func testNeverConnectsWhileTheMacHasWiFiOrEthernet() {
        var policy = AutoConnectPolicy()
        XCTAssertEqual(policy.evaluate(inputs(["a"], network: true, now: 0)), .waitingForOtherNetwork)
        XCTAssertEqual(policy.evaluate(inputs(["a"], network: true, now: 100)), .waitingForOtherNetwork)
    }

    func testUnknownNetworkStateCountsAsOnline() {
        var policy = AutoConnectPolicy()
        XCTAssertEqual(policy.evaluate(inputs(["a"], network: nil, now: 0)), .waitingForOtherNetwork)
    }

    func testConnectsOnlyAfterAStableOfflinePeriod() {
        var policy = AutoConnectPolicy()
        XCTAssertEqual(policy.evaluate(inputs(["a"], network: false, now: 0)), .none)
        XCTAssertEqual(policy.evaluate(inputs(["a"], network: false, now: 5)), .none)
        XCTAssertEqual(policy.evaluate(inputs(["a"], network: false, now: 10)),
                       .connect(deviceID: "a"))
    }

    func testABriefWiFiDropDoesNotTrigger() {
        var policy = AutoConnectPolicy()
        _ = policy.evaluate(inputs(["a"], network: true, now: 0))
        XCTAssertEqual(policy.evaluate(inputs(["a"], network: false, now: 1)), .none)
        XCTAssertEqual(policy.evaluate(inputs(["a"], network: true, now: 4)), .waitingForOtherNetwork)
        // The clock restarts after the network came back.
        XCTAssertEqual(policy.evaluate(inputs(["a"], network: false, now: 6)), .none)
        XCTAssertEqual(policy.evaluate(inputs(["a"], network: false, now: 12)), .none)
        XCTAssertEqual(policy.evaluate(inputs(["a"], network: false, now: 16)),
                       .connect(deviceID: "a"))
    }

    func testOneAttemptPerPlugIn() {
        var policy = AutoConnectPolicy()
        _ = policy.evaluate(inputs(["a"], network: false, now: 0))
        XCTAssertEqual(policy.evaluate(inputs(["a"], network: false, now: 10)),
                       .connect(deviceID: "a"))
        // The attempt failed or the user disconnected: no retry while still plugged in.
        XCTAssertEqual(policy.evaluate(inputs(["a"], network: false, now: 20)), .none)
        // Unplugged and plugged in again: a new arrival.
        _ = policy.evaluate(inputs([], network: false, now: 30))
        XCTAssertEqual(policy.evaluate(inputs(["a"], network: false, now: 31)),
                       .connect(deviceID: "a"))
    }

    func testUserDisconnectKeepsTheDeviceDisconnected() {
        var policy = AutoConnectPolicy()
        _ = policy.evaluate(inputs(["a"], idle: false, network: false, now: 0))
        policy.markAllHandled()  // a session was running, then the user stopped it
        XCTAssertEqual(policy.evaluate(inputs(["a"], network: false, now: 60)), .none)
    }

    func testNothingWhileBusyOrRunning() {
        var policy = AutoConnectPolicy()
        _ = policy.evaluate(inputs(["a"], network: false, now: 0))
        XCTAssertEqual(policy.evaluate(inputs(["a"], idle: false, network: false, now: 30)), .none)
        // Still eligible once idle again.
        XCTAssertEqual(policy.evaluate(inputs(["a"], network: false, now: 31)),
                       .connect(deviceID: "a"))
    }

    func testDevicesPluggedInWhileDisabledAreNotConnectedWhenEnabledLater() {
        var policy = AutoConnectPolicy()
        _ = policy.evaluate(inputs(["a"], enabled: false, network: false, now: 0))
        XCTAssertEqual(policy.evaluate(inputs(["a"], network: false, now: 30)), .none)
    }

    func testPrefersTheSelectedDeviceAndConnectsOnlyOne() {
        var policy = AutoConnectPolicy()
        _ = policy.evaluate(inputs(["a", "b"], network: false, now: 0, preferred: "b"))
        XCTAssertEqual(policy.evaluate(inputs(["a", "b"], network: false, now: 10, preferred: "b")),
                       .connect(deviceID: "b"))
        XCTAssertEqual(policy.evaluate(inputs(["a", "b"], network: false, now: 20)), .none)
    }

    func testNoDevicesNoDecision() {
        var policy = AutoConnectPolicy()
        XCTAssertEqual(policy.evaluate(inputs([], network: true, now: 0)), .none)
    }
}
