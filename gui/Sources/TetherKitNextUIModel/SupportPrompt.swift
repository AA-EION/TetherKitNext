import Foundation

/// When the app shows its small "support development" card, kept separate from the views so the rules are
/// unit-tested and cannot drift into something pushy.
///
/// * The card appears only once the app has proved useful: after the first connected session, or on an install
///   that was updated (it was used before).
/// * The ✕ hides it until the next feature release (a new major or minor version). Patch releases never bring it
///   back, so frequent bug-fix updates do not turn into reminders.
/// * After a feature update the card thanks the user for updating; the simple layout shows only this variant.
/// * Opening the donation page counts as dismissing it for this release.
///
/// Settings always keeps the full donation section, whatever this says.
public struct SupportPrompt: Equatable, Sendable {
    public enum Appearance: Equatable, Sendable {
        case hidden
        /// The standing card (detailed layout only).
        case standing
        /// Shown after an update to a new feature release.
        case afterUpdate(version: String)
    }

    /// Feature release ("1.3") the user dismissed the card in.
    public var dismissedRelease: String?
    /// Version of the previous launch; nil on the first launch that keeps this state.
    public var lastLaunchedVersion: String?
    /// The version the app was updated to, until the card is dismissed.
    public var updatedTo: String?
    /// The user has had at least one working session (or the install predates this state).
    public var hasConnected = false

    public init(dismissedRelease: String? = nil, lastLaunchedVersion: String? = nil, updatedTo: String? = nil,
                hasConnected: Bool = false) {
        self.dismissedRelease = dismissedRelease
        self.lastLaunchedVersion = lastLaunchedVersion
        self.updatedTo = updatedTo
        self.hasConnected = hasConnected
    }

    /// Development builds have no version; they count as one release called "dev".
    static let developmentRelease = "dev"

    /// "1.3.0", "1.3.2-beta.1" → "1.3". nil for anything without a numeric major and minor.
    public static func featureRelease(of version: String?) -> String? {
        guard let version else { return nil }
        let core = version.split(separator: "-", maxSplits: 1).first.map(String.init) ?? version
        let parts = core.split(separator: ".")
        guard parts.count >= 2, let major = Int(parts[0]), let minor = Int(parts[1]) else { return nil }
        return "\(major).\(minor)"
    }

    private static func release(of version: String?) -> String {
        featureRelease(of: version) ?? developmentRelease
    }

    /// Call once per launch. `existingInstall` says whether the app was used before this state existed (an
    /// update from a version without it), which counts as an update.
    public mutating func launched(version: String?, existingInstall: Bool) {
        defer { lastLaunchedVersion = version }
        guard let version, Self.featureRelease(of: version) != nil else { return }
        if let last = lastLaunchedVersion {
            guard Self.release(of: last) != Self.release(of: version) else { return }
        } else if !existingInstall {
            return
        }
        updatedTo = version
        hasConnected = true
    }

    /// A session reached the running state.
    public mutating func connected() {
        hasConnected = true
    }

    /// The ✕, or the donation page was opened.
    public mutating func dismiss(currentVersion: String?) {
        dismissedRelease = Self.release(of: currentVersion)
        updatedTo = nil
    }

    public func appearance(currentVersion: String?) -> Appearance {
        if dismissedRelease == Self.release(of: currentVersion) { return .hidden }
        if let updatedTo { return .afterUpdate(version: updatedTo) }
        return hasConnected ? .standing : .hidden
    }
}

/// Stores `SupportPrompt` in user defaults.
public struct SupportPromptStore {
    static let dismissedKey = "supportPromptDismissedRelease"
    static let lastLaunchedKey = "supportPromptLastLaunchedVersion"
    static let updatedToKey = "supportPromptUpdatedTo"
    static let connectedKey = "supportPromptHasConnected"

    private let defaults: UserDefaults

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    public func load() -> SupportPrompt {
        SupportPrompt(dismissedRelease: defaults.string(forKey: Self.dismissedKey),
                      lastLaunchedVersion: defaults.string(forKey: Self.lastLaunchedKey),
                      updatedTo: defaults.string(forKey: Self.updatedToKey),
                      hasConnected: defaults.bool(forKey: Self.connectedKey))
    }

    public func save(_ prompt: SupportPrompt) {
        defaults.set(prompt.dismissedRelease, forKey: Self.dismissedKey)
        defaults.set(prompt.lastLaunchedVersion, forKey: Self.lastLaunchedKey)
        defaults.set(prompt.updatedTo, forKey: Self.updatedToKey)
        defaults.set(prompt.hasConnected, forKey: Self.connectedKey)
    }
}
