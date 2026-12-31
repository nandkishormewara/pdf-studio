import Foundation
import SwiftUI

/// Settings for all of PDF Studio's screens.
public enum PDFStudioSettings {
    /// The language of the viewer's texts, such as "de", "pt-BR" or "zh-Hans". Nil (the default) follows the app.
    /// A language without a translation gives English. Set it before a viewer is shown.
    ///
    /// An app that is localised in English only shows English texts unless this is set.
    public static var language: String? {
        get { Translations.shared.chosen }
        set { Translations.shared.choose(newValue) }
    }
}

/// The text in the viewer's language, with {name} replaced by the value called `name`. English texts are the keys, as in
/// the web app: mobile/i18n/build.mjs collects them from the calls, so the text has to be written out in the call.
/// The result is for showing only. Never compare or store it.
func tr(_ text: String, _ values: [String: CustomStringConvertible] = [:]) -> String {
    fill(Translations.shared.lookUp(text), values)
}

/// Marks a text that is kept in English and translated with `tr` when it is shown.
func trKey(_ text: String) -> String { text }

private func fill(_ text: String, _ values: [String: CustomStringConvertible]) -> String {
    guard !values.isEmpty else { return text }
    // in one pass, so a brace inside a value (a file name, say) stays as it is
    var out = "", rest = Substring(text)
    while let open = rest.firstIndex(of: "{"), let close = rest[open...].firstIndex(of: "}") {
        out += rest[..<open]
        out += values[String(rest[rest.index(after: open)..<close])]?.description ?? String(rest[open...close])
        rest = rest[rest.index(after: close)...]
    }
    return out + rest
}

/// Finds the texts of a language. Errors are made on any thread, so access is locked.
final class Translations: @unchecked Sendable {
    static let shared = Translations()

    static var available: [String] { Bundle.module.localizations }

    private let lock = NSLock()
    private var wanted: String?
    private var code: String
    private var table: Bundle?

    private init() {
        code = Self.appLanguage
        table = Self.table(code)
    }

    /// The app's language. The system picks it from the app's own localisations.
    private static var appLanguage: String { match(Bundle.module.preferredLocalizations.first ?? "en") }

    var chosen: String? { lock.withLock { wanted } }
    /// The localisation in use, such as "de" or "pt-BR".
    var language: String { lock.withLock { code } }

    func choose(_ language: String?) {
        let next = language.map { Self.match($0) } ?? Self.appLanguage, bundle = Self.table(next)
        lock.withLock { wanted = language; code = next; table = bundle }
    }

    func lookUp(_ text: String) -> String {
        guard let table = lock.withLock({ table }) else { return text }
        return table.localizedString(forKey: text, value: text, table: "Localizable")
    }

    /// For dates and names: the chosen language, or the user's own settings when the viewer follows the app.
    var locale: Locale { chosenLocale ?? .current }
    var chosenLocale: Locale? { lock.withLock { wanted.map { code == "en" && !$0.lowercased().hasPrefix("en") ? Locale(identifier: "en") : Locale(identifier: $0) } } }

    /// The localisation for a language tag such as `pt-PT` or `zh-TW` (the rules of `matchLanguage` in the web app).
    static func match(_ wanted: String, in available: [String] = available) -> String {
        let tag = wanted.lowercased().replacingOccurrences(of: "_", with: "-"), parts = tag.split(separator: "-").map(String.init)
        guard let base = parts.first else { return "en" }
        let code: String
        switch base {
        case "zh": code = !parts.contains("hans") && !Set(parts).isDisjoint(with: ["hant", "tw", "hk", "mo"]) ? "zh-Hant" : "zh-Hans"
        case "pt": code = "pt-BR"
        default: code = base
        }
        // the Swift package manager can write the folder names in lower case
        return available.contains { $0.caseInsensitiveCompare(code) == .orderedSame } ? code : "en"
    }

    private static func table(_ code: String) -> Bundle? {
        guard code != "en", let name = available.first(where: { $0.caseInsensitiveCompare(code) == .orderedSame }) else { return nil }
        return Bundle.module.path(forResource: name, ofType: "lproj").flatMap(Bundle.init(path:))
    }
}

extension View {
    /// Gives a screen the locale and direction of `PDFStudioSettings.language`; without one it keeps the app's.
    /// Each sheet sets it too, because it has a window layer of its own.
    func viewerLanguage() -> some View {
        let locale = Translations.shared.chosenLocale
        return transformEnvironment(\.locale) { if let locale { $0 = locale } }
            .transformEnvironment(\.layoutDirection) { if let locale { $0 = locale.language.characterDirection == .rightToLeft ? .rightToLeft : .leftToRight } }
    }

    /// For what doesn't mirror in a right-to-left language: page coordinates, drawing, measurements.
    func leftToRight() -> some View { environment(\.layoutDirection, .leftToRight) }
}
