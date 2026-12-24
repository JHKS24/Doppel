import Foundation

public enum ADBDeviceParser {
    public static func parse(_ output: String) -> [AndroidDevice] {
        var seen = Set<String>()
        return
            output
            .split(whereSeparator: \Character.isNewline)
            .drop(while: { $0.trimmingCharacters(in: .whitespaces).isEmpty })
            .compactMap(parseLine)
            .filter { seen.insert($0.serial).inserted }
    }

    private static func parseLine(_ rawLine: Substring) -> AndroidDevice? {
        let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !line.isEmpty, !line.hasPrefix("List of devices attached"), !line.hasPrefix("*") else {
            return nil
        }

        let fields = line.split(whereSeparator: \Character.isWhitespace).map(String.init)
        guard fields.count >= 2 else { return nil }

        let serial = fields[0]
        let authorization = DeviceAuthorization(rawValue: fields[1]) ?? .unknown
        let metadata = Dictionary(
            fields.dropFirst(2).compactMap { field -> (String, String)? in
                guard let separator = field.firstIndex(of: ":") else { return nil }
                return (String(field[..<separator]), String(field[field.index(after: separator)...]))
            }, uniquingKeysWith: { first, _ in first }
        )

        return AndroidDevice(
            serial: serial,
            authorization: authorization,
            transport: transport(serial: serial, metadata: metadata),
            model: metadata["model"],
            product: metadata["product"]
        )
    }

    static func tlsConnectInstance(_ serial: String) -> String? {
        let suffix = "._adb-tls-connect._tcp"
        guard serial.hasSuffix(suffix) else { return nil }
        let instance = String(serial.dropLast(suffix.count))
        guard !instance.isEmpty, instance.utf8.count <= 200,
            instance.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-") })
        else { return nil }
        return instance
    }

    private static func transport(serial: String, metadata: [String: String]) -> DeviceTransport {
        if serial.hasPrefix("emulator-") { return .emulator }
        if metadata["usb"] != nil { return .usb }
        if (serial.contains(":") && NetworkEndpoint.parse(serial) != nil) || tlsConnectInstance(serial) != nil {
            return .network
        }
        return .unknown
    }
}
