# GUI Architecture Notes

This document records **what the TetherKitNext GUI implements, why it is structured that way, and which invariants must not be broken**.

Companion reading: [MACOS-NETWORKING-NOTES.md](MACOS-NETWORKING-NOTES.md) explains why `feth` needs `IPConfiguration` and a persistent `SCNetworkService` (no IOKit node, SCDynamicStore injection ignored) and records the commands that verify it. **Read both before modifying GUI, helper or network configuration code.**

## 0. Changes from the Upstream Design (Read First)

This section lists changes from the upstream design; the other sections describe the current app unless this section says otherwise.

| Area | Upstream | Now |
|---|---|---|
| Daemon install | `AuthorizationExecuteWithPrivileges` (via `dlsym`) runs the helper with `--install`, which calls `setuid(0)` and runs `install-helper.sh` to copy files into `/Library/PrivilegedHelperTools` + `/Library/LaunchDaemons` | `SMAppService.daemon(plistName: "com.tetherkitnext.helperd.plist")`. `launchd` runs `Contents/MacOS/tetherkitnext-helper` **in place** from the signed bundle; the user approves it once in Login Items. No files are copied; `InstallerMode.swift` and `install-helper.sh` are gone |
| Label / Mach service | `com.tetherkit.helper` | `com.tetherkitnext.helperd` (distinct label so it never collides with a still-loaded legacy job). The new daemon boots out and deletes the legacy install on first start (`LegacyHelper`) |
| Who may connect | Anyone; security relies only on per-call admin authorization | Team-signed builds: `setCodeSigningRequirement` on both ends (`CodeSigning.swift`, Team ID read from the running binary). Per-call authorization is kept as a second layer. Ad-hoc builds fall back to the authorization-only model |
| Protocol revision | 3 | 5 (`SMAppService` daemon + `setCommandLineToolInstalled` + Touch ID empty-authorization support) |
| Bundle layout | `Contents/Library/HelperTools/` payload | `MacOS/{TetherKitNext,tetherkitnext-cli,tetherkitnext-helper}`, `Frameworks/{libtetherkitnext.0,libusb-1.0.0}.dylib`, `Library/LaunchDaemons/com.tetherkitnext.helperd.plist`, `Resources/Licenses/` |
| CLI on PATH | Installed separately | Daemon-managed symlink `/usr/local/bin/tetherkitnext-cli` → the CLI inside its own bundle (`CommandLineToolLink`) |
| Architectures | arm64, Homebrew libusb | Universal (`arm64` + `x86_64`); libusb 1.0.30 built from a hash-pinned tarball (`scripts/build-libusb.sh`) |
| Layout | Single dashboard under a 700 pt height budget | `NavigationSplitView`: Overview / Device / Network / Activity / Settings; one Connect button per page (status card on Overview, toolbar elsewhere) |
| Dock icon | Activation policy set in SwiftUI `onDisappear` (not reliably called when a `Window` scene closes) | `AppDelegate` derives it from `NSWindow` notifications |

Constraints that still hold: UTF-8 boundary truncation in the C ABI, enum-order `static_assert`s, `.id(model.languageRevision)` for live language switching, and never blocking an XPC queue.

---

## 1. Process and Trust Model

```
┌───────────────────────────────┐         ┌────────────────────────────────┐
│  TetherKitNext.app  (uid 501) │         │  tetherkitnext-helper  (uid 0) │
│                               │   XPC   │                                │
│  · SwiftUI interface          │ ──────► │  · Owns the RNDIS session      │
│  · Prompts for auth token     │         │  · Creates/destroys feth + BPF │
│  · Polls status to refresh UI │ ◄────── │  · Configures IP/routes        │
│  · Never touches USB or NICs  │         │  · Verifies caller credentials │
└───────────────────────────────┘         └────────────────────────────────┘
                                                        ▲
                                                        │ On-demand (MachServices)
                                                  ┌─────┴──────┐
                                                  │  launchd   │
                                                  └────────────┘
```

**The helper's root privileges come from `launchd`, independent of user prompts.** Because the helper starts as `uid 0`, it must authenticate callers itself: every privileged XPC method requires either a verified Team ID code-signing match + local `admin` group membership (when confirmed via Touch ID in team-signed builds) or an externalized `AuthorizationRef` token verified by the helper.

