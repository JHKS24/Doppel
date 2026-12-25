import AndroidRelayCore
import AppKit
import Combine
import SwiftUI

enum StorageSizeFormat {
    static func gigabytes(_ bytes: Int64?) -> String {
        guard let bytes else { return "--" }
        return String(format: "%.2f GB", Double(bytes) / 1_073_741_824)
    }
    static func limit(_ mebibytes: Int) -> String {
        mebibytes >= 1_024 && mebibytes % 1_024 == 0 ? "\(mebibytes / 1_024) GB" : "\(mebibytes) MB"
    }
    static func automatic(_ bytes: Int64?) -> String {
        guard let bytes else { return "--" }
        let megabytes = Double(bytes) / 1_048_576
        if megabytes >= 1_024 { return String(format: "%.2f GB", megabytes / 1_024) }
        return megabytes < 10 && bytes > 0 ? String(format: "%.1f MB", megabytes) : String(format: "%.0f MB", megabytes)
    }
}

struct SettingsStoragePage: View {
    let root: ProductRoot
    @ObservedObject private var storage = StorageManagementController.shared
    private let monitor = ResourceMonitorController.shared
    @State private var monitorOptions = ResourceMonitorController.shared.options
    @State private var historyUnavailableReason = ResourceMonitorController.shared.historyUnavailableReason
    @State private var confirmingClean = false
    @State private var confirmingClearHistory = false

    private static let limitChoices = [32, 64, 128, 256, 512, 1_024, 2_048, 5_120]
    private static let retentionChoices = [1, 7, 30, 90]
    private static let limitRange = 16...16_384

    private var retentionOptions: [Int] {
        Self.retentionChoices.contains(storage.retentionDays)
            ? Self.retentionChoices : (Self.retentionChoices + [storage.retentionDays]).sorted()
    }

