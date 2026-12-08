import AndroidRelayCore
import AppKit
import SwiftUI

struct CallsWorkspace: View {
  @ObservedObject var bluetooth: BluetoothCallController
  @ObservedObject var model: ProductPhoneModel
  @ObservedObject var service: ProductService
  var showsSegments = true
  var root: ProductRoot? = nil
  private var openPhoneBluetoothSettings: (() async -> PhoneBluetoothSettingsResult)? {
    root.map { root in { await root.requestPhoneBluetoothSettings() } }
  }
  private var activeAudio: CallActiveAudio {
    CallActiveAudio.current(outcome: model.callAudioOutcome, macConfirmed: bluetooth.panelUsesMacAudio,
      externalPhoneAudio: root?.confirmedExternalPhoneAudio == true)
  }
  @State private var showingContacts = false
  @State private var search = ""
  @State private var keypad = false
  @State private var audioSettings = false
  private var visibleCalls: [CallHistoryPayload] { model.visibleCalls(query: search) }
  var body: some View {
    CommunicationsGate(service: service, feature: .calls, pairings: root?.pairings,
      hasCachedContent: !model.calls.isEmpty || !model.contacts.isEmpty) {
      VStack(spacing: 0) {
        if showsSegments {
          Picker(L10n.render("전화 목록"), selection: $showingContacts) {
            Text(L10n.render("최근 통화")).tag(false)
            Text(L10n.render("연락처")).tag(true)
          }.pickerStyle(.segmented).fixedSize(horizontal: false, vertical: true).frame(maxWidth: RelayMetrics.Size.inspectorMinWidth)
            .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, RelayMetrics.Spacing.xl).padding(.vertical, RelayMetrics.Spacing.m)
        }
        CallAudioHealthNotice(bluetooth: bluetooth, service: service,
          openPhoneBluetoothSettings: openPhoneBluetoothSettings)
        if let readiness {
          ViewThatFits(in: .horizontal) {
            HStack(spacing: RelayMetrics.Spacing.m) {
              readinessLabel(readiness); Spacer()
              if readiness.offersSettings { callSettings }
            }
            VStack(alignment: .leading, spacing: RelayMetrics.Spacing.m) {
              readinessLabel(readiness)
              if readiness.offersSettings { callSettings }
            }
          }.padding(.horizontal, RelayMetrics.Spacing.xl).padding(.vertical, RelayMetrics.Spacing.m)
        }
        if model.callState.isRinging || model.callState.state == .active { callBar }
        if !keypad {
          CallCommandStatusLine(model: model, insets: EdgeInsets(top: RelayMetrics.Spacing.xs,
            leading: RelayMetrics.Spacing.xl, bottom: RelayMetrics.Spacing.xs, trailing: RelayMetrics.Spacing.xl))
        }
        if showingContacts && showsSegments {
          ContactsContent(model: model, service: service, search: search)
        } else if model.calls.isEmpty && model.callsLoadState != .loaded {
          CallListStatus(state: model.callsLoadState, contacts: false) { Task { await model.refreshCalls(force: true) } }
        } else if visibleCalls.isEmpty {
          ContentUnavailableView {
            Label(search.isEmpty ? L10n.render("최근 통화가 없어요") : L10n.render("검색 결과가 없어요"), systemImage: "phone")
          } description: { Text(L10n.render("연락처를 고르거나 키패드에서 번호를 입력해 주세요.")) }
            actions: { Button(L10n.render("키패드")) { keypad = true }.disabled(!model.canEditNextDialNumber) }
        } else {
          if model.callsLoadState == .failed {
            CallListRetry(contacts: false) { Task { await model.refreshCalls(force: true) } }
          }
          List(visibleCalls) { call in
            HStack(spacing: RelayMetrics.Spacing.l) {
              Image(systemName: CallPresentation.symbol(call.direction)).frame(width: RelayMetrics.Size.iconLarge)
                .foregroundStyle(call.direction == .missed ? RelayStatusColor.danger : .secondary).accessibilityHidden(true)
              VStack(alignment: .leading, spacing: RelayMetrics.Spacing.xs) {
                Text(call.displayName?.isEmpty == false ? call.displayName! : call.number.isEmpty ? L10n.render("알 수 없는 발신자") : call.number)
                  .fontWeight(.semibold).foregroundStyle(call.direction == .missed ? RelayStatusColor.danger : .primary)
                Text(CallPresentation.clockSummary(call)).font(.caption).foregroundStyle(.secondary)
              }
              Spacer(minLength: RelayMetrics.Spacing.m)
              Text(CallPresentation.dateLabel(call.startedAtEpochMilliseconds)).font(.caption).foregroundStyle(.secondary)
                .help(RelayFormat.dayAndTime(Date(timeIntervalSince1970: Double(call.startedAtEpochMilliseconds) / 1_000)))
              PhoneRowActions(model: model, number: call.number)
            }.padding(.vertical, RelayMetrics.Spacing.m).contextMenu { PhoneRowMenu(model: model, number: call.number) }
          }.listStyle(.inset)
        }
      }
    }.navigationTitle(L10n.render("전화"))
      .searchable(text: $search, placement: .toolbar, prompt: L10n.render("이름 또는 전화번호"))
      .toolbar {
        ToolbarItem {
          Button { audioSettings.toggle() } label: { Image(systemName: "headphones") }
            .help(L10n.render("Mac 통화 설정")).accessibilityLabel(L10n.render("Mac 통화 설정"))
            .popover(isPresented: $audioSettings) {
              CallAudioSettings(bluetooth: bluetooth, service: service,
                openPhoneBluetoothSettings: openPhoneBluetoothSettings)
            }
        }
        ToolbarItem {
          Button { keypad.toggle() } label: { Image(systemName: "circle.grid.3x3") }
            .help(model.canEditNextDialNumber ? L10n.render("키패드") : L10n.render("통화 중 키패드는 폰에서 사용해 주세요"))
            .accessibilityLabel(L10n.render("키패드"))
            .disabled(!model.canEditNextDialNumber)
            .popover(isPresented: $keypad) { CallKeypad(model: model) }
        }
        ToolbarItem {
          ToolbarRefreshButton(label: L10n.render("새로고침"),
            busy: ToolbarRefreshBusy.calls(calls: model.callsLoadState, contacts: model.contactsLoadState)) {
            await model.refreshCalls(force: true); await model.refreshContacts(force: true)
          }
        }
      }
      .task { await model.refreshCalls(); guard !Task.isCancelled else { return }; await model.refreshContacts() }
  }
  private var readiness: CallReadinessNotice? {
    CallReadinessNotice.current(callsAllowed: service.allows(.calls), state: model.callState,
      capabilities: service.status?.callCapabilities)
  }
  private var control: CallControlAvailability {
    CallControlAvailability.current(state: model.callState, capabilities: service.status?.callCapabilities)
  }
  private func readinessLabel(_ readiness: CallReadinessNotice) -> some View {
    HStack(alignment: .firstTextBaseline, spacing: RelayMetrics.Spacing.s) {
      if readiness == .checking { ProgressView().controlSize(.mini) }
      else { Image(systemName: readiness.symbol).accessibilityHidden(true) }
      Text(readiness.message).fixedSize(horizontal: false, vertical: true)
    }.font(.caption).foregroundStyle(.secondary).accessibilityElement(children: .combine)
  }
  private var callSettings: some View {
    Button(L10n.render("통화 설정")) { SettingsNavigator.open(.calls) }.fixedSize()
  }
  private var incomingPresentation: IncomingCallPresentation {
    IncomingCallPresentation(route: .incoming(decision: bluetooth.panelConnectionDecision,
      macAvailable: bluetooth.panelMacAudioAvailable,
      phoneHasHeadset: root?.connectedExternalPhoneHeadset == true),
      callsAllowed: service.allows(.calls), controlReady: model.callState.controlReady,
      preparingAudio: model.preparingMacAudio, actionPending: model.callActionPending)
  }
  private var callBar: some View {
    ViewThatFits(in: .horizontal) {
      HStack(spacing: RelayMetrics.Spacing.l) { callIdentity; Spacer(); callControls }
      VStack(alignment: .leading, spacing: RelayMetrics.Spacing.l) { callIdentity; callControls }
    }.padding(RelayMetrics.Spacing.xl).background(.bar)
  }
  private var sim: CallSimPresentation {
    CallSimPresentation.resolve(subscriptionID: model.callState.fieldsV2?.subscriptionID,
      roster: model.subscriptionRosterState, subscriptions: model.subscriptions)
  }
  private var ringingHeadline: CallHeadline {
    let number = model.callState.incomingNumber
    return CallHeadline.incoming(name: number.flatMap { model.contactName(for: $0) }, number: number,
      fields: model.callState.fieldsV2, simLabel: sim.label)
  }
  private var callIdentity: some View {
    HStack(spacing: RelayMetrics.Spacing.l) {
      Image(systemName: "phone.fill").foregroundStyle(RelayStatusColor.success).accessibilityHidden(true)
      VStack(alignment: .leading, spacing: RelayMetrics.Spacing.xxs) {
        if model.callState.isRinging {
          let headline = ringingHeadline
          Text(headline.title).fontWeight(.semibold).fixedSize(horizontal: false, vertical: true)
          Text(headline.detail).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
          if let note = sim.note {
            Text(note).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
          }
          if let reason = control.reason {
            Label(reason, systemImage: "iphone").font(.caption).foregroundStyle(.secondary)
              .fixedSize(horizontal: false, vertical: true)
          } else {
            Label(incomingPresentation.route.incomingLine, systemImage: incomingPresentation.route.symbol)
              .font(.caption).foregroundStyle(.secondary)
          }
        } else {
          Text(model.currentCallDisplayName).fontWeight(.semibold).fixedSize(horizontal: false, vertical: true)
          if let reason = control.reason {
            Label(reason, systemImage: "iphone").font(.caption).foregroundStyle(.secondary)
              .fixedSize(horizontal: false, vertical: true)
          }
          Label(activeAudio.line, systemImage: activeAudio.symbol).font(.caption).foregroundStyle(.secondary)
          if let failure = model.callAudioFailure {
            Text(failure.userMessage).font(.caption).foregroundStyle(RelayStatusColor.warning).fixedSize(horizontal: false, vertical: true)
          }
        }
      }
    }
  }
  private var callControls: some View {
    HStack(spacing: RelayMetrics.Spacing.m) {
      if model.preparingMacAudio { ProgressView().controlSize(.small) }
      if model.callState.isRinging {
        if !control.hidesControls {
          Button(incomingPresentation.route.answerLabel) { Task { await model.answerIncomingCall() } }
            .buttonStyle(.borderedProminent).disabled(!incomingPresentation.canAnswer)
          Button(L10n.render("거절"), role: .destructive) { Task { await model.rejectIncomingCall() } }
            .disabled(!incomingPresentation.canReject)
        }
      } else {
        if let root, model.callState.state == .active {
          if activeAudio.involvesMac {
            Button(L10n.render("폰으로 오디오 이동")) { root.moveCallAudioToPhone() }
              .disabled(activeAudio == .requestingMac && model.callActionPending)
          } else if bluetooth.selectedPhoneID != nil, bluetooth.quarantineReason == nil,
                    activeAudio != .returningToPhone {
            Button(L10n.render("Mac으로 오디오 이동")) { Task { await root.moveCallAudioToMac() } }
              .disabled(model.callActionPending)
          }
        }
        if !control.hidesControls {
          Button(L10n.render("통화 종료"), role: .destructive) { Task { await model.endCall() } }
            .disabled(!model.callState.controlReady || model.callActionPending)
        }
      }
    }.fixedSize()
  }
}

