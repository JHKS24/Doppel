import Foundation

public enum DoppPhoneContract {
    public static let capability = "doppRemindersV1"
    public static let action = "doppReminders"
    public static let maximumItems = 200
    public static let maximumActions = 100
    public static let maximumSorted = 100
    public static let maximumApps = 300
    public static let maximumRings = 8
    public static let features = ["rings", "travel", "remindAt", "schedule", "history"]
    public static let departureFeatures = features + ["departuresOnly"]
    public static let keepsItemsVersion: Int64 = 305

    public struct Ring: Codable, Equatable, Sendable {
        public var at: Int64
        public var kind: String

        public init(at: Int64, kind: String) {
            self.at = at
            self.kind = kind
        }
    }

    public struct App: Codable, Equatable, Sendable {
        public let id: String
        public let package: String
        public let name: String
        public let profile: String?
        public let priority: String
        public let chosenAt: Int64?

        public init(
            id: String, package: String, name: String, profile: String?, priority: String, chosenAt: Int64? = nil
        ) {
            self.id = id
            self.package = package
            self.name = name
            self.profile = profile
            self.priority = priority
            self.chosenAt = chosenAt
        }
    }

    public struct Sorted: Codable, Equatable, Identifiable, Sendable {
        public var id: String
        public var group: String
        public var line: String
        public var app: String
        public var appID: String?
        public var sender: String
        public var package: String
        public var date: Int64
        public var did: String
        public var entry: String?
        public var ask: Bool
        public var who: String?
        public var important: Bool?
        public var call: String?
        public var callText: String?
        public var detail: String?
        public var meetAt: Int64?
        public var meetTimed: Bool?
        public var kind: String?
        public var calling: Bool?
        public var vip: Bool?
        public var weight: Int?
        public var mine: Bool?
        public var due: Int64?
        public var dueDay: String?
        public var reminded: Bool?
        public var seen: Bool?
        public var undone: Bool?
        public var askTime: Bool?
        public var noTime: Bool?

        public init(
            id: String, group: String, line: String, app: String, sender: String, package: String, date: Int64,
            did: String, entry: String?, ask: Bool, who: String? = nil, important: Bool? = nil, call: String? = nil,
            callText: String? = nil, detail: String? = nil, meetAt: Int64? = nil, kind: String? = nil,
            calling: Bool? = nil,
            vip: Bool? = nil, mine: Bool? = nil, due: Int64? = nil, reminded: Bool? = nil, seen: Bool? = nil,
            undone: Bool? = nil,
            weight: Int? = nil, appID: String? = nil
        ) {
            self.weight = weight
            self.seen = seen
            self.undone = undone
            self.kind = kind
            self.calling = calling
            self.vip = vip
            self.mine = mine
            self.due = due
            self.reminded = reminded
            self.detail = detail
            self.meetAt = meetAt
            self.who = who
            self.important = important
            self.call = call
            self.callText = callText
            self.id = id
            self.group = group
            self.line = line
            self.app = app
            self.appID = appID
            self.sender = sender
            self.package = package
            self.date = date
            self.did = did
            self.entry = entry
            self.ask = ask
        }
    }

    public struct Previous: Codable, Equatable, Sendable {
        public let due: Int64
        public let hasTime: Bool
        public let changedAt: Int64
        public let allDayTime: Int64?
        public let dueDay: String?

        public init(due: Int64, hasTime: Bool, changedAt: Int64, allDayTime: Int64? = nil, dueDay: String? = nil) {
            self.due = due
            self.hasTime = hasTime
            self.changedAt = changedAt
            self.allDayTime = allDayTime
            self.dueDay = dueDay
        }
    }

    public struct Item: Codable, Equatable, Sendable {
        public var id: String
        public var title: String
        public var due: Int64
        public var dueDay: String?
        public var hasTime: Bool
        public var alarm: Int64
        public var app: String
        public var appID: String?
        public var sender: String
        public var from: String?
        public var package: String?
        public var kind: String?
        public var weight: Int?
        public var date: Int64?
        public var rings: [Ring]?
        public var baseRings: [Ring]?
        public var travel: Int?
        public var advance: Int?
        public var previous: [Previous]?
        public var endedAt: Int64?
        public var completed: Bool?
        public var restoredAt: Int64?

        public init(
            id: String, title: String, due: Int64, hasTime: Bool, alarm: Int64, app: String, sender: String,
            from: String? = nil,
            package: String? = nil, kind: String? = nil, weight: Int? = nil, date: Int64? = nil, appID: String? = nil,
            rings: [Ring]? = nil, travel: Int? = nil, baseRings: [Ring]? = nil, dueDay: String? = nil,
            advance: Int? = nil
        ) {
            self.advance = advance
            self.dueDay = dueDay
            self.baseRings = baseRings
            self.rings = rings
            self.travel = travel
            self.weight = weight
            self.date = date
            self.from = from
            self.package = package
            self.kind = kind
            self.id = id
            self.title = title
            self.due = due
            self.hasTime = hasTime
            self.alarm = alarm
            self.app = app
            self.appID = appID
            self.sender = sender
        }
    }

