import AndroidRelayCore
import SwiftUI

struct NotificationRenderOwner: Equatable {
    let item: AndroidNotificationSnapshot
    let scope: ProductCollections.NotificationDetailScope
    let privacy: NotificationContentPrivacy
    let attempt: Int

    func owns(_ published: NotificationRenderOwner?) -> Bool { published == self }

    func retries(_ published: NotificationRenderOwner?) -> Bool {
        guard let published, published != self else { return false }
        return published.item == item && published.scope == scope && published.privacy == privacy
    }

    func follows(_ published: NotificationRenderOwner?) -> Bool {
        guard let published else { return false }
        let before = published.item
        return before.id == item.id && published.scope == scope && published.privacy == privacy && privacy.permitsDetail
            && before.fieldsV2?.visibility == item.fieldsV2?.visibility
            && before.hiddenByAndroid == item.hiddenByAndroid
            && before.hasExpandedContent == item.hasExpandedContent
            && (before.fieldsV2?.imageStatus == .restricted) == (item.fieldsV2?.imageStatus == .restricted)
            && (before.title == item.title || item.replyAction.map { $0.id == before.replyAction?.id } == true
                || NotificationReplyDrafts.conversation(before.title)
                    == NotificationReplyDrafts.conversation(item.title))
    }
}

struct NotificationDetailRequest: Equatable {
    let owner: NotificationRenderOwner
    let gate: Bool
}

extension AndroidNotificationSnapshot {
    var inlineActionCount: Int {
        2 - (replyAction == nil ? 0 : 1) - (readAction == nil ? 0 : 1)
    }
    var keepsMoreOnPhone: Bool { hasExpandedContent != false }
    var ownReplyLine: String? { ownReply.map { L10n.render("나") + ": " + $0 } }
    func openedText(_ detail: String?) -> String {
        let text = detail ?? body
        guard let line = ownReplyLine, !text.hasSuffix(line) else { return text }
        return text.isEmpty ? line : text + "\n" + line
    }
}

extension EnvironmentValues {
    @Entry var notificationScroll: ScrollViewProxy?
}

extension NotificationReplyDraft {
    func takeForSending() -> String? {
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        defer { text = "" }
        return text
    }
}

struct NotificationItemRow: View {
    private struct ReplyField: Hashable { let id: String }
    @Environment(\.notificationScroll) private var scroll
    let item: AndroidNotificationSnapshot
    let collection: ProductCollections
    @StateObject private var observation: NotificationRowObservation
    @ObservedObject private var reply: NotificationReplyDraft
    var onOpen: (() -> Void)? = nil
    var onOpenOnPhone: (() -> Void)? = nil
    var onDisableIntegration: (() -> Void)? = nil
    var referenceDate: Date? = nil
    let grouped: Bool
    var phoneActionsAllowed = true
    var receiptsAvailable = false
    let opensOnMac: Bool
    let onAutoDismiss: ((NotificationAutoDismissRule) -> Void)?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var actionStatus = ""
    @FocusState private var replying: Bool
    @State private var expanded = false
    @State private var detail: ProductNotificationDetail?
    @State private var detailError = ""
    @State private var detailImage: NSImage?
    @State private var dragOffset: CGFloat = 0
    @State private var rowWidth: CGFloat = 0
    @State private var draggingHorizontally = false
    @State private var hovered = false
    @State private var removing = false
    @State private var suppressClickUntil = Date.distantPast
    @State private var tracked: TrackedOperation?
    @State private var checkingRequestID: String?
    @State private var detailAttempt = 0
    @State private var detailLoading = false
    @State private var loadTicket = UUID()
    @State private var publishedOwner: NotificationRenderOwner?
    @State private var imageState = NotificationDetailImageState.none
    @State private var bodyTruncated = false
    @State private var replyTruncated = false
    @State private var missingAppIcon = false
    private var busy: Bool { observation.busy }
    private var mutationsDisabled: Bool { busy || !phoneActionsAllowed }
    private var missingPhoneTarget: Bool {
        (onOpenOnPhone == nil || item.isSeparateProfileSource) && item.openAction == nil
    }
    private var openDisabled: Bool {
        if busy { return true }
        if onOpen != nil, opensOnMac { return false }
        return !phoneActionsAllowed || missingPhoneTarget
    }
    private var canExpand: Bool {
        (item.keepsMoreOnPhone || item.ownReply != nil && replyTruncated) && observation.privacy.permitsDetail
    }
    private var expansionAnimation: Animation? {
        reduceMotion ? nil : .easeInOut(duration: NotificationInteraction.expansionDuration)
    }
    private var ownerKey: NotificationRenderOwner {
        .init(
            item: item, scope: collection.notificationDetailScope, privacy: observation.privacy, attempt: detailAttempt)
    }
    private var owned: Bool { ownerKey.owns(publishedOwner) }
    private var retrying: Bool { ownerKey.retries(publishedOwner) }
    private var earlier: Bool { !owned && !retrying && ownerKey.follows(publishedOwner) }

