import AndroidRelayCore
import SwiftUI

struct DoppOpenAIKey: View {
    @ObservedObject var model: HelperScreenModel
    @Environment(\.dismiss) private var dismiss
    @State private var key = ""

    var body: some View {
        VStack(alignment: .leading, spacing: RelayMetrics.Spacing.xl) {
            Text("OpenAI").font(.title2.bold())
            Divider()
            LabeledContent(L10n.render("API 키")) {
                SecureField(L10n.render("키 붙여넣기"), text: $key).textFieldStyle(.roundedBorder).frame(width: 306)
            }
            if model.keySave == .rejected || model.keySave == .failed {
                Text(
                    model.keySave == .rejected
                        ? L10n.render("OpenAI가 이 키를 받지 않았어요. 키를 다시 확인해 주세요.")
                        : L10n.render("키를 저장하지 못했어요. 키를 다시 넣어 주세요.")
                ).foregroundStyle(RelayStatusColor.warning)
            }
            HStack {
                if model.keySave == .checking { ProgressView().controlSize(.small) }
                Spacer()
                Button(L10n.render("취소")) { dismiss() }.relayCancelAction()
                Button(L10n.render("저장하고 사용")) {
                    model.actions?.saveKey(key.trimmingCharacters(in: .whitespacesAndNewlines), sendToPhone: false)
                    key = ""
                }.relayDefaultAction().disabled(
                    key.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || model.actions == nil)
            }.disabled(model.keySave == .checking)
        }
        .padding(RelayMetrics.Spacing.xxxl).frame(width: 430)
        .staysWhenChanged(key, saving: model.keySave == .checking)
        .onChange(of: model.keySave) { _, state in if state == .saved { dismiss() } }
        .onDisappear {
            key = ""
            model.keySave = nil
        }
    }
}

struct AIModelPicker: View {
    let options: [AIModel]
    let selected: String
    var refresh: (() -> Void)?
    let choose: (AIModel) -> Void
    @State private var search = ""

    var body: some View {
        VStack(spacing: RelayMetrics.Spacing.m) {
            HStack {
                TextField(L10n.render("모델 검색"), text: $search).textFieldStyle(.roundedBorder)
                if let refresh {
                    Button(action: refresh) { Image(systemName: "arrow.clockwise") }
                        .buttonStyle(RelayActionButtonStyle(iconOnly: true)).help(L10n.render("모델 목록 업데이트"))
                        .accessibilityLabel(L10n.render("모델 목록 업데이트"))
                }
            }
            if !options.contains(where: { search.isEmpty || $0.id.localizedCaseInsensitiveContains(search) }) {
                ContentUnavailableView(L10n.render("일치하는 모델이 없어요"), systemImage: "magnifyingglass")
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: RelayMetrics.Spacing.xxs) {
                        ForEach(options.filter { search.isEmpty || $0.id.localizedCaseInsensitiveContains(search) }) {
                            option in
                            Button {
                                choose(option)
                            } label: {
                                HStack {
                                    Text(verbatim: option.id).lineLimit(2).truncationMode(.middle)
                                    Spacer()
                                    if option.id == selected { Image(systemName: "checkmark") }
                                }.padding(.horizontal, RelayMetrics.Spacing.m).frame(minHeight: 30).contentShape(
                                    Rectangle()
                                )
                                .background(
                                    .primary.opacity(option.id == selected ? 0.10 : 0),
                                    in: RoundedRectangle(cornerRadius: RelayMetrics.Radius.small))
                            }.buttonStyle(.plain)
                        }
                    }
                }
            }
        }.padding(RelayMetrics.Spacing.xl).frame(width: 350, height: 320)
    }
}

struct DoppChoiceLabel: View {
    let title: String
    var body: some View {
        HStack(spacing: RelayMetrics.Spacing.m) {
            Text(title).lineLimit(1).truncationMode(.middle).frame(maxWidth: .infinity, alignment: .trailing)
            Image(systemName: "chevron.up.chevron.down").font(.caption2.weight(.semibold))
        }.padding(.horizontal, RelayMetrics.Spacing.l).frame(width: 252, height: RelayMetrics.Size.compactRow)
            .background(Color.primary.opacity(0.09), in: RoundedRectangle(cornerRadius: RelayMetrics.Radius.medium))
            .contentShape(Rectangle())
    }
}