> **Key principle: Authorization ≠ root.**
> `AuthorizationCopyRights` does not change the calling process's `uid` or `euid`. It produces a credential token proving the user authorized an action at a point in time, which the unprivileged app passes to the already-root helper for verification.

---

## 2. Directory Layout

```
include/tetherkitnext/capi/tetherkitnext_c.h   Sole extern "C" boundary in the repository
src/capi/                                      C ABI implementation
├── capi_support.{h,cc}                        Fixed-buffer UTF-8 copy, error translation, NIC name validation
├── core_foundation_support.{h,cc}             Minimal RAII wrappers for CF / SCDynamicStore
├── environment.cc                             Version, environment preflight, device enumeration (non-root)
├── log_ring.cc                                Log ring buffer
├── managed_network_service.{h,cc}             Persistent SCNetworkService registration for DHCP
├── net_config.cc                              DHCP / static IP / active state query
├── orphan_cleanup.cc                          Persistent feth registry and orphan cleanup
├── process_runner.{h,cc}                      posix_spawn execution of external tools (no shell)
└── session.cc                                 Session lifecycle, status snapshots, event polling

gui/
├── Package.swift                              SwiftPM manifest
├── Sources/
│   ├── CTetherKitNext/                        Module map for the C ABI (symlinked header)
│   ├── TetherKitNextIPC/                      Shared between App & helper: XPC protocol, models, auth, i18n
│   ├── TetherKitNextCore/                     Swift wrapper over the C ABI
│   ├── TetherKitNextHelper/                   Privileged helper daemon
│   ├── TetherKitNextUIModel/                  Testable UI logic: sidebar panes, interface traffic sampling
│   └── TetherKitNextApp/                      SwiftUI application (main window owned by MainWindowController)
├── Tests/TetherKitNextIPCTests/               Localization, helper constants, authorization, code signing, rate formatting
├── Tests/TetherKitNextUIModelTests/           Panes, interface traffic, link assessment, auto-connect policy, interface style, session failure
├── Resources/                                 App-Info.plist, LaunchDaemon plist, AppIcon
└── Scripts/                                   GUI packaging and helper uninstallation scripts
```

---

## 3. Data Flow

| Direction | Mechanism | Cadence |
|---|---|---|
| Library → helper: status | `tk_session_status_get` snapshot copy | On demand |
| Library → helper: events | `tk_session_poll_events` ring buffer drain | Piggybacked on status poll |
| Library → helper: logs | `tk_drain_logs` ring buffer drain | Every `drainFeed` call |
| Helper → App | XPC with JSON-encoded `Codable` payloads | 500 ms with the window or menu bar panel open; 1 s with only the menu bar rate visible; 2 s otherwise (`PollingPolicy`) |

**Zero callbacks cross the language boundary.** Low-level callbacks originate on libusb event threads and RNDIS control threads; marshaling across C++/Swift boundaries risks re-entrancy deadlocks (e.g., calling `Stop()` inside a callback would attempt to join the control thread from itself). Instead, events and logs are queued inside `libtetherkitnext` and polled by the host.

---

## 4. Critical Implementation Constraints (Do Not Break)

### 4.1 C ABI

- **No cross-boundary ownership transfer.** All outputs are written into caller-allocated fixed-size structs. The sole opaque pointer is `tk_session_t*`, with explicit create/destroy pairing.
- **Fixed-size string truncation must land on a valid UTF-8 code-point boundary.** Slicing mid-character in multi-byte UTF-8 text causes Swift's `String` decoding to corrupt or replace strings. Both C (`CopyText` in `capi_support.h`) and Swift (`CInterop.swift`) enforce safe UTF-8 boundary handling.
- **C enums and C++ enums are cast directly by ordinal position**, locked down by `static_assert` in `session.cc`. Never insert or reorder enum values without updating both sides.
- **Member declaration order in `tk_session` matters**: `events` must be declared before `runtime` so that `runtime` joins its control thread before `events` is destroyed, preventing use-after-free.

### 4.2 `Runtime` Threading Model

