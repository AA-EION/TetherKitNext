import AppKit
import SwiftUI
import TetherKitNextIPC
import TetherKitNextUIModel

/// Owns the main window as a plain AppKit `NSWindow`.
///
/// Why not a SwiftUI `Window` scene (AGENTS.md pitfall 29): with a `MenuBarExtra` alongside, SwiftUI recreates
/// a closed `Window` scene whenever the windowless app is activated, which clicking the menu bar item does,
/// and dismissing the resurrected window after the fact still let it flash. With no window scene SwiftUI has
/// nothing to resurrect. Presentation also becomes deterministic: the window exists from
/// `applicationDidFinishLaunching`, also for bare `swift run` binaries, and `applicationShouldHandleReopen`
/// (Dock / Finder double-click in menu-bar-only mode) reaches us. SwiftUI still renders everything inside an
/// `NSHostingController` with toolbar and title bridging, so `.toolbar` / `.navigationTitle` in ContentView
/// keep working.
///
/// Closing: `isReleasedWhenClosed = false`, so the red button, File ▸ Close (⌘W) and `close()` only order the
/// window out. The SwiftUI view tree is dropped while the window is closed (AppModel.showsWindowContent, AGENTS.md
/// pitfall 52) and rebuilt by `present()`; AppDelegate's window notifications drop the app to the `.accessory` policy
/// (menu-bar-only mode).
///
/// Size stability: `sizingOptions = [.minSize]` makes the hosting controller push only the content's minimum
/// size into the window. By default it also publishes the preferred (intrinsic) size, and pages differ in
/// intrinsic height, so switching pages would resize the window, which macOS 26 animates in step with the
/// content change. It is set before the controller becomes the window's content, so the first layout already
/// uses it.
@MainActor
final class MainWindowController: NSObject, NSWindowDelegate {
    /// Set once at launch by AppDelegate; nil only before that.
    private(set) static var shared: MainWindowController?

    private let model: AppModel
    private let window: NSWindow

    /// Frame autosave name: the window reopens where the user left it.
    private static let autosaveName = "TetherKitNextMainWindow"

    static func install(model: AppModel) -> MainWindowController {
        if let shared { return shared }
        let controller = MainWindowController(model: model)
        shared = controller
        return controller
    }

    private init(model: AppModel) {
        self.model = model

        let hosting = NSHostingController(rootView: MainWindowRoot(model: model))
        hosting.sizingOptions = [.minSize]
        hosting.sceneBridgingOptions = [.toolbars, .title]

        window = NSWindow(
            contentRect: NSRect(x: 0, y: 0,
                                width: Design.Window.defaultWidth,
                                height: Design.Window.defaultHeight),
            styleMask: [.titled, .closable, .miniaturizable, .resizable,
                        .fullSizeContentView],
            backing: .buffered,
            defer: false)
        window.title = "TetherKitNext"
        window.toolbarStyle = .unified
        window.isReleasedWhenClosed = false
        window.contentMinSize = NSSize(width: Design.Window.minWidth,
                                       height: Design.Window.minHeight)
        window.contentViewController = hosting
        // contentViewController adopts the controller's view size; put the design size back before restoring any
        // saved frame.
        window.setContentSize(NSSize(width: Design.Window.defaultWidth,
                                     height: Design.Window.defaultHeight))
        window.center()
        window.setFrameAutosaveName(Self.autosaveName)

        super.init()
        window.delegate = self
    }

    var isVisible: Bool { window.isVisible || window.isMiniaturized }

    // MARK: Layout

    /// Whether the window is currently sized for the simple layout.
    private var isCompact = false
    private static let fullFrameKey = "MainWindowFullFrame"

