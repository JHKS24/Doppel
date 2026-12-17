import AndroidRelayCore
import Foundation

@MainActor enum RelayFormat {
    private static var cache: [String: Any] = [:]
    private static var cachedLanguage: AppLanguage?

    static func cached<T>(_ key: String, make: (Locale) -> T) -> T {
        let language = L10n.language
        if cachedLanguage != language {
            cache.removeAll()
            cachedLanguage = language
        }
        if let value = cache[key] as? T { return value }
        let value = make(language.locale)
        cache[key] = value
        return value
    }

    static func byteCount(_ bytes: Int64) -> String {
        let formatter: ByteCountFormatter = cached("relay.bytes") { _ in
            let formatter = ByteCountFormatter()
            formatter.countStyle = .file
            return formatter
        }
        return formatter.string(fromByteCount: bytes)
    }

    static func relative(_ date: Date, to now: Date = Date()) -> String {
        let formatter: RelativeDateTimeFormatter = cached("relay.relative") { locale in
            let formatter = RelativeDateTimeFormatter()
            formatter.locale = locale
            formatter.unitsStyle = .short
            return formatter
        }
        return formatter.localizedString(for: date, relativeTo: now)
    }

    static func time(_ date: Date) -> String {
        let formatter: DateFormatter = cached("relay.time") { locale in
            let formatter = DateFormatter()
            formatter.locale = locale
            formatter.dateStyle = .none
            formatter.timeStyle = .short
            return formatter
        }
        return formatter.string(from: date)
    }

    static func day(_ date: Date) -> String {
        let formatter: DateFormatter = cached("relay.day") { locale in
            let formatter = DateFormatter()
            formatter.locale = locale
            formatter.dateStyle = .medium
            formatter.timeStyle = .none
            return formatter
        }
        return formatter.string(from: date)
    }

    static func dayAndTime(_ date: Date) -> String {
        let formatter: DateFormatter = cached("relay.dayAndTime") { locale in
            let formatter = DateFormatter()
            formatter.locale = locale
            formatter.dateStyle = .medium
            formatter.timeStyle = .short
            return formatter
        }
        return formatter.string(from: date)
    }

    nonisolated static func duration(_ seconds: TimeInterval) -> String {
        let total = Int(max(0, seconds).rounded(.down))
        let hours = total / 3600
        let minutes = (total % 3600) / 60
        let rest = total % 60
        return hours > 0
            ? String(format: "%d:%02d:%02d", hours, minutes, rest)
            : String(format: "%d:%02d", minutes, rest)
    }
}
