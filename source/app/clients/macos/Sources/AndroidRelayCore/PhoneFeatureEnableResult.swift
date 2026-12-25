import Foundation

public struct PhoneFeatureEnableResult: Codable, Equatable, Sendable {
    public enum Outcome: String, Codable, Sendable { case enabled, pending, blocked, permissionRequired }
    public struct Result: Codable, Equatable, Sendable {
        public let featureID: String
        public let outcome: Outcome
        public init(featureID: String, outcome: Outcome) {
            self.featureID = featureID
            self.outcome = outcome
        }
        private enum CodingKeys: String, CodingKey { case featureID, outcome }
        public init(from decoder: Decoder) throws {
            try rejectMacControlUnknownFields(decoder, allowed: ["featureID", "outcome"])
            let c = try decoder.container(keyedBy: CodingKeys.self)
            self.init(
                featureID: try c.decode(String.self, forKey: .featureID),
                outcome: try c.decode(Outcome.self, forKey: .outcome))
        }
    }
    public let results: [Result]
    public init(results: [Result]) { self.results = results }
    private enum CodingKeys: String, CodingKey { case results }
    public init(from decoder: Decoder) throws {
        try rejectMacControlUnknownFields(decoder, allowed: ["results"])
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(results: try c.decode([Result].self, forKey: .results))
        try validate()
    }
    public func validate() throws {
        let expected = Set(["connection"] + ProductFeature.allCases.map { "feature." + $0.rawValue })
        guard results.count == expected.count, Set(results.map(\.featureID)) == expected else { throw V2Error.invalid }
    }
}
