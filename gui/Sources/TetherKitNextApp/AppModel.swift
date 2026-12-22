import AppKit
import Foundation
import Observation
import SwiftUI
import TetherKitNextCore
import TetherKitNextIPC
import TetherKitNextUIModel

/// All of the UI's state and actions.
///
/// Everything goes through the helper rather than calling the library directly. The app runs as an ordinary
/// user, and creating feth and opening BPF need root, so a session can only run inside the helper. Device
/// enumeration and the environment preflight need no root but also go through it: while a session runs the
/// helper holds the device exclusively, so reading it from the app would give inconsistent results.
@Observable
@MainActor
final class AppModel {
    // MARK: - State exposed to the UI

    private(set) var helperAvailability: HelperAvailability = .unknown
    /// The two version numbers when the running component differs from this app; nil when they match or are unknown.
    private(set) var helperVersionMismatch: HelperVersionMismatch?
    private(set) var environment: EnvironmentReport?
    private(set) var devices: [DeviceDescriptor] = []
    private(set) var status: SessionStatus = .idle
    /// Why the last session failed, kept after the daemon reports `.idle` again (see `SessionFailure`).
    /// Cleared by `dismissFailure()` or a new session.
    private(set) var lastFailure: SessionFailure?
    private(set) var networkState: NetworkState = .empty
    private(set) var throughput: ThroughputSample = .zero
    private(set) var throughputHistory: [ThroughputSample] = []
    private(set) var logs: [LogEntry] = []
    private(set) var droppedLogCount: UInt64 = 0
    /// The daemon is registered but the user has not approved it in System Settings › Login Items yet.
    private(set) var helperNeedsApproval = false
    /// `installHelper()` is restarting the daemon, which is briefly unreachable.
    private var isRestartingHelper = false
    /// State of the `/usr/local/bin/tetherkitnext-cli` link.
    private(set) var commandLineToolState: CommandLineToolState = .current

    /// The device selected in the list; nil means the first one found.
    var selectedDeviceID: String?
    /// The user-adjustable part of the session configuration.
    var requestedMTU: UInt32 = 1500
    var adoptDeviceMAC: Bool = true
    /// The network configuration form.
    ///
    /// Persisted, so a choice like "route all traffic through this interface" sticks across launches and
    /// applies on every Connect.
    var networkConfiguration: NetworkConfiguration = .dhcp {
        didSet {
            guard networkConfiguration != oldValue,
                  let data = try? JSONEncoder().encode(networkConfiguration) else { return }
            UserDefaults.standard.set(data, forKey: Self.networkConfigurationKey)
        }
    }

    private static let networkConfigurationKey = "networkConfiguration"

    private func restoreNetworkConfiguration() {
        guard let data = UserDefaults.standard.data(forKey: Self.networkConfigurationKey),
              let stored = try? JSONDecoder().decode(NetworkConfiguration.self, from: data)
        else { return }
        networkConfiguration = stored
    }

    /// The UI language preference. Changing it updates three places: the Swift message table, libtetherkitnext
    /// (otherwise the log card mixes languages) and the helper (root under launchd, so it cannot see the user's
    /// preference).
    ///
    /// `didSet` also increments `languageRevision`: messages come from a global table that SwiftUI cannot
    /// observe, so the revision forces one rebuild of the view tree.
    var languagePreference: LanguagePreference = .system {
        didSet {
            guard languagePreference != oldValue else { return }
            applyLanguage(languagePreference)
        }
    }

    /// How many times the language has changed. `.id(model.languageRevision)` on the view root triggers the rebuild.
    private(set) var languageRevision = 0

    /// A privileged operation is in progress; the UI disables buttons and shows progress.
    private(set) var isBusy: Bool = false
    /// A start request is in flight (authorization, enumeration, the daemon call) before the session itself
    /// reports `.starting`. Distinct from `isBusy`, which other actions (restarting the background component)
    /// also set.
    private(set) var isStartingSession = false
    /// An error to show to the user.
    var alertMessage: String? {
        didSet {
            // The alert is attached to the main window. In menu-bar-only mode (window ordered out) a failure from the
            // menu bar panel's Connect would stay invisible until the window is next opened, so bring the window up.
            if alertMessage != nil, MainWindowController.shared?.isVisible == false {
                MainWindowController.shared?.present()
            }
        }
    }

    /// The known new version. Drives the "new version available" hint in Settings; nil = none or never checked.
    private(set) var availableUpdate: UpdateChecker.Release?
    /// The result of the manual "check for updates" popup; set back to nil when the view dismisses it.
    var updateCheckResult: UpdateCheckResult?

    var logLevelFilter: LogLevel = .info

    // MARK: - Internal

    private let client = HelperClient()
    private var pollingTask: Task<Void, Never>?
    /// The previous status snapshot, used to compute rates by differencing.
    private var previousStatus: SessionStatus?
    private var sessionStartedAt: Date?
    /// The moment of the last device enumeration. A monotonic clock avoids negative intervals when the system time
    /// changes.
    private var lastDeviceRefresh: ContinuousClock.Instant?

    /// Whether the main window is visible (not closed or minimized). It only affects the polling pace; the Dock
    /// icon policy is derived from AppKit window notifications in AppDelegate.
    private var isWindowVisible = true

    /// Whether the main window's view tree exists. Closing the window only orders it out, and a hidden SwiftUI
    /// tree still re-runs layout (charts included) on every model change, so it is dropped while closed and
    /// rebuilt when the window is shown again.
    private(set) var showsWindowContent = true

    /// The menu bar panel is open: it shows details, so polling runs at the foreground pace.
    private var isMenuPanelVisible = false

    /// When each part of a poll last ran (monotonic seconds), for `PollingPolicy.isDue`.
    @ObservationIgnored private var lastPollWork: [PollingPolicy.Work: TimeInterval] = [:]

