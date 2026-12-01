import Foundation

/// When "Connect automatically" may start a session by itself.
///
/// The rules exist so that plugging in a phone never takes over a Mac that is
/// already online:
///
/// 1. **Only on arrival.** A device triggers once per plug-in. If the user
///    disconnects, it stays disconnected until it is unplugged and plugged in
///    again (or the app restarts). A failed or cancelled attempt counts too, so
///    there is no retry loop and no repeated Touch ID prompts.
/// 2. **Never with another network.** If the Mac has Wi-Fi or Ethernet (other
///    than our own interfaces), nothing happens. The device waits instead.
/// 3. **Failover only when the loss is stable.** If that other network goes
///    away while the device is still plugged in, the device is connected only
///    after the Mac has been without it for `offlineGracePeriod`, so Wi-Fi
///    roaming or a short drop never triggers it. An unknown network state
///    (before the first reading) counts as "has a network".
/// 4. **Only when idle.** Not while a session runs, starts or stops, or while
///    another action is in progress.
public struct AutoConnectPolicy: Sendable {
    /// How long the Mac must have had no other network before a waiting
    /// device is connected.
    public static let offlineGracePeriod: TimeInterval = 10

    /// Devices present at the previous evaluation.
    private var present: Set<String> = []
    /// Devices already tried (or skipped by the user) during this plug-in.
    private var handled: Set<String> = []
    /// Since when the Mac has had no other network; nil while it has one.
    private var offlineSince: TimeInterval?

    public init() {}

    public struct Inputs: Sendable {
        public var enabled: Bool
        /// Present devices in display order (`DeviceDescriptor.id`).
        public var deviceIDs: [String]
        /// The device the user selected, if any.
        public var preferredDeviceID: String?
        /// Idle: daemon reachable, no session starting/running/stopping, no action in progress.
        public var idle: Bool
        /// true / false once known; nil before the first reading.
        public var hasOtherNetwork: Bool?
        /// Monotonic seconds.
        public var now: TimeInterval

        public init(enabled: Bool, deviceIDs: [String], preferredDeviceID: String?,
                    idle: Bool, hasOtherNetwork: Bool?, now: TimeInterval) {
            self.enabled = enabled
            self.deviceIDs = deviceIDs
            self.preferredDeviceID = preferredDeviceID
            self.idle = idle
            self.hasOtherNetwork = hasOtherNetwork
            self.now = now
        }
    }

    public enum Decision: Equatable, Sendable {
        case none
        /// Start a session with this device. The device is marked handled.
        case connect(deviceID: String)
        /// A device is waiting because the Mac already has Wi-Fi or Ethernet.
        case waitingForOtherNetwork
    }

    /// Marks every present device as handled, e.g. when the user disconnects
    /// or a session is running: none of them may trigger until re-plugged.
    public mutating func markAllHandled() {
        handled.formUnion(present)
    }

    public mutating func evaluate(_ inputs: Inputs) -> Decision {
        let current = Set(inputs.deviceIDs)
        // Unplugged devices are forgotten, so plugging them in again counts as a new arrival.
        handled.formIntersection(current)
        present = current

        switch inputs.hasOtherNetwork {
        case false?:
            if offlineSince == nil { offlineSince = inputs.now }
        case true?, nil:
            offlineSince = nil
        }

        guard inputs.enabled else {
            // While off, plugged-in devices are not "waiting": turning the
            // option on later must not connect a device the user ignored.
            handled = current
            return .none
        }
        guard inputs.idle else { return .none }

        let candidates = inputs.deviceIDs.filter { !handled.contains($0) }
        guard !candidates.isEmpty else { return .none }

        guard let offlineSince, inputs.now - offlineSince >= Self.offlineGracePeriod else {
            return inputs.hasOtherNetwork == false ? .none : .waitingForOtherNetwork
        }

        let chosen = inputs.preferredDeviceID.flatMap { candidates.contains($0) ? $0 : nil }
            ?? candidates[0]
        // One device per arrival: the others count as handled, since only one session can run.
        handled.formUnion(candidates)
        return .connect(deviceID: chosen)
    }
}
