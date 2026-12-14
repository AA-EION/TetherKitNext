import XCTest

@testable import TetherKitNextIPC

/// Encoding/decoding and comparison of the helper version string.
///
/// What these cases pin down: which version the running component is is the only fact the app can ask for
/// (`helperVersion` is the method every component answers), and two judgments rely on it. A protocol mismatch
/// must be stopped at the setup page, and a version mismatch must light up "Restart background component".
/// A parsing mistake means silently not reporting: either treating an old component as new (the user keeps
/// running the old library), or showing an update hint every day that does nothing when clicked. Neither
/// gives any error, so only test cases guard against them.
final class HelperConstantsTests: XCTestCase {

    // MARK: - Encoding/decoding

    func testEncodeDecodeRoundTrip() {
        let encoded = HelperConstants.encodeVersion("TetherKitNext 0.1.4 (C++23, macOS 13.3+)")
        let (revision, version, _) = HelperConstants.decodeVersion(encoded)

        XCTAssertEqual(revision, HelperConstants.protocolRevision)
        XCTAssertEqual(version, "TetherKitNext 0.1.4 (C++23, macOS 13.3+)")
    }

    /// The string returned by an old component has no separator; it must still be recognized, with the revision
    /// recorded as 0.
    func testDecodeLegacyVersionWithoutRevision() {
        let (revision, version, _) =
            HelperConstants.decodeVersion("TetherKitNext 0.1.2 (C++23, macOS 13.3+)")

        XCTAssertEqual(revision, 0)
        XCTAssertEqual(version, "TetherKitNext 0.1.2 (C++23, macOS 13.3+)")
        XCTAssertNotEqual(revision, HelperConstants.protocolRevision,
                          "0 must differ from every real revision, or an old component would count as a match")
    }

    // MARK: - Build identity

    /// Two builds can share a version number; the build ID is what tells the
    /// app that the daemon is still running an older binary.
    func testEncodeDecodeCarriesBuildDescription() {
        let build = "build 1a2b3c4d5e, Release, AppleClang 21.0.0, C++23"
        let encoded = HelperConstants.encodeVersion("TetherKitNext 0.2.0 (C++23, macOS 13.3+)",
                                                    build: build)
        let (revision, version, decodedBuild) = HelperConstants.decodeVersion(encoded)
        XCTAssertEqual(revision, HelperConstants.protocolRevision)
        XCTAssertEqual(version, "TetherKitNext 0.2.0 (C++23, macOS 13.3+)")
        XCTAssertEqual(decodedBuild, build)
        XCTAssertEqual(HelperConstants.buildID(of: decodedBuild), "1a2b3c4d5e")
    }

    /// Daemons from before the build field answer "revision|version".
    func testDecodeWithoutBuildField() {
        let (revision, version, build) =
            HelperConstants.decodeVersion("4|TetherKitNext 0.2.0 (C++23, macOS 13.3+)")
        XCTAssertEqual(revision, 4)
        XCTAssertEqual(version, "TetherKitNext 0.2.0 (C++23, macOS 13.3+)")
        XCTAssertEqual(build, "")
        XCTAssertNil(HelperConstants.buildID(of: build))
    }

    func testBuildIDRejectsDescriptionsWithoutPrefix() {
        XCTAssertNil(HelperConstants.buildID(of: "Release, AppleClang 21.0.0"))
        XCTAssertNil(HelperConstants.buildID(of: "build , Release"))
    }

    // MARK: - Version number extraction

    func testSemanticVersionFromLibraryVersionString() {
        XCTAssertEqual(
            HelperConstants.semanticVersion(of: "TetherKitNext 0.1.4 (C++23, macOS 13.3+)"), "0.1.4")
    }

    /// The other two numbers in the string (the C++ standard, the minimum macOS version) must not be taken as the
    /// version number: the former has no dot, and the latter comes after the version number.
    func testSemanticVersionIgnoresBuildConfigurationNumbers() {
        let text = "TetherKitNext 1.0.0 (C++23, macOS 13.3+)"
        XCTAssertEqual(HelperConstants.semanticVersion(of: text), "1.0.0")
    }

    /// Differing only in build configuration (the same version rebuilt with different compile options) does not
    /// count as a version mismatch. This is why the whole string is not compared: it would raise a false alarm
    /// that does not go away when clicked.
    func testSemanticVersionEqualAcrossBuildConfigurations() {
        let installed = HelperConstants.semanticVersion(of: "TetherKitNext 0.1.4 (C++23, macOS 13.3+)")
        let bundled = HelperConstants.semanticVersion(of: "TetherKitNext 0.1.4 (C++26, macOS 15.0+)")

        XCTAssertEqual(installed, bundled)
    }

    func testSemanticVersionDetectsDifferentReleases() {
        let installed = HelperConstants.semanticVersion(of: "TetherKitNext 0.1.3 (C++23, macOS 13.3+)")
        let bundled = HelperConstants.semanticVersion(of: "TetherKitNext 0.1.4 (C++23, macOS 13.3+)")

        XCTAssertNotEqual(installed, bundled)
        XCTAssertEqual(installed, "0.1.3")
        XCTAssertEqual(bundled, "0.1.4")
    }

    /// When it cannot be parsed, fall back to the whole string: a false alarm (a superfluous update hint) is
    /// better than a missed one (the user keeps running the old component without knowing it).
    func testSemanticVersionFallsBackToWholeString() {
        XCTAssertEqual(HelperConstants.semanticVersion(of: "  TetherKitNext dev  "), "TetherKitNext dev")
        XCTAssertNotEqual(HelperConstants.semanticVersion(of: "TetherKitNext dev-a"),
                          HelperConstants.semanticVersion(of: "TetherKitNext dev-b"))
    }

    /// The running component compared to itself must be consistent; if this turns red, the UI would show a
    /// "component needs updating" hint that never goes away.
    func testSemanticVersionIsStableForSameInput() {
        let text = "TetherKitNext 0.1.4 (C++23, macOS 13.3+)"
        XCTAssertEqual(HelperConstants.semanticVersion(of: text),
                       HelperConstants.semanticVersion(of: text))
    }
}
