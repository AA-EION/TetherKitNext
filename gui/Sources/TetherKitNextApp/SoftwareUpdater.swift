import AppKit
@preconcurrency import Sparkle

/// In-app updates through Sparkle: find, download, verify and install a new
/// release, always after the user confirms in Sparkle's update dialog
/// ("Install and Relaunch" / "Remind Me Later" / "Skip This Version").
///
/// * When it is active *
///
///   Only in builds that carry both `SUFeedURL` and `SUPublicEDKey` in
///   Info.plist. build-gui.sh adds them when TETHERKITNEXT_SPARKLE_PUBLIC_KEY is
///   set, which the release workflow does for builds whose DMG it signs. Local,
///   ad-hoc and CI builds have no key: Sparkle is never started and the app
///   keeps the check-only flow (UpdateChecker → release page).
///
/// * Why the update can be trusted *
///
///   * The DMG's EdDSA signature must match the public key inside the running
///     app (`SUVerifyUpdateBeforeExtraction`: checked before anything is unpacked).
///   * Sparkle also requires the new app to carry the same code-signing identity
///     (our Developer ID Team ID) as the installed one.
///   * The feed is served over HTTPS from GitHub releases.
///
/// * The background component *
///
///   Replacing the app does not restart the SMAppService daemon (AGENTS.md
///   pitfall 24): it keeps running the old binary. Before relaunching, this
///   records that an update was installed; on the next launch AppModel
///   restarts the daemon once its build differs and no session is running.
@MainActor
final class SoftwareUpdater {
    static let shared = SoftwareUpdater()

    /// UserDefaults flag consumed by `AppModel.restartHelperAfterUpdateIfNeeded()`.
    nonisolated static let restartHelperAfterUpdateKey = "restartHelperAfterUpdate"

    private let controller: SPUStandardUpdaterController?
    private let delegate = Delegate()

    private init() {
        guard Self.isConfigured else {
            controller = nil
            return
        }
        controller = SPUStandardUpdaterController(startingUpdater: true,
                                                  updaterDelegate: delegate,
                                                  userDriverDelegate: nil)
    }

    /// Whether this build updates itself. False → use the check-only flow.
    var isAvailable: Bool { controller != nil }

    /// Manual "Check for Updates…": Sparkle shows the result (up to date, an
    /// error, or the update dialog with release notes).
    func checkForUpdates() {
        controller?.checkForUpdates(nil)
    }

    /// Mirrors the "check for updates automatically" setting. Sparkle's
    /// scheduled check shows the same confirmation dialog; it never installs
    /// silently (`SUAllowsAutomaticUpdates` is off).
    func setAutomaticallyChecks(_ enabled: Bool) {
        controller?.updater.automaticallyChecksForUpdates = enabled
    }

    private static var isConfigured: Bool {
        let bundle = Bundle.main
        guard bundle.bundleURL.pathExtension == "app",
              let feed = bundle.object(forInfoDictionaryKey: "SUFeedURL") as? String,
              let url = URL(string: feed), url.scheme == "https",
              let key = bundle.object(forInfoDictionaryKey: "SUPublicEDKey") as? String,
              !key.trimmingCharacters(in: .whitespaces).isEmpty else { return false }
        return true
    }

    private final class Delegate: NSObject, SPUUpdaterDelegate {
        nonisolated func updaterWillRelaunchApplication(_ updater: SPUUpdater) {
            UserDefaults.standard.set(true, forKey: SoftwareUpdater.restartHelperAfterUpdateKey)
        }
    }
}