    /// Touch ID / administrator authorization for privileged daemon calls, with its credential cache.
    @ObservationIgnored private let authorization = PrivilegedAuthorization()

    /// The minimum interval of device enumeration.
    ///
    /// Enumeration needs libusb_open to read string descriptors, so it runs much slower than status polling.
    /// A 2-second plug/unplug delay is imperceptible and cuts the overhead to a quarter.
    private static let deviceRefreshInterval: Duration = .seconds(2)

    /// The number of throughput samples kept: one per poll, so the last 60 seconds while a window or the menu bar
    /// panel is open (500 ms), longer while only the menu bar item polls (PollingPolicy).
    private static let historyCapacity = 120

    /// The number of log lines kept.
    ///
    /// 2000 lines cover a whole startup sequence plus several minutes of running; more makes SwiftUI's list lag.
    private static let logCapacity = 2000

    // MARK: - Lifecycle

    /// Applies a language preference to this process, libtetherkitnext and the helper; all three must be updated.
    ///
    /// UserDefaults is written only here and read in `restoreLanguagePreference()`, which share one key constant.
    func applyLanguage(_ preference: LanguagePreference) {
        let resolved = L10n.apply(preference)
        TetherKitNextLibrary.setLanguage(resolved)
        UserDefaults.standard.set(preference.rawValue, forKey: Self.languageDefaultsKey)
        languageRevision += 1
        Task { await client.setLanguage(resolved) }
    }

    /// Restores the language chosen last time; `.system` if none was saved.
    private func restoreLanguagePreference() {
        let stored = UserDefaults.standard.string(forKey: Self.languageDefaultsKey)
        let preference = stored.flatMap(LanguagePreference.init(rawValue:)) ?? .system
        // Setting the stored property would run didSet and save again, so apply directly when unchanged:
        // this is a restore, not a user change.
        if preference != languagePreference {
            languagePreference = preference
        } else {
            applyLanguage(preference)
        }
    }

    private static let languageDefaultsKey = "TetherKitNextLanguagePreference"

