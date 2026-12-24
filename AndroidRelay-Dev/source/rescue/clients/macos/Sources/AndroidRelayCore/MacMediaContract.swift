import Foundation

public struct MacArtworkRequest: Codable, Equatable, Sendable {
    public let pixels: Int
    public let cached: [String]

    public init(pixels: Int, cached: [String]) {
        self.pixels = pixels
        self.cached = cached
    }

    private enum CodingKeys: CodingKey { case pixels, cached }
    public init(from decoder: Decoder) throws {
        try rejectMacControlUnknownFields(decoder, allowed: ["pixels", "cached"])
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            pixels: try fields.decode(Int.self, forKey: .pixels),
            cached: try fields.decode([String].self, forKey: .cached))
        try validate()
    }

    public func validate() throws {
        guard pixels == 96 || pixels == 600, cached.count <= 8, Set(cached).count == cached.count,
            cached.allSatisfy({ macControlHex($0, length: 64) })
        else { throw MacControlErrorCode.invalidRequest }
    }
}

public struct MacMediaArtwork: Codable, Equatable, Sendable, CustomStringConvertible {
    public let id: String
    public let pixels: Int
    public let jpeg: Data?
    public var description: String { "MacMediaArtwork(\(pixels))" }

    public init(id: String, pixels: Int, jpeg: Data? = nil) {
        self.id = id
        self.pixels = pixels
        self.jpeg = jpeg
    }

    private enum CodingKeys: CodingKey { case id, pixels, jpeg }
    public init(from decoder: Decoder) throws {
        try rejectMacControlUnknownFields(decoder, allowed: ["id", "pixels", "jpeg"])
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            id: try fields.decode(String.self, forKey: .id), pixels: try fields.decode(Int.self, forKey: .pixels),
            jpeg: fields.contains(.jpeg) ? try fields.decode(Data.self, forKey: .jpeg) : nil)
        try validate()
    }

    public func validate() throws {
        guard macControlHex(id, length: 64), pixels == 96 || pixels == 600 else {
            throw MacControlErrorCode.invalidRequest
        }
        if let jpeg {
            guard jpeg.count < 120_000, jpeg.starts(with: [0xff, 0xd8]), jpeg.suffix(2).elementsEqual([0xff, 0xd9])
            else { throw MacControlErrorCode.invalidRequest }
        }
    }
}

