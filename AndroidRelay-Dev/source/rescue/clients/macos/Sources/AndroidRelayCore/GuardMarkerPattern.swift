import Foundation

public enum GuardMarkerPattern {
    public static let colors: [[Int]] = [[29, 237, 113], [243, 39, 173], [39, 161, 251]]
    private static func gain(_ bytes: UnsafeBufferPointer<UInt8>, at i: Int, color: Int) -> Double? {
        guard bytes[i + 3] >= 200 else { return nil }
        let expected = colors[color]
        let peakChannel = [1, 0, 2][color]
        let peak = Int(bytes[i + peakChannel])
        let reference = expected[peakChannel]
        let gain = Double(peak) / Double(reference)
        guard gain >= 0.5, gain <= 1.1 else { return nil }
        for channel in 0..<3 {
            guard abs(Int(bytes[i + channel]) * reference - expected[channel] * peak) <= 18 * peak
            else { return nil }
        }
        return gain
    }
    public static func hasVisibleContent(rgba: Data, width: Int, height: Int) -> Bool {
        guard width >= 16, height >= 16, width <= 2048, height <= 2048,
            rgba.count == width * height * 4
        else { return false }
        return rgba.withUnsafeBytes { raw in
            let bytes = raw.bindMemory(to: UInt8.self)
            var tested = 0
            var visible = 0
            for y in stride(from: height / 5, to: height * 9 / 10, by: max(1, height / 100)) {
                for x in stride(from: width / 10, to: width * 9 / 10, by: max(1, width / 100)) {
                    let i = (y * width + x) * 4
                    tested += 1
                    let isMarker = (0..<3).contains { gain(bytes, at: i, color: $0) != nil }
                    if bytes[i + 3] >= 200 && !isMarker && max(bytes[i], bytes[i + 1], bytes[i + 2]) > 48 {
                        visible += 1
                    }
                }
            }
            return tested >= 64 && visible * 100 >= tested
        }
    }
    public static func contains(rgba: Data, width: Int, height: Int) -> Bool {
        guard width > 0, height > 0, width <= 2048, height <= 2048,
            rgba.count == width * height * 4
        else { return false }
        return rgba.withUnsafeBytes { raw in
            let bytes = raw.bindMemory(to: UInt8.self)
            func matches(_ x: Int, _ y: Int, _ color: Int, gain expectedGain: Double? = nil) -> Bool {
                let i = (y * width + x) * 4
                guard let actualGain = gain(bytes, at: i, color: color) else { return false }
                return expectedGain.map { abs(actualGain - $0) <= 0.10 } ?? true
            }
            var rows = 0
            for y in 0..<height {
                var x = 0
                var found = false
                while x < width - 6 {
                    if !matches(x, y, 0) {
                        x += 1
                        continue
                    }
                    let start = x
                    let commonGain = gain(bytes, at: (y * width + x) * 4, color: 0)!
                    while x < width && matches(x, y, 0, gain: commonGain) { x += 1 }
                    let green = x - start
                    if green < 2 { continue }
                    for color in 1...2 {
                        var gap = 0
                        while x < width && !matches(x, y, color, gain: commonGain) && gap < 3 {
                            x += 1
                            gap += 1
                        }
                        let begin = x
                        while x < width && matches(x, y, color, gain: commonGain) { x += 1 }
                        let count = x - begin
                        if count < 2 || count * 2 < green || count > green * 2 { break }
                        if color == 2 { found = true }
                    }
                    if found { break }
                }
                rows = found ? rows + 1 : 0
                if rows >= 2 { return true }
            }
            return false
        }
    }
}
