import AndroidRelayCore
import CoreMedia
import CoreVideo
import Foundation
import VideoToolbox

struct MacEncodedSample: @unchecked Sendable { let value: CMSampleBuffer }
protocol MacScreenEncodingProducer: AnyObject, Sendable {
    func prepare(bitRate: Int, fps: Int) async throws
    func offer(_ frame: MacScreenCaptureFrame)
    func requestKeyframe()
    func invalidateCapture()
    func resumeAfterTransportAdmission()
    func configurationListener(_ listener: @escaping @Sendable (UInt32) -> Void)
    func close()
}

final class MacH264Encoder: MacScreenEncodingProducer, @unchecked Sendable {
    private let queue = DispatchQueue(label: "local.androidrelay.mac-h264-encoder")
    private let lock = NSLock()
    private var latest: MacScreenCaptureFrame?
    private var retained: MacScreenCaptureFrame?
    private var captureEpoch: UInt64 = 0, encodedCaptureEpoch: UInt64 = 0
    private var lastPTS = CMTime.invalid
    private var drainScheduled = false, closing = false, keyframeRequested = false
    private var encoder: VTCompressionSession?
    private var encoding = false, stopped = false, needsIDR = true
    private var encodingRequest = false
    private var frameID: UInt64 = 0, configurationEpoch: UInt64 = 0
    private let resource: String, geometry: MacScreenCaptureGeometry
    private var configuration: IndependentH264ConfigurationState
    private let emit: @Sendable ([Data]) -> Bool
    private let mayEncode: @Sendable () -> Bool
    private let failed: @Sendable () -> Void
    private var configured: (@Sendable (UInt32) -> Void)?
    init(
        resource: String, generation: UInt32 = 1, geometry: MacScreenCaptureGeometry,
        mayEncode: @escaping @Sendable () -> Bool = { true },
        emit: @escaping @Sendable ([Data]) -> Bool, failed: @escaping @Sendable () -> Void
    ) {
        self.resource = resource
        self.configuration = .init(generation: generation)
        self.geometry = geometry
        self.emit = emit
        self.failed = failed
        self.mayEncode = mayEncode
    }
    func prepare(bitRate: Int = 8_000_000, fps: Int = 30) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            queue.async { [self] in
                do {
                    guard !stopped, !lock.withLock({ closing }), encoder == nil,
                        (100_000...20_000_000).contains(bitRate), (5...60).contains(fps)
                    else { throw V2Error.invalid }
                    var candidate: VTCompressionSession?
                    let status = VTCompressionSessionCreate(
                        allocator: kCFAllocatorDefault, width: Int32(geometry.width), height: Int32(geometry.height),
                        codecType: kCMVideoCodecType_H264, encoderSpecification: nil, imageBufferAttributes: nil,
                        compressedDataAllocator: nil,
                        outputCallback: { context, _, status, flags, sample in
                            guard let context else { return }
                            let owner = Unmanaged<MacH264Encoder>.fromOpaque(context).takeUnretainedValue()
                            let wrapped = sample.map { MacEncodedSample(value: $0) }
                            owner.queue.async { [weak owner] in
                                owner?.encoded(status: status, flags: flags, sample: wrapped)
                            }
                        }, refcon: Unmanaged.passUnretained(self).toOpaque(), compressionSessionOut: &candidate)
                    guard status == noErr, let candidate else { throw V2Error.invalid }
                    encoder = candidate
                    let settings: [(CFString, CFTypeRef)] = [
                        (kVTCompressionPropertyKey_ProfileLevel, kVTProfileLevel_H264_Baseline_AutoLevel),
                        (kVTCompressionPropertyKey_AllowFrameReordering, kCFBooleanFalse),
                        (kVTCompressionPropertyKey_RealTime, kCFBooleanTrue),
                        (kVTCompressionPropertyKey_AverageBitRate, bitRate as CFNumber),
                        (kVTCompressionPropertyKey_ExpectedFrameRate, fps as CFNumber),
                        (kVTCompressionPropertyKey_MaxKeyFrameInterval, (fps * 2) as CFNumber),
                    ]
                    for (key, value) in settings {
                        guard VTSessionSetProperty(candidate, key: key, value: value) == noErr else {
                            throw V2Error.invalid
                        }
                    }
                    guard VTCompressionSessionPrepareToEncodeFrames(candidate) == noErr else { throw V2Error.invalid }
                    drain()
                    continuation.resume()
                } catch {
                    stopOnQueue()
                    continuation.resume(throwing: error)
                }
            }
        }
    }
    func offer(_ frame: MacScreenCaptureFrame) {
        let schedule = lock.withLock { () -> Bool in
            guard !closing else { return false }
            latest = frame
            retained = frame
            guard !drainScheduled else { return false }
            drainScheduled = true
            return true
        }
        if schedule { queue.async { [self] in drain() } }
    }
    func requestKeyframe() {
        let schedule = lock.withLock { () -> Bool in
            guard !closing else { return false }
            keyframeRequested = true
            if latest == nil { latest = retained }
            guard latest != nil, !drainScheduled else { return false }
            drainScheduled = true
            return true
        }
        if schedule { queue.async { [self] in drain() } }
    }
    func invalidateCapture() {
        lock.withLock {
            captureEpoch &+= 1
            retained = nil
            latest = nil
            configured?(0)
        }
    }
    func resumeAfterTransportAdmission() { queue.async { [self] in drain() } }
    func configurationListener(_ listener: @escaping @Sendable (UInt32) -> Void) {
        lock.withLock { configured = listener }
    }
    private func drain() {
        guard !stopped, !encoding, let encoder, mayEncode() else { return }
        let frame = lock.withLock { () -> MacScreenCaptureFrame? in
            defer {
                latest = nil
                drainScheduled = false
            }
            guard !closing, let latest else { return nil }
            encodedCaptureEpoch = captureEpoch
            encodingRequest = keyframeRequested
            keyframeRequested = false
            return latest
        }
        guard let frame else { return }
        if configurationEpoch != encodedCaptureEpoch {
            configuration.invalidate()
            configurationEpoch = encodedCaptureEpoch
            needsIDR = true
        }
        needsIDR = needsIDR || encodingRequest
        guard CVPixelBufferGetWidth(frame.pixel) == geometry.width,
            CVPixelBufferGetHeight(frame.pixel) == geometry.height
        else {
            terminate()
            return
        }
        encoding = true
        var pts = frame.presentationTime
        if !pts.isValid || !CMTimeGetSeconds(pts).isFinite || CMTimeGetSeconds(pts) < 0 {
            terminate()
            return
        }
        if lastPTS.isValid && CMTimeCompare(pts, lastPTS) <= 0 {
            pts = CMTimeAdd(lastPTS, CMTime(value: 1, timescale: 1_000_000))
        }
        lastPTS = pts
        let properties = [kVTEncodeFrameOptionKey_ForceKeyFrame as String: needsIDR] as CFDictionary
        let status = VTCompressionSessionEncodeFrame(
            encoder, imageBuffer: frame.pixel,
            presentationTimeStamp: pts, duration: .invalid, frameProperties: properties, sourceFrameRefcon: nil,
            infoFlagsOut: nil)
        if status != noErr {
            encoding = false
            terminate()
        }
    }
    func encoded(status: OSStatus, flags: VTEncodeInfoFlags, sample: MacEncodedSample?) {
        guard !stopped, !lock.withLock({ closing }) else { return }
        encoding = false
        frameID &+= 1
        if lock.withLock({ encodedCaptureEpoch != captureEpoch }) {
            needsIDR = true
            drain()
            return
        }
        if status == noErr, flags.contains(.frameDropped) {
            needsIDR = true
            if encodingRequest {
                lock.withLock {
                    if encodedCaptureEpoch == captureEpoch, latest == nil { latest = retained }
                }
            }
            drain()
            return
        }
        guard status == noErr, let sample else {
            terminate()
            return
        }
        do {
            let sample = sample.value
            guard let format = CMSampleBufferGetFormatDescription(sample),
                let block = CMSampleBufferGetDataBuffer(sample)
            else { throw V2Error.invalid }
            func parameter(_ index: Int) throws -> Data {
                var bytes: UnsafePointer<UInt8>?
                var size = 0
                var count = 0
                var length: Int32 = 0
                guard
                    CMVideoFormatDescriptionGetH264ParameterSetAtIndex(
                        format, parameterSetIndex: index, parameterSetPointerOut: &bytes,
                        parameterSetSizeOut: &size, parameterSetCountOut: &count, nalUnitHeaderLengthOut: &length)
                        == noErr,
                    let bytes, count == 2, length == 4, (1...16300).contains(size)
                else { throw V2Error.invalid }
                return Data(bytes: bytes, count: size)
            }
            let sps = try parameter(0)
            let pps = try parameter(1)
            let size = CMBlockBufferGetDataLength(block)
            guard (1...IndependentH264.maximumFrame).contains(size) else { throw V2Error.size }
            var bytes = Data(count: size)
            guard
                bytes.withUnsafeMutableBytes({
                    CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: size, destination: $0.baseAddress!)
                }) == noErr
            else { throw V2Error.invalid }
            let keyframe = IndependentH264.validAVCC(bytes, keyframe: true)
            guard keyframe || IndependentH264.validAVCC(bytes, keyframe: false) else { throw V2Error.invalid }
            guard
                let candidate = try configuration.stage(
                    sps: sps, pps: pps, keyframe: keyframe,
                    make: { generation in
                        try IndependentH264Packetizer.configuration(
                            resourceID: resource, generation: generation,
                            width: geometry.width, height: geometry.height, physicalWidth: geometry.physicalWidth,
                            physicalHeight: geometry.physicalHeight, sps: sps, pps: pps)
                    })
            else {
                needsIDR = true
                drain()
                return
            }
            var records: [Data] = []
            if candidate.announce { records.append(candidate.wire) }
            if needsIDR && !keyframe {
                drain()
                return
            }
            let seconds = CMTimeGetSeconds(CMSampleBufferGetPresentationTimeStamp(sample))
            guard seconds.isFinite, seconds >= 0, seconds < Double(Int64.max) / 1_000_000 else { throw V2Error.invalid }
            records += try IndependentH264Packetizer.fragments(
                configuration: candidate.wire, id: frameID,
                reference: keyframe ? 0 : frameID - 1, pts: UInt64(seconds * 1_000_000), keyframe: keyframe,
                bytes: bytes)
            let accepted: Bool? = try lock.withLock {
                guard !closing, encodedCaptureEpoch == captureEpoch else { return nil }
                guard emit(records) else { return false }
                try configuration.admitted(candidate)
                if candidate.announce { configured?(candidate.generation) }
                return true
            }
            guard let accepted else {
                needsIDR = true
                drain()
                return
            }
            guard accepted else {
                terminate()
                return
            }
            needsIDR = false
            drain()
        } catch { terminate() }
    }
    private func terminate() {
        guard !stopped else { return }
        stopOnQueue()
        failed()
    }
    func close() {
        lock.withLock {
            closing = true
            latest = nil
            retained = nil
            captureEpoch &+= 1
        }
        queue.async { [self] in stopOnQueue() }
    }
    private func stopOnQueue() {
        stopped = true
        lock.withLock {
            closing = true
            latest = nil
            retained = nil
            drainScheduled = false
        }
        if let encoder {
            VTCompressionSessionCompleteFrames(encoder, untilPresentationTimeStamp: .invalid)
            VTCompressionSessionInvalidate(encoder)
            self.encoder = nil
        }
    }
}
