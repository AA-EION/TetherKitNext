import Foundation

// Language switching for UI messages.
//
// Messages are compiled into the binary rather than shipped as Localizable.strings / String(localized:).
// Those need .lproj directories in a bundle, but the code runs in two product forms: the bare executables
// from `swift build` (development) and the TetherKitNext.app, whose bundled daemon is also a bare
// executable that must produce user-visible text (hints, errors) without a resource bundle next to it.
// Compiled-in messages behave identically in all forms and cannot fail at runtime with a missing .lproj
// that turns everything English. It is the same model as the C++ side (include/tetherkitnext/common/messages.def).
// The cost is Xcode's string catalog editor, which this project (no Xcode project file) does not use.
//
// To add a message:
//   1. Add a case to `L10nKey` in LocalizedStrings.swift.
//   2. Fill in every language (english, spanish, chinese, japanese, german, korean) in the per-language
//      switches in the same file. The switches are exhaustive, so an omission fails to compile.

/// The language preferences a user can choose. `system` means follow macOS.
public enum LanguagePreference: String, CaseIterable, Codable, Sendable {
    case system
    case english
    case spanish
    case chinese
    case japanese
    case german
    case korean
}

/// The language actually in effect. When the preference is `system`, `L10n` resolves it into one of these.
public enum Language: String, CaseIterable, Codable, Sendable {
    case english
    case spanish
    case chinese
    case japanese
    case german
    case korean

    /// Aligned with the C ABI's `tk_language_t` (TK_LANGUAGE_ENGLISH = 0, CHINESE = 1).
    /// The C++ library only ships English and Chinese tables, so the other languages fall back to English there.
    public var cValue: Int32 {
        switch self {
        case .chinese: return 1
        case .english, .spanish, .japanese, .german, .korean: return 0
        }
    }
}

/// Message lookup and language state.
///
/// The state is process-wide: logs and hints are produced from several threads, and thread-local state would
/// show one session's output in two languages. Reads far outnumber writes, so one small lock suffices; each
/// lookup costs one uncontended lock acquisition, negligible next to a SwiftUI render.
public enum L10n {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var storedPreference: LanguagePreference = .system
    nonisolated(unsafe) private static var storedLanguage: Language = resolve(.system)

    /// The language currently in effect.
    public static var language: Language {
        lock.lock()
        defer { lock.unlock() }
        return storedLanguage
    }

    /// The current preference setting (may be `.system`).
    public static var preference: LanguagePreference {
        lock.lock()
        defer { lock.unlock() }
        return storedPreference
    }

    /// Applies a preference and returns the resolved language actually in effect.
    ///
    /// The caller must also push the result to libtetherkitnext (see `TetherKitNextLibrary.setLanguage`),
    /// otherwise the logs the library produces will not match the UI language.
    @discardableResult
    public static func apply(_ preference: LanguagePreference) -> Language {
        let resolved = resolve(preference)
        lock.lock()
        storedPreference = preference
        storedLanguage = resolved
        lock.unlock()
        return resolved
    }

    /// Applies a language directly (used by the helper daemon when the client app tells it).
    @discardableResult
    public static func apply(_ language: Language) -> Language {
        lock.lock()
        storedPreference = LanguagePreference(rawValue: language.rawValue) ?? .system
        storedLanguage = language
        lock.unlock()
        return language
    }

    /// Maps macOS's current preferred languages onto one of the supported languages.
    /// Checks preferred languages in order and defaults to English when no supported language matches.
    public static var systemLanguage: Language {
        for preferred in Locale.preferredLanguages {
            let lower = preferred.lowercased()
            if lower.hasPrefix("es") { return .spanish }
            if lower.hasPrefix("zh") { return .chinese }
            if lower.hasPrefix("ja") { return .japanese }
            if lower.hasPrefix("de") { return .german }
            if lower.hasPrefix("ko") { return .korean }
            if lower.hasPrefix("en") { return .english }
        }
        return .english
    }

    private static func resolve(_ preference: LanguagePreference) -> Language {
        switch preference {
        case .system: return systemLanguage
        case .english: return .english
        case .spanish: return .spanish
        case .chinese: return .chinese
        case .japanese: return .japanese
        case .german: return .german
        case .korean: return .korean
        }
    }

    /// Gets the original text of a message in the current language (without argument substitution).
    public static func text(_ key: L10nKey) -> String {
        return key.translation(for: language)
    }

    /// Gets the original text of a message in the specified language. Tests use it to check placeholders per language.
    public static func text(_ key: L10nKey, in language: Language) -> String {
        return key.translation(for: language)
    }
}

/// Gets a message and substitutes arguments by the rules of `String(format:)`.
///
/// A global function rather than `L10n.text(...)`: there are over two hundred call sites, mostly in SwiftUI
/// view bodies, where every extra character crowds out the layout code. The one-letter name is not ambiguous:
/// `L(` means "a message to be translated is here".
///
/// Placeholders use printf style (`%@` string, `%d` integer, `%.1f` float). When a different word order is
/// needed use the positional form: `%1$@`, `%2$d`.
public func L(_ key: L10nKey, _ arguments: CVarArg...) -> String {
    let pattern = L10n.text(key)
    return arguments.isEmpty ? pattern : String(format: pattern, arguments: arguments)
}

/// Same as above, but with a specified language. For the helper, which renders in the language the app pushed
/// rather than by its own process state (a root process has no user preferences).
public func L(_ key: L10nKey, in language: Language, _ arguments: CVarArg...) -> String {
    let pattern = L10n.text(key, in: language)
    return arguments.isEmpty ? pattern : String(format: pattern, arguments: arguments)
}
