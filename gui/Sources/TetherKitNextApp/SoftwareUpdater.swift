import AppKit
@preconcurrency import Sparkle

/// In-app updates through Sparkle: find, download, verify and install a new release, always after the user
/// confirms in Sparkle's update dialog ("Install and Relaunch" / "Remind Me Later" / "Skip This Version").
///
/// It is active only in builds that carry both `SUFeedURL` and `SUPublicEDKey` in Info.plist. build-gui.sh
/// adds them when TETHERKITNEXT_SPARKLE_PUBLIC_KEY is set, which the release workflow does for builds whose DMG
/// it signs. Local, ad-hoc and CI builds have no key: Sparkle is never started and the app keeps the
/// check-only flow (UpdateChecker, linking to the release page).
///
/// Trust: the DMG's EdDSA signature must match the public key inside the running app
/// (`SUVerifyUpdateBeforeExtraction`, checked before anything is unpacked); Sparkle also requires the new app
/// to carry the same code-signing identity (our Developer ID Team ID) as the installed one; the feed is
/// served over HTTPS from GitHub releases.
///
/// Gentle reminders: the app usually runs without a Dock icon, where Sparkle's scheduled-update window would open
/// behind other apps. Scheduled updates found while the app is not in front are therefore handed to
/// `onScheduledUpdateFound` (the gear dot and the Settings badge, which open this dialog when clicked); Sparkle shows
/// its own window only when it would get focus anyway (at launch, or for a manual check).
///
/// Background component: replacing the app does not restart the SMAppService daemon (AGENTS.md pitfall 24),
/// which keeps running the old binary. Before relaunching, this records that an update was installed; on the
/// next launch AppModel restarts the daemon once its build differs and no session is running.
@MainActor
final class SoftwareUpdater {
    static let shared = SoftwareUpdater()

    /// UserDefaults flag consumed by `AppModel.restartHelperAfterUpdateIfNeeded()`.
    nonisolated static let restartHelperAfterUpdateKey = "restartHelperAfterUpdate"

    private let controller: SPUStandardUpdaterController?
    private let delegate = Delegate()
    private let userDriverDelegate = UserDriverDelegate()

    /// Called with the version of a scheduled update that Sparkle did not show itself (see "Gentle reminders").
    var onScheduledUpdateFound: (@MainActor (String) -> Void)? {
        get { userDriverDelegate.onScheduledUpdateFound }
        set { userDriverDelegate.onScheduledUpdateFound = newValue }
    }

    private init() {
        guard Self.isConfigured else {
            controller = nil
            return
        }
        controller = SPUStandardUpdaterController(startingUpdater: true,
                                                  updaterDelegate: delegate,
                                                  userDriverDelegate: userDriverDelegate)
    }

    /// Whether this build updates itself. False means the check-only flow is used.
    var isAvailable: Bool { controller != nil }

    /// Manual "Check for Updates…": Sparkle shows the result (up to date, an error, or the update dialog with
    /// release notes).
    func checkForUpdates() {
        controller?.checkForUpdates(nil)
    }

    /// Mirrors the "check for updates automatically" setting. Sparkle's scheduled check shows the same
    /// confirmation dialog; it never installs silently (`SUAllowsAutomaticUpdates` is off).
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

    /// Sparkle calls the user driver delegate on the main thread.
    private final class UserDriverDelegate: NSObject, SPUStandardUserDriverDelegate {
        nonisolated(unsafe) var onScheduledUpdateFound: (@MainActor (String) -> Void)?

        nonisolated var supportsGentleScheduledUpdateReminders: Bool { true }

        /// Sparkle shows the update itself only when it gets focus (at launch); otherwise the app's own hint does.
        nonisolated func standardUserDriverShouldHandleShowingScheduledUpdate(
            _ update: SUAppcastItem, andInImmediateFocus immediateFocus: Bool
        ) -> Bool {
            immediateFocus
        }

        nonisolated func standardUserDriverWillHandleShowingUpdate(
            _ handleShowingUpdate: Bool, forUpdate update: SUAppcastItem, state: SPUUserUpdateState
        ) {
            let version = update.displayVersionString
            // Only the callback (a main-actor function, so Sendable) crosses into the main-actor block, not self.
            let found = onScheduledUpdateFound
            MainActor.assumeIsolated {
                if handleShowingUpdate {
                    // In menu-bar-only mode the app is not active; bring the dialog to the front.
                    NSApp.activate()
                } else {
                    found?(version)
                }
            }
        }
    }

    private final class Delegate: NSObject, SPUUpdaterDelegate {
        nonisolated func updaterWillRelaunchApplication(_ updater: SPUUpdater) {
            UserDefaults.standard.set(true, forKey: SoftwareUpdater.restartHelperAfterUpdateKey)
        }
    }
}
