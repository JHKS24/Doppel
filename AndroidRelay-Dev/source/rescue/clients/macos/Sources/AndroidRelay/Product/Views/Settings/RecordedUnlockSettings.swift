import AndroidRelayCore
import Foundation
import SwiftUI

@MainActor final class RecordedUnlockSettingsModel: ObservableObject {
    @Published private(set) var enabled = false
    @Published private(set) var failure: String?
    @Published private(set) var busy = false
    @Published private(set) var activity: RecordedUnlockActivity = .idle
    @Published private(set) var canRecord = false
    @Published var path: MirrorLabUnlockPath = .normal { didSet { result = nil } }
    @Published private var saved: [String] = []
    @Published private var previous: [String] = []
    @Published private(set) var result: String?
    var hasStoredInput: Bool { !saved.isEmpty || !previous.isEmpty }
    var hasSaved: Bool { saved.contains(path.rawValue) }
    var canRestore: Bool { previous.contains(path.rawValue) }
    private var deviceID: String?
    private let port: any RecordedUnlockPort
    private var observer: NSObjectProtocol?
    private var revision = 0
    private var writing = false
    private var reloadAfterWrite = false
    private var writeFailure: String?

    init(port: any RecordedUnlockPort, observe: Bool = true) {
        self.port = port
        canRecord = port.canRecord
        guard observe, let name = port.changedNotification else { return }
        observer = DistributedNotificationCenter.default().addObserver(forName: name, object: nil, queue: .main) {
            [weak self] _ in
            Task { @MainActor in await self?.reload() }
        }
    }
    isolated deinit { if let observer { DistributedNotificationCenter.default().removeObserver(observer) } }

    var isRecording: Bool { if case .recording = activity { true } else { false } }
    var isRunning: Bool { isRecording || activity == .replaying }
    var needsOpenScreen: Bool { !canRecord && !isRunning }

    func select(deviceID: String?) async {
        guard self.deviceID != deviceID else { return }
        self.deviceID = deviceID
        enabled = false
        failure = nil
        activity = .idle
        saved = []
        previous = []
        result = nil
        writeFailure = nil
        await reload()
    }
    func reload() async { await update(nil) }
    func setEnabled(_ value: Bool) async { await update(value) }
    func refreshAvailability() { if canRecord != port.canRecord { canRecord = port.canRecord } }
    func record() async {
        refreshAvailability()
        guard let deviceID, !deviceID.isEmpty, canRecord else { return }
        result = nil
        await port.record(deviceID: deviceID, path: path)
        await reload()
    }
    func manage(_ action: RecordingAction) async {
        guard let deviceID, !busy, !isRunning else { return }
        let target = path
        busy = true
        result = nil
        defer { busy = false }
        do {
            try await port.manage(action, deviceID: deviceID, path: target)
            await reload()
            guard self.deviceID == deviceID, path == target else { return }
            switch action {
            case .check: result = L10n.render("기록 형식과 재생 순서를 확인했어요. 폰에 입력하지 않았어요.")
            case .restore: result = L10n.render("이전 기록으로 되돌렸어요.")
            case .delete: result = L10n.render("이 화면의 잠금 해제 기록을 지웠어요.")
            }
        } catch {
            guard self.deviceID == deviceID, path == target else { return }
            failure =
                (error as? MirrorLabUnlockMacroError) == .invalidRecording
                ? RecordedUnlockPresentation.needsRerecord
                : ((error as? MirrorLabUnlockMacroError) ?? .storage).localizedDescription
        }
    }
    func stop() { port.stopRecording() }
    func discard() { port.cancelRecording() }