    private func detailStillCurrent(_ requested: AndroidNotificationSnapshot) -> Bool {
        observation.privacy.permitsDetail && collection.permitsNotificationDetail(requested.id)
            && collection.notifications.first(where: { $0.id == requested.id }) == requested
    }

    init(
        item: AndroidNotificationSnapshot, collection: ProductCollections,
        onOpen: (() -> Void)? = nil, onOpenOnPhone: (() -> Void)? = nil, onDisableIntegration: (() -> Void)? = nil,
        referenceDate: Date? = nil, grouped: Bool = false,
        phoneActionsAllowed: Bool = true, receiptsAvailable: Bool = false, opensOnMac: Bool = false,
        onAutoDismiss: ((NotificationAutoDismissRule) -> Void)? = nil
    ) {
        self.grouped = grouped
        self.opensOnMac = opensOnMac
        self.onAutoDismiss = onAutoDismiss
        self.item = item
        self.collection = collection
        self.onOpen = onOpen
        self.onOpenOnPhone = onOpenOnPhone
        self.onDisableIntegration = onDisableIntegration
        self.referenceDate = referenceDate
        self.phoneActionsAllowed = phoneActionsAllowed
        self.receiptsAvailable = receiptsAvailable
        reply = collection.replyDraft(for: item.id)
        _observation = StateObject(
            wrappedValue: NotificationRowObservation(
                id: item.id, collection: collection,
                packageName: item.packageName, hasPrivacyMetadata: item.fieldsV2 != nil, item: item))
    }

    private var showsDuration: Bool { item.usesChronometer == true && !expanded && !item.body.isEmpty }
    private var promptsForCodes: Bool { item.hiddenByAndroid == true && collection.hiddenCodesPrompt() }

