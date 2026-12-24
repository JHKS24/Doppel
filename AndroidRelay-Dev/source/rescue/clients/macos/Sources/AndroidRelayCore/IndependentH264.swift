import Foundation
import RelayVideoCore

public struct IndependentH264Configuration: Sendable {
    public let generation: UInt32
    public let width: Int
    public let height: Int
    public let physicalWidth: Int
    public let physicalHeight: Int
    public let sps: Data
    public let pps: Data
    public let quarterTurns: UInt8
    public let vps: Data
    public let codec: IndependentVideoCodec
    public init(
        generation: UInt32, width: Int, height: Int, physicalWidth: Int, physicalHeight: Int, sps: Data, pps: Data,
        quarterTurns: UInt8, vps: Data = Data(), codec: IndependentVideoCodec = .h264
    ) {
        self.generation = generation
        self.width = width
        self.height = height
        self.physicalWidth = physicalWidth
        self.physicalHeight = physicalHeight
        self.sps = sps
        self.pps = pps
        self.quarterTurns = quarterTurns
        self.vps = vps
        self.codec = codec
    }
}

public enum IndependentVideoCodec: String, Sendable {
    case h264, h265
}

public enum IndependentHEVC {
    static func nalType(_ header: UInt8) -> UInt8 { (header >> 1) & 0x3F }
    static func header(_ bytes: Data, at offset: Int, size: Int) -> Bool {
        size >= 3 && bytes[offset] & 0x80 == 0 && bytes[offset] & 1 == 0 && bytes[offset + 1] >> 3 == 0
            && bytes[offset + 1] & 7 != 0
    }
    static let allowed: Set<UInt8> = [0, 1, 2, 3, 4, 5, 6, 7, 19, 20, 21, 32, 33, 34, 35, 38, 39, 40]
    public static func validHVCC(_ bytes: Data, keyframe: Bool) -> Bool {
        var offset = 0
        var count = 0
        var idr = false
        guard bytes.count <= IndependentH264.maximumFrame else { return false }
        while offset < bytes.count {
            guard offset + 4 <= bytes.count else { return false }
            let size = bytes[offset..<(offset + 4)].reduce(0) { ($0 << 8) | Int($1) }
            offset += 4
            guard size > 0, size <= bytes.count - offset, header(bytes, at: offset, size: size) else { return false }
            let type = nalType(bytes[offset])
            guard allowed.contains(type) else { return false }
            idr = idr || (19...21).contains(type)
            offset += size
            count += 1
            guard count <= 1024 else { return false }
        }
        return count > 0 && idr == keyframe
    }
}

