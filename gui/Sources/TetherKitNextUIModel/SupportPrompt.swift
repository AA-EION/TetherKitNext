import Foundation

/// When the app shows its small "support development" card, kept separate from the views so the rules are
/// unit-tested and cannot drift into something pushy.
///
/// * The card appears only once the app has proved useful: after the first connected session, or on an install
///   that was updated (it was used before).
/// * The ✕ hides it until the app is updated to any other version (patch releases and prereleases included).
/// * After an update the card thanks the user for updating; the simple layout shows only this variant.
/// * Opening the donation page counts as dismissing it for this version.
///
/// Settings always keeps the full donation section, whatever this says.
public struct SupportPrompt: Equatable, Sendable {
    public enum Appearance: Equatable, Sendable {
        case hidden
        /// The standing card (detailed layout only).
        case standing
        /// Shown after an update to any other version.
        case afterUpdate(version: String)
    }

    /// Version the user dismissed the card in.
    public var dismissedVersion: String?
    /// Version of the previous launch; nil on the first launch that keeps this state.
    public var lastLaunchedVersion: String?
    /// The version the app was updated to, until the card is dismissed.
    public var updatedTo: String?
    /// The user has had at least one working session (or the install predates this state).
    public var hasConnected = false

    public init(dismissedVersion: String? = nil, lastLaunchedVersion: String? = nil, updatedTo: String? = nil,
                hasConnected: Bool = false) {
        self.dismissedVersion = dismissedVersion
        self.lastLaunchedVersion = lastLaunchedVersion
        self.updatedTo = updatedTo
        self.hasConnected = hasConnected
    }

    /// Development builds have no version; they all count as one version called "dev".
    static let developmentVersion = "dev"

    private static func identity(of version: String?) -> String {
        version ?? developmentVersion
    }

    /// Call once per launch. `existingInstall` says whether the app was used before this state existed (an
    /// update from a version without it), which counts as an update.
    public mutating func launched(version: String?, existingInstall: Bool) {
        defer { lastLaunchedVersion = version }
        guard let version else { return }
        if let last = lastLaunchedVersion {
            guard last != version else { return }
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
        dismissedVersion = Self.identity(of: currentVersion)
        updatedTo = nil
    }

    public func appearance(currentVersion: String?) -> Appearance {
        if dismissedVersion == Self.identity(of: currentVersion) { return .hidden }
        if let updatedTo { return .afterUpdate(version: updatedTo) }
        return hasConnected ? .standing : .hidden
    }
}

/// Stores `SupportPrompt` in user defaults.
public struct SupportPromptStore {
    static let dismissedKey = "supportPromptDismissedVersion"
    static let lastLaunchedKey = "supportPromptLastLaunchedVersion"
    static let updatedToKey = "supportPromptUpdatedTo"
    static let connectedKey = "supportPromptHasConnected"

    private let defaults: UserDefaults

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    public func load() -> SupportPrompt {
        SupportPrompt(dismissedVersion: defaults.string(forKey: Self.dismissedKey),
                      lastLaunchedVersion: defaults.string(forKey: Self.lastLaunchedKey),
                      updatedTo: defaults.string(forKey: Self.updatedToKey),
                      hasConnected: defaults.bool(forKey: Self.connectedKey))
    }

    public func save(_ prompt: SupportPrompt) {
        defaults.set(prompt.dismissedVersion, forKey: Self.dismissedKey)
        defaults.set(prompt.lastLaunchedVersion, forKey: Self.lastLaunchedKey)
        defaults.set(prompt.updatedTo, forKey: Self.updatedToKey)
        defaults.set(prompt.hasConnected, forKey: Self.connectedKey)
    }
}