    public struct Snapshot: Codable, Equatable, Sendable {
        public var revision: Int64
        public var enabled: Bool
        public var items: [Item]
        public var recent: [Item]?
        public var acked: [String]
        public var sorted: [Sorted]?
        public var today: [String: Int]?
        public var apps: [App]?
        public var features: [String]?
        public var base: Int64?
        public var gone: [String]?
        public var keepsItems: Bool?

        public init(
            revision: Int64, enabled: Bool, items: [Item], acked: [String], sorted: [Sorted]? = nil,
            today: [String: Int]? = nil, apps: [App]? = nil, features: [String]? = nil
        ) {
            self.features = features
            self.revision = revision
            self.enabled = enabled
            self.items = items
            self.acked = acked
            self.sorted = sorted
            self.today = today
            self.apps = apps
        }

        public func changes(since base: Int64, sorted old: [Sorted]?, apps known: [App]?) -> Snapshot {
            var result = self
            result.base = base
            if apps == known { result.apps = nil }
            guard let old, let sorted, let rows = ChangedRows.between(old, sorted) else { return result }
            result.sorted = rows.changed
            result.gone = rows.gone
            return result
        }

        public func payload(forPhone version: Int64? = nil) throws -> String {
            let encoder = JSONEncoder()
            var data = try encoder.encode(self)
            let legacy = (version ?? 0) < 300
            let limit = legacy ? 262_144 : 1_048_576
            var compact = self
            if data.count > limit, recent != nil {
                compact.recent = nil
                data = try encoder.encode(compact)
            }
            if data.count > limit, items.contains(where: { $0.previous != nil }) {
                for i in items.indices { compact.items[i].previous = nil }
                data = try encoder.encode(compact)
            }
            for width in [24, 12, 6] where data.count > limit {
                func label(_ value: String) -> String { String(value.prefix(width)) }
                func text(_ value: String) -> String { width == 24 ? value : String(value.prefix(3 * width)) }
                for i in items.indices {
                    compact.items[i].sender = label(items[i].sender)
                    compact.items[i].app = label(items[i].app)
                    compact.items[i].from = items[i].from.map(label)
                    compact.items[i].title = text(items[i].title)
                    if legacy { compact.items[i].baseRings = nil }
                }
                compact.sorted = sorted?.map { row in
                    var short = row
                    short.sender = label(row.sender)
                    short.app = label(row.app)
                    short.who = row.who.map(label)
                    short.call = row.call.map(label)
                    short.callText = row.callText.map(text)
                    short.detail = row.detail.map(text)
                    short.line = text(row.line)
                    return short
                }
                compact.apps = apps?.map {
                    App(
                        id: $0.id, package: $0.package, name: label($0.name), profile: $0.profile,
                        priority: $0.priority, chosenAt: $0.chosenAt)
                }
                data = try encoder.encode(compact)
            }
            return String(decoding: data, as: UTF8.self)
        }
    }

    public enum Kind: String, Codable, Sendable {
        case done, undo, remind, meet, seen, app, travel, remindAt, schedule, restore
    }

    public struct Action: Codable, Equatable, Sendable {
        public var actionId: String
        public var id: String
        public var kind: Kind
        public var at: Int64?
        public var priority: String?
        public var advance: Int?
        public var pickedAt: Int64?
        public var prior: Previous?
        public var previous: [Previous]?

        public init(
            actionId: String, id: String, kind: Kind, at: Int64? = nil, priority: String? = nil, advance: Int? = nil,
            pickedAt: Int64? = nil, prior: Previous? = nil, previous: [Previous]? = nil
        ) {
            self.pickedAt = pickedAt
            self.prior = prior
            self.previous = previous
            self.advance = advance
            self.actionId = actionId
            self.id = id
            self.kind = kind
            self.at = at
            self.priority = priority
        }
    }

    public struct Reply: Codable, Equatable, Sendable {
        public var revision: Int64
        public var actions: [Action]

        public var appParts: [String: String]?
        public var canAlert: Bool?
        public var partial: Bool?
        public var full: Bool?

        public init(
            revision: Int64, actions: [Action], appParts: [String: String]? = nil, canAlert: Bool? = nil,
            partial: Bool? = nil, full: Bool? = nil
        ) {
            self.canAlert = canAlert
            self.partial = partial
            self.full = full
            self.revision = revision
            self.actions = actions
            self.appParts = appParts
        }
    }
}