`Runtime` owns its dedicated control thread where **the startup sequence, keepalive loop, and teardown sequence all run**. This guarantees non-blocking `Start()` and enforces `StateMachine`'s single-thread invariant structurally.

Host threads read state **exclusively** through `Snapshot()` and never touch internal component pointers directly, avoiding data races against `Stop()`.

`RequestStop()` writes a single atomic flag (async-signal-safe), whereas `Stop()` also notifies a condition variable so clicking **Disconnect** in the UI responds immediately.

### 4.3 Network Configuration

- **Always configure addresses via `ipconfig` / `SCNetworkService`, never raw `SIOCAIFADDR` alone.** Raw socket ioctls are recognized by the kernel but ignored by `configd` (resulting in no network service, no scoped DNS, and no default route).
- **External tools (`/usr/sbin/ipconfig`, `/sbin/route`) are executed via `posix_spawn` with an explicit `argv` array and a sanitized environment, never via `/bin/sh`.**
- **Drain stdout/stderr pipes before calling `waitpid`** to avoid classic 64 KiB pipe buffer deadlocks (`process_runner.cc`).
- **Interface names are strictly validated to match `feth<digits>`**, preventing accidental modification of primary interfaces such as `en0`.
- **`SCDynamicStore` handles must be long-lived at the process level**, because dynamic store entries are tied to the session that created them and vanish if a temporary handle is released.

### 4.4 Authorization Verification (`TetherKitNextIPC/Authorization.swift`)

Four security-critical invariants are enforced in `Authorization.swift`:

1. **Helper verification must never pass `.interactionAllowed`** — the root daemon has no UI session and must never allow arbitrary processes to trigger system authorization prompts.
2. **`AuthorizationFree` in the helper must never pass `.destroyRights`** — the credential belongs to the App; destroying rights in the helper would invalidate the App's cached token.
3. **Read-only probe methods do not require authorization**, allowing the UI to distinguish between "helper not running" and "authorization denied".
4. **`AuthorizationMakeExternalForm` produces a 32-byte handle referencing `securityd`'s internal state, not a self-contained token.** If the App releases its `AuthorizationRef` before the XPC call completes, the helper receives `errAuthorizationDenied (-60005)`. `AuthorizationToken` and `AuthorizationBroker.withAuthorization` use `withExtendedLifetime` to keep the reference alive across the XPC round-trip.

**Tokens must be cached and reused (`system.privilege.admin` attributes from `security authorizationdb read`):**

| Attribute | Value | Meaning |
|---|---|---|
| `shared` | `false` | Credentials are **not shared across `AuthorizationRef` instances**; creating a new `AuthorizationRef` always prompts again |
| `timeout` | `300` | Credentials on the **same** `AuthorizationRef` remain valid for 5 minutes |

Therefore, the App caches `AuthorizationToken` across operations for up to 5 minutes (`connect` → automatic post-connect `applyNetwork` → `disconnect` do not prompt again within the window).

### 4.5 Touch ID (Since 1.1.0)

`AuthorizationCopyRights` system prompts only accept an administrator password and do not support Touch ID. In Developer ID team-signed builds, both ends of the XPC connection enforce a mutual code-signing requirement (`CodeSigning.swift`), allowing safe use of `LocalAuthentication`:

- The App confirms user presence via `LAContext.evaluatePolicy(.deviceOwnerAuthentication)` (Touch ID / Apple Watch / password fallback) and sends an empty authorization `Data` payload (`TetherKitNextApp/UserPresence.swift`).
- The helper accepts empty authorization data **only** when both conditions hold (`HelperService.authorize`): the XPC client is pinned to our team-signed App (`CodeSigning.clientRequirement != nil`) **and** the caller's `effectiveUserIdentifier` belongs to the local `admin` group.
- Otherwise, the helper rejects the request as an authorization failure and the App falls back to the standard administrator password dialog.
- Ad-hoc / unsigned development builds have no Team ID (`UserPresence.isAvailable == false`) and always use the `AuthorizationRef` password flow.
- Each confirmation is cached for a 5-minute grace period (`UserPresence.gracePeriod`), so automatic post-connect network configuration does not prompt a second time.

### 4.6 XPC Protocol Revision

