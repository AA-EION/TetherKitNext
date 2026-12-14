import AppKit
import SwiftUI
import TetherKitNextIPC
import TetherKitNextUIModel

/// The settings window of the simple layout ("All Settings…" in the gear sheet).
///
/// Wanting more options is not wanting another layout, so the simple window stays as it is and this window offers
/// every page of the detailed layout except the overview, as tabs (`Pane.settingsWindowPanes`). The pages are the
/// same views the detailed sidebar shows (`PaneContent`), so both layouts always offer the same options.
///
/// Created when opened and released when closed: a closed window keeps no SwiftUI tree (AGENTS.md pitfall 52).
/// While open it counts as a visible window for polling and presents the app's alerts.
@MainActor
final class SettingsWindowController: NSObject, NSWindowDelegate {
    private static var current: SettingsWindowController?

    private static let autosaveName = "TetherKitNextSettingsWindow"
    nonisolated static let selectedPaneKey = "settingsWindowPane"
    private static let defaultSize = NSSize(width: 720, height: 640)
    private static let minimumSize = NSSize(width: 640, height: 480)

    private let model: AppModel
    private let window: NSWindow

    /// Opens the window (on `pane`, or the tab used last), or brings it forward when it is already open.
    static func show(model: AppModel, pane: Pane? = nil) {
        if let pane {
            UserDefaults.standard.set(pane.rawValue, forKey: selectedPaneKey)
        }
        let controller = current ?? SettingsWindowController(model: model)
        current = controller
        controller.present()
    }

    private init(model: AppModel) {
        self.model = model
        let hosting = NSHostingController(rootView: SettingsWindowRoot(model: model))
        // Only the minimum size reaches the window; pages differ in height, and switching tabs must not resize it.
        hosting.sizingOptions = [.minSize]
        hosting.sceneBridgingOptions = [.title]
        window = NSWindow(
            contentRect: NSRect(origin: .zero, size: Self.defaultSize),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false)
        window.isReleasedWhenClosed = false
        window.contentMinSize = Self.minimumSize
        window.contentViewController = hosting
        window.setContentSize(Self.defaultSize)
        window.center()
        window.setFrameAutosaveName(Self.autosaveName)
        super.init()
        window.delegate = self
    }

    private func present() {
        model.settingsWindowDidOpen()
        // In menu-bar-only mode the app has no Dock icon; a window brings it back (AppDelegate does the same on the
        // window notifications, this only avoids a flash of the window behind other apps).
        if NSApp.activationPolicy() != .regular {
            NSApp.setActivationPolicy(.regular)
        }
        if window.isMiniaturized {
            window.deminiaturize(nil)
        }
        window.makeKeyAndOrderFront(nil)
        NSApp.activate()
    }

    func windowWillClose(_ notification: Notification) {
        model.settingsWindowDidClose()
        window.contentViewController = nil
        Self.current = nil
    }
}

/// Tabs of the settings window: the same pages as the detailed sidebar (see `SettingsWindowController`).
struct SettingsWindowRoot: View {
    var model: AppModel

    @AppStorage(PreferenceKey.advancedToolsEnabled) private var advancedToolsEnabled = false
    @AppStorage(SettingsWindowController.selectedPaneKey) private var storedPane = Pane.settings.rawValue
    @State private var confirmingHelperUninstall = false
    @State private var confirmingHelperUpdate = false

    private var panes: [Pane] { Pane.settingsWindowPanes(advancedToolsEnabled: advancedToolsEnabled) }

    /// A stored tab that no longer exists (advanced tools turned off) falls back to Settings.
    private var selection: Binding<Pane> {
        Binding(
            get: { Pane(rawValue: storedPane).flatMap { panes.contains($0) ? $0 : nil } ?? .settings },
            set: { storedPane = $0.rawValue })
    }

    var body: some View {
        TabView(selection: selection) {
            ForEach(panes) { pane in
                PaneContent(model: model, pane: pane, select: { selection.wrappedValue = $0 },
                            requestHelperUpdate: requestHelperUpdate,
                            requestHelperUninstall: { confirmingHelperUninstall = true })
                    .tabItem { Label(pane.title, systemImage: pane.symbol) }
                    .tag(pane)
            }
        }
        .padding(.top, Design.Spacing.small)
        .navigationTitle(selection.wrappedValue.title)
        .appAlerts(model: model, isPresenter: true)
        .helperConfirmations(model: model, confirmingUninstall: $confirmingHelperUninstall,
                             confirmingUpdate: $confirmingHelperUpdate)
        // Rebuild on a language switch (SwiftUI cannot see the global string table change;
        // docs/GUI-ARCHITECTURE.md).
        .id(model.languageRevision)
    }

    private func requestHelperUpdate() {
        model.requestHelperUpdate { confirmingHelperUpdate = true }
    }
}
