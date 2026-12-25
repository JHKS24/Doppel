import Foundation

public struct IndependentH264ConfigurationState: Sendable {
    public struct Candidate: Sendable {
        public let generation: UInt32, wire: Data, announce: Bool
        fileprivate let sets: [Data], revision: UInt64
    }
    private var generation: UInt32, wire = Data(), sets: [Data] = []
    private var revision: UInt64 = 0
    public init(generation: UInt32 = 1) { self.generation = generation }
    public func stage(
        sps: Data, pps: Data, keyframe: Bool,
        make: (UInt32) throws -> Data
    ) throws -> Candidate? {
        let changed = [sps, pps] != sets
        if changed && !keyframe { return nil }
        var next = generation
        if changed && !wire.isEmpty {
            guard generation < UInt32.max else { throw V2Error.rekeyRequired }
            next += 1
        }
        return .init(
            generation: next, wire: changed ? try make(next) : wire, announce: changed,
            sets: [sps, pps], revision: revision)
    }
    public mutating func invalidate() {
        sets = []
        revision += 1
    }
    public mutating func admitted(_ candidate: Candidate) throws {
        guard candidate.revision == revision else { throw V2Error.invalid }
        generation = candidate.generation
        wire = candidate.wire
        sets = candidate.sets
        revision += 1
    }
}