`HelperConstants.protocolRevision` (currently **5**) is incremented whenever `TetherKitNextHelperProtocol` changes and is embedded in the `helperVersion` response so the App can detect version mismatches immediately upon connecting and prompt the user to restart/update the background component.

### 4.7 Swift UI & XPC Client Constraints

- **Both the XPC error handler and reply closure can fire** if a connection drops after a request is sent; `HelperClient` wraps every call in `ContinuationGuard` so a `CheckedContinuation` is never resumed twice.
- **Drop the cached `NSXPCConnection` on invalidation/interruption** so subsequent calls reconnect cleanly.
- **All potentially slow operations in the helper reply asynchronously** (USB handshake, DHCP lease acquisition) so they never block status polling on the XPC queue.
- **Throughput calculations divide byte deltas by the library's monotonic timestamp delta**, not the nominal UI timer interval.
- **Fixed-size C `char` arrays import into Swift as tuples**; always decode them via `CInterop.swift` by scanning up to the first `NUL` or the buffer bound rather than `String(cString:)`.
- **Adaptive polling** (`PollingPolicy`, unit-tested): 500 ms while the main window or the menu bar panel is open; with only the menu bar item visible, 1 s while a session shows live rates and 2 s otherwise. In the background the version check runs every 10 s and the log feed and network readback every 5 s.
- **A closed main window keeps no view tree** (`AppModel.showsWindowContent`): `MainWindowController` only orders the window out, and a hidden SwiftUI tree still re-runs layout (the live chart included) on every model change. It is rebuilt by `present()` before the window is shown.
- **The main window is an AppKit `NSWindow` (`MainWindowController`), not a SwiftUI `Window` scene.** With a `MenuBarExtra` present, SwiftUI recreated a closed `Window` scene whenever the windowless app was activated (clicking the menu bar item), so the old code had to dismiss "unexpected" windows after the fact. The only SwiftUI scene is now the `MenuBarExtra`, and app-wide `.commands` attach to it. Rules: create and present the window from `AppDelegate.applicationDidFinishLaunching`; reopen through `MainWindowController.shared?.present()` (menu bar panel, `applicationShouldHandleReopen`); closing only orders the window out (`isReleasedWhenClosed = false`); File ▸ Close (⌘W) is our own `CommandGroup` item, since SwiftUI provides none without a window scene; the `NSHostingController` uses `sceneBridgingOptions = [.toolbars, .title]` so `.toolbar` / `.navigationTitle` keep working, and `sizingOptions = [.minSize]` so pages with different intrinsic heights never resize the window.
- **Persist UI state with `@AppStorage`, not `@SceneStorage`.** The main window has no SwiftUI scene to store into. The sidebar selection is stored as `Pane.rawValue` and read back through `Pane.resolveStored`, which drops values for hidden advanced pages.
- **Local-link devices** (drones, controllers, goggles, gadget-mode boards): the overview's `LinkKindCard` renders `AppModel.linkAssessment`, which is recomputed every poll and never stored; addresses offered for such devices are session-only. Auto-configuration after Connect no longer raises alerts for DHCP timeouts. See [LOCAL-DEVICES.md](LOCAL-DEVICES.md).
- **Advanced tools are opt-in** (`PreferenceKey.advancedToolsEnabled`, default off). Pages with `Pane.isAdvanced` appear in a separate "Advanced" sidebar section; see [ADVANCED-TOOLS.md](ADVANCED-TOOLS.md).

### 4.7b Interface Localization

Localization tables are compiled directly into the binaries (`TetherKitNextIPC/LocalizedStrings.swift` and `include/tetherkitnext/common/messages.def`) rather than `.lproj` bundles because the helper daemon needs self-contained localized messages without external bundle dependencies.

Switching languages in `AppModel.applyLanguage` updates three places atomically:

| Target | Call | Effect if Omitted |
|---|---|---|
| Swift string table | `L10n.apply(_:)` | UI labels do not change |
| `libtetherkitnext` (in-app) | `TetherKitNextLibrary.setLanguage(_:)` → `tk_set_language` | In-process library messages remain in the old language |
| Helper daemon | XPC `setLanguage(_:)` | Daemon status messages and session logs remain in the old language |

### 4.8 Packaging (`build-gui.sh` / `make-dmg.sh`)