struct DoppChoice<Value: Hashable>: View {
    let title: String
    let options: [Value]
    let label: (Value) -> String
    var reload: (() -> Void)?
    let choose: (Value) -> Void
    @State private var showing = false

    var body: some View {
        Button {
            showing = true
        } label: {
            DoppChoiceLabel(title: title)
        }.buttonStyle(.plain)
            .popover(isPresented: $showing) {
                ScrollView {
                    VStack(spacing: RelayMetrics.Spacing.xs) {
                        ForEach(options, id: \.self) { option in
                            Button {
                                showing = false
                                choose(option)
                            } label: {
                                let name = label(option)
                                Text(name).frame(maxWidth: .infinity, minHeight: 28, alignment: .leading)
                                    .padding(.horizontal, RelayMetrics.Spacing.l).contentShape(Rectangle())
                                    .background(
                                        Color.primary.opacity(title == name ? 0.11 : 0),
                                        in: RoundedRectangle(cornerRadius: RelayMetrics.Radius.small))
                            }.buttonStyle(.plain)
                        }
                        if let reload {
                            Divider()
                            HStack {
                                Spacer()
                                Button(L10n.render("모델 목록 업데이트")) {
                                    showing = false
                                    reload()
                                }
                            }
                        }
                    }.padding(RelayMetrics.Spacing.l)
                }.frame(width: 268, height: min(360, CGFloat(options.count * 32 + (reload == nil ? 18 : 58))))
            }
    }
}

struct AIEffortChoice: View {
    let model: AIModel
    @Binding var effort: String?

    var body: some View {
        if !model.efforts.isEmpty || model.reasoningSupported == true {
            HStack {
                Text(L10n.render("추론 강도"))
                Spacer()
                if model.efforts.isEmpty {
                    Text(L10n.render("모델 기본값")).foregroundStyle(RelayStatusColor.supporting)
                } else {
                    DoppChoice(
                        title: effort.map(label) ?? L10n.render("모델 기본값"),
                        options: [String?.none] + model.efforts.map(Optional.some),
                        label: { $0.map(label) ?? L10n.render("모델 기본값") }
                    ) { effort = $0 }
                }
            }
        }
    }

    private func label(_ value: String) -> String {
        switch value {
        case "none": L10n.render("끔")
        case "dynamic": L10n.render("자동")
        case "minimal": L10n.render("최소")
        case "low": L10n.render("낮음")
        case "medium": L10n.render("중간")
        case "high": L10n.render("높음")
        case "xhigh": L10n.render("매우 높음")
        case "max": L10n.render("최대")
        default: value
        }
    }
}

struct AIConnectionEditor: View {
    @ObservedObject var accounts: AIConnections
    let existing: AIConnection?
    let provider: AIProvider
    @Environment(\.dismiss) private var dismiss
    @State private var oauth: Bool
    @State private var address: String
    @State private var apiKey = ""
    @State private var secret = ""
    @State private var issue: String?
    @State private var deleting = false
    @State private var work: Task<Void, Never>?

