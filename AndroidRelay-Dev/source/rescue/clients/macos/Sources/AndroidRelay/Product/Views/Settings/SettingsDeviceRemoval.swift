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
        if let record { return record.failure == nil ? .removing : .incomplete(record.failure) }
        return cleanupPending ? .incomplete(nil) : nil
    }

    static func title(_ status: Status) -> String {
        switch status {
        case .removing: L10n.render("폰 연결 지우는 중")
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
            ? L10n.render("폰 연결 정보는 지웠지만 정리가 끝나지 않았어요")
            : L10n.render("지운 폰의 정리가 끝나지 않았어요")
    }

    static func actionMessage(_ failure: DeviceCleanupActionFailure) -> String {
        switch failure {
        case .changedPairing: L10n.render("폰 연결 정보가 바뀌어 지우지 않았어요.")
        case .busy: L10n.render("다른 정리 작업이 진행 중이에요. 잠시 뒤 다시 시도해 주세요.")
        case .invalidState: L10n.render("제거 기록이 올바르지 않아 진행하지 않았어요.")
        case .storage: L10n.render("제거 기록을 저장하지 못했어요.")
        case .unavailable: L10n.render("폰을 지우지 못했어요.")
        }
    }

    static func completed(
        before: [DeviceRemovalCoordinator.Record],
        after: [DeviceRemovalCoordinator.Record]
    ) -> DeviceRemovalCoordinator.Record? {
        let finished = Set(before.filter(\.complete).map(\.request.deviceNamespace))
        return after.last { $0.complete && !finished.contains($0.request.deviceNamespace) }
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
            "폰 연결을 지웠어요. 이 Mac에 저장된 이 폰의 연결 정보, 클립보드 기록, 문자 임시 저장본, 보내지 못한 문자, 알림 답장, 미리보기, 전송 기록을 지웠어요. 받은 파일은 그대로 둬요."
        )
    }
    static func confirmation(name: String) -> String {
        L10n.render(
            "\(name)의 연결 정보와, 이 Mac에 저장된 이 폰의 클립보드 기록, 문자 임시 저장본, 보내지 못한 문자, 알림 답장, 미리보기, 전송 기록을 지워요. 내려받은 파일과 폰의 데이터는 그대로 둬요."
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
                HStack(spacing: RelayMetrics.Spacing.s) {
                    if status == .removing { ProgressView().controlSize(.small) }
                    Text(DeviceRemovalPresentation.title(status)).font(.caption).foregroundStyle(.secondary)
                    if let record, legacy {
                        Button(DeviceRemovalPresentation.legacyAction) { forgetLegacy(record.request) }.buttonStyle(
                            .link
                        ).font(.caption).settingsTrailing()
                    } else if let record,
                        DeviceRemovalPresentation.canRetry(
                            record: record, missingOwners: root.missingCleanupOwners,
                            running: running), status != .removing
                    {
                        Button(L10n.render("다시 시도")) { retry(record.request) }.buttonStyle(.link).font(.caption)
                            .settingsTrailing()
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
                    HStack(spacing: RelayMetrics.Spacing.s) {
                        if status == .removing { ProgressView().controlSize(.small) }
                        Text(
                            status == .removing && !legacy
                                ? DeviceRemovalPresentation.title(.removing)
                                : DeviceRemovalPresentation.orphanTitle(record)
                        ).fixedSize(horizontal: false, vertical: true)
                        if legacy {
                            Button(DeviceRemovalPresentation.legacyAction) { forgetLegacy(record) }.buttonStyle(.link)
                                .font(.caption)
                                .settingsTrailing()
                        } else if DeviceRemovalPresentation.canRetry(
                            record: record, missingOwners: root.missingCleanupOwners,
                            running: isRunning), status != .removing
                        {
                            Button(L10n.render("다시 시도")) { retry(record) }.buttonStyle(.link).font(.caption)
                                .settingsTrailing()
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
        Button(action: remove) { Image(systemName: "minus.circle") }
            .disabled(
                running
                    || !DeviceRemovalPresentation.canBeginRemoval(
                        missingOwners: root.missingCleanupOwners,
                        cleanupPending: device.cleanupPending == true)
            )
            .accessibilityLabel(L10n.render("\(device.name) 지우기"))
            .help(L10n.render("이 Mac에서 기기 지우기"))
    }
}

struct SettingsDeviceRemovalNotices: View {
    @ObservedObject var root: ProductRoot
    let hasDevices: Bool
    let completed: DeviceRemovalCoordinator.Record?
    var legacyProblem: String? = nil

    var body: some View {
        if let legacyProblem {
            Label(legacyProblem, systemImage: "exclamationmark.circle")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
        if let completed {
            ForEach(DeviceRemovalPresentation.completionNotes(completed), id: \.self) { note in
                Text(note).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
        let ownersMissing = hasDevices && !root.missingCleanupOwners.isEmpty
        if let failure = root.cleanupActionFailure, !(ownersMissing && root.cleanupSetupFailed) {
            HStack(alignment: .firstTextBaseline, spacing: RelayMetrics.Spacing.s) {
                Label(DeviceRemovalPresentation.actionMessage(failure), systemImage: "exclamationmark.circle")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                if !ownersMissing { setupRetry }
            }
        }
        if ownersMissing {
            HStack(alignment: .firstTextBaseline, spacing: RelayMetrics.Spacing.s) {
                Text(L10n.render("이 버전에서는 폰에서 받은 데이터를 모두 정리할 수 없어 폰 연결 지우기를 쓸 수 없어요."))
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                setupRetry
            }
        }
    }

    @ViewBuilder private var setupRetry: some View {
        if root.cleanupSetupFailed {
            Button(L10n.render("다시 시도")) { Task { await root.configureDeviceCleanup() } }
                .buttonStyle(.link).font(.caption).disabled(root.cleanupInitializing)
        }
    }
}
