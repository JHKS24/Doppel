import AndroidRelayCore
import SwiftUI

enum DeviceRemovalPresentation {
    enum Status: Equatable {
        case removing
        case incomplete(DeviceRemovalCoordinator.Failure?)
    }

    static func record(for profileID: String, in records: [DeviceRemovalCoordinator.Record]) -> DeviceRemovalCoordinator
        .Record?
    {
        records.last { !$0.complete && $0.profileID == profileID }
    }

    static func status(record: DeviceRemovalCoordinator.Record?, cleanupPending: Bool, running: Bool) -> Status? {
        if running { return .removing }
        if let record { return .incomplete(record.failure) }
        return cleanupPending ? .incomplete(nil) : nil
    }

    static func title(_ status: Status) -> String {
        switch status {
        case .removing: L10n.render("기기 삭제 중")
        case .incomplete: L10n.render("정리가 끝나지 않았어요")
        }
    }

    static func detail(_ status: Status) -> String? {
        guard case .incomplete(let failure) = status else { return nil }
        switch failure {
        case .missingOwners?: return L10n.render("이 버전에서는 일부 데이터를 정리할 수 없어 제거를 마치지 못했어요.")
        case .quiesce?: return L10n.render("사용 중인 작업을 멈추지 못했어요.")
        case .erase?: return L10n.render("일부 데이터를 지우지 못했어요.")
        case .storage?: return L10n.render("제거 기록을 저장하지 못했어요.")
        case .busy?: return L10n.render("다른 정리 작업이 진행 중이에요.")
        case nil: return nil
        }
    }

    static func canRetry(record: DeviceRemovalCoordinator.Record?, missingOwners: Set<V2CleanupOwner>, running: Bool)
        -> Bool
    {
        record != nil && missingOwners.isEmpty && !running
    }

    static func canBeginRemoval(missingOwners: Set<V2CleanupOwner>, cleanupPending: Bool) -> Bool {
        missingOwners.isEmpty && !cleanupPending
    }

    static func orphans(_ records: [DeviceRemovalCoordinator.Record], savedProfiles: Set<String>)
        -> [DeviceRemovalCoordinator.Record]
    {
        records.filter { !$0.complete && !savedProfiles.contains($0.profileID) }
    }

    static func credentialsRemoved(_ record: DeviceRemovalCoordinator.Record) -> Bool {
        record.receipts.contains { $0.owner == .credentials && $0.result == .complete }
    }

    static func orphanTitle(_ record: DeviceRemovalCoordinator.Record) -> String {
        credentialsRemoved(record)
            ? L10n.render("기기를 삭제했지만 남은 정보를 다 지우지 못했어요")
            : L10n.render("삭제한 기기의 정보를 다 지우지 못했어요")
    }

    static func actionMessage(_ failure: DeviceCleanupActionFailure) -> String {
        switch failure {
        case .changedPairing: L10n.render("기기 정보가 바뀌어 삭제하지 않았어요.")
        case .busy: L10n.render("다른 정리 작업이 진행 중이에요. 잠시 뒤 다시 시도해 주세요.")
        case .invalidState: L10n.render("제거 기록이 올바르지 않아 진행하지 않았어요.")
        case .storage: L10n.render("제거 기록을 저장하지 못했어요.")
        case .unavailable: L10n.render("기기를 삭제하지 못했어요.")
        }
    }

    static func completed(
        for request: V2CleanupRequest, before: [DeviceRemovalCoordinator.Record],
        after: [DeviceRemovalCoordinator.Record]
    ) -> DeviceRemovalCoordinator.Record? {
        guard !before.contains(where: { $0.request == request && $0.complete }) else { return nil }
        return after.first { $0.request == request && $0.complete }
    }

    struct Completion: Identifiable {
        let id: String
        let name: String?
        let record: DeviceRemovalCoordinator.Record
    }

