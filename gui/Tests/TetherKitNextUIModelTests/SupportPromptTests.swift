import XCTest

@testable import TetherKitNextUIModel

/// The support card must stay a quiet, dismissible note, never a recurring nag.
final class SupportPromptTests: XCTestCase {
    func testFeatureReleaseIgnoresPatchAndPrerelease() {
        XCTAssertEqual(SupportPrompt.featureRelease(of: "1.3.0"), "1.3")
        XCTAssertEqual(SupportPrompt.featureRelease(of: "1.3.2-beta.1"), "1.3")
        XCTAssertEqual(SupportPrompt.featureRelease(of: "2.0"), "2.0")
        XCTAssertNil(SupportPrompt.featureRelease(of: "dev"))
        XCTAssertNil(SupportPrompt.featureRelease(of: nil))
    }

    func testNewInstallWaitsForFirstConnection() {
        var prompt = SupportPrompt()
        prompt.launched(version: "1.3.0", existingInstall: false)
        XCTAssertEqual(prompt.appearance(currentVersion: "1.3.0"), .hidden)
        prompt.connected()
        XCTAssertEqual(prompt.appearance(currentVersion: "1.3.0"), .standing)
    }

    func testUpdateFromVersionWithoutThisStateCountsAsUpdate() {
        var prompt = SupportPrompt()
        prompt.launched(version: "1.3.0", existingInstall: true)
        XCTAssertEqual(prompt.appearance(currentVersion: "1.3.0"), .afterUpdate(version: "1.3.0"))
    }

    func testDismissHidesUntilNextFeatureRelease() {
        var prompt = SupportPrompt()
        prompt.launched(version: "1.3.0", existingInstall: false)
        prompt.connected()
        prompt.dismiss(currentVersion: "1.3.0")
        XCTAssertEqual(prompt.appearance(currentVersion: "1.3.0"), .hidden)

        prompt.launched(version: "1.3.0", existingInstall: false)
        XCTAssertEqual(prompt.appearance(currentVersion: "1.3.0"), .hidden)

        prompt.launched(version: "1.3.1", existingInstall: false)
        XCTAssertEqual(prompt.appearance(currentVersion: "1.3.1"), .hidden, "patch releases never bring it back")

        prompt.launched(version: "1.4.0", existingInstall: false)
        XCTAssertEqual(prompt.appearance(currentVersion: "1.4.0"), .afterUpdate(version: "1.4.0"))

        prompt.dismiss(currentVersion: "1.4.0")
        XCTAssertEqual(prompt.appearance(currentVersion: "1.4.0"), .hidden)
        XCTAssertNil(prompt.updatedTo)
    }

    func testSameVersionRelaunchIsNotAnUpdate() {
        var prompt = SupportPrompt()
        prompt.launched(version: "1.3.0", existingInstall: false)
        prompt.launched(version: "1.3.0", existingInstall: true)
        XCTAssertEqual(prompt.appearance(currentVersion: "1.3.0"), .hidden)
    }

    func testDevelopmentBuildsCanDismiss() {
        var prompt = SupportPrompt()
        prompt.launched(version: nil, existingInstall: true)
        XCTAssertEqual(prompt.appearance(currentVersion: nil), .hidden)
        prompt.connected()
        XCTAssertEqual(prompt.appearance(currentVersion: nil), .standing)
        prompt.dismiss(currentVersion: nil)
        XCTAssertEqual(prompt.appearance(currentVersion: nil), .hidden)
    }

    func testStoreRoundTrips() throws {
        let suite = "SupportPromptTests-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = SupportPromptStore(defaults: defaults)
        XCTAssertEqual(store.load(), SupportPrompt())

        let prompt = SupportPrompt(dismissedRelease: "1.3", lastLaunchedVersion: "1.3.1", updatedTo: nil,
                                   hasConnected: true)
        store.save(prompt)
        XCTAssertEqual(store.load(), prompt)
    }
}
