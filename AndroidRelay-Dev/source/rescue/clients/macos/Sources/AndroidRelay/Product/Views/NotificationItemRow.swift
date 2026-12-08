import AndroidRelayCore
import SwiftUI

struct NotificationRenderOwner: Equatable {
  let item: AndroidNotificationSnapshot
  let scope: ProductCollections.NotificationDetailScope
  let privacy: NotificationContentPrivacy
  let attempt: Int

  func owns(_ published: NotificationRenderOwner?) -> Bool { published == self }
}

struct NotificationDetailRequest: Equatable {
  let owner: NotificationRenderOwner
  let gate: Bool
}

struct NotificationItemRow: View {
  let item: AndroidNotificationSnapshot
  let collection: ProductCollections
  @StateObject private var observation: NotificationRowObservation
  var onOpen: (() -> Void)? = nil
  var onOpenOnPhone: (() -> Void)? = nil
  var onDisableIntegration: (() -> Void)? = nil
  var referenceDate: Date? = nil
  var phoneActionsAllowed = true
  var receiptsAvailable = false
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @State private var autoDismissRule: NotificationAutoDismissRule?
  @State private var replying = false
  @State private var draft = ""
  @State private var actionStatus = ""
  @State private var expanded = false
  @State private var detail: ProductNotificationDetail?
  @State private var detailError = ""
  @State private var detailImage: NSImage?
  @State private var dragOffset: CGFloat = 0
  @State private var rowWidth: CGFloat = 0
  @State private var draggingHorizontally = false
  @State private var suppressClickUntil = Date.distantPast
  @State private var tracked: TrackedOperation?
  @State private var checkingRequestID: String?
  @State private var detailAttempt = 0
  @State private var detailLoading = false
  @State private var loadTicket = UUID()
  @State private var publishedOwner: NotificationRenderOwner?
  @State private var imageState = NotificationDetailImageState.none
  @State private var bodyTruncated = false
  private var busy: Bool { observation.busy }
  private var mutationsDisabled: Bool { busy || !phoneActionsAllowed }
  private var openDisabled: Bool {
    if busy { return true }
    if onOpen != nil, NotificationRoute.resolve(item).opensOnMac { return false }
    return !phoneActionsAllowed
  }
  private var canExpand: Bool { item.hasExpandedContent != false && observation.privacy.permitsDetail }
  private var expansionAnimation: Animation? { reduceMotion ? nil : .easeInOut(duration: NotificationInteraction.expansionDuration) }
  private var ownerKey: NotificationRenderOwner {
    .init(item: item, scope: collection.notificationDetailScope, privacy: observation.privacy, attempt: detailAttempt)
  }
  private var owned: Bool { ownerKey.owns(publishedOwner) }

  private func detailStillCurrent(_ requested: AndroidNotificationSnapshot) -> Bool {
    observation.privacy.permitsDetail && collection.permitsNotificationDetail(requested.id)
      && collection.notifications.first(where: { $0.id == requested.id }) == requested
  }

  init(item: AndroidNotificationSnapshot, collection: ProductCollections,
       onOpen: (() -> Void)? = nil, onOpenOnPhone: (() -> Void)? = nil, onDisableIntegration: (() -> Void)? = nil,
       referenceDate: Date? = nil,
       phoneActionsAllowed: Bool = true, receiptsAvailable: Bool = false) {
    self.item = item; self.collection = collection
    self.onOpen = onOpen; self.onOpenOnPhone = onOpenOnPhone; self.onDisableIntegration = onDisableIntegration; self.referenceDate = referenceDate
    self.phoneActionsAllowed = phoneActionsAllowed; self.receiptsAvailable = receiptsAvailable
    _observation = StateObject(wrappedValue: NotificationRowObservation(id: item.id, collection: collection,
      packageName: item.packageName, hasPrivacyMetadata: item.fieldsV2 != nil, item: item))
  }

