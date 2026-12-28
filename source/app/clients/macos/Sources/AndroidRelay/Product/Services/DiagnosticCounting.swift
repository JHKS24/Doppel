import AndroidRelayCore
import Foundation

struct DiagnosticEpisodes {
    static let gap: TimeInterval = 90
    private var last: [Int64: TimeInterval] = [:]

    mutating func event(_ code: Int64, at now: TimeInterval) -> V2DiagnosticEvent {
        let continues = last[code].map { now - $0 < Self.gap } ?? false
        last[code] = now
        return continues ? .retry : .failure
    }
}

enum DiagnosticCounting {
    static func event(_ value: V2Diagnostic) -> V2DiagnosticEvent {
        guard value.event == .failure, value.category == .bridge else { return value.event }
        switch value.code {
        case 950_000_000...950_000_099, 957_000_001, 957_000_004: return .counter
        case 953_000_011...953_000_014: return .closed
        default: return .failure
        }
    }

    static func counted(_ value: V2Diagnostic) -> V2Diagnostic {
        let event = event(value)
        guard event != value.event else { return value }
        return
            (try? V2Diagnostic(
                category: value.category, event: event, code: value.code, count: value.count,
                lane: value.lane, byteCount: value.byteCount, lastFailureAgeSeconds: value.lastFailureAgeSeconds))
            ?? value
    }
}

struct DiagnosticArchive: Sendable {
    let events: Data?
    let requests: Data?
    let from: Date
    let to: Date
}
