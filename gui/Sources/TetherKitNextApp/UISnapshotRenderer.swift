#if DEBUG
import AppKit
import SwiftUI
import TetherKitNextIPC
import TetherKitNextUIModel

/// Renders every screen of both layouts, in light and dark mode, to PNG files.
///
///     TetherKitNextApp --render-ui-snapshots <directory>
///
/// Debug builds only. Used by .github/workflows/ui-snapshots.yml to show the
/// whole flow (setup → layout choice → simple or detailed) without a device,
/// root or the background daemon: each scene fills a fresh AppModel with
/// sample data (`UISnapshotState`) and never calls `start()`.
///
/// Capture: each scene is shown in a real window and captured with
/// `screencapture -l` (window server output, so Liquid Glass and materials look
/// as they do on screen). If that fails (no screen-recording permission), the
/// window is drawn in-process instead, which can miss glass effects; the
/// manifest records which method was used.
///
/// Writes `manifest.json` next to the images: scene order, flow, title, size
/// and capture method. Preferences touched by scenes are restored at the end.
@MainActor
enum UISnapshotRenderer {
    static var outputDirectory: URL? {
        let arguments = CommandLine.arguments
        guard let index = arguments.firstIndex(of: "--render-ui-snapshots"),
              index + 1 < arguments.count else { return nil }
        return URL(fileURLWithPath: arguments[index + 1], isDirectory: true)
    }

    private struct Scene {
        enum Kind { case window, panel }
        let id: String
        let flow: String
        let title: String
        let note: String
        let kind: Kind
        let size: CGSize
        var preferences: [String: Any] = [:]
        let state: UISnapshotState
        let content: @MainActor (AppModel) -> AnyView
    }

    static func run(to directory: URL) async {
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let touchedKeys = Set(scenes.flatMap { $0.preferences.keys })
            .union([PreferenceKey.selectedPane, PreferenceKey.advancedToolsEnabled,
                    AppModel.autoConnectKey])
        let saved = Dictionary(uniqueKeysWithValues: touchedKeys.map {
            ($0, UserDefaults.standard.object(forKey: $0))
        })

        NSApp.setActivationPolicy(.regular)
        var manifest: [[String: Any]] = []
        for (appearanceName, appearance) in [("light", NSAppearance.Name.aqua),
                                             ("dark", NSAppearance.Name.darkAqua)] {
            NSApp.appearance = NSAppearance(named: appearance)
            for (order, scene) in scenes.enumerated() {
                UserDefaults.standard.set(Pane.overview.rawValue, forKey: PreferenceKey.selectedPane)
                UserDefaults.standard.set(false, forKey: PreferenceKey.advancedToolsEnabled)
                for (key, value) in scene.preferences {
                    UserDefaults.standard.set(value, forKey: key)
                }
                let model = AppModel()
                model.applySnapshotState(scene.state)
                let file = "\(scene.id)-\(appearanceName).png"
                let method = await capture(scene: scene, model: model,
                                           to: directory.appendingPathComponent(file))
                print("snapshot \(file): \(method)")
                manifest.append([
                    "order": order, "id": scene.id, "flow": scene.flow, "title": scene.title,
                    "note": scene.note, "appearance": appearanceName, "file": file,
                    "width": scene.size.width, "height": scene.size.height, "capture": method,
                ])
            }
        }

        for (key, value) in saved {
            if let value { UserDefaults.standard.set(value, forKey: key) }
            else { UserDefaults.standard.removeObject(forKey: key) }
        }
        let systemVersion = ProcessInfo.processInfo.operatingSystemVersionString
        let document: [String: Any] = ["macOS": systemVersion, "scenes": manifest]
        if let data = try? JSONSerialization.data(withJSONObject: document,
                                                  options: [.prettyPrinted, .sortedKeys]) {
            try? data.write(to: directory.appendingPathComponent("manifest.json"))
        }
        exit(0)
    }

    // MARK: Capture

