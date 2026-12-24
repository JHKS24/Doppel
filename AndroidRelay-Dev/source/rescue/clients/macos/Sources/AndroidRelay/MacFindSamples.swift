import AndroidRelayCore
import Foundation

struct MacFindSamples: Sendable {
    static let rate = 48_000
    static let period = 1.6
    static let previewGain: Float = 0.2
    let mono: [Float]

    init(mono: [Float]) { self.mono = mono }

    init(_ tone: MacFindTone) {
        var samples = [Double](repeating: 0, count: Int(Self.period * Double(Self.rate)))
        func note(
            _ offset: Double, _ frequency: Double, _ duration: Double, gain: Double = 1,
            to: Double? = nil, triangle: Bool = false
        ) {
            let rate = Double(Self.rate)
            let start = Int((offset * rate).rounded())
            let end = min(samples.count, start + Int(((duration + 0.02) * rate).rounded()))
            let ramp = duration * 0.9
            let last = to ?? frequency
            let slope = log(last / frequency) / ramp
            let peak = 0.012
            let attack = log(gain / 0.0001) / peak
            let decay = log(0.0001 / gain) / (duration - peak)
            for i in start..<end {
                let t = Double(i - start) / rate
                let cycles =
                    slope == 0
                    ? frequency * t : frequency * expm1(slope * min(ramp, t)) / slope + last * max(0, t - ramp)
                let wave = sin(2 * .pi * cycles)
                let amplitude = t < peak ? 0.0001 * exp(attack * t) : gain * exp(decay * (min(duration, t) - peak))
                samples[i] += amplitude * (triangle ? 2 / .pi * asin(wave) : wave)
            }
        }
        switch tone {
        case .bell:
            for (n, hz) in [1318.5, 1760].enumerated() {
                let t = Double(n) * 0.22
                note(t, hz, 0.9)
                note(t, hz * 2.76, 0.4, gain: 0.35)
                note(t, hz * 5.4, 0.18, gain: 0.15)
            }
        case .drop:
            for n in [0.0, 1, 2] { note(n * 0.17, 620 + n * 160, 0.15, to: 1500 + n * 260) }
        case .signal:
            for t in [0.0, 0.16, 0.32] { note(t, 2093, 0.11, gain: 0.9, triangle: true) }
        case .whistle:
            note(0, 1250, 0.32, gain: 0.9, to: 2250)
            note(0.36, 2250, 0.42, gain: 0.9, to: 1350)
        }
        let divisor = samples.reduce(1.0) { max($0, abs($1)) }
        mono = samples.map { Float($0 / divisor) }
    }

    var preview: MacFindSamples {
        let quiet = mono.map { $0 * Self.previewGain }
        return .init(mono: quiet + quiet)
    }
}