    var body: some View {
        Form {
            SettingsPageTopSection()
            Section {
                LabeledContent(
                    L10n.render("전체 사용량"),
                    value: storage.snapshot == nil
                        ? usageState : StorageSizeFormat.gigabytes(storage.snapshot?.totalBytes)
                )
                .help(usageHelp).settingsSearchTarget("storage-usage")
                LabeledContent(
                    L10n.render("캐시"),
                    value: storage.snapshot == nil
                        ? usageState : StorageSizeFormat.automatic(storage.snapshot?.cacheBytes))
                SettingsStorageLimitPicker(
                    title: L10n.render("캐시 상한"), limit: storage.limitMiB,
                    choices: Self.limitChoices, range: Self.limitRange,
                    rangeMessage: L10n.render("16에서 16384 사이로 입력해 주세요")
                ) { value in
                    Task { await storage.setLimitMiB(value) }
                }.disabled(storage.isBusy)
                Toggle(
                    L10n.render("자동 정리"),
                    isOn: Binding(
                        get: { storage.automaticCleanup },
                        set: { value in Task { await storage.setAutomaticCleanup(value) } })
                )
                .disabled(storage.isBusy)
                Picker(
                    L10n.render("보관 기간"),
                    selection: Binding(
                        get: { storage.retentionDays }, set: { value in Task { await storage.setRetentionDays(value) } }
                    )
                ) {
                    ForEach(retentionOptions, id: \.self) { Text(L10n.render("\($0)일")).tag($0) }
                }.settingsPopUp().disabled(storage.isBusy || !storage.automaticCleanup)
                HStack {
                    Spacer(minLength: 0)
                    Button(L10n.render("캐시 지금 정리")) { confirmingClean = true }.disabled(storage.isBusy)
                    if storage.isBusy || storage.isRefreshing { ProgressView().controlSize(.small) }
                    Button(L10n.render("사용량 다시 확인")) { Task { await storage.refresh() } }.buttonStyle(
                        RelayActionButtonStyle()
                    ).disabled(storage.isBusy || storage.isRefreshing)
                }
                if let failure = storage.failure, !failure.isEmpty {
                    Label(failure, systemImage: "exclamationmark.triangle").font(.caption).foregroundStyle(
                        RelayStatusColor.warning
                    )
                    .fixedSize(horizontal: false, vertical: true)
                }
                if let failure = storage.usageFailure {
                    Label(failure, systemImage: "exclamationmark.triangle").font(.caption).foregroundStyle(.secondary)
                }
            } header: {
                Text(L10n.render("저장 공간"))
            } footer: {
                Text(L10n.render("자동 정리와 상한은 다시 만들 수 있는 캐시에만 적용돼요. 받은 파일과 기록은 그대로예요."))
                    .font(.caption).foregroundStyle(.secondary)
            }
            SettingsCacheRemoval(root: root)
            SettingsPreviewCacheSection(root: root)
            Section(L10n.render("캐시 폴더")) {
                SettingsAdaptiveRow {
                    VStack(alignment: .leading, spacing: RelayMetrics.Spacing.xs) {
                        Text(L10n.render("경로"))
                        Text((storage.cachePath as NSString).abbreviatingWithTildeInPath)
                            .font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
                            .lineLimit(2).truncationMode(.middle).help(storage.cachePath)
                    }
                } trailing: {
                    HStack(spacing: RelayMetrics.Spacing.m) {
                        Button(L10n.render("바꾸기"), action: chooseCacheFolder).disabled(storage.isBusy)
                            .help(L10n.render("고른 폴더 안에 ‘\(RelayIdentity.current.name) Cache’ 폴더를 만들어 써요"))
                        Button(L10n.render("기본 위치로")) { Task { await storage.resetCacheLocation() } }.disabled(
                            storage.isBusy)
                    }
                }
            }
            Section {
                ForEach(ResourceMetric.allCases, id: \.self) { metric in
                    Toggle(ResourceMonitorPresentation.label(metric), isOn: metricBinding(metric))
                        .disabled(monitorOptions.visibleMetrics == [metric])
                }
                Picker(L10n.render("갱신 주기"), selection: option(\.intervalSeconds)) {
                    ForEach([1, 2, 5, 10, 30], id: \.self) { Text(L10n.render("\($0)초")).tag($0) }
                }.settingsPopUp()
            } header: {
                Text(L10n.render("앱 부하"))
            } footer: {
                Text(L10n.render("이 앱의 값만 보여요. GPU, CPU 전력과 디스크 입출력은 읽을 수 없으면 --로 표시해요."))
                    .font(.caption).foregroundStyle(.secondary)
            }.settingsSearchTarget("performance")
            ApplicationTrafficSection()
            Section(L10n.render("앱 부하 기록")) {
                Toggle(L10n.render("기록"), isOn: option(\.recordEnabled))
                Toggle(L10n.render("백그라운드에서도 기록"), isOn: option(\.backgroundRecordEnabled))
                    .disabled(!monitorOptions.recordEnabled)
                Picker(L10n.render("보관 기간"), selection: option(\.retentionDays)) {
                    ForEach([7, 30, 90], id: \.self) { Text(L10n.render("\($0)일")).tag($0) }
                }.settingsPopUp().disabled(!monitorOptions.recordEnabled)
                Picker(L10n.render("용량 상한"), selection: option(\.maximumBytes)) {
                    ForEach([16, 32, 64], id: \.self) { Text("\($0) MB").tag($0 * 1024 * 1024) }
                }.settingsPopUp().disabled(!monitorOptions.recordEnabled)
                if let reason = ResourceMonitorPresentation.historyReason(historyUnavailableReason) {
                    Label(reason, systemImage: "exclamationmark.triangle").font(.caption).foregroundStyle(
                        RelayStatusColor.warning)
                }
                ResourceHistoryView()
                Button(L10n.render("기록 지우기")) { confirmingClearHistory = true }.settingsTrailing()
            }.settingsSearchTarget("performance-history")
        }
        .formStyle(.grouped)
        .onReceive(monitor.$options.removeDuplicates()) { monitorOptions = $0 }
        .onReceive(monitor.$historyUnavailableReason.removeDuplicates()) { historyUnavailableReason = $0 }
        .task { await storage.refreshIfNeeded() }
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didMountNotification)) { _ in
            if storage.usageFailure != nil { Task { await storage.refresh() } }
        }
        .confirmationDialog(L10n.render("캐시를 정리할까요?"), isPresented: $confirmingClean, titleVisibility: .visible) {
            Button(L10n.render("정리"), role: .destructive) { Task { await storage.cleanCache() } }
            Button(L10n.render("취소"), role: .cancel) {}
        } message: {
            Text(L10n.render("미리보기와 아이콘 캐시만 지워요. 받은 파일과 기록은 그대로예요."))
        }
        .confirmationDialog(
            L10n.render("앱 부하 기록을 지울까요?"), isPresented: $confirmingClearHistory, titleVisibility: .visible
        ) {
            Button(L10n.render("지우기"), role: .destructive) { Task { await monitor.clearHistory() } }
            Button(L10n.render("취소"), role: .cancel) {}
        } message: {
            Text(L10n.render("측정 기록만 지워요. 받은 파일과 캐시는 그대로예요."))
        }
    }

    private func option<T>(_ keyPath: WritableKeyPath<ResourceMonitorOptions, T>) -> Binding<T> {
        Binding(
            get: { monitorOptions[keyPath: keyPath] },
            set: { value in
                var next = monitor.options
                next[keyPath: keyPath] = value
                monitor.updateOptions(next)
            })
    }

    private func metricBinding(_ metric: ResourceMetric) -> Binding<Bool> {
        Binding(
            get: { monitorOptions.visibleMetrics.contains(metric) },
            set: { show in
                var next = monitor.options
                if show { next.visibleMetrics.insert(metric) } else { next.visibleMetrics.remove(metric) }
                monitor.updateOptions(next)
            })
    }

    private var usageState: String { storage.isRefreshing ? L10n.render("계산 중") : L10n.render("확인 불가") }

    private var usageHelp: String {
        guard let snapshot = storage.snapshot else { return "" }
        return L10n.render(
            "앱 \(StorageSizeFormat.automatic(snapshot.applicationBytes)), 데이터 \(StorageSizeFormat.automatic(snapshot.dataBytes))"
        )
    }

    private func chooseCacheFolder() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.prompt = L10n.render("선택")
        panel.begin { response in
            guard response == .OK, let url = panel.url else { return }
            Task { @MainActor in await storage.relocateCache(to: url) }
        }
    }
}

