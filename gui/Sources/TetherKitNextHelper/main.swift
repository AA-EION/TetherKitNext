// tetherkitnext-helper: the privileged daemon running as root.
//
// Where its root comes from: launchd. The com.tetherkitnext.helperd.plist embedded in the app (registered via
// SMAppService) declares MachServices, and launchd starts the daemon on demand when the app connects to this
// Mach service, as root from the first instruction. That has nothing to do with whether the user pressed
// the fingerprint, so the helper must re-verify "who is calling" itself on every call; see
// TetherKitNextIPC/Authorization.swift.
//
// How it is installed: the app registers Contents/Library/LaunchDaemons/com.tetherkitnext.helperd.plist
// through SMAppService, whose BundleProgram points at this binary inside TetherKitNext.app. launchd runs it in
// place (nothing is copied into /Library), macOS asks the user to approve it in System Settings › Login
// Items, and replacing the app updates the daemon.
import Foundation
import TetherKitNextCore
import TetherKitNextIPC

/// Writes one line to stderr. The helper is launched by launchd, and stderr goes into the LaunchDaemon's log
/// file, which is the only place to look when troubleshooting problems like "the helper will not start".
func writeToStandardError(_ message: String) {
    FileHandle.standardError.write(Data((message + "\n").utf8))
}

// ---- Only as launchd's root daemon ----
//
// Run by hand (as a user, or with sudo from a shell) the binary would register no Mach service, hold no
// session, and block forever in dispatchMain(). Refuse clearly instead, so stray invocations fail fast.
if geteuid() != 0 || getppid() != 1 {
    writeToStandardError(
        "tetherkitnext-helper is TetherKitNext's background component and is started by launchd. "
            + "Enable it from TetherKitNext.app (Settings › Background Component).")
    exit(64)  // EX_USAGE
}

// ---- Logging ----
//
// Turns on capture so the app can show the library's internal logs in the UI. Output to stderr is unaffected.
TetherKitNextLibrary.startLogCapture(level: .info)

// ---- Legacy install ----
//
// Must run before orphan cleanup: bootout makes the legacy daemon tear down its own feth pair, and only
// then are its registry entries truly orphaned.
if LegacyHelper.removeIfPresent() {
    writeToStandardError("Removed the legacy com.tetherkit.helper LaunchDaemon")
}

// ---- Backstop cleanup ----
//
// If the last run was SIGKILLed, destructors did not run and the feth interface is still in the kernel. This
// is the only place that can recover from that; a signal handler cannot intercept SIGKILL.
do {
    let removed = try TetherKitNextLibrary.cleanupOrphanInterfaces()
    if removed > 0 {
        writeToStandardError(L(.helperOrphansCleaned, Int(removed)))
    }
} catch {
    writeToStandardError(L(.helperOrphanCleanupFailed, error.localizedDescription))
}

let service = HelperService()
let delegate = HelperListenerDelegate(service: service)

// ---- Graceful shutdown ----
//
// `launchctl bootout` sends SIGTERM, and Swift's deinit does not run when the process is terminated. Without
// catching it the interface would leak in the kernel (the on-disk registry is a backstop, but cleaning up
// on the spot is better).
//
// A DispatchSource is used rather than a signal(2) handler: the latter runs in signal context, where very
// little is allowed (no locking, no allocation), while the shutdown teardown needs both. DispatchSource
// turns it into a callback on an ordinary queue.
//
// SIG_IGN must come first: until the DispatchSource takes over, the default behavior (terminating the
// process) is still in effect.
signal(SIGTERM, SIG_IGN)
let terminationSource = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .main)
terminationSource.setEventHandler {
    // The source delivers on the main queue, which is where top-level state (`service`) lives under Swift 6's
    // main-actor isolation of main.swift.
    MainActor.assumeIsolated {
        writeToStandardError(L(.helperSigtermReceived))
        service.shutdown()
        exit(0)
    }
}
terminationSource.resume()

let listener = NSXPCListener(machServiceName: HelperConstants.machServiceName)
listener.delegate = delegate
listener.resume()

writeToStandardError(L(.helperReady, TetherKitNextLibrary.versionInfo.version))

// Block on the main runloop.
//
// There is no "exit after being idle for a while": once a session is running, the helper owns the feth
// interface and the BPF descriptor, and exiting would cut off the user's network. The LaunchDaemon is
// started on demand, so staying alive costs nothing when nobody is using it (it was never launched then).
dispatchMain()
