import Foundation

public enum ClipboardHistoryContract {
    public static let capability = "clipboardHistoryV1"
    public static let maximumRows = 50
    public static let maximumLetters = 300
    public static let maximumRowTextBytes = 1_200
    public static let maximumPieceBytes = PathManager.directPayloadLimit / 2
    public static let previewPixels = 64...1_600

    public static func preview(of text: String) -> String {
        var result = ""
        var letters = 0
        var bytes = 0
        for letter in text {
            bytes += letter.utf8.count
            guard letters < maximumLetters, bytes <= maximumRowTextBytes else { break }
            result.append(letter)
            letters += 1
        }
        return result
    }
}

public struct ClipboardHistoryQuery: Codable, Equatable, Sendable {
    public enum Operation: String, Codable, CaseIterable, Sendable {
        case list, text, image, toPhone, toMac, pin, unpin, delete
    }
    public let operation: Operation
    public let cursor: UUID?
    public let id: String?
    public let offset: Int?
    public let pixels: Int?

    public init(_ operation: Operation, cursor: UUID? = nil, id: String? = nil, offset: Int? = nil, pixels: Int? = nil)
    {
        self.operation = operation
        self.cursor = cursor
        self.id = id
        self.offset = offset
        self.pixels = pixels
    }
    private enum CodingKeys: String, CodingKey { case operation, cursor, id, offset, pixels }
    public init(from decoder: Decoder) throws {
        try rejectMacControlUnknownFields(decoder, allowed: ["operation", "cursor", "id", "offset", "pixels"])
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            try c.decode(Operation.self, forKey: .operation), cursor: try c.decodeIfPresent(UUID.self, forKey: .cursor),
            id: try c.decodeIfPresent(String.self, forKey: .id),
            offset: try c.decodeIfPresent(Int.self, forKey: .offset),
            pixels: try c.decodeIfPresent(Int.self, forKey: .pixels))
    }
    func validate() throws {
        guard (offset ?? 0) >= 0, operation == .image || pixels == nil else { throw MacControlErrorCode.invalidRequest }
        switch operation {
        case .list:
            guard id == nil, (offset ?? 0) < ClipboardHistoryContract.maximumRows, (offset ?? 0) == 0 || cursor != nil
            else {
                throw MacControlErrorCode.invalidRequest
            }
        case .text, .image:
            guard cursor == nil, id.flatMap(UUID.init(uuidString:)) != nil else {
                throw MacControlErrorCode.invalidRequest
            }
            if operation == .image {
                guard let pixels, ClipboardHistoryContract.previewPixels.contains(pixels) else {
                    throw MacControlErrorCode.invalidRequest
                }
            }
        case .toPhone, .toMac, .pin, .unpin, .delete:
            guard cursor == nil, offset == nil, id.flatMap(UUID.init(uuidString:)) != nil else {
                throw MacControlErrorCode.invalidRequest
            }
        }
    }
}

public struct ClipboardHistoryEntry: Codable, Equatable, Sendable {
    public enum Kind: String, Codable, Sendable { case text, image }
    public enum Origin: String, Codable, Sendable { case mac, phone, unknown }
    public let id: String
    public let kind: Kind
    public let origin: Origin
    public let at: Int64
    public let pinned: Bool
    public let size: Int
    public let text: String?

    public init(id: String, kind: Kind, origin: Origin, at: Int64, pinned: Bool, size: Int, text: String?) {
        self.id = id
        self.kind = kind
        self.origin = origin
        self.at = at
        self.pinned = pinned
        self.size = size
        self.text = text
    }
}

public struct ClipboardHistoryPage: Codable, Equatable, Sendable {
    public let cursor: UUID
    public let rows: [ClipboardHistoryEntry]?
    public let onPhone: String?
    public let piece: Data?
    public let more: Bool?

    public init(
        cursor: UUID, rows: [ClipboardHistoryEntry]? = nil, onPhone: String? = nil, piece: Data? = nil,
        more: Bool? = nil
    ) {
        self.cursor = cursor
        self.rows = rows
        self.onPhone = onPhone
        self.piece = piece
        self.more = more
    }
    public func validate() throws {
        guard rows == nil || piece == nil, piece == nil || piece?.isEmpty == false,
            (piece?.count ?? 0) <= ClipboardHistoryContract.maximumPieceBytes
        else { throw V2Error.invalid }
        if let rows {
            guard rows.count <= ClipboardHistoryContract.maximumRows, Set(rows.map(\.id)).count == rows.count,
                rows.allSatisfy({
                    ($0.text != nil) == ($0.kind == .text) && $0.size > 0
                        && ($0.text?.utf8.count ?? 0) <= ClipboardHistoryContract.maximumRowTextBytes
                })
            else { throw V2Error.invalid }
        }
    }
}
