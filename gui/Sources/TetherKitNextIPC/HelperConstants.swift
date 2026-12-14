import Foundation

/// Constants fixed by agreement between the app and the helper.
///
/// One file so that "when a name changes, where else must it change" has one answer: these strings appear in
/// the LaunchDaemon plist and in the code on both ends, and any mismatch shows up as "cannot connect to the
/// helper" with no useful error.
public enum HelperConstants {
    /// Mach service name and launchd label of the privileged daemon.
    ///
    /// Must match `Label` / `MachServices` in Resources/com.tetherkitnext.helperd.plist (embedded in the app at
    /// Contents/Library/LaunchDaemons and registered through SMAppService).
    ///
    /// It differs from the legacy `com.tetherkit.helper` label because launchd refuses to register a second job
    /// under a label that is still loaded, and the legacy daemon may be. The daemon removes the legacy one on
    /// first start (see LegacyHelper).
    public static let machServiceName = "com.tetherkitnext.helperd"

    /// File name of the daemon plist inside Contents/Library/LaunchDaemons, as `SMAppService.daemon(plistName:)`
    /// expects it.
    public static let daemonPlistName = "com.tetherkitnext.helperd.plist"

    /// Bundle identifier of TetherKitNext.app. The daemon only accepts XPC connections from code signed with this
    /// identifier (and its own Team ID).
    public static let appBundleIdentifier = "com.tetherkitnext.app"

    /// Where the command-line tool is linked for terminal use. /usr/local/bin is in the default PATH of every
    /// shell on macOS (/etc/paths) and survives `sudo`, so a symlink there makes `tetherkitnext-cli` and
    /// `sudo tetherkitnext-cli` work without touching shell profiles.
    public static let commandLineToolLinkPath = "/usr/local/bin/tetherkitnext-cli"

    /// Location of the CLI inside the app bundle, relative to Contents/.
    public static let commandLineToolBundlePath = "MacOS/tetherkitnext-cli"

    /// Legacy (pre-SMAppService) installation, removed on first start of the current daemon.
    public enum Legacy {
        public static let label = "com.tetherkit.helper"
        public static let executablePath = "/Library/PrivilegedHelperTools/com.tetherkit.helper"
        public static let launchDaemonPlistPath = "/Library/LaunchDaemons/com.tetherkit.helper.plist"
        public static let toolsDirectory = "/Library/PrivilegedHelperTools"
    }

    /// The authorization right required by privileged operations.
    ///
    /// The built-in `system.privilege.admin` is used rather than a custom right: a custom right must be written
    /// into the policy database with AuthorizationRightSet, which itself needs administrator privileges, so
    /// installing the right would need authorization. The rule is authenticate-admin, which shows exactly the
    /// password / Touch ID dialog we want, and its meaning ("needs administrator identity") fits.
    public static let privilegedRightName = "system.privilege.admin"

    /// The revision number of the XPC interface. Increment it whenever TetherKitNextHelperProtocol changes.
    ///
    /// A daemon that keeps running after the app is replaced can have different method signatures, which shows
    /// up as a hanging call or a crash with no hint that it is a version problem. With this number the app
    /// detects the mismatch on connect and tells the user to restart the background component.
    ///
    /// Revisions:
    ///   1: initial version
    ///   2: the reply of privileged methods changed from (String?) to (String?, Bool), to flag authorization failures
    ///   3: added setLanguage, so the helper's prompts and library logs follow the UI language
    ///   4: SMAppService daemon (new label); adds setCommandLineToolInstalled
    ///   5: privileged calls may carry an empty authorization: a team-signed app has already confirmed the user
    ///      with Touch ID / the login password, and the daemon accepts that for admin users only
    public static let protocolRevision = 5

    /// Encodes the revision number into the version string.
    ///
    /// This reuses the `helperVersion` method instead of adding a new one: a new method is itself a protocol
    /// change that an older daemon does not have, which would again leave a mismatch undetectable. Only a method
    /// every daemon answers can identify an old one.
    ///
    /// Format: `revision|version|build`. The build description (which starts with the git build ID) tells builds
    /// apart that share a version number; older daemons omit it.
    public static func encodeVersion(_ version: String, build: String = "") -> String {
        build.isEmpty ? "\(protocolRevision)|\(version)" : "\(protocolRevision)|\(version)|\(build)"
    }

    /// Parses the version string. A daemon that predates the revision number returns a string without a
    /// separator, and its revision is recorded as 0.
    public static func decodeVersion(_ encoded: String)
        -> (revision: Int, version: String, build: String) {
        guard let separator = encoded.firstIndex(of: "|"),
              let revision = Int(encoded[encoded.startIndex..<separator]) else {
            return (0, encoded, "")
        }
        let rest = encoded[encoded.index(after: separator)...]
        guard let second = rest.firstIndex(of: "|") else {
            return (revision, String(rest), "")
        }
        return (revision, String(rest[rest.startIndex..<second]),
                String(rest[rest.index(after: second)...]))
    }

    /// The build ID (`"1a2b3c4d5e"`) from a library build description
    /// (`"build 1a2b3c4d5e, Release, …"`), or nil when absent.
    public static func buildID(of description: String) -> String? {
        guard description.hasPrefix("build ") else { return nil }
        let id = description.dropFirst("build ".count).prefix { $0 != "," }
        return id.isEmpty ? nil : String(id)
    }

    /// Extracts the semantic version number from the library's version string:
    /// `"TetherKitNext 0.1.4 (C++23, macOS 13.3+)"` -> `"0.1.4"`.
    ///
    /// The whole string is not compared because it also carries the C++ standard and minimum macOS version,
    /// which are build configuration, not version. Comparing it would raise a false "component needs updating"
    /// alarm after any rebuild with different options, and restarting would change nothing for the user.
    ///
    /// When nothing can be extracted (no dotted number) the whole string is used: a false alarm is better than a
    /// missed one, which leaves the user on the old library unknowingly.
    public static func semanticVersion(of text: String) -> String {
        // Require at least one dot, otherwise something like "C++23" would also be taken as a version number.
        guard let range = text.range(of: "[0-9]+(\\.[0-9]+)+", options: .regularExpression) else {
            return text.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return String(text[range])
    }

    /// Timeout of XPC calls (seconds).
    ///
    /// 30 seconds because the slowest call is the DHCP configuration: the library waits up to 10 seconds for a
    /// lease, plus the USB handshake and interface creation, which leaves a 3x margin.
    public static let requestTimeout: TimeInterval = 30
    /// Timeout of the version probe while the daemon has not been found: a running daemon answers it at once.
    public static let probeTimeout: TimeInterval = 3
}
