import Foundation
import Observation

public enum AppLanguage: String, CaseIterable, Identifiable, Sendable {
    case korean = "ko"
    case english = "en"

    public static let fallback: AppLanguage = .korean

    public static func device(_ languages: [String] = systemLanguages()) -> AppLanguage {
        languages.first.map { Locale.Language(identifier: $0).languageCode == .korean } == true ? .korean : .english
    }

    public static func systemLanguages() -> [String] {
        [kCFPreferencesCurrentUser, kCFPreferencesAnyUser].lazy.compactMap {
            CFPreferencesCopyValue(
                "AppleLanguages" as CFString, kCFPreferencesAnyApplication, $0, kCFPreferencesAnyHost) as? [String]
        }.first ?? []
    }

    public var id: String { rawValue }

    public var nativeName: String {
        switch self {
        case .korean: "한국어"
        case .english: "English"
        }
    }

    public var locale: Locale { locale(following: .current) }

    public func locale(following device: Locale) -> Locale {
        var parts = Locale.Components(identifier: device.region.map { "\(rawValue)_\($0.identifier)" } ?? rawValue)
        parts.hourCycle = device.hourCycle
        return Locale(components: parts)
    }
}

public enum AppLanguagePreference {
    public static let suiteName = RelayIdentity.current.scoped("local.androidrelay.product")
    public static let key = "appLanguage.v1"
    public static let changedNotification = Notification.Name(
        RelayIdentity.current.scoped("local.androidrelay.appLanguage.changed"))

    public static func load(from defaults: UserDefaults, device: @autoclosure () -> AppLanguage = .device())
        -> AppLanguage
    {
        defaults.string(forKey: key).flatMap(AppLanguage.init(rawValue:)) ?? device()
    }

    public static func save(_ language: AppLanguage, to defaults: UserDefaults) {
        defaults.set(language.rawValue, forKey: key)
    }
}

public final class AppLanguageState: Observable, @unchecked Sendable {
    public static let shared = AppLanguageState()

    private let registrar = ObservationRegistrar()
    private let lock = NSLock()
    private var stored: AppLanguage

    public init(language: AppLanguage = .fallback) {
        stored = language
    }

    public var language: AppLanguage {
        get {
            registrar.access(self, keyPath: \.language)
            return lock.withLock { stored }
        }
        set {
            guard lock.withLock({ stored != newValue }) else { return }
            registrar.withMutation(of: self, keyPath: \.language) {
                lock.withLock { stored = newValue }
            }
        }
    }
}

public final class LocalizationCatalog: @unchecked Sendable {
    public static let shared = LocalizationCatalog()
    public static let resourceBundleName = "AndroidRelay_AndroidRelayCore.bundle"

    private let bundles: [Bundle]
    private let lock = NSLock()
    private var tables: [AppLanguage: [String: String]] = [:]

    public init(bundles: [Bundle] = LocalizationCatalog.defaultBundles()) {
        self.bundles = bundles
    }

    public func table(_ language: AppLanguage) -> [String: String] {
        lock.withLock {
            if let table = tables[language] { return table }
            let table =
                bundles.lazy.compactMap {
                    $0.url(
                        forResource: "Localizable", withExtension: "strings", subdirectory: nil,
                        localization: language.rawValue)
                }.first.flatMap { url in autoreleasepool { NSDictionary(contentsOf: url) as? [String: String] } } ?? [:]
            tables[language] = table
            return table
        }
    }

    public static func defaultBundles() -> [Bundle] {
        var owners = [Bundle.main.bundleURL, Bundle(for: LocalizationCatalog.self).bundleURL]
        if let executable = Bundle.main.executableURL { owners.append(executable.deletingLastPathComponent()) }
        let resourceBundles = owners.flatMap { owner in
            [owner, owner.deletingLastPathComponent(), owner.appending(path: "Contents/Resources")]
                .map { $0.appending(path: resourceBundleName) }
        }.compactMap(Bundle.init(url:))
        return [Bundle.main] + resourceBundles
    }
}

public struct LocalizedContent: ExpressibleByStringLiteral, ExpressibleByStringInterpolation {
    public let key: String
    public let arguments: [String]
    public init(stringLiteral value: String) {
        key = value
        arguments = []
    }
    public init(stringInterpolation: StringInterpolation) {
        key = stringInterpolation.key
        arguments = stringInterpolation.arguments
    }
    public struct StringInterpolation: StringInterpolationProtocol {
        var key = ""
        var arguments: [String] = []
        public init(literalCapacity: Int, interpolationCount: Int) {
            key.reserveCapacity(literalCapacity)
            arguments.reserveCapacity(interpolationCount)
        }
        public mutating func appendLiteral(_ literal: String) { key += literal }
        public mutating func appendInterpolation<T>(_ value: T) {
            key += "{\(arguments.count)}"
            arguments.append(String(describing: value))
        }
        public mutating func appendInterpolation<T: CVarArg>(_ value: T, specifier: String) {
            appendInterpolation(String(format: specifier, locale: L10n.language.locale, value))
        }
        public mutating func appendInterpolation<F: FormatStyle>(_ value: F.FormatInput, format: F)
        where F.FormatOutput == String { appendInterpolation(format.format(value)) }
    }
}

public enum L10n {
    private static let placeholderPattern = try! NSRegularExpression(
        pattern: #"\{([0-9]+)(?:\|([^|{}]*)\|([^|{}]*))?\}"#)
    public static func render(_ value: LocalizedContent) -> String {
        render(value, language: language)
    }
    public static func render(_ value: LocalizedContent, language: AppLanguage) -> String {
        let content = ProductConnectionMessage.legacyContent(value) ?? value
        return substitute(string(content.key, language: language), arguments: content.arguments)
    }
    public static func substitute(_ template: String, arguments: [String]) -> String {
        guard !arguments.isEmpty, template.contains("{") else { return template }
        let source = template as NSString
        var result = ""
        var offset = 0
        for match in placeholderPattern.matches(in: template, range: NSRange(location: 0, length: source.length)) {
            result += source.substring(with: NSRange(location: offset, length: match.range.location - offset))
            if let index = Int(source.substring(with: match.range(at: 1))), arguments.indices.contains(index) {
                let singular = match.range(at: 2)
                let plural = match.range(at: 3)
                result +=
                    singular.location == NSNotFound
                    ? arguments[index] : source.substring(with: arguments[index] == "1" ? singular : plural)
            } else {
                result += source.substring(with: match.range)
            }
            offset = NSMaxRange(match.range)
        }
        return result + source.substring(from: offset)
    }

    public static var language: AppLanguage { AppLanguageState.shared.language }

    public static func text(_ key: String) -> String {
        string(key, language: language)
    }

    public static func format(_ key: String, _ arguments: any CVarArg...) -> String {
        format(key, language: language, arguments: arguments)
    }

    public static func string(_ key: String, language: AppLanguage, catalog: LocalizationCatalog = .shared) -> String {
        catalog.table(language)[key] ?? catalog.table(.fallback)[key] ?? key
    }

    public static func format(
        _ key: String, language: AppLanguage, arguments: [any CVarArg], catalog: LocalizationCatalog = .shared
    ) -> String {
        String(format: string(key, language: language, catalog: catalog), locale: language.locale, arguments: arguments)
    }
}