struct CallCommandStatusLine: View {
  @ObservedObject var model: ProductPhoneModel
  var insets = EdgeInsets()
  var showsProgress = true
  @State private var resultState: ProductCallState.State?
  @State private var checkedRequestID: String?
  @State private var checkingRequestID: String?

  private var requestID: String? { model.callCommandRequestID }
  private var operation: ProductPhoneModel.CallCommandOperation? { requestID.flatMap { model.callCommands[$0] } }

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      if let notice = CallCommandNotice.visible(model.callCommandOutcome, receipt: operation?.receiptResult,
          action: operation?.action, pending: model.callActionPending,
          checking: requestID != nil && checkingRequestID == requestID,
          checkedByUser: requestID != nil && checkedRequestID == requestID,
          resultState: resultState, currentState: model.callState.state),
          showsProgress || notice != .inProgress {
        HStack(alignment: .firstTextBaseline, spacing: RelayMetrics.Spacing.s) {
          if notice.isProgress { ProgressView().controlSize(.mini) }
          else { Image(systemName: notice.symbol).accessibilityHidden(true) }
          Text(notice.message).fixedSize(horizontal: false, vertical: true)
          if notice == .unconfirmed, let requestID, CallCommandNotice.canCheck(outcome: model.callCommandOutcome,
              receipt: operation?.receiptResult, requestID: requestID,
              receiptsAvailable: model.service.status?.actionReceiptsAvailable) {
            Button(L10n.render("결과 확인")) { check(requestID) }
              .buttonStyle(.link).font(.caption)
          }
        }
        .font(.caption).foregroundStyle(notice.isFailure ? RelayStatusColor.danger : .secondary)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(insets)
        .accessibilityElement(children: .contain)
      }
    }
    .onAppear {
      guard resultState == nil, model.callCommandOutcome.isTerminal, let seen = model.callCommandResultSeen,
        seen.attempt == model.callCommandAttempt else { return }
      resultState = seen.state
    }
    .onChange(of: model.callCommandOutcome) { _, outcome in
      resultState = outcome.isTerminal ? model.callState.state : nil
      rememberResultState()
    }
    .onChange(of: model.callCommandAttempt) { _, _ in
      resultState = model.callCommandOutcome.isTerminal ? model.callState.state : nil
      rememberResultState()
    }
  }

  private func rememberResultState() {
    guard let resultState else { return }
    model.callCommandResultSeen = (model.callCommandAttempt, resultState)
  }

  private func check(_ requestID: String) {
    guard checkingRequestID == nil else { return }
    checkingRequestID = requestID; checkedRequestID = requestID
    Task {
      _ = await model.checkCallCommandReceipt(requestID)
      if checkingRequestID == requestID { checkingRequestID = nil }
      if resultState == nil, model.callCommandOutcome.isTerminal { resultState = model.callState.state }
      rememberResultState()
    }
  }
}

