import XCTest

@testable import TetherKitNextUIModel

/// Layout choice and the one-time decision for existing installs.
final class InterfaceStyleTests: XCTestCase {
    private var defaults: UserDefaults!
    private var suiteName: String!

    override func setUp() {
        suiteName = "InterfaceStyleTests.\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suiteName)
    }

    override func tearDown() {
        defaults.removePersistentDomain(forName: suiteName)
    }

    func testNewInstallHasNoStyleSoTheChooserShows() {
        let preference = InterfaceStylePreference(defaults: defaults)
        preference.migrateIfNeeded(hadPreferencesBefore: false)
        XCTAssertNil(preference.style)
        XCTAssertFalse(preference.announcementPending)
    }

    func testExistingInstallKeepsTheFullViewAndIsToldAboutTheSimpleOne() {
        let preference = InterfaceStylePreference(defaults: defaults)
        preference.migrateIfNeeded(hadPreferencesBefore: true)
        XCTAssertEqual(preference.style, .full)
        XCTAssertTrue(preference.announcementPending)
    }

    func testSystemKeysDoNotMakeAnExistingInstall() {
        XCTAssertFalse(InterfaceStylePreference.indicatesExistingInstall(nil))
        XCTAssertFalse(InterfaceStylePreference.indicatesExistingInstall([:]))
        // Written by AppKit and Sparkle during the first launch, before the check runs.
        XCTAssertFalse(InterfaceStylePreference.indicatesExistingInstall([
            "NSStatusItem Preferred Position Item-0": 812,
            "NSStatusItem Visible Item-0": true,
            "NSWindow Frame TetherKitNextMainWindow": "0 0 1000 720",
            "SUHasLaunchedBefore": true,
            "AppleLanguages": ["en"],
        ]))
        XCTAssertTrue(InterfaceStylePreference.indicatesExistingInstall([
            "NSStatusItem Visible Item-0": true,
            "TetherKitNextLanguagePreference": "en",
        ]))
    }

    func testDecisionIsMadeOnlyOnce() {
        let preference = InterfaceStylePreference(defaults: defaults)
        preference.migrateIfNeeded(hadPreferencesBefore: false)
        // Second launch of a new user who quit during setup: preferences exist
        // now, but this is still not an existing install.
        preference.migrateIfNeeded(hadPreferencesBefore: true)
        XCTAssertNil(preference.style)
        XCTAssertFalse(preference.announcementPending)
    }

    func testAnExplicitChoiceIsNeverOverridden() {
        let preference = InterfaceStylePreference(defaults: defaults)
        preference.style = .simple
        preference.migrateIfNeeded(hadPreferencesBefore: true)
        XCTAssertEqual(preference.style, .simple)
        XCTAssertFalse(preference.announcementPending)
    }

    func testUnknownStoredValueReadsAsNotChosen() {
        defaults.set("compact", forKey: InterfaceStylePreference.styleKey)
        XCTAssertNil(InterfaceStylePreference(defaults: defaults).style)
    }
}