    private var summary: some View {
        HStack(spacing: RelayMetrics.Spacing.m) {
            Button {
                guard Date() > suppressClickUntil else { return }
                if promptsForCodes {
                    SensitiveCodesAccess.openSettings()
                    return
                }
                guard !openDisabled else {
                    actionStatus = L10n.render("지금은 폰에서 열 수 없어요")
                    return
                }
                if let onOpen {
                    onOpen()
                } else if let current = collection.notifications.first(where: { $0.id == item.id }) {
                    collection.openNotification(current)
                }
            } label: {
                HStack(spacing: RelayMetrics.Spacing.l) {
                    if !grouped {
                        NotificationAppIcon(
                            item: item, collection: collection, edge: RelayMetrics.Size.avatar, missing: $missingAppIcon
                        )
                        .help(item.appName)
                    }
                    VStack(alignment: .leading, spacing: RelayMetrics.Spacing.xs) {
                        HStack(alignment: .firstTextBaseline, spacing: RelayMetrics.Spacing.m) {
                            if !item.title.isEmpty
                                && (item.title != item.appName || (item.body.isEmpty && (grouped || !missingAppIcon)))
                            {
                                Text(item.title).font(.body.bold()).fixedSize(horizontal: false, vertical: true)
                            }
                            if !grouped, missingAppIcon {
                                Text(item.appName).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                            }
                            Text(
                                RelayFormat.notificationDate(
                                    item.postedAtEpochMilliseconds, now: referenceDate ?? Date())
                            )
                            .font(.caption.monospacedDigit()).foregroundStyle(.secondary).fixedSize()
                        }
                        if !expanded {
                            if promptsForCodes {
                                Text(SensitiveCodesAccess.hiddenRowBody).font(.body).foregroundStyle(
                                    RelayStatusColor.supporting
                                )
                                .fixedSize(horizontal: false, vertical: true)
                            } else if item.body.isEmpty, let hidden = observation.privacy.message {
                                HStack(alignment: .firstTextBaseline, spacing: RelayMetrics.Spacing.m) {
                                    Text(hidden).font(.caption).foregroundStyle(.secondary).fixedSize(
                                        horizontal: false, vertical: true)
                                    if collection.offersShowingContent(item) {
                                        Button(L10n.render("내용 보기")) {
                                            collection.setPreviewPolicy(.showContent, for: item.packageName)
                                        }
                                        .buttonStyle(RelayActionButtonStyle())
                                        .help(L10n.render("이 앱 알림의 받은 내용을 Mac에서 보여요"))
                                    }
                                }
                            } else {
                                Text(item.body).font(showsDuration ? .title3.weight(.semibold) : .body)
                                    .foregroundStyle(showsDuration ? Color.primary : RelayStatusColor.supporting)
                                    .lineLimit(canExpand ? NotificationInteraction.previewLines : nil).fixedSize(
                                        horizontal: false, vertical: true
                                    )
                                    .reportsTruncation(
                                        of: item.body, font: showsDuration ? .title3.weight(.semibold) : .body,
                                        lineLimit: NotificationInteraction.previewLines, into: $bodyTruncated)
                            }
                            if let line = item.ownReplyLine {
                                Text(line).font(.body).lineLimit(1).truncationMode(.tail)
                                    .reportsTruncation(of: line, font: .body, lineLimit: 1, into: $replyTruncated)
                            }
                        }
                    }.frame(maxWidth: .infinity, alignment: .leading)
                }.multilineTextAlignment(.leading).contentShape(Rectangle())
            }.buttonStyle(.plain)
                .help(item.appName + ", " + L10n.render("알림 열기"))
                .accessibilityHint(item.appName)
                .disabled(busy)
                .notificationHoverCard(
                    enabled: !expanded && canExpand && (bodyTruncated || item.ownReply != nil && replyTruncated)
                ) {
                    NotificationHoverCard(appName: item.appName, title: item.title, bodyText: item.openedText(nil)) {
                        NotificationAppIcon(item: item, collection: collection, edge: RelayMetrics.Size.avatar)
                    }
                }
        }
        .contentShape(Rectangle())
        .simultaneousGesture(mouseSwipe)
    }

    private var canDismiss: Bool { item.isDismissible && !item.isInProgress }

    @ViewBuilder private var dismissButton: some View {
        if canDismiss {
            Button(L10n.render("지우기")) { if Date() > suppressClickUntil { dismiss() } }
                .buttonStyle(RelayActionButtonStyle()).disabled(mutationsDisabled)
                .accessibilityLabel(L10n.render("폰에서도 지우기")).help(L10n.render("폰에서도 지워요"))
        }
    }