public enum IndependentH264 {
    public static let format = "relay-video-core-v1"
    public static let capability = "independentVideoV1"
    public static let maximumFrame = 4 * 1_024 * 1_024
    public static func validateFragment(_ bytes: Data, resourceID: String) throws {
        let session = try V2Bytes.unhex(resourceID)
        guard session.count == 16 else { throw V2Error.invalid }
        let result = session.withUnsafeBytes { owner in
            bytes.withUnsafeBytes { packet in
                rv_packet_validate_v1(
                    packet.bindMemory(to: UInt8.self).baseAddress, bytes.count,
                    owner.bindMemory(to: UInt8.self).baseAddress, 1, UInt32(maximumFrame))
            }
        }
        guard result == RV_OK else { throw V2Error.invalid }
    }
    public static func validAVCC(_ bytes: Data, keyframe: Bool) -> Bool {
        var offset = 0
        var count = 0
        var idr = false
        guard bytes.count <= maximumFrame else { return false }
        while offset < bytes.count {
            guard offset + 4 <= bytes.count else { return false }
            let size = bytes[offset..<(offset + 4)].reduce(0) { ($0 << 8) | Int($1) }
            offset += 4
            guard size > 0, size <= bytes.count - offset, bytes[offset] & 0x80 == 0 else { return false }
            let type = bytes[offset] & 31
            guard (1...23).contains(type) else { return false }
            idr = idr || type == 5
            offset += size
            count += 1
            guard count <= 1024 else { return false }
        }
        return count > 0 && idr == keyframe
    }
    public static func configuration(
        _ data: Data, resourceID: String, webcam: Bool = false,
        codec: IndependentVideoCodec = .h264
    ) throws -> IndependentH264Configuration {
        guard (64...32768).contains(data.count) else { throw V2Error.size }
        guard !webcam || codec == .h264 else { throw V2Error.invalid }
        let hevc = codec == .h265
        guard resourceID.count == 32, resourceID.allSatisfy({ $0.isHexDigit && !$0.isUppercase }) else {
            throw V2Error.invalid
        }
        var config = rv_config()
        var privateBytes: UnsafePointer<UInt8>?
        var privateCount = 0
        var extra = Data()
        let result = data.withUnsafeBytes { bytes -> rv_result in
            let result = rv_config_decode(
                bytes.bindMemory(to: UInt8.self).baseAddress, data.count, &config, &privateBytes, &privateCount)
            if result == RV_OK, let privateBytes { extra = Data(bytes: privateBytes, count: privateCount) }
            return result
        }
        let session = withUnsafeBytes(of: config.session) { V2Bytes.hex(Data($0)) }
        guard result == RV_OK, session == resourceID, config.stream == 1, config.config_id == config.generation,
            config.codec == (hevc ? RV_H265 : RV_H264),
            (webcam ? config.quarter_turns <= 3 : config.quarter_turns == 0), config.ticks_per_second == 1_000_000,
            config.max_frame_bytes == maximumFrame, (64...2560).contains(config.width),
            (64...2560).contains(config.height),
            extra.count >= (hevc ? 41 : 30), extra.count <= 32704,
            extra.prefix(4) == Data((hevc ? "IVHE" : "IVH1").utf8)
        else { throw V2Error.invalid }
        var offset = 4
        func number(_ count: Int) throws -> Int {
            guard offset + count <= extra.count else { throw V2Error.size }
            defer { offset += count }
            return extra[offset..<(offset + count)].reduce(0) { ($0 << 8) | Int($1) }
        }
        guard try number(2) == 1, try number(2) == 0 else { throw V2Error.unsupportedVersion }
        let physicalWidth = try number(4)
        let physicalHeight = try number(4)
        guard (64...8192).contains(physicalWidth), (64...8192).contains(physicalHeight),
            try number(2) == (hevc ? 3 : 2), try number(2) == 0
        else { throw V2Error.invalid }
        func parameter(_ type: UInt8) throws -> Data {
            let count = try number(4)
            guard (1...16300).contains(count), offset + count <= extra.count else { throw V2Error.size }
            let value = Data(extra[offset..<(offset + count)])
            offset += count
            if hevc {
                guard IndependentHEVC.header(value, at: 0, size: value.count),
                    IndependentHEVC.nalType(value[0]) == type,
                    value[1] & 7 == 1
                else { throw V2Error.invalid }
            } else {
                guard let header = value.first, header & 0x80 == 0, header & 31 == type else { throw V2Error.invalid }
            }
            return value
        }
        let vps = try hevc ? parameter(32) : Data()
        let sps = try parameter(hevc ? 33 : 7)
        let pps = try parameter(hevc ? 34 : 8)
        if hevc {
            guard sps.count >= 4, sps[3] & 0xC0 == 0, sps[3] & 0x1F == 1 else { throw V2Error.invalid }
        } else {
            guard sps.count >= 4, sps[1] == 66 else { throw V2Error.invalid }
        }
        guard config.width % 2 == 0, config.height % 2 == 0,
            abs(Int(config.width) * physicalHeight - Int(config.height) * physicalWidth) <= 2
                * max(physicalWidth, physicalHeight)
        else { throw V2Error.invalid }
        guard offset == extra.count else { throw V2Error.invalid }
        if webcam {
            guard config.width == 1280, config.height == 720, physicalWidth == 1280, physicalHeight == 720 else {
                throw V2Error.invalid
            }
        }
        return IndependentH264Configuration(
            generation: config.generation, width: Int(config.width), height: Int(config.height),
            physicalWidth: physicalWidth, physicalHeight: physicalHeight, sps: sps, pps: pps,
            quarterTurns: config.quarter_turns,
            vps: vps, codec: codec)
    }
}
