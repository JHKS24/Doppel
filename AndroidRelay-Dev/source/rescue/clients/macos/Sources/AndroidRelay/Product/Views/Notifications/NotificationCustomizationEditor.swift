import AndroidRelayCore
import SwiftUI
import UniformTypeIdentifiers

struct NotificationCustomizationEditor: View {
    @ObservedObject var store: NotificationCustomizationStore
    let key: NotificationCustomizationKey
    let appName: String
    let profileName: String?
    let isCurrentProfile: Bool?
    let canSave: () -> Bool

    @Environment(\.dismiss) private var dismiss
    @State private var base: NotificationCustomization
    @State private var baseRevision: UInt64
    @State private var displayName: String
    @State private var hideContent: Bool
    @State private var mode: MacNotificationMode?
    @State private var iconChange: NotificationIconChange = .keep
    @State private var previewImage: NSImage?
    @State private var showsImporter = false
    @State private var importing = false
    @State private var importTask: Task<Void, Never>?
    @State private var importGeneration = 0
    @State private var errorMessage: String?

    private static let maxNameLength = 64

    init(
        store: NotificationCustomizationStore, key: NotificationCustomizationKey, appName: String,
        profileName: String?, isCurrentProfile: Bool? = nil, canSave: @escaping () -> Bool = { true }
    ) {
        self.store = store
        self.key = key
        self.appName = appName
        self.profileName = profileName
        self.isCurrentProfile = isCurrentProfile
        self.canSave = canSave
        let current = store.customization(for: key, isCurrentProfile: isCurrentProfile)
        _base = State(initialValue: current)
        _baseRevision = State(initialValue: store.revision)
        _displayName = State(initialValue: current.displayName ?? "")
        _hideContent = State(initialValue: current.hideContent)
        _mode = State(initialValue: current.deliveryMode)
    }

    private var changedElsewhere: Bool {
        store.revision != baseRevision && store.customization(for: key, isCurrentProfile: isCurrentProfile) != base
    }

    var body: some View {
        VStack(spacing: RelayMetrics.Spacing.l) {
            Form {
                Section {
                    HStack(spacing: RelayMetrics.Spacing.l) {
                        preview
                        VStack(alignment: .leading, spacing: RelayMetrics.Spacing.xs) {
                            Text(appName).font(.headline)
                            if let profileName, !profileName.isEmpty {
                                Text(profileName).font(.caption).foregroundStyle(.secondary)
                            }
                        }
                        Spacer(minLength: 0)
                    }
                }
                Section {
                    TextField(L10n.render("표시 이름"), text: $displayName, prompt: Text(appName))
                    LabeledContent(L10n.render("아이콘")) {
                        HStack(spacing: RelayMetrics.Spacing.m) {
                            if importing { ProgressView().controlSize(.small) }
                            Button(L10n.render("선택")) { showsImporter = true }.disabled(importing)
                            Button(L10n.render("초기화")) { resetIcon() }.disabled(importing || !hasIconToReset)
                        }
                    }
                    Toggle(L10n.render("내용 숨김"), isOn: $hideContent)
                    Picker(L10n.render("알림 소리"), selection: $mode) {
                        Text(L10n.render("기본값")).tag(MacNotificationMode?.none)
                        ForEach([MacNotificationMode.sound, .silent, .off], id: \.self) { value in
                            Text(value.title).tag(MacNotificationMode?.some(value))
                        }
                    }
                }
                if changedElsewhere {
                    Section {
                        Text(L10n.render("다른 곳에서 설정이 바뀌었어요. 닫고 다시 열어 주세요."))
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
            .formStyle(.grouped)
            HStack {
                Button(L10n.render("기본값으로")) { resetDraft() }.disabled(importing)
                Spacer()
                Button(L10n.render("취소")) { dismiss() }.keyboardShortcut(.cancelAction)
                Button(L10n.render("저장")) { save() }
                    .keyboardShortcut(.defaultAction).disabled(importing || changedElsewhere)
            }
        }
        .padding(RelayMetrics.Spacing.l)
        .frame(width: 440)
        .frame(minHeight: 400, idealHeight: 440, maxHeight: 560)
        .task {
            let data = await store.iconData(for: key, isCurrentProfile: isCurrentProfile)
            if case .keep = iconChange, let data { previewImage = NSImage(data: data) }
        }
        .onDisappear { importTask?.cancel() }
        .fileImporter(
            isPresented: $showsImporter, allowedContentTypes: [.png, .jpeg, .heic], allowsMultipleSelection: false
        ) {
            result in
            if case .success(let urls) = result, let url = urls.first {
                importIcon(from: url)
            } else if case .failure = result {
                errorMessage = L10n.render("파일을 열지 못했어요.")
            }
        }
        .alert(
            L10n.render("저장하지 못했어요"),
            isPresented: Binding(
                get: { errorMessage != nil }, set: { if !$0 { errorMessage = nil } })
        ) {
            Button(L10n.render("확인"), role: .cancel) {}
        } message: {
            Text(verbatim: errorMessage ?? "")
        }
    }

    private var preview: some View {
        Group {
            if let previewImage {
                Image(nsImage: previewImage).resizable().scaledToFit()
            } else {
                Image(systemName: "app").resizable().scaledToFit().foregroundStyle(.secondary).padding(
                    RelayMetrics.Spacing.s)
            }
        }
        .frame(width: 40, height: 40)
        .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
        .accessibilityHidden(true)
    }

    private var hasIconToReset: Bool {
        switch iconChange {
        case .replace: true
        case .remove: false
        case .keep: base.iconDigest != nil
        }
    }

    private func resetIcon() {
        importGeneration += 1
        importTask?.cancel()
        importing = false
        iconChange = .remove
        previewImage = nil
    }

    private func resetDraft() {
        displayName = ""
        hideContent = false
        mode = nil
        if hasIconToReset { resetIcon() }
    }

    private func importIcon(from url: URL) {
        importGeneration += 1
        let generation = importGeneration
        importTask?.cancel()
        importing = true
        importTask = Task {
            do {
                let data = try await NotificationCustomIconImporter.normalizedPNG(from: url)
                guard !Task.isCancelled, generation == importGeneration else { return }
                iconChange = .replace(data)
                previewImage = NSImage(data: data)
                importing = false
            } catch is CancellationError {
                return
            } catch {
                guard generation == importGeneration else { return }
                importing = false
                errorMessage =
                    (error as? NotificationCustomIconImporter.Failure)?.message
                    ?? L10n.render("아이콘을 가져오지 못했어요.")
            }
        }
    }

    private func save() {
        let name = displayName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard name.count <= Self.maxNameLength else {
            errorMessage = L10n.render("표시 이름은 64자까지 쓸 수 있어요.")
            return
        }
        guard canSave() else {
            errorMessage = L10n.render("지금은 이 기기의 알림 설정을 저장할 수 없어요. 연결과 권한을 확인해 주세요.")
            return
        }
        guard !changedElsewhere else {
            errorMessage = L10n.render("다른 곳에서 설정이 바뀌었어요. 닫고 다시 열어 주세요.")
            return
        }
        let value = NotificationCustomization(
            displayName: name.isEmpty ? nil : name, hideContent: hideContent, deliveryMode: mode)
        do {
            try store.save(value, for: key, appName: appName, iconChange: iconChange)
            dismiss()
        } catch {
            errorMessage = L10n.render("설정을 저장하지 못했어요. 잠시 후 다시 시도해 주세요.")
        }
    }
}