    init(accounts: AIConnections, existing: AIConnection?, initial: AIProvider = .wiro) {
        self.accounts = accounts
        self.existing = existing
        provider = existing?.provider ?? initial
        _oauth = State(initialValue: existing?.isOAuth ?? (initial == .openRouter))
        _address = State(initialValue: existing?.base.absoluteString ?? "")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: RelayMetrics.Spacing.xl) {
            HStack {
                Text(provider.title).font(.title2.bold())
                Spacer()
                if provider == .openRouter && existing == nil {
                    RelayViewChoice(title: L10n.render("연결 방식"), choices: [true, false], selection: $oauth) {
                        $0 ? L10n.render("로그인") : L10n.render("API 키")
                    }
                    .onChange(of: oauth) { _, _ in
                        issue = nil
                        apiKey = ""
                    }
                }
            }
            Divider()
            if oauth {
                Text(work == nil ? L10n.render("브라우저에서 로그인하고 연결을 승인해 주세요.") : L10n.render("브라우저에서 로그인을 완료해 주세요."))
                    .foregroundStyle(.secondary)
            } else {
                Grid(
                    alignment: .leading, horizontalSpacing: RelayMetrics.Spacing.xxl,
                    verticalSpacing: RelayMetrics.Spacing.l
                ) {
                    if provider == .compatible {
                        GridRow {
                            Text(L10n.render("기본 주소"))
                            TextField("https://example.com/v1", text: $address)
                                .disabled(existing != nil).onChange(of: address) { _, _ in apiKey = "" }
                        }
                    }
                    GridRow {
                        Text(L10n.render("API 키"))
                        SecureField(existing == nil ? L10n.render("키 붙여넣기") : L10n.render("새 키 붙여넣기"), text: $apiKey)
                            .accessibilityLabel(L10n.render("API 키"))
                    }
                    if provider == .wiro {
                        GridRow {
                            Text(L10n.render("시크릿"))
                            SecureField(L10n.render("서명 방식에만 필요"), text: $secret)
                        }
                    }
                }.textFieldStyle(.roundedBorder).disabled(work != nil)
                if !provider.checksKey {
                    Text(L10n.render("키가 맞는지는 첫 질문 때 확인해요.")).font(.caption).foregroundStyle(.secondary)
                }
            }
            if let issue {
                Label(issue, systemImage: "exclamationmark.triangle.fill").font(.callout)
                    .foregroundStyle(RelayStatusColor.warning).fixedSize(horizontal: false, vertical: true)
            }
            HStack(spacing: RelayMetrics.Spacing.m) {
                if let existing, !existing.isConnected {
                    Button(L10n.render("연결 삭제"), role: .destructive) { deleting = true }.foregroundStyle(
                        RelayStatusColor.danger
                    )
                    .confirmationDialog(
                        L10n.render("이 연결과 저장한 키를 지울까요?"), isPresented: $deleting, titleVisibility: .visible
                    ) {
                        Button(L10n.render("삭제"), role: .destructive) {
                            run {
                                try await accounts.delete(existing)
                                dismiss()
                            }
                        }
                        Button(L10n.render("취소"), role: .cancel) {}
                    }
                }
                Spacer()
                if work != nil { ProgressView().controlSize(.small) }
                Button(L10n.render("취소")) {
                    work?.cancel()
                    dismiss()
                }.relayCancelAction()
                Button(oauth ? L10n.render("로그인") : L10n.render("저장하고 사용")) { run { try await commit() } }
                    .relayDefaultAction()
                    .disabled(
                        work != nil
                            || !oauth
                                && (apiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                                    || provider == .compatible && address.isEmpty)
                    )
            }
        }
        .padding(RelayMetrics.Spacing.xxxl).frame(width: 468)
        .staysWhenChanged([address, apiKey, secret, "\(oauth)", "\(work != nil)"])
        .onDisappear {
            work?.cancel()
            apiKey = ""
            secret = ""
        }
    }

    private func run(_ action: @escaping @MainActor () async throws -> Void) {
        issue = nil
        work = Task {
            defer { work = nil }
            do { try await action() } catch { if !Task.isCancelled { issue = AIConnections.message(for: error) } }
        }
    }

    private func commit() async throws {
        let item = try existing ?? AIConnection(provider: provider, address: address, oauth: oauth)
        if oauth {
            let stored = try await accounts.savedGoogleClient(item)
            guard provider == .openRouter || stored != nil else {
                issue = L10n.render("저장한 로그인 정보가 없어요. API 키로 새 연결을 추가해 주세요.")
                return
            }
            try await accounts.signIn(item, google: stored)
        } else {
            let key = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
            try await accounts.check(item, key: key)
            try await accounts.save(item, key: secret.isEmpty ? key : key + ":" + secret)
        }
        if existing != nil { Task { await accounts.refresh(item) } }
        dismiss()
    }
}
