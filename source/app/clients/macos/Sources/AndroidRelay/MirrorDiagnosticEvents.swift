import Foundation

enum MirrorDecoderSelection: String, Sendable { case videoToolbox, software }

enum MirrorDiagnosticEvent: String, Sendable, CaseIterable {
    case launched, firstFrame, windowClosed, commandFailed, terminated
    case videoToolboxSelected, softwareSelected
    var decoderSelection: MirrorDecoderSelection? {
        switch self {
        case .videoToolboxSelected: .videoToolbox
        case .softwareSelected: .software
        default: nil
        }
    }
}

struct MirrorDiagnosticParser {
    private let presentationTrace: Bool
    private let zeroCopy: Bool
    private(set) var benchReceipts: [String] = []
    private var line = Data()
    private var discarding = false
    init(presentationTrace: Bool = false, zeroCopy: Bool = false) {
        self.presentationTrace = presentationTrace
        self.zeroCopy = zeroCopy
    }
    mutating func append(_ data: Data) -> [MirrorDiagnosticEvent] {
        benchReceipts.removeAll(keepingCapacity: true)
        var events: [MirrorDiagnosticEvent] = []
        for byte in data {
            if byte == 10 {
                if !discarding {
                    if line == Data("ANDROID_RELAY_FIRST_FRAME_V1".utf8) { events.append(.firstFrame) }
                    if line == Data("ANDROID_RELAY_WINDOW_CLOSED_V1".utf8) { events.append(.windowClosed) }
                    if line == Data("ANDROID_RELAY_DECODER_V1 videotoolbox".utf8) {
                        events.append(.videoToolboxSelected)
                    }
                    if line == Data("ANDROID_RELAY_DECODER_V1 software".utf8) { events.append(.softwareSelected) }
                    if presentationTrace || zeroCopy, let receipt = benchReceipt(line) {
                        benchReceipts.append(receipt + " monotonicSeconds=\(ProcessInfo.processInfo.systemUptime)")
                    }
                }
                line.removeAll(keepingCapacity: true)
                discarding = false
            } else if !discarding {
                if line.count < 256 {
                    line.append(byte)
                } else {
                    line.removeAll(keepingCapacity: true)
                    discarding = true
                }
            }
        }
        return events
    }

    private func benchReceipt(_ bytes: Data) -> String? {
        guard let value = String(data: bytes, encoding: .utf8) else { return nil }
        if zeroCopy {
            if value == "ANDROID_RELAY_ZERO_COPY_V1 on" { return value }
            for reason in ["renderer", "frame", "format", "size", "texture", "memory"] {
                if value == "ANDROID_RELAY_ZERO_COPY_V1 fallback " + reason { return value }
            }
        }
        guard presentationTrace else { return nil }
        let fields = value.split(separator: " ", omittingEmptySubsequences: false)
        guard fields.count == 4, fields[0] == "ANDROID_RELAY_PRESENT_TRACE_V1" else { return nil }
        for (field, key) in zip(fields.dropFirst(), ["presentSubmitted", "presentConfirmed", "presentUnconfirmed"]) {
            let parts = field.split(separator: "=", omittingEmptySubsequences: false)
            guard parts.count == 2, parts[0] == key, !parts[1].isEmpty,
                parts[1].utf8.allSatisfy({ (48...57).contains($0) }), UInt64(parts[1]) != nil
            else { return nil }
        }
        return value
    }
}
