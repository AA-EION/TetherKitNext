import Foundation
import Network

/// Whether this Mac already has a Wi-Fi or Ethernet connection, for the
/// auto-connect rule "never take over a Mac that is already online"
/// (`AutoConnectPolicy`).
///
/// Uses the system's own path evaluation (NWPathMonitor): a path is
/// "satisfied" when macOS considers it usable, and only Wi-Fi and wired
/// Ethernet interfaces count. Our own `feth` interfaces are excluded by name
/// (they are Ethernet to the system). Another phone tethered over USB or a
/// Thunderbolt Ethernet adapter count as Ethernet, which errs on the safe side.
@MainActor
final class NetworkPathWatcher {
    /// nil until the first reading arrives (treated as "online": no auto-connect).
    private(set) var hasOtherNetwork: Bool?

    private let monitor = NWPathMonitor()
    private var started = false

    func start() {
        guard !started else { return }
        started = true
        monitor.pathUpdateHandler = { [weak self] path in
            let online = Self.hasOtherNetwork(path)
            Task { @MainActor in self?.hasOtherNetwork = online }
        }
        monitor.start(queue: DispatchQueue(label: "com.tetherkitnext.app.network-path"))
    }

    nonisolated static func hasOtherNetwork(_ path: NWPath) -> Bool {
        guard path.status == .satisfied else { return false }
        return path.availableInterfaces.contains { interface in
            (interface.type == .wifi || interface.type == .wiredEthernet)
                && !interface.name.hasPrefix("feth")
        }
    }
}