    func start() {
        guard pollingTask == nil else { return }
        // First: whether this install existed before layouts must be measured before anything below writes a
        // preference (language, window frame, updater state).
        let existingInstall = decideInterfaceStyle()
        recordLaunchForSupportPrompt(existingInstall: existingInstall)
        networkWatcher.start()
        restoreLanguagePreference()
        restoreNetworkConfiguration()
        pollingTask = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                await self.refresh()
                // The interval is dynamic: smooth while a session runs or the window is open, slower in background
                // standby.
                try? await Task.sleep(for: self.pollDelay)
            }
        }
        restoreKnownUpdate()
        // Starts Sparkle (when this build is configured for it) with the user's setting. Scheduled updates it
        // does not show itself light up the same hint as the check-only flow.
        SoftwareUpdater.shared.onScheduledUpdateFound = { [weak self] version in
            guard let self, let page = UpdateChecker.projectURL?.appendingPathComponent("releases/tag/v\(version)")
            else { return }
            let release = UpdateChecker.Release(version: version, pageURL: page)
            self.remember(release)
            self.availableUpdate = release
        }
        SoftwareUpdater.shared.setAutomaticallyChecks(
            !UserDefaults.standard.bool(forKey: Self.updateCheckDisabledKey))
        Task { await checkForUpdatesQuietly() }
    }

    /// The main window appears (including reopening from the menu bar).
    ///
    /// Refreshes at once: background polling may be sleeping in its 2-second interval, and the first glance at
    /// the opened window should not show stale data.
    func windowDidAppear() {
        // Called on every key-window change (sheets, alerts, app switches). Refresh only when the window was really
        // hidden: an extra refresh() interleaves with the polling loop's own at every await and can apply replies
        // out of order.
        guard !isWindowVisible else { return }
        isWindowVisible = true
        Task { await refresh() }
    }

    /// The main window is hidden (closed or minimized). Polling continues for the menu bar but slows down.
    func windowDidDisappear() {
        isWindowVisible = false
    }

    /// The main window is about to be shown: rebuild its view tree first, so it never appears empty.
    func mainWindowWillShow() {
        showsWindowContent = true
    }

    /// The main window was closed (or never shown, for a login-item launch): drop its view tree.
    func mainWindowDidClose() {
        showsWindowContent = false
        windowDidDisappear()
    }

    /// Whether the settings window of the simple layout is open (`SettingsWindowController`). It polls at the
    /// foreground pace like the main window, and presents the app's alerts while it is open.
    private(set) var isSettingsWindowOpen = false

    func settingsWindowDidOpen() {
        guard !isSettingsWindowOpen else { return }
        isSettingsWindowOpen = true
        Task { await refresh() }
    }

    func settingsWindowDidClose() {
        isSettingsWindowOpen = false
    }

    /// The menu bar panel opened: poll at the foreground pace and refresh at once.
    func menuPanelDidAppear() {
        guard !isMenuPanelVisible else { return }
        isMenuPanelVisible = true
        Task { await refresh() }
    }

    func menuPanelDidDisappear() {
        isMenuPanelVisible = false
    }

    private var pollingContext: PollingPolicy.Context {
        PollingPolicy.Context(
            windowVisible: isWindowVisible || isSettingsWindowOpen,
            menuPanelVisible: isMenuPanelVisible,
            sessionActive: status.runState == .running || status.runState.isTransitional,
            menuBarShowsSpeed: UserDefaults.standard.object(forKey: PreferenceKey.menuBarShowsSpeed) as? Bool
                ?? true)
    }

    /// The polling interval to use right now (see `PollingPolicy`).
    private var pollDelay: Duration {
        PollingPolicy.interval(pollingContext)
    }

    /// Whether `work` should run in this poll; records the run when it is due.
    private func claimPollWork(_ work: PollingPolicy.Work) -> Bool {
        let now = ProcessInfo.processInfo.systemUptime
        guard PollingPolicy.isDue(work, lastRun: lastPollWork[work], now: now, pollingContext) else { return false }
        lastPollWork[work] = now
        return true
    }

    // MARK: - Polling

    /// Probes the daemon's version and protocol revision. Returns false when this poll should stop: the daemon is
    /// unreachable or speaks another protocol revision.
    private func checkHelperVersion() async -> Bool {
        let wasAvailable = helperAvailability.isAvailable
        do {
            let reply = try await client.helperVersion(
                timeout: wasAvailable ? HelperConstants.requestTimeout : HelperConstants.probeTimeout)
            let (revision, version, build) = HelperConstants.decodeVersion(reply)
            guard revision == HelperConstants.protocolRevision else {
                helperAvailability = .outdated(installed: revision,
                                               expected: HelperConstants.protocolRevision)
                // With a protocol mismatch, do not also report a version mismatch: both prompt the same component
                // update, and two messages would suggest two problems.
                helperVersionMismatch = nil
                // With a mismatched interface, stop sending requests: parameter and reply shapes may differ.
                return false
            }
            helperAvailability = .available(version: version)
            helperVersionMismatch = Self.versionMismatch(installed: version, build: build)
            // A daemon that just appeared (registered, approved, restarted or updated) starts in its default language;
            // the push in applyLanguage only happens on a change.
            let daemonIdentity = "\(version)|\(String(describing: build))"
            if languageSyncedDaemon != daemonIdentity {
                languageSyncedDaemon = daemonIdentity
                let language = L10n.language
                Task { await client.setLanguage(language) }
            }
            helperNeedsApproval = false
            commandLineToolState = .current
        } catch {
            // While the daemon restarts it is briefly unreachable. Keep what we had instead of flashing the setup
            // steps as if it were not registered.
            if isRestartingHelper { return false }
            // Look the daemon up afresh next time (see HelperClient.resetConnection): otherwise a connection made
            // before the user approved the daemon keeps failing until the app is relaunched. Only while it was
            // not found, so a daemon that was working never has calls in flight on the dropped connection.
            if !wasAvailable { client.resetConnection() }
            languageSyncedDaemon = nil
            helperAvailability = .missing(reason: error.localizedDescription)
            helperVersionMismatch = nil
            helperNeedsApproval = HelperInstaller.needsApproval
            // If it cannot connect, stop here: every further request would repeat the same failure and flood the log.
            return false
        }
        return true
    }

    private func refresh() async {
        // The version check also detects a restarted or replaced daemon. While the daemon is unavailable it runs
        // every poll; while it is available it follows the background spacing.
        if !helperAvailability.isAvailable || claimPollWork(.helperVersion) {
            guard await checkHelperVersion() else { return }
        }

        if environment == nil {
            environment = try? await client.environment()
        }

        let wasActive = (status.runState == .running || status.runState == .starting)
        if let fresh = try? await client.sessionStatus() {
            apply(status: fresh)
        }
        if claimPollWork(.feed), let feed = try? await client.drainFeed() {
            apply(feed: feed)
        }

        // The device list is refreshed only when no session runs: a running session holds the device exclusively.
        //
        // It is also refreshed more slowly than status. Enumeration reads USB string descriptors, which needs
        // libusb_open to really open the device; at the 500 ms status pace that would open and close the user's
        // device twice a second, which is wasteful and may disturb it.
        //
        // Exception: when an active session just ended (e.g. the device was unplugged), refresh at once so the
        // list is not stale.
        let sessionJustEnded = wasActive && (status.runState != .running && status.runState != .starting)

        if status.runState != .running, (sessionJustEnded || shouldRefreshDevices()) {
            if let fresh = try? await client.listDevices() {
                devices = fresh
                // If the selected device was unplugged, drop the selection; otherwise "Start" would look for a device
                // at a nonexistent bus address.
                if let selected = selectedDeviceID,
                   !devices.contains(where: { $0.id == selected }) {
                    selectedDeviceID = nil
                }
            }
        }

        if status.systemInterface.isEmpty {
            networkState = .empty
        } else if claimPollWork(.network) {
            networkState = (try? await client.queryNetwork(interface: status.systemInterface))
                ?? .empty
        }

        restartHelperAfterUpdateIfNeeded()
        evaluateAutoConnect()
    }

    /// After Sparkle replaced the app, the daemon still runs the old binary (launchd does not notice). Restart
    /// it once its build differs, but never under a running session: restarting the daemon ends the session, so
    /// the flag then waits for the session to end (the "restart the background component" prompt stays visible).
    private func restartHelperAfterUpdateIfNeeded() {
        let defaults = UserDefaults.standard
        let key = SoftwareUpdater.restartHelperAfterUpdateKey
        guard defaults.bool(forKey: key), helperAvailability.isAvailable else { return }
        guard helperVersionMismatch != nil else {
            defaults.removeObject(forKey: key)  // the daemon already matches
            return
        }
        switch status.runState {
        case .idle, .stopped, .failed:
            guard !isBusy else { return }
            defaults.removeObject(forKey: key)
            Task { await installHelper() }
        case .starting, .running, .stopping:
            return
        }
    }


    private func apply(status fresh: SessionStatus) {
        defer {
            previousStatus = fresh
            status = fresh
        }

        if fresh.runState == .failed, !fresh.fatalMessage.isEmpty {
            lastFailure = SessionFailure(message: fresh.fatalMessage)
        } else if fresh.runState == .running {
            lastFailure = nil
        }

        if fresh.runState == .running, !supportPrompt.hasConnected {
            updateSupportPrompt { $0.connected() }
        }

        if fresh.runState == .running, sessionStartedAt == nil {
            sessionStartedAt = Date()
        } else if fresh.runState != .running, fresh.runState != .stopping {
            sessionStartedAt = nil
            sessionOnlyAddress = nil
            autoConfigureNote = nil
            appliedNetworkConfiguration = nil
        }

        // Both snapshots must come from the same running session with counters that only grew: a reconnect starts
        // new counters at zero, and a rate computed across that reset would be ~10^19 bit/s, which Swift Charts
        // tries to lay out on the main thread and freezes the app.
        guard let previous = previousStatus,
              fresh.runState == .running, previous.runState == .running,
              fresh.monotonicNanos > previous.monotonicNanos,
              fresh.rxBytes >= previous.rxBytes, fresh.txBytes >= previous.txBytes,
              fresh.rxFrames >= previous.rxFrames, fresh.txFrames >= previous.txFrames else {
            if fresh.runState != .running {
                throughput = .zero
            }
            return
        }

        // The denominator is the library's monotonic clock difference, not our polling period: scheduling stretches
        // the real interval between pulls, and a fixed period would overestimate the rate.
        let seconds = Double(fresh.monotonicNanos - previous.monotonicNanos) / 1_000_000_000
        guard seconds > 0 else { return }

        let sample = ThroughputSample(
            timestamp: Date(),
            receiveBitsPerSecond: Double(fresh.rxBytes - previous.rxBytes) * 8 / seconds,
            transmitBitsPerSecond: Double(fresh.txBytes - previous.txBytes) * 8 / seconds,
            receivePacketsPerSecond: Double(fresh.rxFrames - previous.rxFrames) / seconds,
            transmitPacketsPerSecond: Double(fresh.txFrames - previous.txFrames) / seconds)

        throughput = sample
        throughputHistory.append(sample)
        if throughputHistory.count > Self.historyCapacity {
            throughputHistory.removeFirst(throughputHistory.count - Self.historyCapacity)
        }
    }

    private func apply(feed: HelperFeed) {
        if !feed.logs.isEmpty {
            logs.append(contentsOf: feed.logs)
            if logs.count > Self.logCapacity {
                logs.removeFirst(logs.count - Self.logCapacity)
            }
        }
        droppedLogCount += feed.droppedLogs
    }

    // MARK: - Actions

    /// The connected duration; nil when not connected.
    var connectedDuration: TimeInterval? {
        sessionStartedAt.map { Date().timeIntervalSince($0) }
    }

    /// What kind of link the device is: internet-capable or a local device.
    ///
    /// Re-judged from evidence on every poll and never stored per device, so a phone that is merely slow is not
    /// remembered as "local" (LinkAssessment).
    var linkAssessment: LinkAssessment {
        LinkAssessment.assess(isRunning: status.runState == .running,
                              connectedFor: connectedDuration ?? 0,
                              mode: networkConfiguration.mode,
                              network: networkState,
                              peerAddress: status.peerAddress)
    }

    /// The status line shown in the window and the menu bar. A running link to a local device reads
    /// "Connected · local device" rather than suggesting internet.
    var statusLabel: String {
        if status.runState == .running, status.linkUp, linkAssessment.isLocalOnly {
            return L(.statusConnectedLocal)
        }
        return Design.statusLabel(for: status)
    }

    /// An address applied for the current session only (local devices without DHCP). Never written to
    /// `networkConfiguration`: the next phone must not inherit a fixed address meant for a drone. Cleared when
    /// the session ends.
    private(set) var sessionOnlyAddress: String?

    /// The daemon (version + build) the UI language was last pushed to; nil when unreachable.
    @ObservationIgnored private var languageSyncedDaemon: String?

    /// Why automatic configuration after Connect did not finish (no lease, no router). Shown as a quiet detail
    /// next to the link assessment instead of an alert, since for a local device this is expected. Cleared per
    /// session.
    private(set) var autoConfigureNote: String?

    /// The settings this session was configured with; nil when they are unknown (no session, cleared, or a
    /// session-only address).
    private var appliedNetworkConfiguration: NetworkConfiguration?

    /// The form was edited after it was applied: the running session still uses the earlier settings.
    var hasPendingNetworkChanges: Bool {
        guard status.runState == .running, let applied = appliedNetworkConfiguration else { return false }
        return applied != networkConfiguration
    }

    /// Applies `address` (/24, no router, no DNS) to the interface for this session only, for devices with a
    /// fixed address and no DHCP server.
    func useSessionOnlyAddress(_ address: String) async {
        guard !isBusy else { return }
        let interface = status.systemInterface
        guard !interface.isEmpty else {
            alertMessage = L(.interfaceNotReadyYet)
            return
        }
        let configuration = NetworkConfiguration(mode: .manual, address: address,
                                                 netmask: "255.255.255.0")
        if let message = NetworkValidator.validationMessage(for: configuration) {
            alertMessage = message
            return
        }
        isBusy = true
        defer { isBusy = false }
        let applied = await authorized { [self] authorization in
            try await client.applyNetwork(authorization: authorization, interface: interface,
                                          configuration: configuration)
            networkState = (try? await client.queryNetwork(interface: interface)) ?? .empty
        }
        if applied {
            sessionOnlyAddress = address
            autoConfigureNote = nil
            appliedNetworkConfiguration = nil
        }
    }

    /// Drops a session-only address and re-applies the saved settings (normally DHCP), e.g. when a slow device
    /// finally starts its DHCP server. The apply itself clears the session-only address and the auto-configure
    /// note, and only if it succeeds.
    func retrySavedNetworkConfiguration() async {
        await applyNetworkConfiguration()
    }

    var selectedDevice: DeviceDescriptor? {
        if let selectedDeviceID {
            return devices.first { $0.id == selectedDeviceID }
        }
        return devices.first
    }

    /// The log after filtering and consecutive deduplication.
    ///
    /// Folding comes after filtering: two identical INFO entries in the raw stream may have a trace entry
    /// between them, while the adjacent repeats the user sees at the chosen level should merge.
    /// Recomputed in O(n) with n <= 2000, which is cheap at a 500 ms refresh.
    var filteredLogs: [CollapsedLogEntry] {
        var collapsed: [CollapsedLogEntry] = []
        for entry in logs where entry.level >= logLevelFilter {
            if let last = collapsed.last, last.matches(entry) {
                collapsed[collapsed.count - 1].absorb(entry)
            } else {
                collapsed.append(CollapsedLogEntry(entry))
            }
        }
        return collapsed
    }

    /// Starts a session. Pops up the system authorization dialog once.
    func startSession() async {
        guard !isBusy else { return }
        isBusy = true
        isStartingSession = true
        defer {
            isBusy = false
            isStartingSession = false
        }

        lastFailure = nil

        // Enumerate again first: turning USB tethering on makes Android re-enumerate with a new bus address, and
        // the list may be up to one refresh period old.
        await refreshDevices()

        var configuration = SessionConfiguration(mtu: requestedMTU,
                                                 adoptDeviceMAC: adoptDeviceMAC)
        // Bus + address tell apart two devices of the same model; VID/PID are passed too. The C filter requires
        // every given field to match, so if the address went stale and now belongs to another device, the start
        // fails instead of claiming the wrong one.
        if let device = selectedDevice {
            configuration.vendorID = device.vendorID
            configuration.productID = device.productID
            configuration.busNumber = device.busNumber
            configuration.deviceAddress = device.deviceAddress
        }

        let started = await authorized { [self] authorization in
            throughputHistory.removeAll()
            // New session's counters start at zero; don't diff against the old session's.
            previousStatus = nil
            try await client.startSession(authorization: authorization,
                                          configuration: configuration)
        }
        if started, UserDefaults.standard.object(forKey: Self.autoConfigureNetworkKey) as? Bool
            ?? true {
            await configureNetworkAfterConnect()
        }
    }

    /// Defaults key for "configure the network automatically on connect".
    static let autoConfigureNetworkKey = "autoConfigureNetworkOnConnect"

    /// One-click internet: once the virtual interface exists, apply the addressing mode chosen on the Network
    /// page (DHCP unless the user set up something else), so Connect alone brings the tethered link up.
    ///
    /// Runs inside startSession's busy window and reuses the authorization token Connect just obtained, so
    /// there is no second prompt. Skipped when the mode is "don't configure", when a static form is incomplete,
    /// or when the interface already has an address (e.g. a persistent network service picked it up).
    private func configureNetworkAfterConnect() async {
        guard networkConfiguration.mode != .none,
              NetworkValidator.validationMessage(for: networkConfiguration) == nil else { return }

        // The session reaches running (and names its interface) only after the RNDIS handshake and feth creation;
        // poll for that, bounded.
        var interface = ""
        for _ in 0..<60 {
            guard let fresh = try? await client.sessionStatus() else { return }
            if fresh.runState == .failed || fresh.runState == .stopped {
                // The daemon reports a failure once and then drops the session, so this read may be the only one that
                // carries the reason.
                apply(status: fresh)
                return
            }
            if fresh.runState == .running, !fresh.systemInterface.isEmpty {
                interface = fresh.systemInterface
                break
            }
            try? await Task.sleep(for: .milliseconds(250))
        }
        guard !interface.isEmpty else { return }

        if let current = try? await client.queryNetwork(interface: interface),
           current.hasAddress {
            networkState = current
            appliedNetworkConfiguration = networkConfiguration
            return
        }

        let configuration = networkConfiguration
        await authorized { [self] authorization in
            do {
                try await client.applyNetwork(authorization: authorization, interface: interface,
                                              configuration: configuration)
            } catch let failure as HelperClient.Failure where failure.isAuthorizationProblem {
                throw failure  // let `authorized` re-prompt
            } catch {
                // No alert: a device without a DHCP server or router is a normal local link, not a failure. The live
                // link assessment explains it and offers what to do next.
                autoConfigureNote = error.localizedDescription
            }
            appliedNetworkConfiguration = configuration
            networkState = (try? await client.queryNetwork(interface: interface)) ?? .empty
        }
    }

    // MARK: - Layout

    /// The main window's layout; nil until a new user has chosen (the chooser appears right after the setup assistant).
    private(set) var interfaceStyle: InterfaceStyle?
    /// The one-time "new: simple view" announcement for updated installs.
    private(set) var interfaceStyleAnnouncementPending = false
    @ObservationIgnored private let interfaceStylePreference = InterfaceStylePreference()

    /// Returns whether the app had preferences before this launch (an install that was used before).
    private func decideInterfaceStyle() -> Bool {
        let hadPreferences = InterfaceStylePreference.indicatesExistingInstall(
            Bundle.main.bundleIdentifier.flatMap { UserDefaults.standard.persistentDomain(forName: $0) })
        interfaceStylePreference.migrateIfNeeded(hadPreferencesBefore: hadPreferences)
        interfaceStyle = interfaceStylePreference.style
        interfaceStyleAnnouncementPending = interfaceStylePreference.announcementPending
        return hadPreferences
    }

    func setInterfaceStyle(_ style: InterfaceStyle) {
        interfaceStylePreference.style = style
        interfaceStyle = style
        dismissInterfaceStyleAnnouncement()
    }

    func dismissInterfaceStyleAnnouncement() {
        interfaceStylePreference.announcementPending = false
        interfaceStyleAnnouncementPending = false
    }

    // MARK: - Support card

    /// The small, dismissible "support development" card (rules in `SupportPrompt`).
    private(set) var supportAppearance: SupportPrompt.Appearance = .hidden
    @ObservationIgnored private var supportPrompt = SupportPrompt()
    @ObservationIgnored private let supportPromptStore = SupportPromptStore()

    private func recordLaunchForSupportPrompt(existingInstall: Bool) {
        supportPrompt = supportPromptStore.load()
        updateSupportPrompt { $0.launched(version: UpdateChecker.currentVersion, existingInstall: existingInstall) }
    }

    private func updateSupportPrompt(_ change: (inout SupportPrompt) -> Void) {
        change(&supportPrompt)
        supportPromptStore.save(supportPrompt)
        supportAppearance = supportPrompt.appearance(currentVersion: UpdateChecker.currentVersion)
    }

    /// The card's ✕: hidden until the next update.
    func dismissSupportPrompt() {
        updateSupportPrompt { $0.dismiss(currentVersion: UpdateChecker.currentVersion) }
    }

    /// Opens the donation page. From the card, this also puts the card away until the next update.
    func openDonationPage(fromCard: Bool = false) {
        NSWorkspace.shared.open(Vendor.donationURL)
        if fromCard { dismissSupportPrompt() }
    }

    // MARK: - Auto-connect

    static let autoConnectKey = "autoConnectEnabled"

    /// "Connect automatically when a device is plugged in". Off by default; the rules (never with Wi-Fi/Ethernet,
    /// once per plug-in) are in AutoConnectPolicy.
    var autoConnectEnabled = UserDefaults.standard.bool(forKey: AppModel.autoConnectKey) {
        didSet { UserDefaults.standard.set(autoConnectEnabled, forKey: Self.autoConnectKey) }
    }
    /// A device is plugged in but auto-connect holds back because the Mac is online.
    private(set) var autoConnectWaiting = false
    @ObservationIgnored private var autoConnectPolicy = AutoConnectPolicy()
    @ObservationIgnored private let networkWatcher = NetworkPathWatcher()

    /// Runs after every poll.
    private func evaluateAutoConnect() {
        let state = status.runState
        let idle = helperAvailability.isAvailable && !isBusy && !isRestartingHelper
            && (state == .idle || state == .stopped || state == .failed)
        let decision = autoConnectPolicy.evaluate(.init(
            enabled: autoConnectEnabled,
            deviceIDs: devices.map(\.id),
            preferredDeviceID: selectedDeviceID,
            idle: idle,
            hasOtherNetwork: networkWatcher.hasOtherNetwork,
            now: ProcessInfo.processInfo.systemUptime))
        // A session (started by hand or automatically) uses up the arrival: after the user disconnects, the device
        // stays disconnected until re-plugged.
        if state == .running || state.isTransitional {
            autoConnectPolicy.markAllHandled()
        }
        autoConnectWaiting = decision == .waitingForOtherNetwork
        if case .connect(let deviceID) = decision {
            selectedDeviceID = deviceID
            Task { await startSession() }
        }
    }

    /// Hides the last failure. Local only: the daemon already dropped the dead session, so there is nothing to
    /// stop and no authorization to ask for.
    func dismissFailure() {
        lastFailure = nil
    }

    /// Stops the session.
    func stopSession() async {
        guard !isBusy else { return }
        isBusy = true
        defer { isBusy = false }

        await authorized { [self] authorization in
            try await client.stopSession(authorization: authorization)
        }
    }

    /// Applies the network configuration.
    func applyNetworkConfiguration() async {
        guard !isBusy else { return }
        let interface = status.systemInterface
        guard !interface.isEmpty else {
            alertMessage = L(.interfaceNotReadyYet)
            return
        }
        if let message = NetworkValidator.validationMessage(for: networkConfiguration) {
            alertMessage = message
            return
        }

        isBusy = true
        defer { isBusy = false }

        // A copy: the form stays editable while the apply runs.
        let configuration = networkConfiguration
        let applied = await authorized { [self] authorization in
            try await client.applyNetwork(authorization: authorization, interface: interface,
                                          configuration: configuration)
            // Read back once so the UI shows the address actually in effect without waiting for the next poll.
            networkState = (try? await client.queryNetwork(interface: interface)) ?? .empty
        }
        if applied {
            appliedNetworkConfiguration = configuration
            // The saved settings replaced whatever was applied for this session only.
            sessionOnlyAddress = nil
            autoConfigureNote = nil
        }
    }

    /// Revokes the IP configuration on the interface.
    ///
    /// A separate action rather than a "do not configure" mode plus Apply: revoking is a one-time operation, and
    /// putting it in the mode selector would suggest that choosing it already takes effect.
    func clearNetworkConfiguration() async {
        guard !isBusy else { return }
        let interface = status.systemInterface
        guard !interface.isEmpty else { return }

        isBusy = true
        defer { isBusy = false }

        let cleared = await authorized { [self] authorization in
            try await client.applyNetwork(authorization: authorization, interface: interface,
                                          configuration: NetworkConfiguration(mode: .none))
            networkState = (try? await client.queryNetwork(interface: interface)) ?? .empty
        }
        if cleared {
            appliedNetworkConfiguration = nil
            sessionOnlyAddress = nil
            autoConfigureNote = nil
        }
    }

    /// Manually refreshes the device list (the refresh button).
    ///
    /// Not throttled: the user clicking the button wants to see results immediately.
    func refreshDevices() async {
        lastDeviceRefresh = .now
        devices = (try? await client.listDevices()) ?? []
        if let selected = selectedDeviceID, !devices.contains(where: { $0.id == selected }) {
            selectedDeviceID = nil
        }
    }

    /// Whether enough time has passed since the last enumeration. Also records this one.
    private func shouldRefreshDevices() -> Bool {
        let now = ContinuousClock.now
        if let last = lastDeviceRefresh, now - last < Self.deviceRefreshInterval {
            return false
        }
        lastDeviceRefresh = now
        return true
    }

    func clearLogs() {
        logs.removeAll()
        droppedLogCount = 0
    }

    /// The library version this app bundles, which is the version the background component should have.
    ///
    /// The library's version is used rather than the Info.plist version: the daemon in the bundle loads the same
    /// libtetherkitnext as the app, so both sides share a source. A bare `swift run` executable has no bundle,
    /// where reading Info.plist would fail.
    ///
    /// Cached in a `static let` because it is burned into the dylib at compile time and never changes while the
    /// process lives, unlike the hint strings that follow the language. The regex extraction also runs once,
    /// since this check hangs on the 500 ms polling.
    private static let bundledVersion =
        HelperConstants.semanticVersion(of: TetherKitNextLibrary.versionInfo.version)

    /// Whether the running component and the bundled one are the same version. Returns nil when they match.
    ///
    /// Build IDs are compared too: two builds can share a version number, and the daemon keeps running the old
    /// binary after the app is replaced until it is restarted.
    private static func versionMismatch(installed: String, build: String) -> HelperVersionMismatch? {
        let installedVersion = HelperConstants.semanticVersion(of: installed)
        let installedBuild = HelperConstants.buildID(of: build)
        let differentBuild = installedBuild != nil && bundledBuild != nil
            && installedBuild != bundledBuild
        guard installedVersion != bundledVersion || differentBuild else { return nil }
        if installedVersion == bundledVersion, let installedBuild, let bundledBuild {
            return HelperVersionMismatch(installed: "\(installedVersion) (\(installedBuild))",
                                         expected: "\(bundledVersion) (\(bundledBuild))")
        }
        return HelperVersionMismatch(installed: installedVersion, expected: bundledVersion)
    }

    private static let bundledBuild =
        HelperConstants.buildID(of: TetherKitNextLibrary.versionInfo.build)

    /// Registers the daemon with SMAppService (onboarding card), or restarts it from this app bundle when its
    /// version differs ("Restart background component").
    ///
    /// No password prompt: macOS asks the user to approve the background item in System Settings › Login Items.
    /// When approval is pending we open that pane; polling picks the daemon up as soon as it is enabled.
    func installHelper() async {
        guard !isBusy else { return }
        isBusy = true
        defer { isBusy = false }

        let restarting = helperAvailability.isAvailable
            || HelperInstaller.status == .enabled
        isRestartingHelper = restarting
        defer { isRestartingHelper = false }
        // The (re)started daemon begins in its default language; resend on next contact.
        languageSyncedDaemon = nil
        do {
            if restarting {
                try await HelperInstaller.reregister()
            } else {
                try HelperInstaller.register()
            }
        } catch {
            isRestartingHelper = false
            await refresh()
            alertMessage = error.localizedDescription
            return
        }

        helperNeedsApproval = HelperInstaller.needsApproval
        if helperNeedsApproval {
            isRestartingHelper = false
            await refresh()
            HelperInstaller.openApprovalSettings()
            return
        }
        // launchd starts the daemon on the first connection; give it time.
        for _ in 0..<20 {
            await refresh()
            if helperAvailability.isAvailable, helperVersionMismatch == nil { return }
            try? await Task.sleep(for: .milliseconds(500))
        }
        isRestartingHelper = false
        await refresh()
    }

    /// Unregisters the daemon. launchd sends it SIGTERM, which stops a running session and destroys the virtual
    /// interfaces (the UI warns first).
    func uninstallHelper() async {
        guard !isBusy else { return }
        isBusy = true
        defer { isBusy = false }

        // Remove our CLI link while the daemon can still do it; best effort.
        if commandLineToolState == .installed {
            await authorized(prompt: L(.authPromptCommandLineTool),
                         reason: L(.presenceReasonCommandLineTool)) { [self] authorization in
                try await client.setCommandLineToolInstalled(authorization: authorization,
                                                             install: false)
            }
        }
        do {
            try await HelperInstaller.unregister()
        } catch {
            alertMessage = error.localizedDescription
        }
        authorization.forget()
        UserPresence.reset()
        helperNeedsApproval = false
        commandLineToolState = .current
        await refresh()
    }

    /// Opens System Settings › Login Items (approval card button).
    func openHelperApprovalSettings() {
        HelperInstaller.openApprovalSettings()
    }

    // MARK: - Command-line tool

    /// Links or unlinks `/usr/local/bin/tetherkitnext-cli` → the CLI in this bundle.
    func setCommandLineToolInstalled(_ install: Bool) async {
        guard !isBusy else { return }
        isBusy = true
        defer { isBusy = false }

        await authorized(prompt: L(.authPromptCommandLineTool),
                         reason: L(.presenceReasonCommandLineTool)) { [self] authorization in
            try await client.setCommandLineToolInstalled(authorization: authorization,
                                                         install: install)
        }
        commandLineToolState = .current
    }

    // MARK: - Checking for updates

    /// Manual check (the App menu "Check for Updates..."). The result is shown in a dialog either way.
    ///
    /// Builds that update themselves hand this to Sparkle, whose dialog offers to download, verify and install
    /// the update; others show the release page.
    func checkForUpdates() async {
        if SoftwareUpdater.shared.isAvailable {
            SoftwareUpdater.shared.checkForUpdates()
            return
        }
        guard let current = UpdateChecker.currentVersion else {
            updateCheckResult = .unavailable
            return
        }
        do {
            let latest = try await UpdateChecker.fetchLatestRelease()
            remember(latest)
            if UpdateChecker.isNewer(latest.version, than: current) {
                availableUpdate = latest
                updateCheckResult = .updateAvailable(latest)
            } else {
                availableUpdate = nil
                updateCheckResult = .upToDate(current: current)
            }
        } catch {
            updateCheckResult = .failed(error.localizedDescription)
        }
    }

    /// Automatic check: at most once a day, silent on failure. A new version only lights up the hint in
    /// Settings and never interrupts with a popup.
    /// It can be turned off with `defaults write com.tetherkitnext.app updateCheckDisabled -bool YES`.
    private func checkForUpdatesQuietly() async {
        guard let current = UpdateChecker.currentVersion else { return }
        let defaults = UserDefaults.standard
        guard !defaults.bool(forKey: Self.updateCheckDisabledKey) else { return }
        if let last = defaults.object(forKey: Self.updateLastCheckedKey) as? Date,
           Date().timeIntervalSince(last) < 24 * 60 * 60 {
            return
        }

        guard let latest = try? await UpdateChecker.fetchLatestRelease() else { return }
        defaults.set(Date(), forKey: Self.updateLastCheckedKey)
        remember(latest)
        availableUpdate = UpdateChecker.isNewer(latest.version, than: current) ? latest : nil
    }

    /// Records the latest version found, so the hint survives a launch that throttling skips.
    private func remember(_ release: UpdateChecker.Release) {
        let defaults = UserDefaults.standard
        defaults.set(release.version, forKey: Self.updateKnownVersionKey)
        defaults.set(release.pageURL.absoluteString, forKey: Self.updateKnownPageKey)
    }

    /// Restores the new-version hint found last time. Once the app is upgraded (current >= remembered) it
    /// stops matching, so no cleanup is needed.
    private func restoreKnownUpdate() {
        guard let current = UpdateChecker.currentVersion,
              let version = UserDefaults.standard.string(forKey: Self.updateKnownVersionKey),
              let page = UserDefaults.standard.string(forKey: Self.updateKnownPageKey),
              let pageURL = URL(string: page), pageURL.scheme == "https",
              pageURL.host == "github.com",
              UpdateChecker.isNewer(version, than: current) else { return }
        availableUpdate = UpdateChecker.Release(version: version, pageURL: pageURL)
    }

    private static let updateCheckDisabledKey = "updateCheckDisabled"
    private static let updateLastCheckedKey = "updateLastCheckedAt"
    private static let updateKnownVersionKey = "updateKnownVersion"
    private static let updateKnownPageKey = "updateKnownPageURL"

    /// Runs `body` with the least prompting the system allows (see `PrivilegedAuthorization`). A failure is
    /// shown as an alert; cancelling is normal and shows nothing. Returns whether `body` ran to completion.
    @discardableResult
    private func authorized(prompt: String = L(.authPromptSession),
                            reason: String = L(.presenceReasonSession),
                            _ body: @escaping (Data) async throws -> Void) async -> Bool {
        switch await authorization.run(prompt: prompt, reason: reason, body) {
        case .completed:
            return true
        case .cancelled:
            return false
        case .failed(let message):
            alertMessage = message
            return false
        }
    }
}

