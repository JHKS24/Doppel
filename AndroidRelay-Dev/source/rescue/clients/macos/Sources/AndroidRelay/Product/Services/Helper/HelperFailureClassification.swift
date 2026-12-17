import AndroidRelayCore
import Foundation

enum HelperFailureClassification {
    static func unexpected(_ error: Error, eventType: String) -> HelperRouteFailure {
        if let failure = error as? HelperRouteFailure { return failure }
        if let code = error as? HelperError { return HelperRouteFailure(code: code, detail: .null) }
        if error is CancellationError { return HelperRouteFailure(code: .cancelled, detail: .null) }
        return HelperRouteFailure(code: .unexpectedLocalFailure, detail: detail(error, eventType: eventType))
    }

    static func unreadableProvider(_ error: Error, eventType: String) -> HelperRouteFailure {
        HelperRouteFailure(code: .providerDataUnreadable, detail: detail(error, eventType: eventType))
    }

    static func detail(_ error: Error, eventType: String) -> HelperJSON {
        let decoded = decoding(error)
        return .object([
            "eventType": .string(safeEventType(eventType)),
            "errorKind": .string(decoded?.kind ?? shortType(error)),
            "codingPath": .string(decoded?.path ?? ""),
        ])
    }

    private static func decoding(_ error: Error) -> (kind: String, path: String)? {
        let context: DecodingError.Context
        let kind: String
        switch error {
        case DecodingError.typeMismatch(_, let value):
            kind = "decoding.typeMismatch"
            context = value
        case DecodingError.valueNotFound(_, let value):
            kind = "decoding.valueNotFound"
            context = value
        case DecodingError.keyNotFound(_, let value):
            kind = "decoding.keyNotFound"
            context = value
        case DecodingError.dataCorrupted(let value):
            kind = "decoding.dataCorrupted"
            context = value
        default: return nil
        }
        let path = context.codingPath.prefix(8).map(safeCodingComponent).joined(separator: ".")
        return (kind, path)
    }

    private static let knownCodingFields: Set<String> = [
        "type", "response", "error", "code", "param", "status", "output", "content", "role", "text", "refusal",
        "arguments", "call_id", "name", "namespace", "usage", "input_tokens", "output_tokens", "input_tokens_details",
        "output_tokens_details", "reasoning_tokens", "cached_tokens", "cache_write_tokens",
        "cache_write_tokens_details",
        "ttl_30m_tokens", "ttl_12h_tokens", "incomplete_details", "reason", "model", "id", "service_tier",
    ]

    private static func safeCodingComponent(_ key: any CodingKey) -> String {
        if let index = key.intValue { return "[\(max(0,min(index,9999)))]" }
        return knownCodingFields.contains(key.stringValue) ? key.stringValue : "field"
    }

    private static func shortType(_ error: Error) -> String {
        String(String(reflecting: type(of: error)).suffix(96))
    }

    private static func safeEventType(_ value: String) -> String {
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "._-"))
        let scalars = value.unicodeScalars.prefix(64)
        guard !scalars.isEmpty, scalars.allSatisfy({ allowed.contains($0) }) else { return "unknown" }
        return String(String.UnicodeScalarView(scalars))
    }
}
