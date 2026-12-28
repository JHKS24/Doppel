import AndroidRelayCore
import Foundation

enum CatalogStatusPresentation {
    enum Action: Equatable {
        case refresh, retry
        case continueLoading
        case narrowRange
        case parentFolder
    }
    struct Notice: Equatable {
        let message: String
        let action: Action?
    }

    static func isComplete(_ state: CatalogState?) -> Bool { state == .complete }

    static func count(_ shown: Int, state: CatalogState?, total: Int?, searching: Bool) -> String {
        if isComplete(state) { return L10n.render("\(shown)개") }
        if searching { return L10n.render("불러온 항목 중 \(shown)개") }
        if let total, total > shown { return L10n.render("불러온 항목 \(shown) / \(total)개") }
        return L10n.render("불러온 항목 \(shown)개")
    }

    static func selection(_ count: Int, bytes: String, state: CatalogState?, folders: Int = 0) -> String {
        if folders == count && folders > 0 { return L10n.render("폴더는 안의 파일을 골라 받아 주세요.") }
        if folders > 0 { return L10n.render("\(count - folders)개 선택됨, 총 \(bytes), 폴더 제외") }
        return isComplete(state)
            ? L10n.render("\(count)개 선택됨, 총 \(bytes)")
            : L10n.render("불러온 항목 중 \(count)개 선택됨, 총 \(bytes)")
    }

    static func moreNote(state: CatalogState?, hasMore: Bool) -> String? {
        hasMore && (state == .partial || state == .legacyRange) ? L10n.render("더 불러올 항목이 있어요") : nil
    }

    static func legacyHelp(_ state: CatalogState?) -> String? {
        state == .legacyRange ? L10n.render("폰 앱을 업데이트하면 목록이 바뀌어도 빠짐없이 불러올 수 있어요.") : nil
    }

    static func notice(
        state: CatalogState?, failure: CatalogFailure?, photos: Bool, inFolder: Bool,
        canNarrow: Bool, hasRows: Bool, hasMore: Bool
    ) -> Notice? {
        guard state == .stale, let failure else { return nil }
        if !photos, let reason = failure.inaccessibleFolderReason {
            return folderNotice(reason, inFolder: inFolder, hasRows: hasRows, hasMore: hasMore)
        }
        switch failure {
        case .cursorExpired: return Notice(message: L10n.render("목록이 만료됐어요. 새로고침해 주세요."), action: .refresh)
        case .sourceChanged: return Notice(message: L10n.render("폰의 목록이 바뀌었어요. 새로고침해 주세요."), action: .refresh)
        case .size:
            return canNarrow
                ? Notice(message: L10n.render("목록이 너무 커요. 범위를 줄여 주세요."), action: .narrowRange)
                : Notice(message: L10n.render("목록이 너무 커서 불러오지 못했어요."), action: nil)
        case .permission:
            if photos { return Notice(message: L10n.render("폰에서 사진 접근을 허용해 주세요."), action: .retry) }
            return Notice(
                message: inFolder
                    ? L10n.render("이 폴더에 접근할 수 없어요.")
                    : L10n.render("폰에서 파일 접근을 허용해 주세요."), action: .retry)
        case .unavailable:
            return Notice(
                message: L10n.render("목록을 불러오지 못했어요."), action: hasRows && hasMore ? .continueLoading : .retry)
        }
    }

    static func folderNotice(_ reason: CatalogFolderFailureReason, inFolder: Bool, hasRows: Bool, hasMore: Bool)
        -> Notice
    {
        switch reason {
        case .permissionLost:
            return Notice(message: L10n.render("이 폴더에 접근할 권한이 없어졌어요. 폰에서 폴더를 다시 선택해 주세요."), action: .retry)
        case .folderMissing:
            return inFolder
                ? Notice(message: L10n.render("이 폴더를 찾을 수 없어요."), action: .parentFolder)
                : Notice(message: L10n.render("선택한 폴더를 찾을 수 없어요. 폰에서 폴더를 다시 선택해 주세요."), action: .retry)
        case .providerError:
            return Notice(
                message: L10n.render("폰에서 폴더를 읽지 못했어요. 다시 시도해 주세요."),
                action: hasRows && hasMore ? .continueLoading : .retry)
        }
    }

    static func parentFolder(of folder: String) -> String {
        folder.split(separator: "/").dropLast().joined(separator: "/")
    }