public struct MacMediaInput: Codable, Equatable, Sendable {
    public enum Operation: String, Codable, CaseIterable, Sendable { case play, pause, next, previous, seek }
    public let playerID: String
    public let revision: String
    public let operation: Operation
    public let position: Double?
    public init(playerID: String, revision: String, operation: Operation, position: Double? = nil) {
        self.playerID = playerID
        self.revision = revision
        self.operation = operation
        self.position = position
    }
    public static let players: Set<String> = ["com.apple.Music", "com.spotify.client"]
    public static func acceptsPlayerID(_ id: String) -> Bool {
        guard id.utf8.count <= 255, id.contains(".") else { return false }
        return id.split(separator: ".", omittingEmptySubsequences: false).allSatisfy { part in
            !part.isEmpty && part.first != "-" && part.last != "-"
                && part.utf8.allSatisfy {
                    (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) || $0 == 45
                }
        }
    }
    public func validate() throws {
        guard Self.acceptsPlayerID(playerID), revision.utf8.count == 64,
            revision.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }),
            operation == .seek
                ? position != nil && position!.isFinite && position! >= 0 && position! <= 604800 : position == nil
        else { throw MacControlErrorCode.invalidRequest }
    }
    private enum CodingKeys: String, CodingKey { case playerID, revision, operation, position }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: MacMediaField.self)
        guard c.allKeys.allSatisfy({ ["playerID", "revision", "operation", "position"].contains($0.stringValue) })
        else { throw MacControlErrorCode.invalidRequest }
        let v = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            playerID: try v.decode(String.self, forKey: .playerID),
            revision: try v.decode(String.self, forKey: .revision),
            operation: try v.decode(Operation.self, forKey: .operation),
            position: try v.decodeIfPresent(Double.self, forKey: .position))
        try validate()
    }
}
private struct MacMediaField: CodingKey {
    let stringValue: String
    var intValue: Int? { nil }
    init?(stringValue: String) { self.stringValue = stringValue }
    init?(intValue: Int) { return nil }
}
public struct MacMediaPlayer: Codable, Equatable, Sendable, CustomStringConvertible {
    private enum CodingKeys: String, CodingKey {
        case id, name, revision, title, artist, playing, position, duration, error, commands, playbackRate, artwork
    }
    public let id: String
    public let name: String
    public let revision: String?
    public let title: String?
    public let artist: String?
    public let playing: Bool?
    public let position: Double?
    public let duration: Double?
    public let error: MacControlErrorCode?
    public let commands: [MacMediaInput.Operation]?
    public let playbackRate: Double?
    public private(set) var artwork: MacMediaArtwork?
    public var description: String { "MacMediaPlayer(\(id))" }
    public init(
        id: String, name: String, revision: String? = nil, title: String? = nil, artist: String? = nil,
        playing: Bool? = nil, position: Double? = nil, duration: Double? = nil, error: MacControlErrorCode? = nil,
        commands: [MacMediaInput.Operation]? = nil, playbackRate: Double? = nil
    ) {
        self.id = id
        self.name = name
        self.revision = revision
        self.title = title
        self.artist = artist
        self.playing = playing
        self.position = position
        self.duration = duration
        self.error = error
        self.commands = commands
        self.playbackRate = playbackRate
    }
    public func withArtwork(_ value: MacMediaArtwork?) -> Self {
        var result = self
        result.artwork = value
        return result
    }
    public init(from decoder: Decoder) throws {
        let all = try decoder.container(keyedBy: MacMediaField.self)
        guard all.allKeys.allSatisfy({ CodingKeys(stringValue: $0.stringValue) != nil }) else {
            throw MacControlErrorCode.invalidRequest
        }
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            id: try c.decode(String.self, forKey: .id), name: try c.decode(String.self, forKey: .name),
            revision: try c.decodeIfPresent(String.self, forKey: .revision),
            title: try c.decodeIfPresent(String.self, forKey: .title),
            artist: try c.decodeIfPresent(String.self, forKey: .artist),
            playing: try c.decodeIfPresent(Bool.self, forKey: .playing),
            position: try c.decodeIfPresent(Double.self, forKey: .position),
            duration: try c.decodeIfPresent(Double.self, forKey: .duration),
            error: try c.decodeIfPresent(MacControlErrorCode.self, forKey: .error),
            commands: try c.decodeIfPresent([MacMediaInput.Operation].self, forKey: .commands),
            playbackRate: try c.decodeIfPresent(Double.self, forKey: .playbackRate))
        artwork = try c.decodeIfPresent(MacMediaArtwork.self, forKey: .artwork)
        try validate()
    }
    public func validate() throws {
        guard MacMediaInput.acceptsPlayerID(id), name.utf8.count <= 96,
            (title?.utf8.count ?? 0) <= 256, (artist?.utf8.count ?? 0) <= 256
        else { throw MacControlErrorCode.invalidRequest }
        if let artwork {
            guard error == nil else { throw MacControlErrorCode.invalidRequest }
            try artwork.validate()
        }
        if let commands {
            guard error == nil, !name.isEmpty, Set(commands).count == commands.count,
                !commands.contains(.seek) || (duration ?? 0) > 0,
                !MacMediaInput.players.contains(id) || commands.isEmpty
            else { throw MacControlErrorCode.invalidRequest }
        } else {
            guard MacMediaInput.players.contains(id), playbackRate == nil else {
                throw MacControlErrorCode.invalidRequest
            }
        }
        if let playbackRate {
            guard playbackRate.isFinite, (0...16).contains(playbackRate) else {
                throw MacControlErrorCode.invalidRequest
            }
        }
        if let revision { try MacMediaInput(playerID: id, revision: revision, operation: .play).validate() }
        if let duration {
            guard duration.isFinite && (0...604800).contains(duration) else { throw MacControlErrorCode.invalidRequest }
        }
        if let position {
            guard position.isFinite && position >= 0 && position <= (duration ?? 604800) else {
                throw MacControlErrorCode.invalidRequest
            }
        }
        if error == nil {
            guard revision != nil, playing != nil, position != nil, duration != nil else {
                throw MacControlErrorCode.invalidRequest
            }
        }
    }
}
