import Foundation
import TetherKitNextIPC

/// The instantaneous rate obtained from one sample.
struct ThroughputSample: Identifiable, Equatable {
    let id = UUID()
    let timestamp: Date
    let receiveBitsPerSecond: Double
    let transmitBitsPerSecond: Double
    let receivePacketsPerSecond: Double
    let transmitPacketsPerSecond: Double

    static let zero = ThroughputSample(timestamp: .distantPast, receiveBitsPerSecond: 0,
                                       transmitBitsPerSecond: 0, receivePacketsPerSecond: 0,
                                       transmitPacketsPerSecond: 0)
}

/// Consecutive repeated logs are folded into one.
///
/// Periodic paths (such as device enumeration every 2 seconds) would otherwise fill the whole column with
/// the same sentence and drown the informative lines. The id comes from the first entry; repeats only update
/// the count and timestamp, so the row keeps its identity and the list need not rebuild it.
struct CollapsedLogEntry: Identifiable {
    let first: LogEntry
    private(set) var latest: LogEntry
    private(set) var count: Int = 1

    init(_ entry: LogEntry) {
        first = entry
        latest = entry
    }

    var id: UUID { first.id }

    /// Only entries identical apart from the timestamp count as repeats: messages that carry changing values
    /// (addresses, counts) stay on separate lines.
    func matches(_ entry: LogEntry) -> Bool {
        entry.level == first.level && entry.thread == first.thread
            && entry.message == first.message
    }

    mutating func absorb(_ entry: LogEntry) {
        latest = entry
        count += 1
    }
}

/// The reachability of the helper. The UI uses it to choose between the setup steps and normal operation.
enum HelperAvailability: Equatable {
    case unknown
    case available(version: String)
    case missing(reason: String)
    /// The installed helper speaks a different XPC protocol revision than this app.
    ///
    /// A separate state rather than part of `missing`: the setup page must tell "not registered" apart from
    /// "registered but incompatible".
    case outdated(installed: Int, expected: Int)

    var isAvailable: Bool {
        if case .available = self { return true }
        return false
    }
}

/// The running background component differs in version or build from the one this app bundles.
///
/// After the app is replaced the daemon keeps running the old binary until it is restarted. The protocol is
/// still compatible, so the app keeps working and offers "Restart background component". This differs from
/// `HelperAvailability.outdated`, where the protocol itself does not match and further calls would hang or
/// crash, so the UI stops at the setup page.
struct HelperVersionMismatch: Equatable {
    /// The running component's version, e.g. `"0.1.3"`.
    let installed: String
    /// The version this app bundles, which the restart brings in.
    let expected: String
}

/// The result of a manual "check for updates", driving a popup.
enum UpdateCheckResult: Equatable {
    case upToDate(current: String)
    case updateAvailable(UpdateChecker.Release)
    case failed(String)
    /// A development build (the bare executable from `swift run`) has no version number to compare.
    case unavailable
}
