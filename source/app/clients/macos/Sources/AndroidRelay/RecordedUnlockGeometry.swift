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
        try document.packets(token: token, on: self)
    }
    fileprivate func admit(_ document: MirrorLabUnlockMacroDocument) throws {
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
    }
    fileprivate func pixel(_ point: MirrorLabUnlockMacroPoint, in document: MirrorLabUnlockMacroDocument) throws -> (
        x: UInt32, y: UInt32
    ) {
        func tolerance(_ display: Int, _ frame: Int) -> Int {
            document.captureGeometry == nil ? 0 : max(1, display / frame)
        }
        let physicalPoint = try point.pixels(width: displayWidth, height: displayHeight)
        guard
            let x = inverse(
                physicalPoint.x, frame: frameWidth, display: displayWidth,
                tolerance: tolerance(displayWidth, frameWidth)),
            let y = inverse(
                physicalPoint.y, frame: frameHeight, display: displayHeight,
                tolerance: tolerance(displayHeight, frameHeight))
        else {
            throw RecordedUnlockFailure.inexactRecording
        }
        return (UInt32(x), UInt32(y))
    }
}

extension MirrorLabUnlockMacroDocument {
    var usesTouch: Bool { steps.contains { $0.point != nil } }

    func packets(token: UInt64, on geometry: RecordedUnlockGeometry?) throws -> [RecordedUnlockPacket] {
        try validate()
        if usesTouch {
            guard let geometry else { throw RecordedUnlockFailure.geometryUnavailable }
            try geometry.admit(self)
        }
        var result: [RecordedUnlockPacket] = []
        var touch: (x: UInt32, y: UInt32)?
        var keys = Set<UInt32>()
        func append(
            _ action: RecordedUnlockPacket.Action, at offset: Double, x: UInt32, y: UInt32 = 0,
            frame: RecordedUnlockGeometry? = nil
        ) {
            result.append(
                .init(
                    op: .step, action: action.rawValue, token: token, sequence: UInt32(result.count + 1),
                    width: UInt16(frame?.frameWidth ?? 0), height: UInt16(frame?.frameHeight ?? 0), x: x, y: y,
                    elapsed: UInt32((offset * 1_000_000).rounded())))
        }
        do {
            for step in steps {
                switch step.phase {
                case .down, .move, .up:
                    guard let geometry, let point = step.point else { throw RecordedUnlockFailure.inexactRecording }
                    let at = try geometry.pixel(point, in: self)
                    append(
                        step.phase == .down ? .down : step.phase == .up ? .up : .move, at: step.offset, x: at.x,
                        y: at.y, frame: geometry)
                    touch = step.phase == .up ? nil : at
                case .keyDown, .keyUp:
                    guard let usage = step.usage.map({ UInt32($0) }) else {
                        throw RecordedUnlockFailure.inexactRecording
                    }
                    if step.phase == .keyDown { keys.insert(usage) } else { keys.remove(usage) }
                    append(
                        step.phase == .keyDown ? .keyDown : .keyUp, at: step.offset, x: usage,
                        y: UInt32(step.modifiers | min(step.repeatCount, 1000) << 8))
                case .text:
                    for scalar in String(decoding: step.text, as: UTF8.self).unicodeScalars {
                        append(.text, at: step.offset, x: scalar.value)
                    }
                case .key:
                    guard let code = RecordedUnlockPacket.taps[step.key ?? step.systemKey ?? ""] else {
                        throw RecordedUnlockFailure.inexactRecording
                    }
                    append(.key, at: step.offset, x: code)
                case .cancel:
                    for usage in keys.sorted() { append(.keyUp, at: step.offset, x: usage) }
                    if let touch { append(.cancel, at: step.offset, x: touch.x, y: touch.y, frame: geometry) }
                    keys.removeAll()
                    touch = nil
                default: throw RecordedUnlockFailure.inexactRecording
                }
            }
            return result
        } catch {
            for i in result.indices { result[i].clear() }
            throw error
        }
    }
}

extension RecordedUnlockPacket {
    static let taps: [String: UInt32] = [
        "back": 0x0c0224, "home": 0x0c0223, "recents": 0x0c01a2,
        "volumeUp": 0x0c00e9, "volumeDown": 0x0c00ea, "volumeMute": 0x0c00e2,
    ]

    func step(on geometry: RecordedUnlockGeometry) throws -> MirrorLabUnlockMacroStep {
        guard let action = Action(rawValue: action) else { throw RecordedUnlockFailure.invalidRecording }
        let offset = Double(elapsed) / 1_000_000
        switch action {
        case .down: return .init(offset: offset, phase: .down, point: try geometry.point(self))
        case .up: return .init(offset: offset, phase: .up, point: try geometry.point(self))
        case .move: return .init(offset: offset, phase: .move, point: try geometry.point(self))
        case .cancel: return .init(offset: offset, phase: .cancel)
        case .keyDown:
            return .init(
                offset: offset, phase: .keyDown, usage: Int(x), repeatCount: Int(y >> 8), modifiers: Int(y & 0xff))
        case .keyUp: return .init(offset: offset, phase: .keyUp, usage: Int(x), modifiers: Int(y & 0xff))
        case .text:
            guard let scalar = Unicode.Scalar(x) else { throw RecordedUnlockFailure.invalidRecording }
            return .init(offset: offset, phase: .text, text: Data(String(scalar).utf8))
        case .key:
            guard let name = Self.taps.first(where: { $0.value == x })?.key else {
                throw RecordedUnlockFailure.invalidRecording
            }
            let system = InputRecordKeyboard.SystemKey(rawValue: name)
            return .init(offset: offset, phase: .key, key: system == nil ? name : nil, systemKey: system?.rawValue)
        }
    }
}