    static func title(_ action: Action) -> String {
        switch action {
        case .refresh: L10n.render("새로고침")
        case .retry, .continueLoading: L10n.render("다시 시도")
        case .narrowRange: L10n.render("최근 30일만 보기")
        case .parentFolder: L10n.render("상위 폴더로 이동")
        }
    }

    static func symbol(_ failure: CatalogFailure?) -> String {
        switch failure?.inaccessibleFolderReason {
        case .permissionLost?: return "lock"
        case .folderMissing?: return "folder.badge.questionmark"
        case .providerError?: return "exclamationmark.arrow.triangle.2.circlepath"
        case nil: break
        }
        switch failure {
        case .cursorExpired?: return "clock.arrow.circlepath"
        case .sourceChanged?: return "arrow.triangle.2.circlepath"
        case .size?: return "exclamationmark.triangle"
        case .permission?: return "lock"
        case .unavailable?, nil: return "exclamationmark.arrow.triangle.2.circlepath"
        }
    }

    static func sortNote(order: CatalogFileSort, state: CatalogState?, loading: Bool) -> String? {
        guard order.requiresCompleteScope, !isComplete(state) else { return nil }
        return loading ? L10n.render("전체 목록 불러오는 중") : L10n.render("불러온 항목에서 정렬")
    }

    static func emptyText(searching: Bool, state: CatalogState?) -> String? {
        if state == .stale { return nil }
        guard searching else { return L10n.render("표시할 항목이 없어요") }
        return isComplete(state) ? L10n.render("검색 결과가 없어요") : L10n.render("불러온 항목에는 없어요")
    }

    static func photoRootTitle(limited: Bool?) -> String {
        limited == true ? L10n.render("허용한 사진") : L10n.render("전체")
    }

    static func rootTitle(access: String?, album: String? = nil, photosLimited: Bool? = nil) -> String {
        if let album { return album.isEmpty ? photoRootTitle(limited: photosLimited) : L10n.render("폰 사진") }
        return access == "folder" ? L10n.render("선택한 폴더") : L10n.render("내 폰")
    }

    static func scopeHelp(access: String?) -> String? {
        switch access {
        case "folder": L10n.render("폰에서 선택한 폴더와 하위 폴더만 보여요.")
        case "all_files": L10n.render("폰의 모든 파일을 보여요.")
        default: nil
        }
    }
}

enum ThumbnailFailurePresentation {
    static func message(_ failure: RecentThumbnailFailure) -> String {
        switch failure {
        case .timeout: L10n.render("미리보기 요청 시간이 초과됐어요.")
        case .busy: L10n.render("폰이 바빠요. 잠시 후 다시 시도해 주세요.")
        case .permission: L10n.render("사진 접근이 필요해요.")
        case .unavailable: L10n.render("미리보기를 불러오지 못했어요.")
        case .invalidImage: L10n.render("미리보기 이미지를 읽지 못했어요.")
        }
    }

    static func failure(_ state: RecentThumbnailState?) -> RecentThumbnailFailure? {
        if case .failed(let reason)? = state { return reason }
        return nil
    }

    static func accessibilityValue(_ state: RecentThumbnailState?) -> String? {
        switch state {
        case .loading?: L10n.render("미리보기 불러오는 중")
        case .failed(let reason)?: message(reason)
        case .ready?, nil: nil
        }
    }
}

enum PhoneFilePickerPresentation {
    static func message(_ result: PhoneFilePickerResult) -> String {
        switch result {
        case .opened: L10n.render("폰에서 파일을 선택해 주세요. 고른 파일은 Mac 저장 폴더로 바로 받아요.")
        case .localConnectionRequired: L10n.render("USB 또는 같은 Wi-Fi 연결이 필요해요.")
        case .changedDevice: L10n.render("연결된 폰이 바뀌어 열지 않았어요.")
        case .failed: L10n.render("폰에서 파일 선택 화면을 열지 못했어요.")
        }
    }

    static func unavailable(_ reason: PhoneFilePickerUnavailableReason) -> String {
        switch reason {
        case .localConnectionRequired: L10n.render("USB 또는 같은 Wi-Fi 연결이 필요해요.")
        case .notConnected: L10n.render("폰에 연결해 주세요.")
        case .filesDisabled: L10n.render("파일 공유를 켜 주세요.")
        case .unverifiedLocalRoute: L10n.render("로컬 연결을 확인해 주세요.")
        case .gatewayUnavailable: L10n.render("폰의 파일 선택 기능을 사용할 수 없어요.")
        }
    }

