import CoreVideo
import Foundation
@preconcurrency import WebRTC

struct GoogleI420Color: Sendable, Equatable {
    enum Matrix: UInt8, Sendable {
        case unspecified = 0, bt601 = 1, bt709 = 2, bt2020 = 3
    }
    let matrix: Matrix
    let fullRange: Bool
    static let unspecified = Self(matrix: .unspecified, fullRange: false)

    static func from(_ frame: RTCVideoFrame) -> Self {
        guard let native = frame.buffer as? RTCCVPixelBuffer else {
            return Self(matrix: .bt601, fullRange: false)
        }
        return from(native.pixelBuffer)
    }

    static func from(_ buffer: CVPixelBuffer) -> Self {
        let format = CVPixelBufferGetPixelFormatType(buffer)
        let fullRange =
            format == kCVPixelFormatType_420YpCbCr8BiPlanarFullRange
            || format == kCVPixelFormatType_420YpCbCr8PlanarFullRange
        let attachment = CVBufferCopyAttachment(buffer, kCVImageBufferYCbCrMatrixKey, nil)
        let matrix: Matrix
        if let attachment, CFEqual(attachment, kCVImageBufferYCbCrMatrix_ITU_R_709_2) {
            matrix = .bt709
        } else if let attachment, CFEqual(attachment, kCVImageBufferYCbCrMatrix_ITU_R_2020) {
            matrix = .bt2020
        } else {
            matrix = .bt601
        }
        return Self(matrix: matrix, fullRange: fullRange)
    }
}
