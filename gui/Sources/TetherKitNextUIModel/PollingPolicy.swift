import Foundation

/// How often the app talks to the background component, and which parts of a poll are due.
///
/// The menu bar item shows live rates, so polling continues after the main window closes. In that state only the
/// rate needs to be fresh: the version check, the log feed and the network readback can run every few seconds, and
/// the rate once per second is enough for a status item. Each poll is an XPC round trip per item and an update of
/// every view that reads the model, so this is what keeps the app's idle CPU low.
public enum PollingPolicy {
    /// What the app currently shows.
    public struct Context: Equatable, Sendable {
        /// The main window is on screen (not closed, not minimized).
        public var windowVisible: Bool
        /// The menu bar panel is open.
        public var menuPanelVisible: Bool
        /// A session is running, starting or stopping.
        public var sessionActive: Bool
        /// The menu bar item shows live rates.
        public var menuBarShowsSpeed: Bool

        public init(windowVisible: Bool, menuPanelVisible: Bool, sessionActive: Bool, menuBarShowsSpeed: Bool) {
            self.windowVisible = windowVisible
            self.menuPanelVisible = menuPanelVisible
            self.sessionActive = sessionActive
            self.menuBarShowsSpeed = menuBarShowsSpeed
        }

        /// Someone is looking at a surface that shows details.
        public var isForeground: Bool { windowVisible || menuPanelVisible }
    }

    /// The parts of a poll that may be skipped in the background.
    public enum Work: CaseIterable, Sendable {
        /// Daemon version and protocol revision (detects a restarted or replaced daemon).
        case helperVersion
        /// The log and notice feed. The daemon buffers it, so draining less often loses nothing.
        case feed
        /// The interface's addresses, router and DNS.
        case network
    }

    /// The delay between two polls.
    public static func interval(_ context: Context) -> Duration {
        if context.isForeground { return .milliseconds(500) }
        if context.sessionActive && context.menuBarShowsSpeed { return .seconds(1) }
        return .seconds(2)
    }

    /// The minimum time between two runs of `work`; 0 means every poll.
    public static func spacing(for work: Work, _ context: Context) -> TimeInterval {
        if context.isForeground { return 0 }
        switch work {
        case .helperVersion: return 10
        case .feed, .network: return 5
        }
    }

    /// Whether `work` is due, given when it last ran (monotonic seconds; nil = never).
    public static func isDue(_ work: Work, lastRun: TimeInterval?, now: TimeInterval, _ context: Context) -> Bool {
        guard let lastRun else { return true }
        return now - lastRun >= spacing(for: work, context)
    }
}
