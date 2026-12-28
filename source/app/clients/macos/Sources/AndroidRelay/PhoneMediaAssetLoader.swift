import AVFoundation
import AndroidRelayCore
import Foundation
import UniformTypeIdentifiers

final class PhoneMediaAssetLoader: NSObject, AVAssetResourceLoaderDelegate, @unchecked Sendable {
    private final class Request: @unchecked Sendable {
        let value: AVAssetResourceLoadingRequest
        var task: Task<Void, Never>?
        init(_ value: AVAssetResourceLoadingRequest) { self.value = value }
    }
    let asset: AVURLAsset
    private let lease: PhoneMediaLease
    private let ranges: PhoneMediaRanges
    private let queue = DispatchQueue(label: "relay-phone-media-loader")
    private var requests: [ObjectIdentifier: Request] = [:]
    private var closed = false
    private var lastFailure: PhoneMediaError?
    var playbackFailure: PhoneMediaError? { queue.sync { lastFailure } }

    static func failure(for error: Error) -> PhoneMediaError? {
        switch error {
        case ProductError.remote("source_changed"), V2Error.sourceChanged: .sourceChanged
        case ProductError.remote("busy"), GatewayError.rejected(.busy): .busy
        default: error as? PhoneMediaError
        }
    }
    init(lease: PhoneMediaLease, ranges: PhoneMediaRanges) {
        self.lease = lease
        self.ranges = ranges
        asset = AVURLAsset(url: URL(string: "androidrelay-media://\(lease.leaseID)/source")!)
        super.init()
        asset.resourceLoader.setDelegate(self, queue: queue)
    }
    func resourceLoader(
        _ resourceLoader: AVAssetResourceLoader,
        shouldWaitForLoadingOfRequestedResource value: AVAssetResourceLoadingRequest
    ) -> Bool {
        guard !closed, value.request.url == asset.url else { return false }
        guard requests.count < 20 else {
            lastFailure = .busy
            value.finishLoading(with: PhoneMediaError.busy)
            return true
        }
        let request = Request(value)
        let id = ObjectIdentifier(value)
        requests[id] = request
        request.task = Task { [weak self] in
            guard let self else { return }
            do {
                try await ranges.ready()
                let range: Range<Int64>? = try await configure(request)
                if let range {
                    var cursor = range.lowerBound
                    while cursor < range.upperBound {
                        try Task.checkCancellation()
                        let bytes = try await ranges.read(
                            offset: cursor,
                            length: Int(min(Int64(PhoneMediaContract.maximumRead), range.upperBound - cursor)))
                        guard !bytes.isEmpty else { throw PhoneMediaError.sourceChanged }
                        try await respond(bytes, request: request)
                        cursor += Int64(bytes.count)
                    }
                }
                finish(request, error: nil)
            } catch { finish(request, error: error) }
        }
        return true
    }
    func resourceLoader(_ resourceLoader: AVAssetResourceLoader, didCancel value: AVAssetResourceLoadingRequest) {
        requests.removeValue(forKey: ObjectIdentifier(value))?.task?.cancel()
    }
    private func configure(_ request: Request) async throws -> Range<Int64>? {
        try await withCheckedThrowingContinuation { continuation in
            queue.async { [self] in
                guard !closed, requests[ObjectIdentifier(request.value)] === request else {
                    continuation.resume(throwing: CancellationError())
                    return
                }
                let info = request.value.contentInformationRequest
                info?.contentType = UTType(mimeType: lease.mime.baseMIMEType)?.identifier
                info?.contentLength = lease.size
                info?.isByteRangeAccessSupported = true
                guard let data = request.value.dataRequest else {
                    continuation.resume(returning: nil)
                    return
                }
                let start = max(data.requestedOffset, data.currentOffset)
                guard data.requestedOffset >= 0, start >= 0, start <= lease.size, data.requestedLength >= 0,
                    Int64(data.requestedLength) <= Int64.max - data.requestedOffset
                else {
                    continuation.resume(throwing: PhoneMediaError.invalid)
                    return
                }
                let end =
                    data.requestsAllDataToEndOfResource
                    ? lease.size : min(lease.size, data.requestedOffset + Int64(data.requestedLength))
                guard end >= start else {
                    continuation.resume(throwing: PhoneMediaError.invalid)
                    return
                }
                continuation.resume(returning: start..<end)
            }
        }
    }
    private func respond(_ bytes: Data, request: Request) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            queue.async { [self] in
                guard !closed, requests[ObjectIdentifier(request.value)] === request, !request.value.isCancelled else {
                    continuation.resume(throwing: CancellationError())
                    return
                }
                request.value.dataRequest?.respond(with: bytes)
                continuation.resume()
            }
        }
    }
    private func finish(_ request: Request, error: Error?) {
        queue.async { [self] in
            guard !closed, requests[ObjectIdentifier(request.value)] === request, !request.value.isCancelled else {
                return
            }
            requests.removeValue(forKey: ObjectIdentifier(request.value))
            if lastFailure != .sourceChanged { lastFailure = error.flatMap(Self.failure) }
            if let error { request.value.finishLoading(with: error) } else { request.value.finishLoading() }
        }
    }
    func close() {
        queue.async { [self] in
            closed = true
            requests.values.forEach { request in
                request.task?.cancel()
                if !request.value.isCancelled { request.value.finishLoading(with: PhoneMediaError.closed) }
            }
            requests.removeAll()
        }
        Task { await ranges.close() }
    }
}
