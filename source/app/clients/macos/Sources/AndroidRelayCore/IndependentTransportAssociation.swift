import Foundation

enum IndependentTransportAssociation {
    static let capability = "independentVideoAssociationV1"
    static func parse(_ value: String?, split: Bool, selected: Bool) throws -> Int32 {
        if !split {
            guard value == nil else { throw V2Error.invalid }
            return 0
        }
        guard selected else { throw V2Error.capabilityRequired }
        switch value {
        case "control": return 1
        case "video": return 2
        default: throw V2Error.invalid
        }
    }
}
