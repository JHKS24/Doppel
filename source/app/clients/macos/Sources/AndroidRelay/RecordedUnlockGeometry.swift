import AndroidRelayCore
import Foundation

struct RecordedUnlockGeometry: Codable, Equatable, Sendable {
    var displayWidth: Int
    var displayHeight: Int
    var rotation: UInt8
    var frameWidth: Int
    var frameHeight: Int

    init(phone: PhoneControlWireState, frame: RecordedUnlockPacket) throws {
        guard let width = phone.unlockDisplayWidth, let height = phone.unlockDisplayHeight,
            let rotation = phone.rotation, (0...3).contains(rotation),
            (2...8192).contains(width), (2...8192).contains(height), (2...8192).contains(Int(frame.width)),
            (2...8192).contains(Int(frame.height))
        else {
            throw RecordedUnlockFailure.geometryUnavailable
        }
        guard abs(width * Int(frame.height) - height * Int(frame.width)) <= max(width, height) * 16 else {
            throw RecordedUnlockFailure.geometryChanged
        }
        displayWidth = width
        displayHeight = height
        self.rotation = UInt8(rotation)
        frameWidth = Int(frame.width)
        frameHeight = Int(frame.height)
    }
    func matches(_ phone: PhoneControlWireState) -> Bool {
        phone.unlockDisplayWidth == displayWidth && phone.unlockDisplayHeight == displayHeight
            && phone.rotation == Int(rotation)
    }
    private func physical(_ pixel: Int, frame: Int, display: Int) -> Int {
        if frameWidth == displayWidth && frameHeight == displayHeight { return pixel }
        return Int((Double(display) * (1 / Double(frame))) * Double(pixel))
    }
    func point(_ packet: RecordedUnlockPacket) throws -> MirrorLabUnlockMacroPoint {
        guard Int(packet.width) == frameWidth, Int(packet.height) == frameHeight,
            packet.x < packet.width, packet.y < packet.height
        else { throw RecordedUnlockFailure.geometryChanged }
        return .init(
            x: Double(physical(Int(packet.x), frame: frameWidth, display: displayWidth)) / Double(displayWidth - 1),
            y: Double(physical(Int(packet.y), frame: frameHeight, display: displayHeight)) / Double(displayHeight - 1))
    }
    private func inverse(_ pixel: Int, frame: Int, display: Int, tolerance: Int) -> Int? {
        let approximate = Int(Double(pixel) * Double(frame) / Double(display))
        let nearest = (max(0, approximate - 2)...min(frame - 1, approximate + 2)).min {
            abs(physical($0, frame: frame, display: display) - pixel)
                < abs(physical($1, frame: frame, display: display) - pixel)
        }
        return nearest.flatMap { abs(physical($0, frame: frame, display: display) - pixel) <= tolerance ? $0 : nil }
    }
    func packets(_ document: MirrorLabUnlockMacroDocument, token: UInt64) throws -> [RecordedUnlockPacket] {
        try document.validate()
        guard document.orientation == rotation else { throw RecordedUnlockFailure.geometryChanged }
        if let previous = document.captureGeometry {
            guard
                previous.displayWidth == displayWidth && previous.displayHeight == displayHeight
                    && previous.rotation == rotation
            else {
                throw RecordedUnlockFailure.geometryChanged
            }
        } else {
            guard rotation == 0 else { throw RecordedUnlockFailure.inexactRecording }
        }
        let tolerance = document.captureGeometry == nil ? 0 : 1
        var result: [RecordedUnlockPacket] = []
        do {
            for (index, step) in document.steps.enumerated() {
                let action: UInt8
                switch step.phase {
                case .down: action = 0
                case .up: action = 1
                case .move: action = 2
                case .cancel: action = 3
                default: throw RecordedUnlockFailure.inexactRecording
                }
                let physicalPoint = try step.point?.pixels(width: displayWidth, height: displayHeight)
                let x: Int
                let y: Int
                if let physicalPoint {
                    guard
                        let ix = inverse(
                            physicalPoint.x, frame: frameWidth, display: displayWidth, tolerance: tolerance),
                        let iy = inverse(
                            physicalPoint.y, frame: frameHeight, display: displayHeight, tolerance: tolerance)
                    else {
                        throw RecordedUnlockFailure.inexactRecording
                    }
                    x = ix
                    y = iy
                } else if action == 3, let previous = result.last {
                    x = Int(previous.x)
                    y = Int(previous.y)
                } else {
                    throw RecordedUnlockFailure.inexactRecording
                }
                result.append(
                    .init(
                        op: .step, action: action, token: token, sequence: UInt32(index + 1),
                        width: UInt16(frameWidth), height: UInt16(frameHeight), x: UInt32(x), y: UInt32(y),
                        elapsed: UInt32((step.offset * 1_000_000).rounded())))
            }
            return result
        } catch {
            for i in result.indices { result[i].clear() }
            throw error
        }
    }
}