struct ContactsWorkspace: View {
  let root: ProductRoot
  @ObservedObject private var model: ProductPhoneModel
  @State private var search = ""
  init(root: ProductRoot) { self.root = root; model = root.phone }
  var body: some View {
    CommunicationsGate(service: root.service, feature: .calls, pairings: root.pairings,
      hasCachedContent: !model.contacts.isEmpty || !model.calls.isEmpty) {
      ContactsContent(model: model, service: root.service, search: search)
    }.navigationTitle(L10n.render("연락처"))
      .searchable(text: $search, placement: .toolbar, prompt: L10n.render("이름 또는 전화번호"))
      .toolbar {
        ToolbarItem {
          ToolbarRefreshButton(label: L10n.render("새로고침"),
            busy: ToolbarRefreshBusy.calls(calls: model.callsLoadState, contacts: model.contactsLoadState)) {
            await model.refreshContacts(force: true); await model.refreshCalls(force: true)
          }
        }
      }
      .task { await model.refreshContacts(); guard !Task.isCancelled else { return }; await model.refreshCalls() }
  }
}

struct ContactsContent: View {
  @ObservedObject var model: ProductPhoneModel
  @ObservedObject var service: ProductService
  let search: String
  @State private var category = ContactListCategory.all
  private var contacts: [ProductContact] { model.visibleContacts(category: category, query: search) }
  var body: some View {
    VStack(spacing: 0) {
      Picker(L10n.render("연락처 목록"), selection: $category) {
        Text(L10n.render("전체")).tag(ContactListCategory.all)
        Text(L10n.render("즐겨찾기")).tag(ContactListCategory.favorites)
        Text(L10n.render("자주 통화")).tag(ContactListCategory.frequent)
      }.pickerStyle(.segmented).fixedSize(horizontal: false, vertical: true).frame(maxWidth: RelayMetrics.Size.callCategoryWidth)
        .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, RelayMetrics.Spacing.xl).padding(.vertical, RelayMetrics.Spacing.m)
      if model.contactsLoadState == .permissionRequired
          || (service.isConnected && (service.status?.contactsReady == false
            || service.status?.callCapabilities?.contacts == false)) {
        ContentUnavailableView {
          Label(L10n.render("연락처 권한을 허용해 주세요"), systemImage: "person.crop.circle")
        } description: {
          Text(L10n.render("연락처 권한 없이도 통화를 사용할 수 있어요"))
        } actions: { Button(L10n.render("기능 켜기")) { SettingsNavigator.open(feature: .calls) } }
      } else if model.contacts.isEmpty && model.contactsLoadState != .loaded {
        CallListStatus(state: model.contactsLoadState, contacts: true) { Task { await model.refreshContacts(force: true) } }
      } else if contacts.isEmpty {
        ContentUnavailableView(search.isEmpty ? L10n.render("표시할 연락처가 없어요") : L10n.render("검색 결과가 없어요"), systemImage: "person.crop.circle")
      } else {
        if model.contactsLoadState == .failed {
          CallListRetry(contacts: true) { Task { await model.refreshContacts(force: true) } }
        }
        List(contacts) { contact in
          HStack(spacing: RelayMetrics.Spacing.l) {
            ContactAvatar(name: contact.name)
            VStack(alignment: .leading, spacing: RelayMetrics.Spacing.xs) {
              HStack(spacing: RelayMetrics.Spacing.xs) {
                Text(contact.name).fontWeight(.semibold)
                if contact.starred == true { Image(systemName: "star.fill").font(.caption).foregroundStyle(.secondary).accessibilityLabel(L10n.render("즐겨찾기")) }
              }
              Text(contact.number).textSelection(.enabled).font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            PhoneRowActions(model: model, number: contact.number)
          }.padding(.vertical, RelayMetrics.Spacing.m).contextMenu { PhoneRowMenu(model: model, number: contact.number) }
        }.listStyle(.inset)
      }
    }
  }
}

