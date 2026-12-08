import CryptoKit
import Foundation

public struct ProductTransferProgress: Equatable, Sendable {
    public static let maximumChunkBytes = 32_768

    public let transferID: String
    public let totalBytes: Int64
    public private(set) var offset: Int64

    public init(uploadID: String, totalBytes: Int64, offer: ProductReceipt) throws {
        guard totalBytes >= 0, totalBytes <= TransferContract.maximumFileBytes else { throw ProductTransferProgressError.invalidFileSize }
        guard offer.id == uploadID,
              Self.isBounded(offer.offset, totalBytes: totalBytes),
              Self.isProgressState(offer.state, offset: offer.offset, totalBytes: totalBytes)
        else { throw ProductTransferProgressError.invalidReceipt }
        transferID = uploadID
        self.totalBytes = totalBytes
        offset = offer.offset
    }

    public init(downloadID: String, totalBytes: Int64) throws {
        guard totalBytes >= 0, totalBytes <= TransferContract.maximumFileBytes else { throw ProductTransferProgressError.invalidFileSize }
        transferID = downloadID
        self.totalBytes = totalBytes
        offset = 0
    }

    public var remainingBytes: Int64 { totalBytes - offset }
    public var isComplete: Bool { offset == totalBytes }
    public var nextChunkByteCount: Int {
        Int(min(Int64(Self.maximumChunkBytes), remainingBytes))
    }

    public func validatedFileOffset() throws -> UInt64 {
        guard Self.isBounded(offset, totalBytes: totalBytes),
              let value = UInt64(exactly: offset)
        else { throw ProductTransferProgressError.invalidReceipt }
        return value
    }

    public mutating func acceptUploadReceipt(
        _ receipt: ProductReceipt,
        sentByteCount: Int
    ) throws {
        guard let sent = Int64(exactly: sentByteCount),
              sent > 0,
              sentByteCount <= Self.maximumChunkBytes,
              sent <= remainingBytes
        else { throw ProductTransferProgressError.invalidChunk }
        let (expected, overflow) = offset.addingReportingOverflow(sent)
        guard !overflow,
              receipt.id == transferID,
              Self.isBounded(receipt.offset, totalBytes: totalBytes),
              receipt.offset == expected,
              Self.isProgressState(
                receipt.state, offset: receipt.offset, totalBytes: totalBytes)
        else { throw ProductTransferProgressError.invalidReceipt }
        offset = receipt.offset
    }

    public mutating func acceptDownloadChunk(
        _ chunk: ProductChunk,
        requestedByteCount: Int
    ) throws {
        guard let requested = Int64(exactly: requestedByteCount),
              requested > 0,
              requestedByteCount <= Self.maximumChunkBytes,
              requested <= remainingBytes,
              chunk.offset == offset,
              !chunk.data.isEmpty
        else { throw ProductTransferProgressError.invalidChunk }
        let actual = Int64(chunk.data.count)
        guard actual <= requested, actual <= remainingBytes else {
            throw ProductTransferProgressError.invalidChunk
        }
        let checksum = SHA256.hash(data: chunk.data)
            .map { String(format: "%02x", $0) }
            .joined()
        guard checksum == chunk.sha256 else {
            throw ProductTransferProgressError.checksumMismatch
        }
        let (next, overflow) = offset.addingReportingOverflow(actual)
        guard !overflow, next > offset, next <= totalBytes else {
            throw ProductTransferProgressError.invalidChunk
        }
        offset = next
    }

    public func validateFinishedReceipt(_ receipt: ProductReceipt) throws {
        guard isComplete else { throw ProductTransferProgressError.incompleteTransfer }
        guard receipt.id == transferID,
              receipt.offset == totalBytes,
              receipt.state == "complete"
        else { throw ProductTransferProgressError.invalidReceipt }
    }

    public func validateAcknowledgement(_ receipt: ProductReceipt) throws {
        guard receipt.id == transferID,
              receipt.offset == 0,
              receipt.state == "complete"
        else { throw ProductTransferProgressError.invalidReceipt }
    }

    private static func isBounded(_ offset: Int64, totalBytes: Int64) -> Bool {
        offset >= 0 && offset <= totalBytes
    }

    private static func isProgressState(
        _ state: String,
        offset: Int64,
        totalBytes: Int64
    ) -> Bool {
        state == "receiving" || (state == "complete" && offset == totalBytes)
    }
}

public enum ProductTransferProgressError: Error, Equatable, LocalizedError, Sendable {
    case invalidFileSize
    case invalidReceipt
    case invalidChunk
    case checksumMismatch
    case incompleteTransfer

    public var errorDescription: String? {
        switch self {
        case .checksumMismatch:
            L10n.render("파일 조각 확인에 실패했어요. 다시 전송해 주세요.")
        default:
            L10n.render("폰의 파일 전송 응답이 올바르지 않아 작업을 멈췄어요.")
        }
    }
}