- **Always copy dylibs with `cp -a` rather than `install`** to preserve versioned symlinks (`libtetherkitnext.dylib` → `libtetherkitnext.0.dylib`).
- **Always re-sign binaries after modifying Mach-O headers with `install_name_tool`**, otherwise macOS on Apple Silicon terminates the process with `Killed: 9` (`SIGKILL` due to invalid code signature).
- **The app binary must be stamped with SDK ≥ 26 (`LC_BUILD_VERSION` `sdk`).** macOS 26+ picks the window chrome from that field, and a SwiftPM link can stamp the deployment target instead. `build-gui.sh` rewrites only `sdk` with `vtool` (using `xcrun --show-sdk-version`; `minos` stays 14.0) before `lipo`, and fails the build if the signed binary is still below 26. `swift run` binaries skip this and may show legacy chrome; that is expected. See [MACOS-27.md](MACOS-27.md).
- **Bundle `libusb-1.0.0.dylib` inside `Contents/Frameworks/`** and sign it with the same identity so Hardened Runtime library validation succeeds.
- **Strip build-directory `@rpath` entries** from release binaries so dyld always loads the bundled Frameworks rather than development paths on the build machine.

### 4.9 In-App Privileged Helper Installation (`SMAppService`)

`HelperInstaller.swift` registers, restarts and removes the daemon with `SMAppService.daemon(plistName: "com.tetherkitnext.helperd.plist")` (see Section 0). Restart through `HelperInstaller.reregister()`, which waits for `launchd` to finish the transition (AGENTS.md pitfall 27). The installer based on `AuthorizationExecuteWithPrivileges` and a setuid trampoline was removed in 1.0.

### 4.9b Layouts and auto-connect (`SimpleView.swift`, `LayoutViews.swift`, `AutoConnectPolicy.swift`)

- `AppModel.interfaceStyle` (`InterfaceStylePreference`, UIModel) selects the window content: setup assistant → (new installs) `LayoutChooserView` with Simple preselected → `SimpleView` or the sidebar layout. Updated installs are migrated to `.full` and get `LayoutAnnouncementSheet` once.
- More options never mean another layout: the simple view's gear sheet holds the everyday settings, and **All Settings…** opens `SettingsWindowController`, a separate window whose tabs are every page of the detailed sidebar except the overview (`Pane.settingsWindowPanes`, unit-tested for parity). Both layouts render pages through the same `PaneContent` view, and the app's alerts and helper confirmations are shared modifiers (`appAlerts`, `helperConfirmations`); while the settings window is open it presents the alerts and polls at the foreground pace. It is released on close, like the main window's tree.
- `LayoutPreview` draws both layouts with shapes (follows dark mode and accent color, no per-language screenshots).
- `MainWindowController.applyLayout(compact:animate:)` makes the simple window fixed-size and restores the detailed frame (persisted as `MainWindowFullFrame`).
- Auto-connect: `NetworkPathWatcher` (NWPathMonitor, Wi-Fi/Ethernet only, `feth*` excluded) feeds `AutoConnectPolicy`, evaluated after every poll. See AGENTS.md pitfall 49.
- Support card (`SupportCard.swift`, `SupportPrompt` in UIModel): a dismissible card at the bottom of the overview, and in the simple layout a one-line link after every update. See AGENTS.md pitfall 53.

### 4.10 Updates (`SoftwareUpdater.swift`, `UpdateChecker.swift`)

