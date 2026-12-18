import Foundation

enum DoppLevel: Int, Comparable, Sendable {
    case low, normal, high

    static func < (a: DoppLevel, b: DoppLevel) -> Bool { a.rawValue < b.rawValue }

    struct Facts: Equatable, Sendable {
        var kind: DoppKind
        var calling = false
        var vip = false
        var mine = false
        var due: Date?
        var seen = false
    }

    nonisolated static let soon: TimeInterval = 3 * 3600
    nonisolated static let changeWindow: TimeInterval = 24 * 3600

    nonisolated static func of(_ f: Facts, now: Date) -> DoppLevel {
        guard f.seen else { return raw(f, now: now) }
        var quiet = f
        quiet.calling = false
        quiet.vip = false
        quiet.mine = false
        return raw(quiet, now: now)
    }

    nonisolated static func raw(_ f: Facts, now: Date) -> DoppLevel {
        let quiet = f.kind == .chatter || f.kind == .promotion
        if f.calling { return .high }
        if f.vip && !quiet { return .high }
        if let due = f.due {
            let ahead = due.timeIntervalSince(now)
            switch f.kind {
            case .appointment, .deadline: if ahead > 0 && ahead <= soon { return .high }
            case .changed, .cancelled: if ahead >= 0 && ahead <= changeWindow { return .high }
            default: break
            }
        }
        if quiet { return .low }
        if f.mine { return .normal }
        switch f.kind {
        case .appointment, .deadline, .changed, .cancelled, .question: return .normal
        case .update, .chatter, .promotion: return .low
        }
    }

    nonisolated static func order<T>(
        _ items: [T], now: Date, level: (T) -> DoppLevel, due: (T) -> Date?, date: (T) -> Date
    ) -> [T] {
        items.map { ($0, level($0), due($0).flatMap { $0 > now ? $0 : nil }, date($0)) }
            .sorted { a, b in
                if a.1 != b.1 { return a.1 > b.1 }
                switch (a.2, b.2) {
                case (let x?, let y?): if x != y { return x < y }
                case (.some, nil): return true
                case (nil, .some): return false
                case (nil, nil): break
                }
                return a.3 > b.3
            }
            .map(\.0)
    }
}

extension DoppSortedNotice {
    func facts(entry: DoppAutoEntry?, open: (String) -> Bool) -> DoppLevel.Facts {
        var due: Date?
        if let e = entry, !e.undone, let d = e.due {
            switch kind {
            case .appointment, .deadline: if e.outcome == .added, e.reminder.map(open) == true { due = d }
            case .changed, .cancelled: if e.outcome != .completed { due = d }
            default: break
            }
        }
        return .init(
            kind: kind, calling: calling == true, vip: vip == true, mine: mine == true, due: due, seen: seen == true)
    }

    func waitsForMe(_ entry: DoppAutoEntry?) -> Bool {
        guard findsMe, seen != true else { return false }
        guard let e = entry else { return self.entry == nil }
        return e.outcome == .question && !e.undone
    }

    func hasReminder(_ entry: DoppAutoEntry?, open: (String) -> Bool) -> Bool {
        guard let e = entry, !e.undone, e.outcome == .added else { return false }
        return e.reminder.map(open) == true
    }
}