private struct PhoneRowActions: View {
  @ObservedObject var model: ProductPhoneModel
  let number: String
  var body: some View {
    HStack(spacing: RelayMetrics.Spacing.l) {
      Button { Task { await model.dial(number: number) } } label: { Image(systemName: "phone") }
        .disabled(model.callState.dialReady != true || model.callActionPending || PhoneRecipient.validated(number, forMessage: false) == nil)
        .help(L10n.render("전화 걸기")).accessibilityLabel(L10n.render("전화 걸기"))
      Button { model.beginMessage(to: number) } label: { Image(systemName: "message") }
        .disabled(PhoneRecipient.validated(number) == nil)
        .help(L10n.render("문자 보내기")).accessibilityLabel(L10n.render("문자 보내기"))
      Button { copyPhoneNumber(number) } label: { Image(systemName: "doc.on.doc") }
        .disabled(number.isEmpty).help(L10n.render("번호 복사")).accessibilityLabel(L10n.render("번호 복사"))
    }.buttonStyle(.borderless)
  }
}
private struct PhoneRowMenu: View {
  @ObservedObject var model: ProductPhoneModel
  let number: String
  var body: some View {
    Button(L10n.render("전화 걸기")) { Task { await model.dial(number: number) } }
      .disabled(model.callState.dialReady != true || model.callActionPending || PhoneRecipient.validated(number, forMessage: false) == nil)
    Button(L10n.render("문자 보내기")) { model.beginMessage(to: number) }.disabled(PhoneRecipient.validated(number) == nil)
    Button(L10n.render("번호 복사")) { copyPhoneNumber(number) }.disabled(number.isEmpty)
  }
}
@MainActor private func copyPhoneNumber(_ number: String) {
  NSPasteboard.relay.clearContents(); NSPasteboard.relay.setString(number, forType: .string)
}