  var body: some View {
    VStack(alignment: .leading, spacing: RelayMetrics.Spacing.m) {
      HStack(alignment: .top, spacing: RelayMetrics.Spacing.l) {
        Button {
          guard Date() > suppressClickUntil else { return }
          guard !openDisabled else { actionStatus = L10n.render("지금은 폰에서 열 수 없어요"); return }
          if let onOpen { onOpen() }
          else if let current = collection.notifications.first(where: { $0.id == item.id }) { collection.openNotification(current) }
        } label: {
          HStack(alignment: .top, spacing: RelayMetrics.Spacing.l) {
            NotificationAppIcon(item: item, collection: collection, edge: RelayMetrics.Size.avatar)
            VStack(alignment: .leading, spacing: RelayMetrics.Spacing.xxs) {
              HStack {
                Text(item.appName).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                Spacer()
                Text(RelayFormat.notificationDate(item.postedAtEpochMilliseconds, now: referenceDate ?? Date()))
                  .font(.caption2).foregroundStyle(.secondary).fixedSize()
              }
              Text(item.title).font(.body.weight(.semibold)).fixedSize(horizontal: false, vertical: true)
              if !expanded {
                if item.body.isEmpty, let hidden = observation.privacy.message {
                  Text(hidden).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                } else {
                  Text(item.body).font(.body).foregroundStyle(.secondary)
                    .lineLimit(canExpand ? NotificationInteraction.previewLines : nil).fixedSize(horizontal: false, vertical: true)
                    .reportsTruncation(of: item.body, font: .body, lineLimit: NotificationInteraction.previewLines, into: $bodyTruncated)
                }
              }
            }.frame(maxWidth: .infinity, alignment: .leading)
          }.contentShape(Rectangle())
        }.buttonStyle(.plain)
          .help(L10n.render("알림 열기"))
          .disabled(busy)
          .notificationHoverCard(enabled: !expanded && canExpand && bodyTruncated) {
            NotificationHoverCard(appName: item.appName, title: item.title, bodyText: item.body) {
              NotificationAppIcon(item: item, collection: collection, edge: RelayMetrics.Size.avatar)
            }
          }
        if item.isDismissible {
          Button { if Date() > suppressClickUntil { dismiss() } } label: { Image(systemName: "xmark") }
            .buttonStyle(.borderless).accessibilityLabel(L10n.render("폰에서도 지우기"))
            .help(L10n.render("폰에서도 지우기")).disabled(mutationsDisabled)
        }
      }
      .contentShape(Rectangle())
      .simultaneousGesture(mouseSwipe)
      if expanded {
        VStack(alignment: .leading, spacing: RelayMetrics.Spacing.m) {
          Text((owned ? detail?.body : nil) ?? item.body).font(.body).textSelection(.enabled)
            .fixedSize(horizontal: false, vertical: true)
          if owned, let image = detailImage {
            Image(nsImage: image).resizable().scaledToFit().frame(maxHeight: RelayMetrics.Size.notificationPictureMax)
              .accessibilityLabel(L10n.render("알림 이미지"))
          }
          if owned, let message = imageState.message {
            HStack(alignment: .firstTextBaseline, spacing: RelayMetrics.Spacing.m) {
              Text(message).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
              if imageState.canRetry {
                Button(L10n.render("이미지를 다시 불러오기")) { detailAttempt += 1 }
                  .buttonStyle(.link).font(.caption).disabled(!phoneActionsAllowed)
              }
            }
          }
          if detailLoading { ProgressView().controlSize(.small) }
          if owned, !detailError.isEmpty {
            HStack(alignment: .firstTextBaseline, spacing: RelayMetrics.Spacing.m) {
              Text(detailError).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
              Button(L10n.render("다시 시도")) { detailAttempt += 1 }.buttonStyle(.link).font(.caption)
                .disabled(!phoneActionsAllowed)
            }
          }
        }
        .padding(.leading, RelayMetrics.Size.avatar + RelayMetrics.Spacing.l)
        .frame(maxWidth: .infinity, alignment: .leading)
        .transition(.opacity)
        .task(id: NotificationDetailRequest(owner: ownerKey, gate: phoneActionsAllowed)) {
          if ownerKey.owns(publishedOwner), detail != nil, detailError.isEmpty { return }
          let ticket = UUID()
          loadTicket = ticket
          let owner = ownerKey
          let requested = owner.item
          let live = { !Task.isCancelled && loadTicket == ticket }
          let current = { live() && detailStillCurrent(requested) && collection.notificationDetailScope == owner.scope }
          publishedOwner = nil
          detail = nil; detailError = ""; detailImage = nil; imageState = .none; detailLoading = false
          guard phoneActionsAllowed else { return }
          guard observation.privacy.permitsDetail else { return }
          detailLoading = true
          defer { if live() { detailLoading = false } }
          do {
            let value = try await collection.notificationDetail(requested.id)
            guard current() else { return }
            let image = value.png.isEmpty ? nil : await NotificationImageDecoder.decode(value.png, maxPixels: NotificationCollectionLimits.detailPixels)
            guard current() else { return }
            let state = NotificationDetailImageState.resolve(status: value.imageStatus, hasBytes: !value.png.isEmpty,
              decoded: image != nil)
            withAnimation(expansionAnimation) {
              detail = value; detailImage = state == .shown ? image : nil; imageState = state
              publishedOwner = owner
            }
          } catch ProductCollections.NotificationDetailError.previewRestricted {
            guard live() else { return }
            expanded = false
          } catch {
            guard live() else { return }
            detailError = L10n.render("알림 내용을 불러오지 못했어요. 다시 시도해 주세요.")
            publishedOwner = owner
          }
        }
      }
      if canExpand || onOpenOnPhone != nil || item.openAction != nil || item.replyAction != nil || item.readAction != nil
        || !item.additionalActions.isEmpty || statusVisible {
        ViewThatFits(in: .horizontal) {
        HStack(spacing: RelayMetrics.Spacing.l) {
          if item.replyAction != nil {
            Button(L10n.render("답장")) { replying.toggle() }.disabled(mutationsDisabled)
          }
          if let action = item.readAction {
            Button(L10n.render("읽음으로 표시")) { markRead(actionID: action.id) }.disabled(mutationsDisabled)
          }
          ForEach(item.additionalActions) { action in
            Button(action.title ?? "") { perform(actionID: action.id) }.disabled(mutationsDisabled).lineLimit(1)
          }
          Spacer(minLength: 0)
          statusSlot
          if onOpenOnPhone != nil || item.openAction != nil {
            Button(L10n.render("폰에서 열기"), action: openOnPhone)
              .font(.caption).disabled(mutationsDisabled)
          }
          if canExpand {
            Button {
              withAnimation(expansionAnimation) { expanded.toggle() }
            } label: {
              Image(systemName: "chevron.down")
                .rotationEffect(.degrees(expanded ? 180 : 0))
                .frame(minWidth: RelayMetrics.Size.iconLarge, minHeight: RelayMetrics.Size.iconMedium).contentShape(Rectangle())
            }
            .help(L10n.render(expanded ? "알림 접기" : "알림 펼치기"))
            .accessibilityLabel(L10n.render(expanded ? "알림 접기" : "알림 펼치기"))
          }
        }.buttonStyle(.borderless).fixedSize(horizontal: true, vertical: false)
        HStack(spacing: RelayMetrics.Spacing.l) {
          statusSlot
          Menu(L10n.render("알림 동작")) { contextActions }.fixedSize()
        }
        }
        .frame(maxWidth: .infinity, alignment: .trailing)
      }
      if replying, let action = item.replyAction {
        HStack {
          TextField(L10n.render("답장 입력"), text: $draft, axis: .vertical).lineLimit(1...4).textFieldStyle(.roundedBorder)
          Button(L10n.render("닫기")) { replying = false }
          Button(L10n.render("보내기")) { Task { await sendReply(actionID: action.id) } }
            .disabled(mutationsDisabled || draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
      }
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { rowWidth = $0 }
    .offset(x: dragOffset)
    .background(alignment: dragOffset < 0 ? .trailing : .leading) {
      if dragOffset != 0 {
        Image(systemName: "xmark").foregroundStyle(.white)
          .frame(width: min(abs(dragOffset), rowWidth)).frame(maxHeight: .infinity)
          .background(.red)
          .accessibilityHidden(true)
      }
    }
    .clipped()
    .swipeActions(edge: .trailing, allowsFullSwipe: true) { swipeDismissButton }
    .swipeActions(edge: .leading, allowsFullSwipe: true) { swipeDismissButton }
    .onChange(of: canExpand) { _, available in if !available { expanded = false } }
    .onChange(of: observation.privacy) { _, privacy in
      if !privacy.permitsDetail {
        loadTicket = UUID()
        detail = nil; detailImage = nil; imageState = .none; detailError = ""; detailLoading = false; expanded = false
      }
    }
    .onChange(of: expanded) { _, value in
      if !value { loadTicket = UUID(); detail = nil; detailImage = nil; detailError = ""; imageState = .none; detailLoading = false }
    }
    .onReceive(collection.replyDraftRestore.restored) { key in if key.notificationID == item.id { takeRestoredDraft() } }
    .onAppear { takeRestoredDraft() }
    .onChange(of: item.seenRevision) { _, _ in
      tracked = nil; checkingRequestID = nil
      if !replying { actionStatus = "" }
    }
    .onChange(of: phoneActionsAllowed) { _, allowed in
      if allowed, actionStatus == L10n.render("지금은 폰에서 열 수 없어요") { actionStatus = "" }
    }
    .onDisappear { loadTicket = UUID(); detail = nil; detailImage = nil }
    .contextMenu { contextActions }
    .sheet(item: $autoDismissRule) { rule in NotificationAutoDismissEditor(collection: collection, rule: rule) }
  }

  private var notice: NotificationOperationNotice? {
    tracked.flatMap({ tracked in NotificationOperationNotice.current(kind: tracked.kind,
      operation: observation.operations[tracked.key], acknowledged: tracked.acknowledged, stillListed: true,
      checking: checkingRequestID == tracked.key.requestID) })
      ?? NotificationOperationNotice.restored(observation.latestButtonResponse)
  }
  private var statusVisible: Bool { notice != nil || busy || !actionStatus.isEmpty }
  @ViewBuilder private var statusSlot: some View {
    if let notice {
      HStack(alignment: .firstTextBaseline, spacing: RelayMetrics.Spacing.s) {
        if notice == .checking || busy { ProgressView().controlSize(.mini) }
        else { Image(systemName: notice.symbol).foregroundStyle(.secondary).accessibilityHidden(true) }
        Text(notice.message).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.tail)
          .help(notice.message)
        if case .unconfirmed = notice, let tracked,
           NotificationOperationNotice.canCheck(observation.operations[tracked.key], receiptsAvailable: receiptsAvailable) {
          Button(L10n.render("결과 확인")) { check(tracked.key) }.buttonStyle(.link).font(.caption).fixedSize()
        }
        if notice.offersDismissRetry {
          Button(L10n.render("다시 시도")) { dismiss() }.buttonStyle(.link).font(.caption).fixedSize()
            .disabled(mutationsDisabled)
        }
      }
      .accessibilityElement(children: .contain)
    } else if busy || !actionStatus.isEmpty {
      HStack(alignment: .firstTextBaseline, spacing: RelayMetrics.Spacing.s) {
        if busy { ProgressView().controlSize(.mini) }
        if !actionStatus.isEmpty {
          Text(actionStatus).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.tail)
            .help(actionStatus)
        }
      }
      .accessibilityElement(children: .combine)
    }
  }

  @ViewBuilder private var contextActions: some View {
      Button(L10n.render("알림 열기")) {
        if let onOpen { onOpen() } else { collection.openNotification(item) }
      }.disabled(openDisabled)
      if item.replyAction != nil {
        if replying {
          Button(L10n.render("답장 닫기")) { replying = false }
        } else {
          Button(L10n.render("답장")) { replying = true }.disabled(mutationsDisabled)
        }
      }
      if let action = item.readAction {
        Button(L10n.render("읽음으로 표시")) { markRead(actionID: action.id) }.disabled(mutationsDisabled)
      }
      ForEach(item.additionalActions) { action in
        Button(action.title ?? "") { perform(actionID: action.id) }.disabled(mutationsDisabled)
      }
      Button(L10n.render("폰에서 열기"), action: openOnPhone)
        .disabled(mutationsDisabled || (onOpenOnPhone == nil && item.openAction == nil))
      if canExpand {
        Button(L10n.render(expanded ? "알림 접기" : "알림 펼치기")) { expanded.toggle() }
      }
      if !item.isSeparateProfileSource {
        Menu(L10n.render("이 앱 알림")) {
          NotificationDeliveryContextMenu(collection: collection, packageName: item.packageName, appName: item.appName)
        }
        if let onDisableIntegration {
          Button(L10n.render("이 앱 알림 연동 끄기"), action: onDisableIntegration)
            .help(L10n.render("이 앱의 알림을 Mac으로 가져오지 않아요. 폰의 알림은 그대로예요."))
        }
      }
      if item.isDismissible {
        if collection.canEditAutoDismissRules {
          Button(L10n.render("이런 알림 자동으로 지우기")) {
            autoDismissRule = .init(keyword: item.title, packageName: item.packageName)
          }
          Divider()
        }
        Button(L10n.render("폰에서도 지우기"), role: .destructive) { dismiss() }.disabled(mutationsDisabled)
      }
  }

  private var mouseSwipe: some Gesture {
    DragGesture(minimumDistance: NotificationInteraction.swipeMinimum)
      .onChanged { value in
        guard item.isDismissible, !mutationsDisabled else { return }
        if !draggingHorizontally {
          guard abs(value.translation.width) > abs(value.translation.height) * NotificationInteraction.horizontalDominance else { return }
          draggingHorizontally = true
        }
        suppressClickUntil = Date().addingTimeInterval(NotificationInteraction.clickSuppression)
        dragOffset = value.translation.width
      }
      .onEnded { value in
        let commit = draggingHorizontally && item.isDismissible && !mutationsDisabled
          && abs(value.translation.width) >= min(NotificationInteraction.maximumCommit, max(NotificationInteraction.minimumCommit, rowWidth * NotificationInteraction.swipeFraction))
        draggingHorizontally = false
        guard commit else {
          withAnimation(expansionAnimation) { dragOffset = 0 }
          return
        }
        suppressClickUntil = Date().addingTimeInterval(NotificationInteraction.clickSuppression)
        withAnimation(expansionAnimation) { dragOffset = value.translation.width < 0 ? -rowWidth : rowWidth }
        Task {
          await dismissAndReport()
          withAnimation(expansionAnimation) { dragOffset = 0 }
        }
      }
  }

  @ViewBuilder private var swipeDismissButton: some View {
    if item.isDismissible {
      Button(role: .destructive) { dismiss() } label: {
        Label(L10n.render("폰에서도 지우기"), systemImage: "xmark")
      }.disabled(mutationsDisabled)
    }
  }

  private func dismiss() {
    Task { await dismissAndReport() }
  }

  private func dismissAndReport() async {
    let requestID = UUID().uuidString.lowercased()
    tracked = TrackedOperation(key: .init(notificationID: item.id, requestID: requestID), kind: .dismiss)
    await collection.dismiss(item.id, requestID: requestID)
  }

  private func markRead(actionID: String) {
    let requestID = UUID().uuidString.lowercased()
    tracked = TrackedOperation(key: .init(notificationID: item.id, requestID: requestID), kind: .read)
    Task {
      let acknowledged = await collection.performNotificationAction(id: item.id, actionID: actionID, requestID: requestID)
      if tracked?.key.requestID == requestID { tracked?.acknowledged = acknowledged }
    }
  }

  private func perform(actionID: String) {
    let requestID = UUID().uuidString.lowercased()
    tracked = TrackedOperation(key: .init(notificationID: item.id, requestID: requestID), kind: .action)
    Task {
      let acknowledged = await collection.performNotificationAction(id: item.id, actionID: actionID, requestID: requestID)
      if tracked?.key.requestID == requestID { tracked?.acknowledged = acknowledged }
    }
  }

  private func check(_ key: ProductCollections.NotificationOperationKey) {
    guard checkingRequestID == nil else { return }
    checkingRequestID = key.requestID
    Task {
      _ = await collection.checkNotificationActionReceipt(notificationID: key.notificationID, requestID: key.requestID)
      if checkingRequestID == key.requestID { checkingRequestID = nil }
    }
  }

  private func takeRestoredDraft() {
    guard item.replyAction != nil,
      let text = collection.replyDraftRestore.take(deviceID: collection.notificationDeviceID, notificationID: item.id) else { return }
    draft = text; replying = true; actionStatus = ""
  }

  private func sendReply(actionID: String) async {
    let requestID = UUID().uuidString.lowercased()
    if await collection.performNotificationAction(id: item.id, actionID: actionID, text: draft, requestID: requestID) {
      draft = ""; replying = false; actionStatus = L10n.render("앱에 전달됨")
      return
    }
    if let saved = collection.notificationReplies.first(where: { $0.id == requestID }) {
      draft = ""; replying = false
      actionStatus = NotificationReplyPresentation.status(saved.state)
    } else {
      actionStatus = NotificationReplyPresentation.notSavedMessage(
        issue: collection.notificationActionIssue(notificationID: item.id, requestID: requestID),
        journalFull: NotificationReplyPresentation.journalFull(collection.notificationReplies))
    }
  }

  private func openOnPhone() {
    if let onOpenOnPhone { onOpenOnPhone() }
    else { collection.openNotification(item, preferPhone: true) }
  }
}

private struct TrackedOperation: Equatable {
  let key: ProductCollections.NotificationOperationKey
  let kind: NotificationRowOperation
  var acknowledged = false
}
