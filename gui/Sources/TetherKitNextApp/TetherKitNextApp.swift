import AppKit
import SwiftUI
import TetherKitNextIPC
import TetherKitNextUIModel

/// TetherKitNext's GUI entry point.
///
/// The app runs as the logged-in user with no privileges; everything that needs root (feth, BPF, IP
/// configuration) is done by the SMAppService daemon over XPC. See docs/GUI-ARCHITECTURE.md.
///
/// Menu-bar-only mode: closing the main window does not quit. The app drops to the `.accessory` activation
/// policy (no Dock icon, no app menu) and lives on as the menu bar item with live rates. Sessions run in the
/// daemon anyway; the app is only a window onto them. Reopening the window from the menu bar item brings the
/// Dock icon back. Polling keeps going (the menu bar needs it) at the background pace of `PollingPolicy`, and
/// the closed window keeps no view tree (`AppModel.showsWindowContent`).
@main
struct TetherKitNextApplication: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate

    var body: some Scene {
        // No Window scene: the main window is an AppKit NSWindow owned by MainWindowController (see there for why).
        // The menu bar extra is the only SwiftUI scene; app-wide commands attach to it.
        MenuBarExtra {
            MenuBarPanel(model: appDelegate.model)
        } label: {
            MenuBarLabel(model: appDelegate.model)
        }
        .menuBarExtraStyle(.window)
        .commands {
            CommandGroup(replacing: .newItem) {}
            // Without a Window scene SwiftUI provides no File ▸ Close; ⌘W hides the window like the red button
            // (menu-bar-only mode).
            CommandGroup(after: .newItem) { CloseWindowMenuItem(model: appDelegate.model) }
            CommandGroup(replacing: .appInfo) { AboutMenuItem(model: appDelegate.model) }
            CommandGroup(after: .appInfo) { AppMenuItems(model: appDelegate.model) }
            CommandGroup(replacing: .appSettings) { SettingsMenuItem(model: appDelegate.model) }
            CommandGroup(before: .toolbar) { LayoutMenuItem(model: appDelegate.model) }
        }
    }
}

/// Keeps the Dock icon in sync with the main window.
///
/// The activation policy is derived from AppKit window notifications, not SwiftUI's `onDisappear`, which does
/// not fire reliably when a window is closed and would leave the Dock icon behind (AGENTS.md pitfall 19).
/// Any visible, non-panel window gives `.regular`; none gives `.accessory`.
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    /// The single app model, shared by the main window and the menu bar extra. Owned here (not by the App struct)
    /// because the AppKit-owned main window is created from `applicationDidFinishLaunching`.
    let model = AppModel()
    private var observers: [NSObjectProtocol] = []

    /// Whether macOS started the app as a login item ("Open at login" in Settings).
    /// Read in applicationWillFinishLaunching, while the launch Apple event is current.
    private var launchedAsLoginItem = false

    func applicationWillFinishLaunching(_ notification: Notification) {
        // The 'oapp' event of a login-item launch carries keyAEPropData = keyAELaunchedAsLogInItem.
        // Four-char codes spelled out to avoid importing Carbon for three constants.
        let openApplication: AEEventID = 0x6F61_7070  // 'oapp' kAEOpenApplication
        let propertyData: AEKeyword = 0x7072_6474     // 'prdt' keyAEPropData
        let loginItem: OSType = 0x6C67_6974           // 'lgit' keyAELaunchedAsLogInItem
        if let event = NSAppleEventManager.shared().currentAppleEvent,
           event.eventID == openApplication,
           event.paramDescriptor(forKeyword: propertyData)?.enumCodeValue == loginItem {
            launchedAsLoginItem = true
        }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        #if DEBUG
        // CI: render every screen to PNG and exit (UISnapshotRenderer). The model is never started, so no daemon,
        // USB or network access happens.
        if let directory = UISnapshotRenderer.outputDirectory {
            Task { await UISnapshotRenderer.run(to: directory) }
            return
        }
        #endif
        model.start()
        let windowController = MainWindowController.install(model: model)
        if launchedAsLoginItem {
            // Start quietly in the menu bar; the window is one click away.
            NSApp.setActivationPolicy(.accessory)
            model.mainWindowDidClose()
        } else {
            windowController.present()
        }

        let center = NotificationCenter.default
        for name in [NSWindow.willCloseNotification, NSWindow.didBecomeKeyNotification,
                     NSWindow.didMiniaturizeNotification, NSWindow.didDeminiaturizeNotification] {
            observers.append(center.addObserver(forName: name, object: nil,
                                                queue: .main) { notification in
                let window = notification.object as? NSWindow
                let closing = notification.name == NSWindow.willCloseNotification
                MainActor.assumeIsolated {
                    AppDelegate.updateActivationPolicy(excluding: closing ? window : nil)
                }
            })
        }
    }

    /// Menu bar item stays; closing the last window must not quit the app.
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }

    /// Dock icon click or Finder double-click while the app is running. The main window is AppKit-owned, so
    /// reopen events arrive here; reopen the window instead of doing nothing (menu-bar-only mode has no Dock
    /// icon, but a Finder double-click still lands here).
    func applicationShouldHandleReopen(_ sender: NSApplication,
                                       hasVisibleWindows flag: Bool) -> Bool {
        if !(MainWindowController.shared?.isVisible ?? true) {
            MainWindowController.shared?.present()
        }
        return true
    }

    static func updateActivationPolicy(excluding closing: NSWindow? = nil) {
        let hasAppWindow = NSApp.windows.contains { window in
            window !== closing && isAppWindow(window)
                && (window.isVisible || window.isMiniaturized)
        }
        let policy: NSApplication.ActivationPolicy = hasAppWindow ? .regular : .accessory
        guard NSApp.activationPolicy() != policy else { return }
        NSApp.setActivationPolicy(policy)
        if policy == .regular {
            NSApp.activate()
        }
    }

    /// Real document-style windows, as opposed to the menu bar extra's panel, the status item itself, popovers
    /// and alerts' sheets.
    private static func isAppWindow(_ window: NSWindow) -> Bool {
        !(window is NSPanel) && window.canBecomeMain
            && window.styleMask.contains(.titled)
    }
}