**Self-update (Sparkle 2.10.1).** `SoftwareUpdater` wraps `SPUStandardUpdaterController` and is active only when Info.plist has `SUFeedURL` and `SUPublicEDKey`. `build-gui.sh` adds both when `TETHERKITNEXT_SPARKLE_PUBLIC_KEY` is set (the release workflow, from the `SPARKLE_ED_PUBLIC_KEY` repository variable). The feed is `releases/latest/download/appcast.xml`, written by `scripts/make-appcast.py` for stable releases only. The app usually has no Dock icon, so it opts into Sparkle's gentle reminders: a scheduled update that would open behind other apps is shown as the gear dot and the Settings badge instead (`onScheduledUpdateFound`), which open Sparkle's dialog when clicked. Only Developer ID builds embed the key; ad-hoc test builds stay check-only.
- Always user-confirmed: `SUAllowsAutomaticUpdates` / `SUAutomaticallyUpdate` are off; scheduled checks show Sparkle's dialog. The Settings toggle drives `automaticallyChecksForUpdates`.
- Trust: EdDSA signature checked before extraction (`SUVerifyUpdateBeforeExtraction`), plus Sparkle's same-Team-ID code-signing check. The release job runs `scripts/verify-sparkle-signature.swift` with the key embedded in the built app, so a secret/variable mismatch fails the release instead of every user's update.
- `CFBundleVersion` is the release workflow's run number (Sparkle compares it). Never build a release from another workflow, whose run numbers are unrelated.
- The daemon: `updaterWillRelaunchApplication` sets `restartHelperAfterUpdate`; after relaunch `AppModel.restartHelperAfterUpdateIfNeeded()` restarts it once its build differs and no session is running.
- Packaging: `Sparkle.framework` is copied with `ditto` from `gui/.build/artifacts` and re-signed inside-out (Installer.xpc, Downloader.xpc with `--preserve-metadata=entitlements`, Autoupdate, Updater.app, the framework) before the app.

**Check-only fallback.** Builds without the key (local, ad-hoc, CI) use `UpdateChecker.swift`, which queries GitHub's `releases/latest` API and performs semantic version comparison against `CFBundleShortVersionString` in `Info.plist` (single-sourced from `CMakeLists.txt`), opening the release page rather than replacing the app:

- **Two entry points**: manual "Check for Updates…" in the application menu (presents a result dialog with the release page link), and an automatic background check at most once per 24 hours that quietly surfaces a non-intrusive badge when a newer release is available.
- **Privacy**: only queries the public GitHub Releases API (`https://api.github.com/repos/AA-EION/TetherKitNext/releases/latest`) and fails silently when offline. Can be disabled completely via:
  ```bash
  defaults write com.tetherkitnext.app updateCheckDisabled -bool YES
  ```
- Bare `swift run` executables have no `Info.plist` version string and automatically skip the check.
- Every release must be tagged `vX.Y.Z` and published as a GitHub Release so `releases/latest` resolves it.

---

## 5. Implemented Features & Known Limitations

### Implemented

| Capability | Location |
|---|---|
| Environment preflight (root, `feth` sysctls, MTU cap) | `tk_check_environment` |
| USB device enumeration + vendor/product/serial strings | `tk_list_devices` |
| Session lifecycle (non-blocking start, status snapshots, events) | `tk_session_*` |
| Log ring capture and polling | `tk_drain_logs` |
| DHCP / Static IPv4 / Teardown | `tk_net_apply`, `tk_net_clear` |
| Live active network state readback (IP, gateway, DNS, primary default route) | `tk_net_query` |
| Orphan `feth` interface cleanup | `tk_cleanup_orphan_interfaces` |
| Privileged helper daemon (`SMAppService`) + Team ID & authorization checks | `gui/Sources/TetherKitNextHelper` |
| In-app helper registration / update / uninstallation | `gui/Sources/TetherKitNextApp/HelperInstaller.swift` |
| Self-update (Sparkle) with a check-only fallback (daily auto-check + manual menu item) | `gui/Sources/TetherKitNextApp/UpdateChecker.swift` |
| SwiftUI dashboard (Status, Devices, Network, Throughput, Activity log, Settings) | `gui/Sources/TetherKitNextApp` |
| Live menu bar throughput indicator + background (menu-bar-only) mode | `gui/Sources/TetherKitNextApp/Views/MenuBarPanel.swift` |
| GUI in six languages (en, es, zh, ja, de, ko), C++ library and CLI in English and Chinese; runtime-switchable across UI, library and helper | `gui/Sources/TetherKitNextIPC/Localization.swift`, `tk_set_language` |

### Known Limitations