    private func update(_ value: Bool?) async {
        if value == nil, writing {
            reloadAfterWrite = true
            return
        }
        revision += 1
        let attempt = revision
        refreshAvailability()
        guard let deviceID, !deviceID.isEmpty else {
            enabled = false
            failure = nil
            busy = false
            activity = .idle
            return
        }
        busy = true
        defer { if revision == attempt { busy = false } }
        guard let value else {
            let state = await port.state(deviceID: deviceID)
            if revision == attempt { apply(state) }
            return
        }
        writing = true
        let state = await port.setAutomatic(value, deviceID: deviceID)
        writing = false
        if self.deviceID == deviceID {
            writeFailure = state.failure
            apply(state)
        }
        if reloadAfterWrite {
            reloadAfterWrite = false
            await update(nil)
        }
    }
    private func apply(_ state: RecordedUnlockState) {
        if let automatic = state.automatic {
            enabled = automatic
            saved = state.saved
            previous = state.previous
        }
        failure = state.failure ?? writeFailure
        if activity != state.activity {
            result = nil
            activity = state.activity
        }
        refreshAvailability()
    }
}

struct RecordedUnlockRows: View {
    @State private var confirmDeletion = false
    @ObservedObject var model: RecordedUnlockSettingsModel
    let allowed: Bool

    var body: some View {
        LabeledContent {
            Picker(RecordedUnlockPresentation.pathTitle, selection: $model.path) {
                ForEach(MirrorLabUnlockPath.allCases, id: \.self) {
                    Text(RecordedUnlockPresentation.pathTitle($0)).tag($0)
                }
            }.settingsPopUp()
                .labelsHidden().fixedSize()
                .disabled(!allowed || model.isRunning || model.busy)
        } label: {
            VStack(alignment: .leading, spacing: RelayMetrics.Spacing.xs) {
                Text(RecordedUnlockPresentation.pathTitle)
                feedback
            }
        }
        HStack {
            Spacer(minLength: 0)
            if model.isRecording {
                Button(RecordedUnlockPresentation.discard) { model.discard() }
                Button(RecordedUnlockPresentation.stop) { model.stop() }
            } else {
                if model.hasSaved {
                    Button(L10n.render("기록 점검")) { Task { await model.manage(.check) } }
                        .help(L10n.render("폰에 입력하지 않고 저장된 순서만 확인해요."))
                    if model.canRestore {
                        Button(L10n.render("이전 기록 복원")) { Task { await model.manage(.restore) } }
                    }
                    Button(role: .destructive) {
                        confirmDeletion = true
                    } label: {
                        Label(L10n.render("기록 지우기|recording"), systemImage: "trash").labelStyle(.iconOnly)
                    }
                    .confirmationDialog(L10n.render("선택한 화면의 현재 기록과 이전 기록을 지울까요?"), isPresented: $confirmDeletion) {
                        Button(L10n.render("지우기"), role: .destructive) { Task { await model.manage(.delete) } }
                    }
                }
                Button(model.hasSaved ? L10n.render("다시 기록") : L10n.text("잠금 해제 입력 기록하기")) {
                    Task { await model.record() }
                }
                .disabled(!model.canRecord)
            }
        }
        .disabled(!allowed || (model.busy && !model.isRecording) || model.activity == .replaying)
    }

    @ViewBuilder private var feedback: some View {
        if model.needsOpenScreen {
            Text(RecordedUnlockPresentation.needsOpenScreen)
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        } else if model.isRecording {
            Text(RecordedUnlockPresentation.timeLimit)
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
        if let result = model.result {
            Text(result).font(.callout).foregroundStyle(RelayStatusColor.supporting)
        } else if let status = RecordedUnlockPresentation.status(model.activity) {
            Text(status).font(.caption)
                .foregroundStyle(
                    RecordedUnlockPresentation.isProblem(model.activity) ? RelayStatusColor.warning : Color.secondary
                )
                .fixedSize(horizontal: false, vertical: true)
            if model.activity == .needsRerecord {
                Text(RecordedUnlockPresentation.needsRerecordDetail)
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
        if let failure = model.failure {
            Text(failure).font(.caption).foregroundStyle(RelayStatusColor.warning)
        }
    }
}