    private var actionButtons: some View {
        HStack(spacing: RelayMetrics.Spacing.m) {
            if item.replyAction != nil {
                Button(L10n.render("답장")) { reply.open.toggle() }.disabled(mutationsDisabled)
            }
            if let action = item.readAction {
                Button(L10n.render("읽음으로 표시")) { markRead(actionID: action.id) }.disabled(mutationsDisabled)
            }
            let actions = item.additionalActions
            ForEach(actions.prefix(item.inlineActionCount)) { action in
                Button(action.title ?? "") { perform(actionID: action.id) }.disabled(mutationsDisabled).lineLimit(1)
            }
            if actions.count > item.inlineActionCount {
                Menu {
                    ForEach(actions.dropFirst(item.inlineActionCount)) { action in
                        Button(action.title ?? "") { perform(actionID: action.id) }.disabled(mutationsDisabled)
                    }
                } label: {
                    Label(L10n.render("알림 동작"), systemImage: "ellipsis").labelStyle(.iconOnly)
                        .frame(width: RelayMetrics.Size.compactRow, height: RelayMetrics.Size.compactRow)
                }.menuStyle(.button).menuIndicator(.hidden).buttonStyle(RelayActionButtonStyle(iconOnly: true))
                    .help(L10n.render("알림 동작"))
            }
            if canExpand {
                Button {
                    withAnimation(expansionAnimation) { expanded.toggle() }
                } label: {
                    RelayDisclosureChevron(open: expanded)
                        .frame(minWidth: RelayMetrics.Size.iconLarge, minHeight: RelayMetrics.Size.iconMedium)
                        .contentShape(Rectangle())
                }
                .help(L10n.render(expanded ? "알림 접기" : "알림 펼치기"))
                .accessibilityLabel(L10n.render(expanded ? "알림 접기" : "알림 펼치기"))
            }
            dismissButton
        }.buttonStyle(RelayActionButtonStyle()).fixedSize(horizontal: true, vertical: false)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: RelayMetrics.Spacing.m) {
            if canExpand || item.replyAction != nil || item.readAction != nil || !item.additionalActions.isEmpty {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: RelayMetrics.Spacing.l) {
                        summary.frame(minWidth: 172, idealWidth: 172, maxWidth: .infinity, alignment: .leading)
                        HStack(spacing: 0) {
                            result
                            actionButtons
                        }.layoutPriority(1)
                    }
                    VStack(alignment: .trailing, spacing: RelayMetrics.Spacing.m) {
                        summary
                        HStack(spacing: 0) {
                            result
                            ViewThatFits(in: .horizontal) {
                                actionButtons
                                HStack(spacing: RelayMetrics.Spacing.m) {
                                    Menu(L10n.render("알림 동작")) { contextActions }.fixedSize()
                                    dismissButton
                                }
                            }
                        }
                    }
                }
            } else {
                HStack(spacing: RelayMetrics.Spacing.l) {
                    summary.frame(minWidth: 172, idealWidth: 172, maxWidth: .infinity, alignment: .leading)
                    HStack(spacing: 0) {
                        result
                        dismissButton
                    }.layoutPriority(1)
                }
            }
            if expanded {
                let earlier = earlier
                let shown = owned || earlier || retrying
                VStack(alignment: .leading, spacing: RelayMetrics.Spacing.m) {
                    Text(item.openedText(shown ? detail?.body : nil)).font(.body).textSelection(.enabled)
                        .foregroundStyle(earlier ? .secondary : .primary)
                        .fixedSize(horizontal: false, vertical: true)
                    if shown, let image = detailImage {
                        Image(nsImage: image).resizable().scaledToFit().frame(
                            maxHeight: RelayMetrics.Size.notificationPictureMax
                        )
                        .opacity(earlier ? 0.5 : 1)
                        .accessibilityLabel(L10n.render("알림 이미지"))
                    }
                    if shown, !(retrying && detailLoading), let message = imageState.message {
                        HStack(alignment: .firstTextBaseline, spacing: RelayMetrics.Spacing.m) {
                            Text(message).font(.caption).foregroundStyle(.secondary).fixedSize(
                                horizontal: false, vertical: true)
                            if imageState.canRetry {
                                Button(L10n.render("이미지를 다시 불러오기")) { detailAttempt += 1 }
                                    .buttonStyle(RelayActionButtonStyle()).disabled(!phoneActionsAllowed || earlier)
                            }
                        }
                    }
                    if detailLoading && !earlier { ProgressView().controlSize(.small) }
                    if owned, !detailError.isEmpty {
                        HStack(alignment: .firstTextBaseline, spacing: RelayMetrics.Spacing.m) {
                            Text(detailError).font(.caption).foregroundStyle(.secondary).fixedSize(
                                horizontal: false, vertical: true)
                            Button(L10n.render("다시 시도")) { detailAttempt += 1 }.buttonStyle(RelayActionButtonStyle())
                                .disabled(!phoneActionsAllowed)
                        }
                    }
                }
                .padding(.leading, grouped ? 0 : RelayMetrics.Size.avatar + RelayMetrics.Spacing.l)
                .frame(maxWidth: .infinity, alignment: .leading)
                .transition(.opacity)
                .task(id: NotificationDetailRequest(owner: ownerKey, gate: phoneActionsAllowed)) {
                    if ownerKey.owns(publishedOwner), detail != nil, detailError.isEmpty { return }
                    let ticket = UUID()
                    loadTicket = ticket
                    let owner = ownerKey
                    let requested = owner.item
                    let live = { !Task.isCancelled && loadTicket == ticket }
                    let current = {
                        live() && detailStillCurrent(requested) && collection.notificationDetailScope == owner.scope
                    }
                    if detail == nil || !owner.follows(publishedOwner) {
                        publishedOwner = nil
                        detail = nil
                        detailImage = nil
                        imageState = .none
                    }
                    detailError = ""
                    detailLoading = false
                    guard phoneActionsAllowed, item.keepsMoreOnPhone else { return }
                    guard observation.privacy.permitsDetail else { return }
                    detailLoading = true
                    defer { if live() { detailLoading = false } }
                    do {
                        let value = try await collection.notificationDetail(requested.id)
                        guard current() else { return }
                        let image =
                            value.png.isEmpty
                            ? nil
                            : await NotificationImageDecoder.decode(
                                value.png, maxPixels: NotificationCollectionLimits.detailPixels)
                        guard current() else { return }
                        let state = NotificationDetailImageState.resolve(
                            status: value.imageStatus, hasBytes: !value.png.isEmpty,
                            decoded: image != nil)
                        withAnimation(expansionAnimation) {
                            detail = value
                            detailImage = state == .shown ? image : nil
                            imageState = state
                            publishedOwner = owner
                        }
                    } catch ProductCollections.NotificationDetailError.previewRestricted {
                        guard live() else { return }
                        expanded = false
                    } catch ProductError.remote("stale_action") {
                        guard live() else { return }
                        detail = nil
                        detailImage = nil
                        imageState = .none
                        publishedOwner = owner
                    } catch {
                        guard live() else { return }
                        if detail != nil, owner.retries(publishedOwner) {
                            publishedOwner = owner
                            return
                        }
                        detail = nil
                        detailImage = nil
                        imageState = .none
                        detailError = L10n.render("알림 내용을 불러오지 못했어요. 다시 시도해 주세요.")
                        publishedOwner = owner
                    }
                }
            }
            if reply.open, let action = item.replyAction {
                let field = ReplyField(id: item.id)
                let focused = replying
                HStack {
                    TextField(L10n.render("답장 입력"), text: $reply.text, axis: .vertical).lineLimit(1...4).textFieldStyle(
                        .roundedBorder
                    )
                    .focused($replying).onAppear { replying = true }.onExitCommand { reply.open = false }
                    Button(L10n.render("닫기")) { reply.open = false }
                    Button(L10n.render("보내기")) { onThisPhone { await sendReply(actionID: action.id) } }
                        .keyboardShortcut(replying ? KeyboardShortcut(.return, modifiers: .command) : nil)
                        .disabled(
                            mutationsDisabled || replyTooLong
                                || reply.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
                .id(field)
                .onGeometryChange(for: CGFloat.self) {
                    focused ? $0.size.height : 0
                } action: { height in
                    if height > 0 { scroll?.scrollTo(field) }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(grouped ? 0 : RelayMetrics.Spacing.l)
        .onGeometryChange(for: CGFloat.self) {
            $0.size.width
        } action: {
            rowWidth = $0
        }
        .offset(x: dragOffset)
        .background(alignment: dragOffset < 0 ? .trailing : .leading) {
            if canDismiss {
                RelayStatusColor.deleteFill
                    .frame(width: abs(dragOffset))
                    .overlay {
                        Image(systemName: "trash.fill").foregroundStyle(.white).opacity(min(1, abs(dragOffset) / 44))
                    }
                    .clipped().accessibilityHidden(true).allowsHitTesting(false)
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: grouped ? 0 : RelayMetrics.Radius.card))
        .frame(height: removing ? 0 : nil)
        .clipped()
        .opacity(removing ? 0 : 1)
        .contentShape(Rectangle())
        .onHover { inside in hovered = inside }
        .background {
            if hovered && !mutationsDisabled && !item.isInProgress {
                NotificationTrackpadSwipe(changed: updateSwipe, ended: finishSwipe).id(item.seenRevision)
            }
        }
        .onChange(of: mutationsDisabled) { _, blocked in if blocked && !removing { closeSwipe() } }
        .onChange(of: canExpand) { _, available in if !available { expanded = false } }
        .onChange(of: observation.privacy) { _, privacy in
            if !privacy.permitsDetail {
                loadTicket = UUID()
                detail = nil
                detailImage = nil
                imageState = .none
                detailError = ""
                detailLoading = false
                expanded = false
            }
        }
        .onChange(of: expanded) { _, value in
            if !value {
                loadTicket = UUID()
                detail = nil
                detailImage = nil
                detailError = ""
                imageState = .none
                detailLoading = false
            }
        }
        .onReceive(collection.replyDraftRestore.restored) { key in
            if key.notificationID == item.id { takeRestoredDraft() }
        }
        .onAppear { takeRestoredDraft() }
        .onChange(of: item.seenRevision) { _, _ in
            closeSwipe()
            tracked = nil
            checkingRequestID = nil
            if !reply.open { actionStatus = "" }
        }
        .onChange(of: phoneActionsAllowed) { _, allowed in
            if allowed, actionStatus == L10n.render("지금은 폰에서 열 수 없어요") { actionStatus = "" }
        }
        .onDisappear {
            hovered = false
            closeSwipe()
            loadTicket = UUID()
        }
        .contextMenu { contextActions }
    }

    private var notice: NotificationOperationNotice? {
        let notice = operationNotice
        return notice == .delivered && shownOperation?.kind == .reply && item.ownReply != nil ? nil : notice
    }
    private var operationNotice: NotificationOperationNotice? {
        shownOperation.flatMap({ tracked in
            NotificationOperationNotice.current(
                kind: tracked.kind,
                operation: observation.operations[tracked.key], acknowledged: tracked.acknowledged, stillListed: true,
                checking: checkingRequestID == tracked.key.requestID)
        })
            ?? NotificationOperationNotice.restored(observation.latestButtonResponse)
    }
    private var shownOperation: TrackedOperation? {
        tracked
            ?? NotificationOperationNotice.unresolved(observation.operations, replies: collection.notificationReplies)
            .map { TrackedOperation(key: $0.key, kind: $0.rowKind) }
    }
    private var replyTooLong: Bool { reply.open && NotificationReplyPresentation.tooLong(reply.text) }
    private var ownStatus: String { replyTooLong ? L10n.render("답장이 너무 길어요") : actionStatus }
    private var statusVisible: Bool { notice != nil || busy || !ownStatus.isEmpty }
    @ViewBuilder private var result: some View {
        if statusVisible {
            statusSlot.padding(.trailing, RelayMetrics.Spacing.l).frame(idealWidth: 0, alignment: .trailing)
                .layoutPriority(1)
        }
    }
    @ViewBuilder private var statusSlot: some View {
        if statusVisible {
            let notice = notice
            let message = ownStatus.isEmpty ? notice?.message ?? "" : ownStatus
            HStack(alignment: .firstTextBaseline, spacing: RelayMetrics.Spacing.xs) {
                if notice == .checking || busy {
                    ProgressView().controlSize(.mini)
                } else if let notice, ownStatus.isEmpty {
                    Image(systemName: notice.symbol).foregroundStyle(.secondary).accessibilityHidden(true)
                }
                if !message.isEmpty {
                    Text(message).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.tail)
                        .help(message)
                }
                if ownStatus.isEmpty, case .unconfirmed = notice, let shownOperation,
                    NotificationOperationNotice.canCheck(
                        observation.operations[shownOperation.key], receiptsAvailable: receiptsAvailable)
                {
                    Button(L10n.render("결과 확인")) { check(shownOperation) }.buttonStyle(RelayActionButtonStyle())
                        .fixedSize()
                        .disabled(!phoneActionsAllowed)
                }
                if ownStatus.isEmpty, let shownOperation,
                    notice?.offersDismissRetry(
                        shownOperation.kind, dismissible: canDismiss,
                        action: observation.operations[shownOperation.key]?.action) == true
                {
                    Button(L10n.render("다시 시도")) { dismiss() }.buttonStyle(RelayActionButtonStyle()).fixedSize()
                        .disabled(mutationsDisabled)
                }
            }
            .accessibilityElement(children: notice == nil ? .combine : .contain)
        }
    }

    @ViewBuilder private var contextActions: some View {
        Button(L10n.render("알림 열기")) {
            if let onOpen { onOpen() } else { collection.openNotification(item) }
        }.disabled(openDisabled)
        if item.replyAction != nil {
            if reply.open {
                Button(L10n.render("답장 닫기")) { reply.open = false }
            } else {
                Button(L10n.render("답장")) { reply.open = true }.disabled(mutationsDisabled)
            }
        }
        if let action = item.readAction {
            Button(L10n.render("읽음으로 표시")) { markRead(actionID: action.id) }.disabled(mutationsDisabled)
        }
        ForEach(item.additionalActions) { action in
            Button(action.title ?? "") { perform(actionID: action.id) }.disabled(mutationsDisabled)
        }
        if item.hiddenByAndroid == true || DiagnosticTopic.explainsHidden(item.body) {
            Button(L10n.render("내용이 가려진 이유")) { DiagnosticManualRequest.shared.open(.hiddenContent) }
        }
        Button(L10n.render("폰에서 열기"), action: openOnPhone)
            .disabled(mutationsDisabled || missingPhoneTarget)
            .help(L10n.render(missingPhoneTarget && !item.isSeparateProfileSource ? "화면 공유가 꺼져 있어요" : "폰에서 열기"))
        if canExpand {
            Button(L10n.render(expanded ? "알림 접기" : "알림 펼치기")) { expanded.toggle() }
        }
        if !item.isSeparateProfileSource {
            if !promptsForCodes, item.body.isEmpty, !observation.privacy.permitsDetail,
                collection.offersShowingContent(item)
            {
                Button(L10n.render("내용 보기")) { collection.setPreviewPolicy(.showContent, for: item.packageName) }
                    .help(L10n.render("이 앱 알림의 받은 내용을 Mac에서 보여요"))
            }
            Menu(L10n.render("이 앱 알림")) {
                NotificationDeliveryContextMenu(
                    collection: collection, packageName: item.packageName, appName: item.appName)
            }
            if let onDisableIntegration {
                Button(L10n.render("이 앱 알림 연동 끄기"), action: onDisableIntegration)
                    .help(L10n.render("이 앱의 알림을 Mac으로 가져오지 않아요. 폰의 알림은 그대로예요."))
            }
        }
        if canDismiss {
            if collection.canEditAutoDismissRules, let onAutoDismiss {
                Button(L10n.render("이런 알림 자동으로 지우기")) {
                    onAutoDismiss(.init(keyword: item.title, packageName: item.packageName))
                }.disabled(collection.autoDismissRules.count >= 100)
                Divider()
            }
            Button(L10n.render("폰에서도 지우기"), role: .destructive) { dismiss() }.disabled(mutationsDisabled)
        }
    }

    private var mouseSwipe: some Gesture {
        DragGesture(minimumDistance: NotificationInteraction.swipeMinimum)
            .onChanged { value in
                if !draggingHorizontally && !NotificationInteraction.horizontal(value.translation) { return }
                updateSwipe(value.translation.width)
            }
            .onEnded { _ in finishSwipe(false) }
    }

    private func updateSwipe(_ delta: CGFloat) {
        guard !item.isInProgress && !mutationsDisabled && !removing else { return }
        draggingHorizontally = true
        suppressClickUntil = Date().addingTimeInterval(NotificationInteraction.clickSuppression)
        dragOffset = NotificationInteraction.offset(delta, width: rowWidth, dismissible: item.isDismissible)
    }

    private func closeSwipe() {
        draggingHorizontally = false
        withAnimation(reduceMotion ? nil : .spring(duration: 0.26, bounce: item.isDismissible ? 0 : 0.35)) {
            removing = false
            dragOffset = 0
        }
    }

    private func finishSwipe(_ cancelled: Bool) {
        guard draggingHorizontally else { return }
        draggingHorizontally = false
        suppressClickUntil = Date().addingTimeInterval(NotificationInteraction.clickSuppression)
        guard !cancelled, canDismiss, !mutationsDisabled,
            abs(dragOffset) >= NotificationInteraction.commitDistance(rowWidth)
        else {
            closeSwipe()
            return
        }
        withAnimation(reduceMotion ? nil : .easeOut(duration: 0.22)) {
            dragOffset = dragOffset < 0 ? -rowWidth : rowWidth
            removing = true
        }
        onThisPhone {
            await dismissAndReport()
            if collection.notifications.contains(where: { $0.id == item.id }) { closeSwipe() }
        }
    }

    private func onThisPhone(_ action: @escaping @MainActor () async -> Void) {
        onSamePhone({ [collection] in collection.notificationDeviceID }, action)
    }

    private func beginOperation(_ kind: NotificationRowOperation) -> String {
        let requestID = UUID().uuidString.lowercased()
        actionStatus = ""
        tracked = TrackedOperation(key: .init(notificationID: item.id, requestID: requestID), kind: kind)
        return requestID
    }

    private func dismiss() {
        onThisPhone { await dismissAndReport() }
    }

    private func dismissAndReport() async {
        let requestID = beginOperation(.dismiss)
        await collection.dismiss(item.id, requestID: requestID, logicalRevision: item.fieldsV2?.logicalRevision)
    }

    private func markRead(actionID: String) {
        let requestID = beginOperation(.read)
        onThisPhone {
            let acknowledged = await collection.performNotificationAction(
                id: item.id, actionID: actionID, requestID: requestID)
            if tracked?.key.requestID == requestID { tracked?.acknowledged = acknowledged }
        }
    }

    private func perform(actionID: String) {
        let requestID = beginOperation(.action)
        onThisPhone {
            let acknowledged = await collection.performNotificationAction(
                id: item.id, actionID: actionID, requestID: requestID)
            if tracked?.key.requestID == requestID { tracked?.acknowledged = acknowledged }
        }
    }

    private func check(_ operation: TrackedOperation) {
        guard checkingRequestID == nil else { return }
        let key = operation.key
        tracked = operation
        actionStatus = ""
        checkingRequestID = key.requestID
        Task {
            _ = await collection.checkNotificationActionReceipt(
                notificationID: key.notificationID, requestID: key.requestID)
            if checkingRequestID == key.requestID { checkingRequestID = nil }
        }
    }

    private func takeRestoredDraft() {
        guard let action = item.replyAction else { return }
        collection.replyDraftRestore.take(deviceID: collection.notificationDeviceID, notificationID: item.id) { entry in
            guard collection.replySource(entry)?.replyAction?.id == action.id else { return false }
            reply.add(entry.text)
            actionStatus = ""
            return true
        }
    }

    private func sendReply(actionID: String) async {
        let requestID = UUID().uuidString.lowercased()
        let reply = reply
        guard let text = reply.takeForSending() else { return }
        let key = ProductCollections.NotificationOperationKey(notificationID: item.id, requestID: requestID)
        actionStatus = ""
        let sent = await collection.performNotificationAction(
            id: item.id, actionID: actionID, text: text, requestID: requestID)
        if sent || collection.notificationReplies.contains(where: { $0.id == requestID }) {
            if reply.text.isEmpty { reply.open = false }
            tracked = TrackedOperation(key: key, kind: .reply)
        } else {
            reply.text = reply.text.isEmpty ? text : text + "\n" + reply.text
            actionStatus = NotificationReplyPresentation.notSavedMessage(
                issue: collection.notificationActionIssue(notificationID: item.id, requestID: requestID),
                journalFull: collection.notificationActionOperations[key]?.receiptResult == .failed(.remote(.busy)))
        }
    }

    private func openOnPhone() {
        if let onOpenOnPhone { onOpenOnPhone() } else { collection.openNotification(item, preferPhone: true) }
    }
}

private struct TrackedOperation: Equatable {
    let key: ProductCollections.NotificationOperationKey
    let kind: NotificationRowOperation
    var acknowledged = false
}