| Item | Notes |
|---|---|
| **Static IP DNS registration** | `IPConfiguration` natively publishes DNS only in DHCP mode. In static IP mode, `tk_net_query` always reads back the actual system resolver configuration (`SCDynamicStore` / `scutil --dns`) so the UI reflects real state. |
| **End-to-end DHCP verified on real hardware** | Verified with Android USB tethering (2026-07-28): plug in → Connect in App → `feth0` acquires DHCP lease on phone subnet → bidirectional ping → `iperf3` reaches ~326 Mbps RX / ~302 Mbps TX. Session stays active in the helper even if the GUI app quits (background mode by design). |
| **AuthorizationServices vs. Touch ID** | `AuthorizationCopyRights` prompts only for an admin password (a macOS system API limitation; see Section 4.5). Since 1.1.0, signed builds use `LAContext` for Touch ID confirmation before XPC dispatch, with a 5-minute token grace window. |
| **Hotplug** | `Context::SupportsHotplug()` is available in the USB layer, while the GUI currently refreshes device enumeration every 2 seconds. |
| **IPv6** | Network configuration in the GUI currently manages IPv4 (`DHCP` / static IPv4); IPv6 link-local works automatically via separate MAC addresses on `feth0` and `feth1`. |
| **Single active session** | The helper daemon manages one active RNDIS session at a time. |
| **App icon** | Full `.icns` set (`gui/Resources/AppIcon.icns`). |
| **Supported UI languages** | The GUI has six languages (`en`, `es`, `zh`, `ja`, `de`, `ko`), compiled into `LocalizedStrings.swift` with an exhaustive `switch`; `Localization.swift` defines the `Language` enum. The C++ library and CLI (`messages.def`) have only English and Chinese, and the other four fall back to English in the library (`Language.cValue`). Adding a language means extending the `Language` enum and every exhaustive table. |

---

## 6. Building and Running

```bash
# 1. Build C++ core and shared library (produces libtetherkitnext.dylib)
cmake -S . -B build -DCMAKE_BUILD_TYPE=RelWithDebInfo
cmake --build build -j

# 2. Build and bundle GUI (.app bundle via ./gui/Scripts/build-gui.sh)
cmake --build build --target gui

# 3. Launch the app. On first launch, enable the privileged background component
#    in System Settings › General › Login Items & Extensions (see Section 0 & 4.9).
open dist/TetherKitNext.app
```

During development, you can also build and run the SwiftPM package directly:

```bash
export TETHERKITNEXT_LIB_DIR="$PWD/build/lib"
swift build --package-path gui
swift test  --package-path gui     # Runs the TetherKitNextIPC and TetherKitNextUIModel tests
```

To uninstall the helper daemon and clean up state from the terminal:

```bash
sudo ./gui/Scripts/uninstall-helper.sh
```

Troubleshooting quick reference:

| Symptom | Where to Check First |
|---|---|
| UI stays on "Enable Background Component" | Check `launchctl print system/com.tetherkitnext.helperd` (or legacy `system/com.tetherkit.helper`) and ensure the app is in `/Applications` and enabled in *System Settings › General › Login Items & Extensions*. |
| Helper fails to start | Check `/var/log/tetherkitnext-helper.log` (or unified logging for `com.tetherkitnext.helperd`). |
| Connection fails | Check the **Activity** log panel in the app (supports one-click copy). |
| App still links against Homebrew `libusb` | Inspect `otool -L dist/TetherKitNext.app/Contents/Frameworks/libtetherkitnext.0.*.dylib`. |
| Clicking "Connect" reports `errAuthorizationExternalizeNotAllowed (-60005)` | The App released `AuthorizationRef` prematurely before the helper finished `CreateFromExternalForm`; see Section 4.4 rule 4. |
| UI shows "Background Component Needs Update" | The app and running helper have mismatched `protocolRevision` or `buildId`; click **Update Background Component** in the app. |
| Authorization prompt asks for password instead of Touch ID | `AuthorizationCopyRights` only supports password entry on ad-hoc builds; signed builds (1.1.0+) use `LAContext` for Touch ID (see Section 4.5). |
| Re-plugging device and clicking "Connect" says session is already running | Running an older helper daemon that did not clear `failed`/`stopped` sessions; update/restart the background component. |
| Window chrome looks like an old app on macOS 26+ (small traffic lights) | The binary's `LC_BUILD_VERSION` `sdk` stamp is below 26. `build-gui.sh` rewrites and then checks it; verify with `otool -l …/MacOS/TetherKitNext \| grep -A4 LC_BUILD_VERSION`. |


