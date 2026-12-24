import AndroidRelayCore
import AppKit
import Combine

enum CatalogState: Equatable { case loading, partial, complete, legacyRange, stale }
enum CatalogFolderFailureReason: String, CaseIterable, Equatable, Sendable {
    case permissionLost = "folder_permission_lost"
    case folderMissing = "folder_missing"
    case providerError = "folder_provider_error"
}
enum CatalogFailure: Equatable {
    case cursorExpired, sourceChanged, size
    case permission(CatalogFolderFailureReason?), unavailable(CatalogFolderFailureReason?)
    static var permission: Self { .permission(nil) }
    static var unavailable: Self { .unavailable(nil) }
    var inaccessibleFolderReason: CatalogFolderFailureReason? {
        switch self {
        case .permission(let reason), .unavailable(let reason): reason
        default: nil
        }
    }
    init(_ error: Error) {
        if case ProductError.remote(let code) = error, let reason = CatalogFolderFailureReason(rawValue: code) {
            self = reason == .permissionLost ? .permission(reason) : .unavailable(reason)
            return
        }
        switch error {
        case ProductError.remote("cursor_expired"): self = .cursorExpired
        case V2Error.sourceChanged, ProductError.remote("source_changed"): self = .sourceChanged
        case V2Error.size, ProductError.remote("size"): self = .size
        case ProductError.remote("permission"): self = .permission
        default: self = .unavailable
        }
    }
}
enum RecentThumbnailFailure: Equatable {
    case timeout, busy, permission, unavailable, invalidImage
    var transient: Bool { self == .timeout || self == .busy }
    init(code: String) {
        switch code {
        case "timeout": self = .timeout
        case "busy": self = .busy
        case "permission": self = .permission
        default: self = .unavailable
        }
    }
    init(_ error: Error) {
        switch error {
        case CommandRunnerError.timeout, V2Error.expired, V2Error.closed, ProductError.remote("timeout"),
            ProductError.remote("expired"):
            self = .timeout
        case V2Error.busy, ProductError.remote("busy"): self = .busy
        case ProductError.remote("permission"): self = .permission
        case ProductError.notConnected: self = .timeout
        default: self = .unavailable
        }
    }
}
enum RecentThumbnailState: Equatable { case loading, ready, failed(RecentThumbnailFailure) }
@MainActor final class RecentThumbnailLease: ObservableObject {
    let key: String
    @Published var image: NSImage?
    init(key: String, image: NSImage?) {
        self.key = key
        self.image = image
    }
}
@MainActor final class WeakThumbnailLease {
    weak var value: RecentThumbnailLease?
    init(_ value: RecentThumbnailLease) { self.value = value }
}

enum PhoneFilePickerResult: Equatable { case opened, localConnectionRequired, changedDevice, failed }
enum PhoneFilePickerUnavailableReason: Equatable {
    case notConnected, filesDisabled, localConnectionRequired, unverifiedLocalRoute, gatewayUnavailable
}
enum PhoneFilePickerAvailability: Equatable {
    case available, unavailable(PhoneFilePickerUnavailableReason)
    var isAvailable: Bool { self == .available }
}

enum CatalogFileSort: String, CaseIterable {
    case name, modified, size, kind
    var remote: ProductRecentSort { self == .modified ? .modified : .name }
    var requiresCompleteScope: Bool { self == .size || self == .kind }
}
