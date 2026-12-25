import Foundation

public enum ClipboardClockCalibration {
    public static func macMilliseconds(_ phoneMilliseconds: Int64?, offset: Int64?) -> Int64? {
        guard let phoneMilliseconds, phoneMilliseconds > 0, let offset else { return nil }
        let (value, overflow) = phoneMilliseconds.subtractingReportingOverflow(offset)
        return !overflow && value > 0 ? value : nil
    }

    public static func productPayload(_ data: Data, action: String, offset: Int64?) throws -> Data {
        guard offset != nil, action == "clipboardGet" || action == "clipboardImageGet",
            var value = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        else { return data }
        if action == "clipboardGet" {
            value["createdAtMacMilliseconds"] = macMilliseconds(
                value["createdAtMilliseconds"] as? Int64, offset: offset)
        } else if var image = value["image"] as? [String: Any] {
            image["createdAtMacMilliseconds"] = macMilliseconds(image["createdAt"] as? Int64, offset: offset)
            value["image"] = image
        }
        return try JSONSerialization.data(withJSONObject: value)
    }

}
