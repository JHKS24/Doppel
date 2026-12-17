import AndroidRelayCore
import CoreGraphics
import Foundation
@preconcurrency import ScreenCaptureKit

@MainActor enum MirrorFrameProbe {
    static var permitted: Bool { CGPreflightScreenCaptureAccess() }
    static func requestPermission() -> Bool { CGRequestScreenCaptureAccess() }
    static func verify(
        processID: Int32, blackoutVisible: Bool, windowID: UInt32? = nil,
        initialWindow: SCWindow? = nil,
        refreshIfNeeded: (@MainActor () throws -> Void)? = nil
    ) async throws -> UInt32? {
        guard permitted else { throw ScreenGuardError.rejected("mac_capture_permission") }
        var selectedWindowID = windowID
        var selectedWindow = initialWindow.flatMap {
            $0.owningApplication?.processID == processID && (windowID == nil || $0.windowID == windowID) ? $0 : nil
        }
        return try await verifySamples(
            blackoutVisible: blackoutVisible,
            capture: {
                if selectedWindow == nil {
                    let all = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: false)
                    selectedWindow = all.windows.filter({
                        $0.owningApplication?.processID == processID
                            && (selectedWindowID == nil || $0.windowID == selectedWindowID) && $0.frame.width >= 100
                            && $0.frame.height >= 100
                    })
                    .max(by: { $0.frame.width * $0.frame.height < $1.frame.width * $1.frame.height })
                }
                guard let window = selectedWindow else { return nil }
                selectedWindowID = window.windowID
                let filter = SCContentFilter(desktopIndependentWindow: window)
                let configuration = SCStreamConfiguration()
                configuration.width = min(1024, max(320, Int(window.frame.width)))
                configuration.height = min(
                    2048,
                    max(
                        200, Int(Double(configuration.width) * Double(window.frame.height) / Double(window.frame.width))
                    ))
                configuration.showsCursor = false
                let image = try await SCScreenshotManager.captureImage(
                    contentFilter: filter, configuration: configuration)
                let data = try pixels(image)
                let width = image.width
                let height = image.height
                let sample = await Task.detached {
                    GuardMarkerPattern.hasVisibleContent(rgba: data, width: width, height: height)
                }.value
                return Sample(windowID: window.windowID, hasContent: sample)
            }, refreshIfNeeded: refreshIfNeeded)
    }
    struct Sample {
        let windowID: UInt32
        let hasContent: Bool
    }
    static func verifySamples(
        blackoutVisible: Bool, capture: () async throws -> Sample?,
        refreshIfNeeded: (() throws -> Void)? = nil,
        now: () -> ContinuousClock.Instant = { .now },
        pause: () async throws -> Void = { try await Task.sleep(for: .milliseconds(100)) }
    ) async throws -> UInt32? {
        let deadline = now() + .milliseconds(4500)
        var consecutive = 0
        var attempts = 0
        var refreshed = false
        var failure = "mirror_window_missing"
        var captureFailure: Error?
        while now() < deadline {
            try Task.checkCancellation()
            let sample: Sample?
            do {
                sample = try await capture()
                captureFailure = nil
            } catch is CancellationError { throw CancellationError() } catch {
                sample = nil
                captureFailure = error
            }
            try Task.checkCancellation()
            if now() >= deadline { break }
            attempts += 1
            if let sample {
                let verified = blackoutVisible ? !sample.hasContent : sample.hasContent
                failure = blackoutVisible ? "mirror_cover_missing" : "mirror_content_black"
                consecutive = verified ? consecutive + 1 : 0
                if consecutive >= 2 { return sample.windowID }
                if blackoutVisible, sample.hasContent, attempts >= 7, !refreshed {
                    try refreshIfNeeded?()
                    refreshed = true
                }
            } else {
                consecutive = 0
            }
            try await pause()
        }
        if let captureFailure { throw captureFailure }
        throw ScreenGuardError.rejected(failure)
    }
    private static func pixels(_ image: CGImage) throws -> Data {
        guard image.width <= 2048, image.height <= 2048 else { throw ScreenGuardError.invalidReply }
        var data = Data(count: image.width * image.height * 4)
        try data.withUnsafeMutableBytes { bytes in
            guard let space = CGColorSpace(name: CGColorSpace.sRGB),
                let context = CGContext(
                    data: bytes.baseAddress, width: image.width, height: image.height,
                    bitsPerComponent: 8, bytesPerRow: image.width * 4, space: space,
                    bitmapInfo: CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue)
            else {
                throw ScreenGuardError.invalidReply
            }
            context.draw(image, in: CGRect(x: 0, y: 0, width: CGFloat(image.width), height: CGFloat(image.height)))
        }
        return data
    }
}