private struct CallKeypad: View {
  @ObservedObject var model: ProductPhoneModel
  @State private var confirm = false
  @State private var confirmedNumber = ""
  @State private var invalid = false
  var body: some View {
    VStack(spacing: RelayMetrics.Spacing.l) {
      TextField(L10n.render("전화번호"), text: $model.dialNumber).font(.title2).textFieldStyle(.roundedBorder)
        .onSubmit { verifyNumber() }.onChange(of: model.dialNumber) { _, _ in invalid = false }
        .disabled(!model.canEditNextDialNumber)
      LazyVGrid(columns: Array(repeating: GridItem(.flexible()), count: 3), spacing: RelayMetrics.Spacing.m) {
        ForEach(["1", "2", "3", "4", "5", "6", "7", "8", "9", "*", "0", "#"], id: \.self) { key in
          Button { model.dialNumber += key } label: { Text(key).font(.title2).frame(maxWidth: .infinity).frame(minHeight: RelayMetrics.Size.control) }
            .accessibilityLabel(key).help(key).disabled(!model.canEditNextDialNumber)
        }
      }
      HStack {
        Button { model.dialNumber = String(model.dialNumber.dropLast()) } label: { Image(systemName: "delete.left") }
          .disabled(model.dialNumber.isEmpty || !model.canEditNextDialNumber)
          .help(L10n.render("한 글자 지우기")).accessibilityLabel(L10n.render("한 글자 지우기"))
        Spacer()
        Button(L10n.render("문자 보내기")) { model.beginMessage(to: model.dialNumber) }
          .disabled(PhoneRecipient.validated(model.dialNumber) == nil)
        Button(L10n.render("전화 걸기")) { verifyNumber() }.buttonStyle(.borderedProminent)
          .disabled(model.callState.dialReady != true || model.callActionPending || model.dialNumber.isEmpty)
      }
      if invalid { Text(L10n.render("올바른 전화번호를 입력해 주세요.")).font(.caption).foregroundStyle(RelayStatusColor.danger) }
      CallCommandStatusLine(model: model)
    }.padding(RelayMetrics.Spacing.xl).frame(minWidth: RelayMetrics.Size.callKeypadMinWidth).fixedSize(horizontal: false, vertical: true)
      .confirmationDialog(L10n.render("\(confirmedNumber)로 전화할까요?"), isPresented: $confirm, titleVisibility: .visible) {
        Button(L10n.render("전화 걸기")) { Task { await model.dial(number: confirmedNumber) } }
        Button(L10n.render("취소"), role: .cancel) {}
      }
  }
  private func verifyNumber() {
    guard let number = PhoneRecipient.validated(model.dialNumber, forMessage: false) else { invalid = true; return }
    guard model.callState.dialReady == true, !model.callActionPending else { return }
    confirmedNumber = number; confirm = true
  }
}