#if DEBUG
// MARK: - UI snapshots (debug builds only)

/// The state one UI snapshot shows (UISnapshotRenderer). Lives in this file so it can set the model's
/// private(set) state directly; nothing here touches the daemon, USB or the network, and `start()` is never called.
struct UISnapshotState {
    var helper: HelperAvailability = .available(version: "1.3.0")
    var needsApproval = false
    var style: InterfaceStyle? = .simple
    var announcementPending = false
    var devices: [DeviceDescriptor] = []
    var selectedDeviceID: String?
    var status: SessionStatus = .idle
    var network: NetworkState = .empty
    /// Down / up in bits per second; also fills the 60-second chart.
    var rates: (down: Double, up: Double)?
    var failureMessage: String?
    var autoConnectEnabled = false
    var autoConnectWaiting = false
    var updateVersion: String?
    var support: SupportPrompt.Appearance = .hidden
    var logs: [LogEntry] = []
    var connectedFor: TimeInterval = 0
    var environment: EnvironmentReport?
}

extension AppModel {
    func applySnapshotState(_ state: UISnapshotState) {
        helperAvailability = state.helper
        helperNeedsApproval = state.needsApproval
        interfaceStyle = state.style
        interfaceStyleAnnouncementPending = state.announcementPending
        devices = state.devices
        selectedDeviceID = state.selectedDeviceID
        status = state.status
        networkState = state.network
        lastFailure = state.failureMessage.map(SessionFailure.init(message:))
        autoConnectEnabled = state.autoConnectEnabled
        autoConnectWaiting = state.autoConnectWaiting
        availableUpdate = state.updateVersion.map {
            UpdateChecker.Release(version: $0,
                                  pageURL: URL(string: "https://github.com/AA-EION/TetherKitNext/releases")!)
        }
        supportAppearance = state.support
        logs = state.logs
        environment = state.environment
        sessionStartedAt = state.status.runState == .running
            ? Date().addingTimeInterval(-state.connectedFor) : nil
        if let rates = state.rates {
            let now = Date()
            throughputHistory = (0..<Self.historyCapacity).map { index in
                let phase = Double(index) / 9
                let wobble = 0.75 + 0.25 * sin(phase) * cos(phase / 3)
                return ThroughputSample(
                    timestamp: now.addingTimeInterval(Double(index - Self.historyCapacity) * 0.5),
                    receiveBitsPerSecond: rates.down * wobble,
                    transmitBitsPerSecond: rates.up * (1.6 - wobble),
                    receivePacketsPerSecond: rates.down * wobble / 12_000,
                    transmitPacketsPerSecond: rates.up * (1.6 - wobble) / 12_000)
            }
            throughput = throughputHistory.last ?? .zero
        }
    }
}
#endif
