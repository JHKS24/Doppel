import Foundation

struct ScreenEngineReadiness {
    private let marker: String
    private var pending = Data()
    private var discardingLine = false
    private(set) var presented = false
    init(marker: String = "ANDROID_RELAY_FIRST_FRAME_V1") { self.marker = marker }
    mutating func consume(_ bytes: Data) -> Bool {
        guard !presented else { return false }
        pending.append(bytes)
        while let newline = pending.firstIndex(of: 10) {
            let line = String(decoding: pending[..<newline], as: UTF8.self)
            pending.removeSubrange(...newline)
            if discardingLine {
                discardingLine = false
                continue
            }
            if line == marker {
                presented = true
                pending.removeAll()
                return true
            }
        }
        if pending.count > 65_536 {
            pending.removeAll()
            discardingLine = true
        }
        return false
    }
}
