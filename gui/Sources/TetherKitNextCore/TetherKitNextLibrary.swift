import CTetherKitNext
import Foundation
import TetherKitNextIPC

/// The process-level interface of libtetherkitnext: version, environment preflight, device enumeration, logs.
///
/// This group needs no root, and both the app and the helper can call it.
public enum TetherKitNextLibrary {
    /// The maximum number of devices enumerated at once.
    /// The maximum number of devices enumerated at once.
    ///
    /// 16 is a limit that will never be hit: plugging in 16 RNDIS devices at once is absurd, and a fixed-size
    /// array means no memory management. If it is exceeded tk_list_devices still reports the total and we just
    /// do not show the excess.
    private static let deviceCapacity = 16

    /// The maximum number of log entries drained at once.
    /// The maximum number of log entries drained at once.
    ///
    /// Matches the C-side ring buffer's capacity (256): smaller and the backlog would never be fully drained,
    /// larger is meaningless.
    private static let logCapacity = 256

    /// Synchronizes the UI language to libtetherkitnext.
    /// Synchronizes the UI language to libtetherkitnext.
    ///
    /// It must be called, or the UI would be in one language while the library logs in the log card are in
    /// another. Logs already queued are not re-rendered (they were strings when produced), so call it early; on a
    /// language switch, newly produced logs are immediately in the new language.
    public static func setLanguage(_ language: Language) {
        tk_set_language(language.cValue)
    }

    public static var versionInfo: (version: String, build: String, libusb: String) {
        var info = tk_version_info_t()
        tk_version(&info)
        return (String(fixedCArray: info.text),
                String(fixedCArray: info.build),
                String(fixedCArray: info.libusb))
    }

    /// Runtime environment preflight. Always succeeds: "environment unacceptable" is a result, not a failure.
    public static func checkEnvironment() -> EnvironmentReport {
        var raw = tk_environment_t()
        _ = tk_check_environment(&raw)
        let version = versionInfo
        return EnvironmentReport(
            isRoot: raw.is_root,
            sysctlsOK: raw.sysctls_ok,
            sysctlDetail: String(fixedCArray: raw.sysctl_detail),
            fethMaxMTU: raw.feth_max_mtu,
            version: version.version,
            buildDescription: version.build,
            libusbVersion: version.libusb)
    }

    /// Enumerates RNDIS devices.
    ///
    /// - Parameter readStrings: Whether to read the vendor name / product name / serial number. This needs
    ///   opening the device, and during a session the device is held exclusively, so pass false then.
    public static func listDevices(readStrings: Bool = true) throws -> [DeviceDescriptor] {
        var buffer = [tk_device_info_t](repeating: tk_device_info_t(), count: deviceCapacity)
        var count = 0
        var error = tk_error_t()

        let result = tk_list_devices(&buffer, deviceCapacity, &count, readStrings, &error)
        try check(result, error)

        return buffer.prefix(min(count, deviceCapacity)).map { raw in
            DeviceDescriptor(
                vendorID: raw.vendor_id,
                productID: raw.product_id,
                busNumber: raw.bus_number,
                deviceAddress: raw.device_address,
                manufacturer: String(fixedCArray: raw.manufacturer),
                product: String(fixedCArray: raw.product),
                serial: String(fixedCArray: raw.serial),
                summary: String(fixedCArray: raw.description),
                usedAndroidQuirk: raw.used_android_quirk)
        }
    }

    // MARK: - Logs

    /// Turns on log capture and sets the level.
    public static func startLogCapture(level: LogLevel = .info) {
        tk_set_log_level(level.rawValue)
        tk_enable_log_capture(true)
    }

    /// Drains the buffered logs. Returns the entries and "the number dropped because the buffer filled".
    public static func drainLogs() -> (entries: [LogEntry], dropped: UInt64) {
        var buffer = [tk_log_record_t](repeating: tk_log_record_t(), count: logCapacity)
        var dropped: UInt64 = 0
        let taken = tk_drain_logs(&buffer, logCapacity, &dropped)

        let entries = buffer.prefix(taken).map { raw in
            LogEntry(
                level: LogLevel(rawValue: raw.level) ?? .info,
                timestamp: Date(timeIntervalSince1970: Double(raw.wall_nanos) / 1_000_000_000),
                thread: String(fixedCArray: raw.thread),
                message: String(fixedCArray: raw.message))
        }
        return (Array(entries), dropped)
    }

    // MARK: - Orphan interfaces

    /// Cleans up feth interfaces left in the kernel after a process was forcibly killed. Needs root.
    ///
    /// The helper should call it once unconditionally at startup: after a SIGKILL the interface is still in the
    /// kernel, and neither RAII nor signal handling can recover from that.
    @discardableResult
    public static func cleanupOrphanInterfaces() throws -> Int {
        var removed = 0
        var error = tk_error_t()
        let result = tk_cleanup_orphan_interfaces(&removed, &error)
        try check(result, error)
        return removed
    }
}
