import AndroidRelayCore
import CoreGraphics
import CoreMedia
import CoreVideo
import Foundation
@preconcurrency import ScreenCaptureKit

enum MacScreenCaptureError: Error { case permissionRequired, invalidGeometry, unavailable, stopped }
enum MacScreenCaptureDisposition {
    case frame, idle, invalidate
    static func classify(status: Int?, dataReady: Bool, hasPixel: Bool) -> Self {
        if status == SCFrameStatus.idle.rawValue || status == SCFrameStatus.started.rawValue { return .idle }
        if status == SCFrameStatus.complete.rawValue { return dataReady && hasPixel ? .frame : .idle }
        return .invalidate
    }
}
struct MacScreenCaptureGeometry: Sendable, Equatable {
    let displayID: UInt32
    let width: Int, height: Int
    let physicalWidth: Int, physicalHeight: Int
    let inputBounds: ReverseScreenInputBounds?
    init(
        displayID: UInt32, width: Int, height: Int, physicalWidth: Int, physicalHeight: Int,
        inputBounds: ReverseScreenInputBounds? = nil
    ) {
        self.displayID = displayID
        self.width = width
        self.height = height
        self.physicalWidth = physicalWidth
        self.physicalHeight = physicalHeight
        self.inputBounds = inputBounds
    }
}
struct MacScreenCaptureFrame: @unchecked Sendable {
    let pixel: CVPixelBuffer
    let presentationTime: CMTime
}
@MainActor protocol MacScreenCaptureProducer: AnyObject {
    func prepare(displayID: UInt32, maxSize: Int, fps: Int) async throws -> MacScreenCaptureGeometry
    func beginCapture() async throws
    func close()
}

@MainActor final class MacScreenCaptureSource: MacScreenCaptureProducer {
    private let output: MacScreenCaptureOutput
    private var stream: SCStream?
    private var generation: UInt64 = 0
    private var closed = false
    init(
        frame: @escaping @Sendable (MacScreenCaptureFrame) -> Void, invalidated: @escaping @Sendable () -> Void = {},
        failed: @escaping @Sendable () -> Void
    ) {
        output = MacScreenCaptureOutput(frame: frame, invalidated: invalidated, failed: failed)
    }
    func prepare(displayID: UInt32 = CGMainDisplayID(), maxSize: Int = 1920, fps: Int = 30) async throws
        -> MacScreenCaptureGeometry
    {
        guard !closed, stream == nil else { throw MacScreenCaptureError.stopped }
        guard MacScreenCapturePermission.permitted else { throw MacScreenCaptureError.permissionRequired }
        guard (320...2560).contains(maxSize), (5...60).contains(fps) else {
            throw MacScreenCaptureError.invalidGeometry
        }
        generation &+= 1
        let ticket = generation
        let content = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true)
        guard !closed, generation == ticket else { throw MacScreenCaptureError.stopped }
        guard let display = content.displays.first(where: { $0.displayID == displayID }),
            (64...8192).contains(display.width), (64...8192).contains(display.height)
        else { throw MacScreenCaptureError.invalidGeometry }
        let filter = SCContentFilter(display: display, excludingWindows: [])
        let scale = min(Double(filter.pointPixelScale), Double(maxSize) / Double(max(display.width, display.height)))
        let width = Int(Double(display.width) * scale) / 2 * 2
        let height = Int(Double(display.height) * scale) / 2 * 2
        guard width >= 64, height >= 64 else { throw MacScreenCaptureError.invalidGeometry }
        let configuration = SCStreamConfiguration()
        configuration.width = width
        configuration.height = height
        configuration.pixelFormat = kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
        configuration.minimumFrameInterval = CMTime(value: 1, timescale: Int32(fps))
        configuration.queueDepth = 3
        configuration.showsCursor = true
        configuration.capturesAudio = false
        let candidate = SCStream(filter: filter, configuration: configuration, delegate: output)
        output.bind(candidate)
        try candidate.addStreamOutput(output, type: .screen, sampleHandlerQueue: output.queue)
        stream = candidate
        let bounds = CGDisplayBounds(displayID)
        return .init(
            displayID: displayID, width: width, height: height,
            physicalWidth: display.width, physicalHeight: display.height,
            inputBounds: .init(x: bounds.minX, y: bounds.minY, width: bounds.width, height: bounds.height))
    }
    func beginCapture() async throws {
        guard !closed, let candidate = stream else { throw MacScreenCaptureError.stopped }
        let ticket = generation
        do {
            try await candidate.startCapture()
            guard !closed, generation == ticket, stream === candidate else {
                try? await candidate.stopCapture()
                throw MacScreenCaptureError.stopped
            }
        } catch {
            if stream === candidate {
                stream = nil
                output.retire(candidate)
            }
            throw error
        }
    }
    func close() {
        guard !closed else { return }
        closed = true
        generation &+= 1
        guard let old = stream else { return }
        stream = nil
        output.retire(old)
        Task { try? await old.stopCapture() }
    }
}

private final class MacScreenCaptureOutput: NSObject, SCStreamOutput, SCStreamDelegate, @unchecked Sendable {
    let queue = DispatchQueue(label: "local.androidrelay.mac-screen-capture")
    private let lock = NSLock()
    private weak var owner: SCStream?
    private let frame: @Sendable (MacScreenCaptureFrame) -> Void
    private let failed: @Sendable () -> Void
    private let invalidated: @Sendable () -> Void
    init(
        frame: @escaping @Sendable (MacScreenCaptureFrame) -> Void, invalidated: @escaping @Sendable () -> Void,
        failed: @escaping @Sendable () -> Void
    ) {
        self.frame = frame
        self.failed = failed
        self.invalidated = invalidated
    }
    func bind(_ stream: SCStream) { lock.withLock { owner = stream } }
    func retire(_ stream: SCStream) { lock.withLock { if owner === stream { owner = nil } } }
    func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .screen, lock.withLock({ owner === stream }) else { return }
        guard CMSampleBufferIsValid(sampleBuffer) else {
            invalidated()
            return
        }
        let attachments =
            CMSampleBufferGetSampleAttachmentsArray(sampleBuffer, createIfNecessary: false)
            as? [[SCStreamFrameInfo: Any]]
        let status = attachments?.first?[.status] as? Int
        let pixel = CMSampleBufferGetImageBuffer(sampleBuffer)
        switch MacScreenCaptureDisposition.classify(
            status: status, dataReady: CMSampleBufferDataIsReady(sampleBuffer), hasPixel: pixel != nil)
        {
        case .idle: return
        case .invalidate:
            invalidated()
            return
        case .frame: break
        }
        guard let pixel else { return }
        frame(.init(pixel: pixel, presentationTime: CMSampleBufferGetPresentationTimeStamp(sampleBuffer)))
    }
    func stream(_ stream: SCStream, didStopWithError error: any Error) {
        let notify = lock.withLock { () -> Bool in
            guard owner === stream else { return false }
            owner = nil
            return true
        }
        if notify { failed() }
    }
}
