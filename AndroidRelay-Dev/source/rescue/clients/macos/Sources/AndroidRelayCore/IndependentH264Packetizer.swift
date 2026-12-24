import Foundation
import RelayVideoCore

private final class IndependentPacketBatch {
    var records: [Data] = []
}

public enum IndependentH264Packetizer {
    public static func configuration(
        resourceID: String, generation: UInt32, width: Int, height: Int,
        physicalWidth: Int, physicalHeight: Int, sps: Data, pps: Data
    ) throws -> Data {
        guard resourceID.count == 32, resourceID.allSatisfy({ $0.isHexDigit && !$0.isUppercase }),
            generation > 0, (64...2560).contains(width), (64...2560).contains(height),
            (64...8192).contains(physicalWidth), (64...8192).contains(physicalHeight),
            (4...16300).contains(sps.count), (1...16300).contains(pps.count)
        else { throw V2Error.invalid }
        var extra = Data("IVH1".utf8) + V2Bytes.be(1, count: 2) + V2Bytes.be(0, count: 2)
        extra += V2Bytes.be(UInt64(physicalWidth), count: 4) + V2Bytes.be(UInt64(physicalHeight), count: 4)
        extra += V2Bytes.be(2, count: 2) + V2Bytes.be(0, count: 2)
        extra += V2Bytes.be(UInt64(sps.count), count: 4) + sps + V2Bytes.be(UInt64(pps.count), count: 4) + pps
        var config = rv_config()
        let session = stride(from: 0, to: 32, by: 2).map { offset -> UInt8 in
            let start = resourceID.index(resourceID.startIndex, offsetBy: offset)
            return UInt8(resourceID[start..<resourceID.index(start, offsetBy: 2)], radix: 16)!
        }
        withUnsafeMutableBytes(of: &config.session) { output in _ = output.copyBytes(from: session) }
        config.stream = 1
        config.generation = generation
        config.config_id = generation
        config.codec = RV_H264
        config.width = UInt32(width)
        config.height = UInt32(height)
        config.ticks_per_second = 1_000_000
        config.max_frame_bytes = UInt32(IndependentH264.maximumFrame)
        var wire = Data(count: 32768)
        var count = 0
        let result = extra.withUnsafeBytes { input in
            wire.withUnsafeMutableBytes { output in
                rv_config_encode(
                    &config, input.bindMemory(to: UInt8.self).baseAddress, extra.count,
                    output.bindMemory(to: UInt8.self).baseAddress, 32768, &count)
            }
        }
        guard result == RV_OK else { throw V2Error.size }
        wire = wire.prefix(count)
        _ = try IndependentH264.configuration(wire, resourceID: resourceID)
        return wire
    }
    public static func fragments(
        configuration: Data, id: UInt64, reference: UInt64, pts: UInt64,
        keyframe: Bool, bytes: Data
    ) throws -> [Data] {
        guard !bytes.isEmpty, bytes.count <= IndependentH264.maximumFrame, configuration.count <= 32768 else {
            throw V2Error.size
        }
        var config = rv_config()
        var extra: UnsafePointer<UInt8>?
        var extraCount = 0
        guard
            configuration.withUnsafeBytes({
                rv_config_decode(
                    $0.bindMemory(to: UInt8.self).baseAddress,
                    configuration.count, &config, &extra, &extraCount)
            }) == RV_OK
        else { throw V2Error.invalid }
        var frame = rv_frame(id: id, reference: reference, pts: pts, keyframe: keyframe)
        var scratch = Data(count: 32768)
        let batch = IndependentPacketBatch()
        let result = bytes.withUnsafeBytes { input in
            scratch.withUnsafeMutableBytes { output in
                rv_packetize(
                    &config, &frame, input.bindMemory(to: UInt8.self).baseAddress, bytes.count,
                    output.bindMemory(to: UInt8.self).baseAddress, 32768,
                    { context, bytes, count in
                        guard let context, let bytes, count <= 32768 else { return false }
                        let batch = Unmanaged<IndependentPacketBatch>.fromOpaque(context).takeUnretainedValue()
                        guard batch.records.count < 129 else { return false }
                        batch.records.append(Data(bytes: bytes, count: count))
                        return true
                    }, Unmanaged.passUnretained(batch).toOpaque())
            }
        }
        guard result == RV_OK else { throw V2Error.invalid }
        return batch.records
    }
}