    private static func capture(scene: Scene, model: AppModel, to url: URL) async -> String {
        let root = scene.content(model)
        let hosting = NSHostingController(rootView: root)
        hosting.sizingOptions = []
        let window: NSWindow
        switch scene.kind {
        case .window:
            hosting.sceneBridgingOptions = [.toolbars, .title]
            window = NSWindow(contentRect: NSRect(origin: .zero, size: scene.size),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable,
                                          .fullSizeContentView],
                              backing: .buffered, defer: false)
            window.title = "TetherKitNext"
            window.toolbarStyle = .unified
        case .panel:
            window = NSWindow(contentRect: NSRect(origin: .zero, size: scene.size),
                              styleMask: [.titled, .fullSizeContentView],
                              backing: .buffered, defer: false)
            window.titlebarAppearsTransparent = true
            window.titleVisibility = .hidden
            for button in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton] {
                window.standardWindowButton(button)?.isHidden = true
            }
        }
        window.isReleasedWhenClosed = false
        window.contentViewController = hosting
        window.setContentSize(scene.size)
        window.setFrameOrigin(NSPoint(x: 120, y: 120))
        activate(window)

        // Layout, first data, and entrance animations.
        try? await Task.sleep(for: .milliseconds(1800))
        // A launched-from-shell process is not always frontmost: make sure the
        // window is key, or it is captured with inactive (grey) chrome and tints.
        activate(window)
        try? await Task.sleep(for: .milliseconds(400))

        var method = "screencapture"
        if !screencapture(windowNumber: window.windowNumber, to: url) {
            method = drawInProcess(window: window, to: url) ? "cacheDisplay" : "failed"
        }
        window.orderOut(nil)
        window.close()
        return method
    }

    private static func activate(_ window: NSWindow) {
        NSRunningApplication.current.activate(options: [.activateAllWindows])
        NSApp.activate()
        window.makeKeyAndOrderFront(nil)
        window.makeMain()
        window.orderFrontRegardless()
    }

    private static func screencapture(windowNumber: Int, to url: URL) -> Bool {
        try? FileManager.default.removeItem(at: url)
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
        // -x silent, -o no shadow, -l one window.
        process.arguments = ["-x", "-o", "-l\(windowNumber)", url.path]
        do {
            try process.run()
            process.waitUntilExit()
        } catch {
            return false
        }
        let size = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int) ?? 0
        return process.terminationStatus == 0 && size > 0
    }

    private static func drawInProcess(window: NSWindow, to url: URL) -> Bool {
        guard let view = window.contentView?.superview ?? window.contentView,
              let representation = view.bitmapImageRepForCachingDisplay(in: view.bounds) else {
            return false
        }
        view.cacheDisplay(in: view.bounds, to: representation)
        guard let data = representation.representation(using: .png, properties: [:]) else {
            return false
        }
        return (try? data.write(to: url)) != nil
    }

    // MARK: Sample data

    private static let pixel = DeviceDescriptor(
        vendorID: 0x18D1, productID: 0x4EE4, busNumber: 20, deviceAddress: 3,
        manufacturer: "Google", product: "Pixel 8", serial: "", summary: "Bus 020 Device 003: 18d1:4ee4",
        usedAndroidQuirk: false)
    private static let galaxy = DeviceDescriptor(
        vendorID: 0x04E8, productID: 0x6863, busNumber: 20, deviceAddress: 5,
        manufacturer: "Samsung", product: "Galaxy S24", serial: "", summary: "Bus 020 Device 005: 04e8:6863",
        usedAndroidQuirk: false)
    private static let drone = DeviceDescriptor(
        vendorID: 0x2CA3, productID: 0x001F, busNumber: 20, deviceAddress: 7,
        manufacturer: "", product: "RC Controller", serial: "", summary: "Bus 020 Device 007: 2ca3:001f",
        usedAndroidQuirk: false)

    private static func session(_ state: RunState, device: DeviceDescriptor? = nil,
                                peer: String? = nil, failure: String = "") -> SessionStatus {
        let device = device ?? pixel
        let running = state == .running
        return SessionStatus(
            runState: state, rndisState: running ? .dataInitialized : .initializing,
            linkUp: running, paused: false,
            systemInterface: running ? "feth4012" : "", driverInterface: running ? "feth4013" : "",
            deviceMAC: running ? "2a:41:9c:07:5e:11" : "", mtu: running ? 1500 : 0,
            linkSpeedMbps: running ? 425 : 0,
            vendorDescription: device.manufacturer, deviceDescription: device.product,
            rxFrames: running ? 1_842_311 : 0, rxBytes: running ? 2_418_000_000 : 0, rxDropped: 0,
            txFrames: running ? 912_440 : 0, txBytes: running ? 318_000_000 : 0, txDropped: 0,
            rxQueueDepth: 0, linkKernelDrops: 0, txBackpressure: 0,
            monotonicNanos: 1, fatalMessage: failure, peerAddress: peer)
    }

    private static let internet = NetworkState(
        hasAddress: true, address: "10.181.42.17", netmask: "255.255.255.0",
        router: "10.181.42.1", dnsServers: ["10.181.42.1"], method: "DHCP",
        serviceState: "BOUND", hasDefaultRoute: true, isPrimaryDefaultRoute: true)

    private static let logs: [LogEntry] = {
        let start = Date().addingTimeInterval(-90)
        let lines: [(LogLevel, String, String)] = [
            (.info, "control", "Found RNDIS device Google Pixel 8 (18d1:4ee4) on bus 20, address 3"),
            (.info, "control", "RNDIS negotiation complete: version 1.0, MTU 1500, device aggregation limit 15800 bytes / 10 packets"),
            (.info, "control", "Created feth4012 (host) / feth4013 (driver)"),
            (.info, "bridge", "Data path running: 4 bulk OUT slots, 8 bulk IN transfers"),
            (.info, "helper", "DHCP lease on feth4012: 10.181.42.17/24, router 10.181.42.1"),
            (.warning, "usb", "bulk IN transfer timed out once; resubmitted"),
            (.info, "helper", "Network service promoted to the top of the service order"),
        ]
        return lines.enumerated().map { index, line in
            LogEntry(level: line.0, timestamp: start.addingTimeInterval(Double(index) * 6),
                     thread: line.1, message: line.2)
        }
    }()

    private static let windowSize = CGSize(width: Design.Window.defaultWidth,
                                           height: Design.Window.defaultHeight)

    private static func content(_ model: AppModel) -> AnyView {
        AnyView(ContentView(model: model)
            .frame(width: model.interfaceStyle == .simple && model.helperAvailability.isAvailable
                   ? SimpleView.windowSize.width : nil))
    }

    private static func simple(_ id: String, _ title: String, _ note: String,
                               _ state: UISnapshotState) -> Scene {
        var state = state
        state.style = .simple
        return Scene(id: id, flow: "simple", title: title, note: note, kind: .window,
                     size: SimpleView.windowSize, state: state, content: content)
    }

    private static func detailed(_ id: String, _ title: String, _ note: String,
                                 pane: Pane = .overview, advanced: Bool = false,
                                 _ state: UISnapshotState) -> Scene {
        var state = state
        state.style = .full
        return Scene(id: id, flow: "detailed", title: title, note: note, kind: .window,
                     size: windowSize,
                     preferences: [PreferenceKey.selectedPane: pane.rawValue,
                                   PreferenceKey.advancedToolsEnabled: advanced],
                     state: state, content: content)
    }

    private static var scenes: [Scene] {
        var running = UISnapshotState()
        running.devices = [pixel]
        running.status = session(.running)
        running.network = internet
        running.rates = (down: 186_000_000, up: 24_000_000)
        running.connectedFor = 754
        running.logs = logs

        var local = UISnapshotState()
        local.devices = [drone]
        local.status = session(.running, device: drone, peer: "192.168.42.1")
        local.rates = (down: 3_200_000, up: 420_000)
        local.connectedFor = 75

        var failed = UISnapshotState()
        failed.devices = []
        failed.failureMessage = "bulk IN transfer failed: [libusb: LIBUSB_ERROR_NO_DEVICE(-4)]"

        var ready = UISnapshotState()
        ready.devices = [pixel]

        var supported = ready
        supported.support = .standing

        return [
            // Shared start
            Scene(id: "01-setup", flow: "start", title: "Setup assistant",
                  note: "First launch: the background component must be enabled before anything else.",
                  kind: .window, size: windowSize,
                  state: UISnapshotState(helper: .missing(reason: "not registered"), style: nil),
                  content: content),
            Scene(id: "02-setup-approval", flow: "start", title: "Setup: approve in System Settings",
                  note: "Shown when macOS asks the user to allow the background component.",
                  kind: .window, size: windowSize,
                  state: UISnapshotState(helper: .missing(reason: "approval"), needsApproval: true,
                                         style: nil),
                  content: content),
            Scene(id: "03-choose-layout", flow: "start", title: "Choose your look",
                  note: "Right after setup, new installs pick a layout; Simple is preselected.",
                  kind: .window, size: windowSize, state: UISnapshotState(style: nil),
                  content: content),

            // Simple
            simple("10-simple-no-device", "No device",
                   "Plug-in hint; the button is dimmed.", UISnapshotState()),
            simple("11-simple-ready", "Device ready", "One device found: one click to connect.", ready),
            simple("12-simple-two-devices", "Two devices",
                   "The device chip becomes a menu to pick one.",
                   UISnapshotState(devices: [pixel, galaxy], selectedDeviceID: pixel.id)),
            simple("13-simple-connecting", "Connecting", "Pulsing ring while the session starts.",
                   UISnapshotState(devices: [pixel], status: session(.starting))),
            simple("14-simple-connected", "Connected",
                   "Green button; speeds, last-minute sparkline and session time in the panel.", running),
            simple("15-simple-local-device", "Local device without an address",
                   "A drone controller with no DHCP: one click applies a session-only address.", local),
            simple("16-simple-failure", "Connection ended",
                   "Plain-language cause with Dismiss; details on hover.", failed),
            simple("17-simple-auto-connect-waiting", "Auto-connect holding back",
                   "A phone is plugged in, but this Mac is on Wi-Fi, so it does not connect by itself.",
                   UISnapshotState(devices: [pixel], autoConnectEnabled: true,
                                   autoConnectWaiting: true)),
            Scene(id: "18-simple-settings", flow: "simple", title: "Gear: settings sheet",
                  note: "Layout, auto-connect, language, updates, and a way to all settings.",
                  kind: .panel, size: CGSize(width: 360, height: 520),
                  state: UISnapshotState(devices: [pixel], updateVersion: "1.4.0"),
                  content: { model in
                      AnyView(SimpleSettingsSheet(model: model, requestHelperUpdate: {}))
                  }),
            Scene(id: "18b-simple-all-settings", flow: "simple", title: "All Settings… window",
                  note: "Every page of the detailed layout as tabs, without leaving the simple layout.",
                  kind: .panel, size: CGSize(width: 720, height: 640), state: running,
                  content: { model in AnyView(SettingsWindowRoot(model: model)) }),
            simple("19-simple-after-update", "After an update",
                   "One dismissible support line, shown after every update.",
                   UISnapshotState(devices: [pixel], support: .afterUpdate(version: "1.3.0"))),

            // Detailed
            Scene(id: "20-announcement", flow: "detailed", title: "Announcement (updated installs)",
                  note: "Shown once to users updating from a version without layouts; they keep the detailed view.",
                  kind: .panel, size: CGSize(width: 520, height: 470),
                  state: UISnapshotState(style: .full, announcementPending: true),
                  content: { model in AnyView(LayoutAnnouncementSheet(model: model)) }),
            detailed("21-detailed-no-device", "Overview: no device", "Waiting for a device.",
                     UISnapshotState()),
            detailed("22-detailed-ready", "Overview: device ready", "Device found, not connected.", ready),
            detailed("23-detailed-connected", "Overview: connected",
                     "Status, live chart, address.", running),
            detailed("24-detailed-local-device", "Overview: local device",
                     "Explains a link without internet and offers a session-only address.", local),
            detailed("25-detailed-failure", "Overview: connection ended",
                     "Failure banner with Dismiss.", failed),
            detailed("25-detailed-support", "Overview: support card",
                     "Small card at the bottom once the app has connected; the ✕ hides it until the next "
                         + "update.",
                     supported),
            detailed("26-detailed-device", "Device page", "Device choice and advanced options.",
                     pane: .device, running),
            detailed("27-detailed-network", "Network page", "DHCP or static IP, DNS, route all traffic.",
                     pane: .network, running),
            detailed("28-detailed-activity", "Activity page", "Live log.", pane: .activity, running),
            detailed("29-detailed-settings", "Settings page",
                     "Background component, layout, general, updates.", pane: .settings, running),
            detailed("30-detailed-interfaces", "Advanced: Interfaces",
                     "Opt-in advanced tools (shows the runner's own interfaces).",
                     pane: .interfaces, advanced: true, running),
            Scene(id: "31-menu-bar-panel", flow: "detailed", title: "Menu bar panel",
                  note: "Same in both layouts: status, speeds, connect/disconnect.",
                  kind: .panel, size: CGSize(width: 280, height: 330), state: running,
                  content: { model in AnyView(MenuBarPanel(model: model)) }),
        ]
    }
}
#endif