/// "About TetherKitNext", replaced so the panel carries the vendor credit and a link to its website.
private struct AboutMenuItem: View {
    var model: AppModel

    var body: some View {
        let _ = model.languageRevision
        Button(L(.aboutApp)) { Vendor.showAboutPanel() }
    }
}

private struct AppMenuItems: View {
    var model: AppModel

    var body: some View {
        // Read the revision so the whole group re-renders on a language switch (see docs/GUI-ARCHITECTURE.md,
        // SwiftUI and global lookup tables).
        let _ = model.languageRevision

        Button(L(.menuCheckForUpdates)) {
            Task { await model.checkForUpdates() }
        }
        LanguageMenu(model: model)
    }
}

/// "Settings…" (⌘,): the Settings page of the detailed layout, or the settings window of the simple one. Disabled
/// until setup is done and a layout is chosen, because neither exists before that.
private struct SettingsMenuItem: View {
    var model: AppModel

    var body: some View {
        let _ = model.languageRevision
        Button(L(.menuSettings)) {
            switch model.interfaceStyle {
            case .simple:
                SettingsWindowController.show(model: model, pane: .settings)
            case .full:
                UserDefaults.standard.set(Pane.settings.rawValue, forKey: PreferenceKey.selectedPane)
                MainWindowController.shared?.present()
            case nil:
                break
            }
        }
        .keyboardShortcut(",")
        .disabled(model.interfaceStyle == nil || !model.helperAvailability.isAvailable)
    }
}

struct LanguageMenu: View {
    var model: AppModel

    var body: some View {
        Menu(L(.languageMenuTitle)) {
            LanguagePicker(model: model)
                .pickerStyle(.inline)
                .labelsHidden()
        }
    }
}

struct LanguagePicker: View {
    var model: AppModel

    var body: some View {
        Picker(L(.languageLabel), selection: Bindable(model).languagePreference) {
            Text(L(.languageSystem)).tag(LanguagePreference.system)
            Text(L(.languageEnglish)).tag(LanguagePreference.english)
            Text(L(.languageSpanish)).tag(LanguagePreference.spanish)
            Text(L(.languageChinese)).tag(LanguagePreference.chinese)
            Text(L(.languageJapanese)).tag(LanguagePreference.japanese)
            Text(L(.languageGerman)).tag(LanguagePreference.german)
            Text(L(.languageKorean)).tag(LanguagePreference.korean)
        }
    }
}

/// View ▸ Use Simple View / Use Detailed View (⇧⌘L). Hidden until a layout has been chosen (setup assistant
/// and chooser come first).
private struct LayoutMenuItem: View {
    var model: AppModel

    var body: some View {
        let _ = model.languageRevision
        if let style = model.interfaceStyle, model.helperAvailability.isAvailable {
            Button(L(style == .simple ? .menuUseFullView : .menuUseSimpleView)) {
                model.setInterfaceStyle(style == .simple ? .full : .simple)
                MainWindowController.shared?.present()
            }
            .keyboardShortcut("l", modifiers: [.command, .shift])
        }
    }
}

/// File ▸ Close (⌘W).
private struct CloseWindowMenuItem: View {
    var model: AppModel

    var body: some View {
        let _ = model.languageRevision
        Button(L(.closeWindow)) { MainWindowController.shared?.closeFrontWindow() }
            .keyboardShortcut("w")
    }
}