struct SettingsStorageLimitPicker: View {
    let title: String
    let limit: Int
    let choices: [Int]
    let range: ClosedRange<Int>
    let rangeMessage: String
    let setLimit: (Int) -> Void
    @State private var limitText = ""
    @State private var limitIssue = false
    @State private var editingLimit = false

    private var options: [Int] {
        choices.contains(limit) ? choices : (choices + [limit]).sorted()
    }

    var body: some View {
        Picker(
            title,
            selection: Binding<Int?>(
                get: { limit },
                set: { value in
                    if let value {
                        setLimit(value)
                    } else {
                        limitText = String(limit)
                        limitIssue = false
                        editingLimit = true
                    }
                })
        ) {
            ForEach(options, id: \.self) { value in
                Text(StorageSizeFormat.limit(value)).tag(Optional(value))
            }
            Divider()
            Text(L10n.render("직접 입력 (MB)")).tag(Int?.none)
        }.settingsPopUp()
            .popover(isPresented: $editingLimit, attachmentAnchor: .point(.trailing)) {
                VStack(alignment: .leading, spacing: RelayMetrics.Spacing.l) {
                    Text(L10n.render("직접 입력 (MB)")).font(.headline)
                    TextField("MB", text: $limitText).textFieldStyle(.roundedBorder).onSubmit(applyLimit)
                        .accessibilityLabel(L10n.render("직접 입력 (MB)"))
                    if limitIssue { Text(rangeMessage).font(.callout).foregroundStyle(RelayStatusColor.warning) }
                    HStack {
                        Spacer()
                        Button(L10n.render("취소")) { editingLimit = false }.relayCancelAction()
                        Button(L10n.render("적용"), action: applyLimit).relayDefaultAction()
                    }
                }.frame(width: 260).padding(RelayMetrics.Spacing.xl)
            }
    }

    private func applyLimit() {
        guard let value = Int(limitText.trimmingCharacters(in: .whitespaces)), range.contains(value) else {
            limitIssue = true
            return
        }
        limitIssue = false
        editingLimit = false
        setLimit(value)
    }
}