    static func needsLegacyForget(record: DeviceRemovalCoordinator.Record?, unscopedCount: Int) -> Bool {
        guard let record, !record.complete, unscopedCount > 0 else { return false }
        return record.receipts.contains { $0.owner == .receipts && $0.result == .blocked }
    }
    static var legacyDetail: String { L10n.render("출처를 확인할 수 없는 이전 저장 목록이 남아 있어 정리를 마치지 못했어요.") }
    static var legacyAction: String { L10n.render("이전 목록 지우기") }
    static var legacyQuestion: String { L10n.render("출처를 확인할 수 없는 이전 목록을 지울까요?") }
    static var legacyExplanation: String { L10n.render("Mac에 받은 항목 목록에서만 지워요. 내려받은 파일은 그대로 둬요.") }
    static var legacyConfirm: String { L10n.render("목록 지우기") }
    static var legacyFailed: String { L10n.render("이전 목록을 지우지 못했어요.") }

    static var removedNote: String {
        L10n.render(
            "기기를 삭제했어요. 이 Mac에 저장된 이 폰의 연결 정보, 잠금 해제 동작, 클립보드 기록, 문자 임시 저장본, 보내지 못한 문자, 알림 답장, 미리보기, 전송 기록을 지웠어요. 받은 파일은 그대로 둬요."
        )
    }
    static func confirmation(name: String) -> String {
        L10n.render(
            "\(name)의 연결 정보와, 이 Mac에 저장된 이 폰의 잠금 해제 동작, 클립보드 기록, 문자 임시 저장본, 보내지 못한 문자, 알림 답장, 미리보기, 전송 기록을 지워요. 내려받은 파일과 폰의 데이터는 그대로 둬요."
        )
    }

    static func completionNotes(_ record: DeviceRemovalCoordinator.Record) -> [String] {
        guard record.complete else { return [] }
        var notes = [removedNote]
        if !record.remoteRevocationConfirmed {
            notes.append(L10n.render("원격 연결 해제는 확인하지 못했어요."))
        }
        return notes
    }
}

struct SettingsDeviceRemovalStatus: View {
    @ObservedObject var root: ProductRoot
    let device: PairedDevice
    let role: String
    let running: Bool
    var unscopedCount = 0
    let retry: (V2CleanupRequest) -> Void
    var forgetLegacy: (V2CleanupRequest) -> Void = { _ in }

    var body: some View {
        let record = DeviceRemovalPresentation.record(for: device.id, in: root.cleanupRecords)
        if let status = DeviceRemovalPresentation.status(
            record: record,
            cleanupPending: device.cleanupPending == true, running: running)
        {
            let legacy =
                !running && DeviceRemovalPresentation.needsLegacyForget(record: record, unscopedCount: unscopedCount)
            VStack(alignment: .leading, spacing: RelayMetrics.Spacing.xxs) {
                HStack(spacing: RelayMetrics.Spacing.xs) {
                    if status == .removing { ProgressView().controlSize(.small) }
                    Text(DeviceRemovalPresentation.title(status)).font(.caption).foregroundStyle(.secondary)
                    if let record, legacy {
                        Button(DeviceRemovalPresentation.legacyAction) { forgetLegacy(record.request) }.buttonStyle(
                            RelayActionButtonStyle()
                        ).font(.caption).settingsTrailing()
                    } else if let record,
                        DeviceRemovalPresentation.canRetry(
                            record: record, missingOwners: root.missingCleanupOwners,
                            running: running), status != .removing
                    {
                        Button(L10n.render("다시 시도")) { retry(record.request) }.buttonStyle(RelayActionButtonStyle())
                            .font(.caption).settingsTrailing()
                    }
                }
                if let detail = legacy
                    ? DeviceRemovalPresentation.legacyDetail : DeviceRemovalPresentation.detail(status)
                {
                    Text(detail).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }
            .accessibilityElement(children: .combine)
        } else if !role.isEmpty {
            Text(role).font(.caption).foregroundStyle(.secondary)
        }
    }
}

struct SettingsOrphanDeviceCleanups: View {
    @ObservedObject var root: ProductRoot
    let savedProfiles: Set<String>
    let running: Set<String>
    var unscopedCount = 0
    let retry: (DeviceRemovalCoordinator.Record) -> Void
    let forgetLegacy: (DeviceRemovalCoordinator.Record) -> Void