    /// Resizes the window for a layout: the simple view is a small, fixed window; the detailed view gets back its
    /// last frame (remembered across launches) or the default size. The top-left corner stays put.
    func applyLayout(compact: Bool, animate: Bool) {
        guard compact != isCompact else { return }
        isCompact = compact
        if compact {
            // Only a detailed-sized frame is worth remembering. After a relaunch in the simple layout the autosaved
            // frame is the small one, and saving it would replace the detailed frame from the earlier session.
            if window.frame.width >= Design.Window.minWidth, window.frame.height >= Design.Window.minHeight {
                UserDefaults.standard.set(NSStringFromRect(window.frame), forKey: Self.fullFrameKey)
            }
            window.styleMask.remove(.resizable)
            // A light window: transparent title bar without a separator, showing the app name and the gear
            // (SimpleView's title and toolbar item); the content starts right below it.
            window.titlebarAppearsTransparent = true
            window.titleVisibility = .visible
            window.titlebarSeparatorStyle = .none
            window.contentMinSize = SimpleView.windowSize
            let size = window.frameRect(forContentRect: NSRect(origin: .zero,
                                                               size: SimpleView.windowSize)).size
            var frame = window.frame
            frame.origin.y += frame.height - size.height
            frame.size = size
            window.setFrame(frame, display: true, animate: animate)
        } else {
            window.styleMask.insert(.resizable)
            window.titlebarAppearsTransparent = false
            window.titleVisibility = .visible
            window.titlebarSeparatorStyle = .automatic
            window.contentMinSize = NSSize(width: Design.Window.minWidth,
                                           height: Design.Window.minHeight)
            var frame = UserDefaults.standard.string(forKey: Self.fullFrameKey)
                .map(NSRectFromString) ?? .zero
            if frame.width < Design.Window.minWidth || frame.height < Design.Window.minHeight {
                let size = window.frameRect(forContentRect: NSRect(
                    x: 0, y: 0, width: Design.Window.defaultWidth,
                    height: Design.Window.defaultHeight)).size
                frame = NSRect(x: window.frame.minX, y: window.frame.maxY - size.height,
                               width: size.width, height: size.height)
            }
            // Keep it on a screen (the saved frame may be from another display setup).
            if let visible = (window.screen ?? NSScreen.main)?.visibleFrame,
               !visible.intersects(frame) {
                frame.origin = NSPoint(x: visible.midX - frame.width / 2,
                                       y: visible.midY - frame.height / 2)
            }
            window.setFrame(frame, display: true, animate: animate)
        }
    }

    /// Shows the window and brings the app forward. Idempotent: safe from launch, the menu bar panel, and Dock /
    /// Finder reopen alike.
    func present() {
        model.mainWindowWillShow()
        if NSApp.activationPolicy() != .regular {
            NSApp.setActivationPolicy(.regular)
        }
        if window.isMiniaturized {
            window.deminiaturize(nil)
        }
        window.makeKeyAndOrderFront(nil)
        NSApp.activate()
    }

    /// File ▸ Close (⌘W). A minimized main window is never key, so `NSApp.keyWindow?.performClose` alone would do
    /// nothing for it; fall back to closing the main window when nothing else is key.
    func closeFrontWindow() {
        if let key = NSApp.keyWindow {
            key.performClose(nil)
        } else if window.isMiniaturized {
            window.close()
        }
    }

    // MARK: NSWindowDelegate

    func windowDidBecomeKey(_ notification: Notification) {
        model.windowDidAppear()
    }

    func windowWillClose(_ notification: Notification) {
        model.mainWindowDidClose()
    }

    func windowDidMiniaturize(_ notification: Notification) {
        model.windowDidDisappear()
    }

    func windowDidDeminiaturize(_ notification: Notification) {
        model.windowDidAppear()
    }
}

/// The SwiftUI content of the main window.
private struct MainWindowRoot: View {
    var model: AppModel

    var body: some View {
        let compact = model.interfaceStyle == .simple && model.helperAvailability.isAvailable
        ZStack {
            // A closed window keeps no view tree (AppModel.showsWindowContent): hidden SwiftUI views still re-run
            // layout on every poll.
            if model.showsWindowContent {
                ContentView(model: model)
            }
        }
        .frame(minWidth: compact ? SimpleView.windowSize.width : Design.Window.minWidth,
               minHeight: compact ? SimpleView.minimumContentHeight : Design.Window.minHeight)
        .onAppear {
            MainWindowController.shared?.applyLayout(compact: compact, animate: false)
        }
        .onChange(of: compact) { _, compact in
            MainWindowController.shared?.applyLayout(compact: compact, animate: true)
        }
        // Rebuild on a language switch (SwiftUI cannot see the global string table change;
        // docs/GUI-ARCHITECTURE.md).
        .id(model.languageRevision)
    }
}
