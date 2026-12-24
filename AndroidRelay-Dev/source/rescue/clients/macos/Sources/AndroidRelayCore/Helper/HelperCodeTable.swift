import Foundation

public final class HelperCodeTable: Sendable {
    public struct Meaning: Equatable, Sendable { public let family: String, meaning: String }
    private struct Row: Decodable { let source: String, code: Int64, family: String, meaning: String }
    private struct Field: Decodable, Sendable {
        let name: String, divisor: Int64, modulus: Int64, labels: [String: String]?
    }
    private struct Rule: Decodable, Sendable {
        let source: String, family: String, baseCode: Int64, count: Int64, meaningTemplate: String, fields: [Field]
        func decode(_ code: Int64) -> Meaning? {
            let offset = code - baseCode
            guard offset >= 0, offset < count else { return nil }
            var text = meaningTemplate
            for field in fields {
                let number = String(offset / field.divisor % field.modulus)
                let value: String
                if let labels = field.labels {
                    guard let label = labels[number] else { return nil }
                    value = label
                } else {
                    value = number
                }
                text = text.replacingOccurrences(of: "{\(field.name)}", with: value)
            }
            return Meaning(family: family, meaning: text)
        }
    }
    private struct Document: Decodable { let version: Int, entries: [Row], ranges: [Rule] }
    private let rows: [String: [Int64: Meaning]], ranges: [String: [Rule]]
    public static let shared: Result<HelperCodeTable, Error> = Result {
        try HelperCodeTable(data: HelperRules.resource("codes.json"))
    }
    public init(data: Data) throws {
        let document = try JSONDecoder().decode(Document.self, from: data)
        guard document.version == 2 else { throw HelperError.invalid }
        var rows = [String: [Int64: Meaning]]()
        for row in document.entries {
            rows[row.source, default: [:]][row.code] = Meaning(family: row.family, meaning: row.meaning)
        }
        self.rows = rows
        self.ranges = Dictionary(grouping: document.ranges, by: \.source).mapValues {
            $0.sorted { $0.baseCode < $1.baseCode }
        }
    }
    public func lookup(source: String, code: Int64) -> Meaning? {
        if let row = rows[source]?[code] { return row }
        let rules = ranges[source] ?? []
        var low = 0
        var high = rules.count
        while low < high {
            let mid = (low + high) / 2
            if rules[mid].baseCode <= code { low = mid + 1 } else { high = mid }
        }
        return low > 0 ? rules[low - 1].decode(code) : nil
    }
}
