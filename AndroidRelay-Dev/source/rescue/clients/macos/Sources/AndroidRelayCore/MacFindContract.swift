import Foundation

public enum MacFindContract {
    public static let capability = "macFindV1"
    public static let maximumSounds = 5
    public static let maximumBytes = 256 * 1024
    public static let durationMs = 60_000
    public static func validName(_ name: String) -> Bool {
        !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && name.utf8.count <= 255
            && name.rangeOfCharacter(from: .controlCharacters) == nil && !name.contains("/") && !name.contains("\\")
    }
    public static func custom(_ id: String) -> Bool {
        UUID(uuidString: id)?.uuidString.lowercased() == id
    }
}

public enum MacFindTone: String, Codable, CaseIterable, Sendable {
    case bell, drop, signal, whistle
}

public enum MacFindLid: String, Codable, Sendable {
    case unknown, open, closed
}

public enum MacFindSilence: String, Codable, Sendable {
    case soundOff, call, output
}

public struct MacFindSound: Codable, Equatable, Sendable, Identifiable {
    public let id: String
    public let name: String

    public init(id: String, name: String) {
        self.id = id
        self.name = name
    }

    public init(from decoder: Decoder) throws {
        try rejectMacControlUnknownFields(decoder, allowed: ["id", "name"])
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(id: try c.decode(String.self, forKey: .id), name: try c.decode(String.self, forKey: .name))
    }

    public var valid: Bool { MacFindContract.custom(id) && MacFindContract.validName(name) }
}

public struct MacFindLibrary: Codable, Equatable, Sendable {
    public var selected: String
    public var sounds: [MacFindSound]

    public init(selected: String = MacFindTone.bell.rawValue, sounds: [MacFindSound] = []) {
        self.selected = selected
        self.sounds = sounds
    }

    public init(from decoder: Decoder) throws {
        try rejectMacControlUnknownFields(decoder, allowed: ["selected", "sounds"])
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            selected: try c.decode(String.self, forKey: .selected),
            sounds: try c.decode([MacFindSound].self, forKey: .sounds))
    }

    public func contains(_ id: String) -> Bool {
        MacFindTone(rawValue: id) != nil || sounds.contains { $0.id == id }
    }

    public var valid: Bool {
        sounds.count <= MacFindContract.maximumSounds && sounds.allSatisfy(\.valid)
            && Set(sounds.map(\.id)).count == sounds.count && contains(selected)
    }
}

public struct MacFindInput: Codable, Equatable, Sendable {
    public enum Operation: String, Codable, Sendable { case watch, ring, display, select, add, delete, read }
    public let operation: Operation
    public var startsFind: Bool { operation == .ring || operation == .display }
    public let id: String?
    public let name: String?
    public let audio: Data?

    public init(_ operation: Operation, id: String? = nil, name: String? = nil, audio: Data? = nil) {
        self.operation = operation
        self.id = id
        self.name = name
        self.audio = audio
    }

    public init(from decoder: Decoder) throws {
        try rejectMacControlUnknownFields(decoder, allowed: ["operation", "id", "name", "audio"])
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            try c.decode(Operation.self, forKey: .operation), id: try c.decodeIfPresent(String.self, forKey: .id),
            name: try c.decodeIfPresent(String.self, forKey: .name),
            audio: try c.decodeIfPresent(Data.self, forKey: .audio))
    }

    public var valid: Bool {
        if operation == .add {
            return id == nil && name.map(MacFindContract.validName) == true
                && (1...MacFindContract.maximumBytes).contains(audio?.count ?? 0)
        }
        guard name == nil, audio == nil else { return false }
        if operation == .watch || operation == .display { return id == nil }
        if operation == .ring && id == nil { return true }
        guard let id else { return false }
        return MacFindContract.custom(id)
            || ((operation == .select || operation == .ring) && MacFindTone(rawValue: id) != nil)
    }
}

public struct MacFindReport: Codable, Equatable, Sendable {
    public let revision: Int64
    public let soundEnabled: Bool
    public let library: MacFindLibrary
    public let lid: MacFindLid?
    public let shownToken: String?
    public let startedAtMs: Int64?
    public let remainingMs: Int
    public let reason: MacFindSilence?
    public let audio: Data?

    public init(
        revision: Int64, soundEnabled: Bool, library: MacFindLibrary, lid: MacFindLid? = nil,
        shownToken: String? = nil, startedAtMs: Int64? = nil, remainingMs: Int = 0,
        reason: MacFindSilence? = nil, audio: Data? = nil
    ) {
        self.revision = revision
        self.soundEnabled = soundEnabled
        self.library = library
        self.lid = lid
        self.shownToken = shownToken
        self.startedAtMs = startedAtMs
        self.remainingMs = remainingMs
        self.reason = reason
        self.audio = audio
    }

    public init(from decoder: Decoder) throws {
        try rejectMacControlUnknownFields(
            decoder,
            allowed: [
                "revision", "soundEnabled", "library", "lid", "shownToken",
                "startedAtMs", "remainingMs", "reason", "audio",
            ])
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            revision: try c.decode(Int64.self, forKey: .revision),
            soundEnabled: try c.decode(Bool.self, forKey: .soundEnabled),
            library: try c.decode(MacFindLibrary.self, forKey: .library),
            lid: try c.decodeIfPresent(MacFindLid.self, forKey: .lid),
            shownToken: try c.decodeIfPresent(String.self, forKey: .shownToken),
            startedAtMs: try c.decodeIfPresent(Int64.self, forKey: .startedAtMs),
            remainingMs: try c.decode(Int.self, forKey: .remainingMs),
            reason: try c.decodeIfPresent(MacFindSilence.self, forKey: .reason),
            audio: try c.decodeIfPresent(Data.self, forKey: .audio))
    }

    func validate(active: Bool?, token: String?) throws {
        guard revision >= 0, library.valid, let active, active == (startedAtMs != nil),
            (0...MacFindContract.durationMs).contains(remainingMs)
        else { throw V2Error.invalid }
        if let audio, !(1...MacFindContract.maximumBytes).contains(audio.count) { throw V2Error.invalid }
        if let shownToken {
            guard UUID(uuidString: shownToken) != nil, remainingMs > 0,
                active
                    ? (token == shownToken && reason == nil && (startedAtMs ?? 0) > 0) : (reason != nil && token == nil)
            else { throw V2Error.invalid }
        } else if active || remainingMs != 0 || reason != nil {
            throw V2Error.invalid
        }
    }
}