    static func reason(_ availability: PhoneFilePickerAvailability) -> PhoneFilePickerUnavailableReason? {
        if case .unavailable(let reason) = availability { return reason }
        return nil
    }

    static func help(_ availability: PhoneFilePickerAvailability) -> String {
        reason(availability).map(unavailable) ?? L10n.render("폰의 파일 선택 화면을 열어요.")
    }

    static func caption(_ availability: PhoneFilePickerAvailability, pageExplains: Bool) -> String? {
        guard !pageExplains, let reason = reason(availability), reason != .notConnected else { return nil }
        return unavailable(reason)
    }

    static func usable(canRequest: Bool, availability: PhoneFilePickerAvailability) -> Bool {
        canRequest || availability.isAvailable
    }
    static let requestHelp = "폰에 파일 선택을 요청해요. 폰에서 요청을 확인하면 선택 화면이 열려요."
    static func afterRequest(sent: Bool, noticed: Bool) -> String {
        guard sent else { return L10n.render("폰에 파일 선택을 요청하지 못했어요.") }
        return noticed
            ? L10n.render("폰에서 \(ProductName.app) 알림을 눌러 파일을 골라 주세요. 고른 파일은 Mac 저장 폴더로 바로 받아요.")
            : L10n.render("폰에서 \(ProductName.app)을 열어 파일을 골라 주세요. 고른 파일은 Mac 저장 폴더로 바로 받아요.")
    }

    static func afterClick(_ result: PhoneFilePickerResult, availability: PhoneFilePickerAvailability) -> String {
        if result == .localConnectionRequired, let reason = reason(availability) { return unavailable(reason) }
        return message(result)
    }
}

@MainActor enum ReceiveOutcomePresentation {
    static func note(_ registration: SavedMediaRegistration?) -> String? {
        switch registration {
        case nil, .registered?: nil
        case .failed(.unsupportedMedia)?: L10n.render("파일은 저장됐지만 지원하지 않는 미디어예요.")
        case .failed?: L10n.render("파일은 저장됐지만 사진 저장함에 추가하지 못했어요.")
        }
    }

    static func line(_ transfer: FileReceiveTransfer?) -> String? {
        guard let transfer else { return nil }
        switch transfer.status {
        case .completed: return L10n.render("Mac에 저장됨")
        case .preparing, .queued, .transferring, .confirming, .rechecking: return L10n.render("저장 중")
        default: return FileTransferRowText.detail(transfer.status, direction: .receive, remainingSeconds: nil)
        }
    }
}

enum ReceiveDestinationPresentation {
    static func needsSelection(_ state: ReceiveDestinationAction.State, pending: String?, key: String) -> Bool {
        state == .needsSelection && pending == key
    }
}

enum SavedMediaPresentation {
    static func availabilityNote(_ availability: SavedMediaAvailability?, recordedBytes: Int64) -> String? {
        switch availability {
        case .missing?: L10n.render("파일을 찾을 수 없어요")
        case .inaccessible?: L10n.render("파일에 접근할 수 없어요")
        case .available(let version)?: version.bytes != UInt64(max(0, recordedBytes)) ? L10n.render("파일이 변경됐어요") : nil
        case nil: nil
        }
    }

    static func canLocate(_ availability: SavedMediaAvailability?) -> Bool {
        availability == .missing || availability == .inaccessible
    }

    static func footer(problem: String?) -> String? { problem }

    static func itemFailure(_ failure: SavedMediaFailure?) -> String? {
        switch failure {
        case .unsupportedMedia?: L10n.render("지원하는 사진 또는 동영상 파일을 선택해 주세요.")
        case .missing?: L10n.render("선택한 파일을 찾을 수 없어요.")
        case .inaccessible?: L10n.render("선택한 파일에 접근할 수 없어요.")
        case .storage?: L10n.render("저장함 변경 사항을 저장하지 못했어요.")
        case .removedDevice?: L10n.render("제거한 폰의 항목은 바꿀 수 없어요.")
        case .confirmationRequired?, nil: nil
        }
    }
}
