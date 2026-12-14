import Foundation

/// The two layouts of the main window.
///
/// * `.simple`: one round button to connect, the device and the status at a
///   glance, settings behind a gear.
/// * `.full`: the original sidebar layout with every card, chart and tool.
///
/// Nothing is lost by choosing either: sessions, network settings and the menu
/// bar item are the same; only the window differs.
public enum InterfaceStyle: String, CaseIterable, Sendable {
    case simple
    case full
}

/// The stored layout choice, and the one-time decision for installs that
/// predate it.
///
/// * New install → no style yet. The window shows the layout chooser right
///   after the setup assistant (the background component must work first), with
///   `.simple` preselected.
/// * Existing install (updated from a version without layouts) → keeps
///   `.full`, exactly as before, and gets a one-time announcement that offers
///   the simple view.
///
/// "Existing" is decided once, at the first launch of a version with layouts,
/// before anything else writes preferences: an install that already has
/// preferences was used before. The decision is stored, so a new user who
/// quits halfway through setup is not mistaken for an existing one later.
public struct InterfaceStylePreference {
    public static let styleKey = "interfaceStyle"
    public static let announcementPendingKey = "interfaceStyleAnnouncementPending"
    public static let decidedKey = "interfaceStyleDecided"

    private let defaults: UserDefaults

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    /// Whether a preferences domain shows that the app was used before. Only the app's own keys count: AppKit and
    /// frameworks write theirs (status item position, window frames, Sparkle's `SU…` state) during the very first
    /// launch, before this is measured.
    public static func indicatesExistingInstall(_ domain: [String: Any]?) -> Bool {
        guard let domain else { return false }
        let systemPrefixes = ["NS", "Apple", "com.apple.", "SU", "WebKit"]
        return domain.keys.contains { key in !systemPrefixes.contains(where: key.hasPrefix) }
    }

    /// Runs once per install. `hadPreferencesBefore` must be measured before
    /// this launch writes anything of its own (`indicatesExistingInstall`).
    public func migrateIfNeeded(hadPreferencesBefore: Bool) {
        guard !defaults.bool(forKey: Self.decidedKey) else { return }
        defaults.set(true, forKey: Self.decidedKey)
        guard style == nil, hadPreferencesBefore else { return }
        style = .full
        defaults.set(true, forKey: Self.announcementPendingKey)
    }

    /// nil until the user has chosen (new installs, before the chooser).
    public var style: InterfaceStyle? {
        get { defaults.string(forKey: Self.styleKey).flatMap(InterfaceStyle.init(rawValue:)) }
        nonmutating set { defaults.set(newValue?.rawValue, forKey: Self.styleKey) }
    }

    /// Whether the "new: simple view" announcement still has to be shown.
    public var announcementPending: Bool {
        get { defaults.bool(forKey: Self.announcementPendingKey) }
        nonmutating set { defaults.set(newValue, forKey: Self.announcementPendingKey) }
    }
}