    var body: some View {
        ForEach(
            DeviceRemovalPresentation.orphans(root.cleanupRecords, savedProfiles: savedProfiles),
            id: \.request.deviceNamespace
        ) { record in
            let isRunning = running.contains(record.profileID)
            let status = DeviceRemovalPresentation.status(record: record, cleanupPending: true, running: isRunning)
            let legacy =
                !isRunning && DeviceRemovalPresentation.needsLegacyForget(record: record, unscopedCount: unscopedCount)
            HStack(alignment: .top, spacing: RelayMetrics.Spacing.l) {
                Image(systemName: "iphone.slash").foregroundStyle(.secondary).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: RelayMetrics.Spacing.xxs) {
                    HStack(spacing: RelayMetrics.Spacing.xs) {
                        if status == .removing { ProgressView().controlSize(.small) }
                        Text(
                            status == .removing && !legacy
                                ? DeviceRemovalPresentation.title(.removing)
                                : DeviceRemovalPresentation.orphanTitle(record)
                        ).fixedSize(horizontal: false, vertical: true)
                        if legacy {
                            Button(DeviceRemovalPresentation.legacyAction) { forgetLegacy(record) }.buttonStyle(
                                RelayActionButtonStyle()
                            ).font(.caption)
                                .settingsTrailing()
                        } else if DeviceRemovalPresentation.canRetry(
                            record: record, missingOwners: root.missingCleanupOwners,
                            running: isRunning), status != .removing
                        {
                            Button(L10n.render("다시 시도")) { retry(record) }.buttonStyle(RelayActionButtonStyle()).font(
                                .caption
                            ).settingsTrailing()
                        }
                    }
                    if let status,
                        let detail = legacy
                            ? DeviceRemovalPresentation.legacyDetail : DeviceRemovalPresentation.detail(status)
                    {
                        Text(detail).font(.caption).foregroundStyle(.secondary).fixedSize(
                            horizontal: false, vertical: true)
                    }
                }
            }
            .accessibilityElement(children: .combine)
        }
    }
}

struct SettingsDeviceRemoveButton: View {
    @ObservedObject var root: ProductRoot
    let device: PairedDevice
    let running: Bool
    let remove: () -> Void

    var body: some View {
        Button(action: remove) { Image(systemName: "trash") }
            .buttonStyle(RelayActionButtonStyle(iconOnly: true))
            .disabled(
                running
                    || !DeviceRemovalPresentation.canBeginRemoval(
                        missingOwners: root.missingCleanupOwners,
                        cleanupPending: device.cleanupPending == true)
            )
            .accessibilityLabel(L10n.render("\(device.name) 삭제"))
            .help(L10n.render("이 Mac에서 기기 삭제"))
    }
}

struct SettingsDeviceRemovalNotices: View {
    @ObservedObject var root: ProductRoot
    let hasDevices: Bool
    let completed: [DeviceRemovalPresentation.Completion]
    var legacyProblem: String? = nil

    var body: some View {
        if let legacyProblem {
            Label(legacyProblem, systemImage: "exclamationmark.circle")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
        ForEach(completed) { result in
            ForEach(DeviceRemovalPresentation.completionNotes(result.record), id: \.self) { note in
                Text(verbatim: [result.name, note].compactMap { $0 }.joined(separator: "  "))
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
        let ownersMissing =
            hasDevices && !root.missingCleanupOwners.isEmpty && (root.cleanupConfigured || root.cleanupSetupFailed)
        if let failure = root.cleanupActionFailure, !(ownersMissing && root.cleanupSetupFailed) {
            HStack(alignment: .firstTextBaseline, spacing: RelayMetrics.Spacing.xs) {
                Label(DeviceRemovalPresentation.actionMessage(failure), systemImage: "exclamationmark.circle")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                if !ownersMissing { setupRetry }
            }
        }
        if ownersMissing {
            HStack(alignment: .firstTextBaseline, spacing: RelayMetrics.Spacing.xs) {
                Text(L10n.render("이 버전에서는 폰에서 받은 데이터를 모두 지울 수 없어 기기를 삭제할 수 없어요."))
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                setupRetry
            }
        }
    }

    @ViewBuilder private var setupRetry: some View {
        if root.cleanupSetupFailed {
            Button(L10n.render("다시 시도")) { Task { await root.configureDeviceCleanup() } }
                .buttonStyle(RelayActionButtonStyle()).font(.caption).disabled(root.cleanupInitializing)
        }
    }
}
