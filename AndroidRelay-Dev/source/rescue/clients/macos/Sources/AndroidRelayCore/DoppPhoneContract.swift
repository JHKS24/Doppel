import Foundation

public enum DoppPhoneContract {
    public static let capability = "doppRemindersV1"
    public static let action = "doppReminders"
    public static let maximumItems = 200
    public static let maximumActions = 100
    public static let maximumSorted = 100

    public struct Sorted: Codable, Equatable, Sendable {
        public var id: String
        public var group: String
        public var line: String
        public var app: String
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
        public var kind: String?
        public var calling: Bool?
        public var vip: Bool?
        public var mine: Bool?
        public var due: Int64?
        public var reminded: Bool?
        public var seen: Bool?
        public var undone: Bool?

        public init(
            id: String, group: String, line: String, app: String, sender: String, package: String, date: Int64,
            did: String, entry: String?, ask: Bool, who: String? = nil, important: Bool? = nil, call: String? = nil,
            callText: String? = nil, detail: String? = nil, meetAt: Int64? = nil, kind: String? = nil,
            calling: Bool? = nil,
            vip: Bool? = nil, mine: Bool? = nil, due: Int64? = nil, reminded: Bool? = nil, seen: Bool? = nil,
            undone: Bool? = nil
        ) {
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
            self.sender = sender
            self.package = package
            self.date = date
            self.did = did
            self.entry = entry
            self.ask = ask
        }
    }

    public struct Item: Codable, Equatable, Sendable {
        public var id: String
        public var title: String
        public var due: Int64
        public var hasTime: Bool
        public var alarm: Int64
        public var app: String
        public var sender: String
        public var from: String?
        public var package: String?
        public var kind: String?

        public init(
            id: String, title: String, due: Int64, hasTime: Bool, alarm: Int64, app: String, sender: String,
            from: String? = nil,
            package: String? = nil, kind: String? = nil
        ) {
            self.from = from
            self.package = package
            self.kind = kind
            self.id = id
            self.title = title
            self.due = due
            self.hasTime = hasTime
            self.alarm = alarm
            self.app = app
            self.sender = sender
        }
    }

    public struct Snapshot: Codable, Equatable, Sendable {
        public var revision: Int64
        public var enabled: Bool
        public var items: [Item]
        public var acked: [String]
        public var sorted: [Sorted]?
        public var today: [String: Int]?

        public init(
            revision: Int64, enabled: Bool, items: [Item], acked: [String], sorted: [Sorted]? = nil,
            today: [String: Int]? = nil
        ) {
            self.revision = revision
            self.enabled = enabled
            self.items = items
            self.acked = acked
            self.sorted = sorted
            self.today = today
        }

        public func payload() throws -> String {
            String(decoding: try JSONEncoder().encode(self), as: UTF8.self)
        }
    }

    public enum Kind: String, Codable, Sendable { case done, undo, remind, meet, seen }

    public struct Action: Codable, Equatable, Sendable {
        public var actionId: String
        public var id: String
        public var kind: Kind
        public var at: Int64?

        public init(actionId: String, id: String, kind: Kind, at: Int64? = nil) {
            self.actionId = actionId
            self.id = id
            self.kind = kind
            self.at = at
        }
    }

    public struct Reply: Codable, Equatable, Sendable {
        public var revision: Int64
        public var actions: [Action]

        public init(revision: Int64, actions: [Action]) {
            self.revision = revision
            self.actions = actions
        }
    }
}
