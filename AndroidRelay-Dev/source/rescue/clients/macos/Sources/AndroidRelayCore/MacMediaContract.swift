import Foundation

public struct MacMediaInput: Codable, Equatable, Sendable {
    public enum Operation: String, Codable, Sendable { case play, pause, next, previous, seek }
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
    public func validate() throws {
        guard Self.players.contains(playerID), revision.utf8.count == 64,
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
public struct MacMediaPlayer: Codable, Equatable, Sendable {
    private enum CodingKeys: String, CodingKey {
        case id, name, revision, title, artist, playing, position, duration, error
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
    public init(
        id: String, name: String, revision: String? = nil, title: String? = nil, artist: String? = nil,
        playing: Bool? = nil, position: Double? = nil, duration: Double? = nil, error: MacControlErrorCode? = nil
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
    }
    public init(from decoder: Decoder) throws {
        let all = try decoder.container(keyedBy: MacMediaField.self)
        guard
            all.allKeys.allSatisfy({
                ["id", "name", "revision", "title", "artist", "playing", "position", "duration", "error"].contains(
                    $0.stringValue)
            })
        else { throw MacControlErrorCode.invalidRequest }
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            id: try c.decode(String.self, forKey: .id), name: try c.decode(String.self, forKey: .name),
            revision: try c.decodeIfPresent(String.self, forKey: .revision),
            title: try c.decodeIfPresent(String.self, forKey: .title),
            artist: try c.decodeIfPresent(String.self, forKey: .artist),
            playing: try c.decodeIfPresent(Bool.self, forKey: .playing),
            position: try c.decodeIfPresent(Double.self, forKey: .position),
            duration: try c.decodeIfPresent(Double.self, forKey: .duration),
            error: try c.decodeIfPresent(MacControlErrorCode.self, forKey: .error))
        try validate()
    }
    public func validate() throws {
        guard MacMediaInput.players.contains(id), name.utf8.count <= 96,
            (title?.utf8.count ?? 0) <= 256, (artist?.utf8.count ?? 0) <= 256
        else { throw MacControlErrorCode.invalidRequest }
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
