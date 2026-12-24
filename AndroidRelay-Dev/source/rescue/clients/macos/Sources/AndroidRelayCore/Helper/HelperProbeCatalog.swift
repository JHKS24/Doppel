import Foundation

public enum HelperProbeFieldType: String, Sendable {
    case boolean, integer, string, stringArray

    public func accepts(_ value: HelperJSON) -> Bool {
        switch self {
        case .boolean: return value.bool != nil
        case .integer: return value.int != nil
        case .string: return value.string != nil
        case .stringArray: return value.array.map { $0.allSatisfy { $0.string != nil } } ?? false
        }
    }
}

public struct HelperProbeDefinition: Sendable {
    public let id: String
    public let devices: [String]
    public let arguments: HelperJSON
    public let fields: [String: HelperProbeFieldType]
    public let source: [String]
    public let scope: String
    public let timeoutMs: Int64

    public func resolvedScope(arguments: HelperJSON) -> String {
        scope == "endpoint" ? arguments["endpoint"].string! : scope
    }
}

public struct HelperProbeCatalog: Sendable {
    public let definitions: [String: HelperProbeDefinition]
    public static let resultLimitBytes = 16_384
    private static let ids: Set<String> = [
        "phone.network", "phone.wifi", "phone.power", "phone.doppel", "phone.notifications", "mac.network", "mac.adb",
        "screen.progress", "endpoint.reachability",
    ]

    public init(_ table: HelperJSON) throws {
        try HelperWire.closed(table, ["schemaVersion", "probes"])
        guard table["schemaVersion"].int == 1 else { throw HelperError.unsupported }
        try Self.validateText(table)
        guard let entries = table["probes"].array else { throw HelperError.invalid }
        var definitions = [String: HelperProbeDefinition]()
        for row in entries {
            try HelperWire.closed(row, ["id", "devices", "arguments", "fields", "source", "scope", "timeoutMs"])
            guard let id = row["id"].string, Self.ids.contains(id), definitions[id] == nil,
                let devices = row["devices"].array, let fields = row["fields"].object, !fields.isEmpty,
                let sources = row["source"].array, !sources.isEmpty,
                row["timeoutMs"].int == 10_000
            else { throw HelperError.invalid }
            let expectedDevices =
                id == "endpoint.reachability" ? ["mac", "phone"] : [id.hasPrefix("phone.") ? "phone" : "mac"]
            guard devices == expectedDevices.map(HelperJSON.string),
                sources.allSatisfy({ $0.string?.isEmpty == false }),
                Set(sources.compactMap(\.string)).count == sources.count,
                row["scope"].string
                    == (id == "endpoint.reachability" ? "endpoint" : id == "screen.progress" ? "mainScreen" : "local"),
                row["arguments"] == Self.argumentSchema(endpoint: id == "endpoint.reachability")
            else { throw HelperError.invalid }
            var types = [String: HelperProbeFieldType]()
            for (name, value) in fields {
                guard name.range(of: #"^[a-z][A-Za-z0-9]*$"#, options: .regularExpression) != nil,
                    let type = value.string.flatMap(HelperProbeFieldType.init(rawValue:))
                else { throw HelperError.invalid }
                types[name] = type
            }
            definitions[id] = .init(
                id: id, devices: expectedDevices, arguments: row["arguments"], fields: types,
                source: sources.compactMap(\.string), scope: row["scope"].string!, timeoutMs: 10_000)
        }
        guard Set(definitions.keys) == Self.ids else { throw HelperError.invalid }
        self.definitions = definitions
    }

    public func definition(_ id: String) throws -> HelperProbeDefinition {
        guard let value = definitions[id] else { throw HelperError.unsupported }
        return value
    }

    public func validate(id: String, device: String, arguments: HelperJSON) throws -> HelperProbeDefinition {
        let definition = try definition(id)
        guard definition.devices.contains(device) else { throw HelperError.forbidden }
        try HelperRules.validate(arguments, schema: definition.arguments)
        return definition
    }

    private static func argumentSchema(endpoint: Bool) -> HelperJSON {
        .object([
            "type": .string("object"), "additionalProperties": .bool(false),
            "required": .array(endpoint ? [.string("endpoint")] : []),
            "properties": .object(
                endpoint
                    ? [
                        "endpoint": .object([
                            "type": .string("string"), "enum": .array([.string("peer"), .string("relay")]),
                        ])
                    ] : [:]),
        ])
    }

    private static func validateText(_ value: HelperJSON) throws {
        if let text = value.string, text.contains("\0") || text.contains("\n") { throw HelperError.invalid }
        for item in value.array ?? [] { try validateText(item) }
        for (key, item) in value.object ?? [:] {
            try validateText(.string(key))
            try validateText(item)
        }
    }
}
