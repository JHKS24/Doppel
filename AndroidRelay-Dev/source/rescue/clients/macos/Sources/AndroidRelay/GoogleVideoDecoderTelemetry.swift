import CoreVideo
import Foundation
@preconcurrency import WebRTC

final class GoogleVideoDecoderTelemetry: @unchecked Sendable {
    struct Snapshot: Codable, Sendable {
        var submitted: UInt64 = 0
        var completed: UInt64 = 0
        var pending: Int = 0
        var maximumPending: Int = 0
        var totalCallbackMilliseconds: Double = 0
        var maximumCallbackMilliseconds: Double = 0
        var lastCallbackMilliseconds: Double?
        var captureAgeAtDecodeMilliseconds: Double?
        var captureAgeAtCallbackMilliseconds: Double?
        var lastEncodedBytes = 0
        var maximumEncodedBytes = 0
        var lastRtpTimestamp: UInt32?
        var timestampRegressions: UInt64 = 0
        var pixelFormat: UInt32?
        var colorMatrix: String?
    }
    private struct Pending {
        let submittedAt: UInt64
        let captureUnixMilliseconds: Double?
    }
    private let lock = NSLock()
    private var value = Snapshot()
    private var pending: [UInt32: Pending] = [:]

    func submitted(_ image: RTCEncodedImage) {
        let now = DispatchTime.now().uptimeNanoseconds
        let wall = Date().timeIntervalSince1970 * 1_000
        let raw = Double(image.ntpTimeMs)
        let capture = raw > 3_000_000_000_000 ? raw - 2_208_988_800_000 : raw
        let validCapture =
            capture > 1_000_000_000_000 && abs(wall - capture) < 60_000
            ? capture : nil
        lock.withLock {
            value.submitted &+= 1
            value.lastEncodedBytes = image.buffer.count
            value.maximumEncodedBytes = max(value.maximumEncodedBytes, image.buffer.count)
            value.captureAgeAtDecodeMilliseconds = validCapture.map { wall - $0 }
            if pending.count >= 128 {
                pending.removeAll(keepingCapacity: true)
            }
            pending[image.timeStamp] = Pending(submittedAt: now, captureUnixMilliseconds: validCapture)
            value.pending = pending.count
            value.maximumPending = max(value.maximumPending, pending.count)
        }
    }

    func completed(_ frame: RTCVideoFrame) {
        let now = DispatchTime.now().uptimeNanoseconds
        let timestamp = UInt32(bitPattern: frame.timeStamp)
        lock.withLock {
            value.completed &+= 1
            if let native = frame.buffer as? RTCCVPixelBuffer {
                value.pixelFormat = CVPixelBufferGetPixelFormatType(native.pixelBuffer)
                let matrix = CVBufferCopyAttachment(native.pixelBuffer, kCVImageBufferYCbCrMatrixKey, nil)
                if let matrix, CFEqual(matrix, kCVImageBufferYCbCrMatrix_ITU_R_601_4) {
                    value.colorMatrix = "bt601"
                } else if let matrix, CFEqual(matrix, kCVImageBufferYCbCrMatrix_ITU_R_709_2) {
                    value.colorMatrix = "bt709"
                } else if let matrix, CFEqual(matrix, kCVImageBufferYCbCrMatrix_ITU_R_2020) {
                    value.colorMatrix = "bt2020"
                } else {
                    value.colorMatrix = "unspecified"
                }
            }
            if let previous = value.lastRtpTimestamp,
                Int32(bitPattern: timestamp &- previous) < 0
            {
                value.timestampRegressions &+= 1
            }
            value.lastRtpTimestamp = timestamp
            if let entry = pending.removeValue(forKey: timestamp), now >= entry.submittedAt {
                let duration = Double(now - entry.submittedAt) / 1_000_000
                value.lastCallbackMilliseconds = duration
                value.totalCallbackMilliseconds += duration
                value.maximumCallbackMilliseconds = max(value.maximumCallbackMilliseconds, duration)
                value.captureAgeAtCallbackMilliseconds = entry.captureUnixMilliseconds.map {
                    Date().timeIntervalSince1970 * 1_000 - $0
                }
            }
            value.pending = pending.count
        }
    }

    func snapshot() -> Snapshot { lock.withLock { value } }
}

final class GoogleMeasuredVideoDecoderFactory: NSObject, RTCVideoDecoderFactory {
    private let factory = RTCDefaultVideoDecoderFactory()
    private let telemetry: GoogleVideoDecoderTelemetry
    init(telemetry: GoogleVideoDecoderTelemetry) { self.telemetry = telemetry }
    func supportedCodecs() -> [RTCVideoCodecInfo] { factory.supportedCodecs() }
    func createDecoder(_ info: RTCVideoCodecInfo) -> (any RTCVideoDecoder)? {
        guard let decoder = factory.createDecoder(info) else { return nil }
        return GoogleMeasuredVideoDecoder(decoder: decoder, telemetry: telemetry)
    }
}

private final class GoogleMeasuredVideoDecoder: NSObject, RTCVideoDecoder {
    private let decoder: any RTCVideoDecoder
    private let telemetry: GoogleVideoDecoderTelemetry
    init(decoder: any RTCVideoDecoder, telemetry: GoogleVideoDecoderTelemetry) {
        self.decoder = decoder
        self.telemetry = telemetry
    }
    func setCallback(_ callback: @escaping RTCVideoDecoderCallback) {
        decoder.setCallback { [telemetry] frame in
            telemetry.completed(frame)
            callback(frame)
        }
    }
    func startDecode(withNumberOfCores numberOfCores: Int32) -> Int {
        decoder.startDecode(withNumberOfCores: numberOfCores)
    }
    func release() -> Int { decoder.release() }
    func decode(
        _ encodedImage: RTCEncodedImage, missingFrames: Bool,
        codecSpecificInfo: (any RTCCodecSpecificInfo)?, renderTimeMs: Int64
    ) -> Int {
        telemetry.submitted(encodedImage)
        return decoder.decode(
            encodedImage, missingFrames: missingFrames,
            codecSpecificInfo: codecSpecificInfo, renderTimeMs: renderTimeMs)
    }
    func implementationName() -> String { decoder.implementationName() }
}
