import Foundation

enum DoppLevel: Int, Comparable, Sendable {
    case low, normal, high

    static func < (a: DoppLevel, b: DoppLevel) -> Bool { a.rawValue < b.rawValue }

    struct Facts: Equatable, Sendable {
        var kind: DoppKind
        var calling = false
        var weight = 0
        var mine = false
        var due: Date?
        var seen = false
        var effectiveWeight: Int { seen || kind == .chatter ? min(0, weight) : weight }
    }

    nonisolated static let soon: TimeInterval = 3 * 3600
    nonisolated static let changeWindow: TimeInterval = 24 * 3600

    nonisolated static func of(_ f: Facts, now: Date) -> DoppLevel {
        var points: Int
        switch f.kind {
        case .promotion, .spam: return .low
        case .appointment, .deadline, .changed, .cancelled, .question: points = 2
        case .update: points = 1
        case .chatter: points = 0
        }
        if !f.seen {
            if f.calling { points += 4 }
            if f.mine { points += 1 }
        }
        if let due = f.due {
            let ahead = due.timeIntervalSince(now)
            switch f.kind {
            case .appointment, .deadline: if ahead > 0 && ahead <= soon { points += 3 }
            case .changed, .cancelled: if ahead >= 0 && ahead <= changeWindow { points += 3 }
            default: break
            }
        }
        points += f.effectiveWeight
        return points >= 4 ? .high : points >= 2 ? .normal : .low
    }

    nonisolated static func order<T>(
        _ items: [T], now: Date, level: (T) -> DoppLevel, due: (T) -> Date?,
        weight: (T) -> Int = { _ in 0 }, date: (T) -> Date
    ) -> [T] {
        items.map { ($0, level($0), due($0).flatMap { $0 > now ? $0 : nil }, weight($0), date($0)) }
            .sorted { a, b in
                if a.1 != b.1 { return a.1 > b.1 }
                switch (a.2, b.2) {
                case (let x?, let y?): if x != y { return x < y }
                case (.some, nil): return true
                case (nil, .some): return false
                case (nil, nil): break
                }
                if a.3 != b.3 { return a.3 > b.3 }
                return a.4 > b.4
            }
            .map(\.0)
    }
}

extension DoppAutoEntry {
    func facts(record: DoppSortedNotice?, memory: DoppMemory, open: (String) -> Bool) -> DoppLevel.Facts {
        if let record { return record.facts(entry: self, memory: memory, open: open) }
        let when = outcome == .added && !undone && reminder.map(open) == true ? due : nil
        return .init(
            kind: kind,
            weight: memory.weight(
                package: package, profile: profile, isCurrent: isCurrent, sender: sender, speaker: speaker), due: when)
    }
}

extension DoppSortedNotice {
    func facts(entry: DoppAutoEntry?, memory: DoppMemory = DoppMemory(), open: (String) -> Bool) -> DoppLevel.Facts {
        var due: Date?
        if let e = entry, !e.undone, let d = e.due {
            switch kind {
            case .appointment, .deadline: if e.outcome == .added, e.reminder.map(open) == true { due = d }
            case .changed, .cancelled: if e.outcome != .completed { due = d }
            default: break
            }
        }
        return .init(
            kind: kind, calling: calling == true, weight: weight(in: memory), mine: mine == true, due: due,
            seen: seen == true)
    }

    func waitsForMe(_ entry: DoppAutoEntry?, memory: DoppMemory) -> Bool {
        guard findsMe(in: memory), seen != true else { return false }
        guard let e = entry else { return self.entry == nil }
        return e.outcome == .question && !e.undone
    }

    func hasReminder(_ entry: DoppAutoEntry?, open: (String) -> Bool) -> Bool {
        guard let e = entry, !e.undone, e.outcome == .added else { return false }
        return e.reminder.map(open) == true
    }
}
