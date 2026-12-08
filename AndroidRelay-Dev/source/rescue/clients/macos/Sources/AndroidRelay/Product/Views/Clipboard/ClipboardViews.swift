import AndroidRelayCore
import AppKit
import SwiftUI

struct ClipboardThumbnail: View {
  let item: ClipboardHistoryItem
  let history: ClipboardHistoryStore
  var edge: CGFloat = RelayMetrics.Size.thumbnail
  @Environment(\.displayScale) private var displayScale
  @State private var thumbnail: NSImage?
  @State private var failed = false
  private var thumbnailKey: ClipboardThumbnailCache.Key {
    ClipboardThumbnailCache.Key(id: item.id, pixels: Int((edge * displayScale).rounded(.up)))
  }

  var body: some View {
    Group {
      if let thumbnail {
        Image(nsImage: thumbnail).resizable().scaledToFit()
      } else if failed {
        Image(systemName: "photo.badge.exclamationmark")
          .font(.title3).foregroundStyle(.secondary).help(L10n.render("미리보기를 불러오지 못했어요"))
      } else {
        Image(systemName: item.kind == .image ? "photo" : "text.alignleft")
          .font(.title3).foregroundStyle(.secondary)
      }
    }
    .frame(width: edge, height: edge)
    .background(.quaternary.opacity(0.35), in: RoundedRectangle(cornerRadius: RelayMetrics.Radius.medium))
    .overlay { RoundedRectangle(cornerRadius: RelayMetrics.Radius.medium).stroke(.quaternary) }
    .accessibilityElement(children: .ignore)
    .accessibilityLabel(failed ? L10n.render("미리보기를 불러오지 못했어요") : "")
    .accessibilityHidden(!failed)
    .task(id: thumbnailKey) {
      thumbnail = nil; failed = false
      guard item.kind == .image else { return }
      let image = await history.thumbnail(for: item, pixels: thumbnailKey.pixels)
      guard !Task.isCancelled else { return }
      thumbnail = image
      failed = image == nil
    }
  }
}

struct ClipboardImageNoticeObserver: View {
  @ObservedObject var controller: ImageClipboardController
  let forward: (String) -> Void
  var withdraw: (String) -> Void = { _ in }
  @State private var shown = ""

  var body: some View {
    Color.clear.frame(width: 0, height: 0).accessibilityHidden(true)
      .onChange(of: controller.message, initial: true) { _, message in
        guard !message.isEmpty else {
          if !shown.isEmpty { withdraw(shown); shown = "" }
          return
        }
        let line = ClipboardImageReceivePresentation.notice(message: message, failure: controller.receiveFailure)
        shown = line
        forward(line)
      }
  }
}

struct ClipboardHistoryLoadBanner: View {
  @ObservedObject var history: ClipboardHistoryStore
  var compact = false
  @State private var retrying = false

  var body: some View {
    if let notice = ClipboardHistoryLoadNotice.notice(for: history.loadState) {
      ViewThatFits(in: .horizontal) {
        HStack(alignment: .firstTextBaseline, spacing: RelayMetrics.Spacing.l) {
          text(notice); Spacer(minLength: 0); retry
        }
        VStack(alignment: .leading, spacing: RelayMetrics.Spacing.s) { text(notice); retry }
      }
    }
  }

  private func text(_ notice: ClipboardHistoryLoadNotice) -> some View {
    VStack(alignment: .leading, spacing: RelayMetrics.Spacing.xxs) {
      Label(notice.title, systemImage: "exclamationmark.triangle").font(compact ? .caption : .callout)
      if let detail = notice.detail { Text(detail).font(.caption).foregroundStyle(.secondary) }
    }.fixedSize(horizontal: false, vertical: true)
  }

  private var retry: some View {
    Button(L10n.render("다시 시도")) {
      retrying = true
      Task {
        defer { retrying = false }
        try? await history.reload()
      }
    }.controlSize(.small).disabled(retrying)
  }
}

struct ClipboardHistoryRow: View {
  let item: ClipboardHistoryItem
  let history: ClipboardHistoryStore
  let copied: Bool
  let selected: Bool
  let canSend: Bool
  let action: (ClipboardRowAction) -> Void
  @State private var hovering = false

  var body: some View {
    HStack(spacing: RelayMetrics.Spacing.l) {
      ClipboardThumbnail(item: item, history: history)
      VStack(alignment: .leading, spacing: RelayMetrics.Spacing.xs) {
        HStack(spacing: RelayMetrics.Spacing.xs) {
          if item.isPinned {
            Image(systemName: "pin.fill").font(.caption)
              .help(L10n.render("자동 삭제되지 않아요"))
              .accessibilityLabel(L10n.render("고정됨"))
          }
          Text(item.kind == .text ? String((item.previewText ?? "").prefix(ClipboardTuning.rowPreviewCharacters)) : L10n.render("이미지"))
            .lineLimit(ClipboardTuning.rowPreviewLines).frame(maxWidth: .infinity, alignment: .leading)
        }
        Text(metadata).font(.caption).foregroundStyle(.secondary)
          .fixedSize(horizontal: false, vertical: true)
      }
      Spacer(minLength: 0)
      if copied {
        Label(L10n.render("복사됨"), systemImage: "checkmark")
          .font(.caption.weight(.medium)).foregroundStyle(RelayStatusColor.success)
          .padding(.horizontal, RelayMetrics.Spacing.m).padding(.vertical, RelayMetrics.Spacing.xs)
          .background(.green.opacity(0.09), in: Capsule())
      }
      HStack(spacing: RelayMetrics.Spacing.m) {
        rowButton(L10n.render("복사"), symbol: "doc.on.doc", action: .copy).disabled(!toolsShown)
        rowButton(item.isPinned ? L10n.render("고정 해제") : L10n.render("고정"),
          symbol: item.isPinned ? "pin.slash" : "pin", action: .togglePin).disabled(!toolsShown)
        Menu { rowActions } label: {
          Label(L10n.render("더 보기"), systemImage: "ellipsis").labelStyle(.iconOnly)
            .frame(width: RelayMetrics.Size.iconLarge, height: RelayMetrics.Size.iconLarge)
        }.menuStyle(.borderlessButton).menuIndicator(.hidden)
          .help(L10n.render("더 보기")).accessibilityLabel(L10n.render("더 보기"))
      }
      .opacity(toolsShown ? 1 : 0)
      .allowsHitTesting(toolsShown)
      .accessibilityHidden(!toolsShown)
    }
    .padding(.vertical, RelayMetrics.Spacing.m)
    .contentShape(Rectangle())
    .onHover { hovering = $0 }
    .onTapGesture(count: 2) { action(ClipboardRowPolicy.action(for: .doubleClick)) }
    .onTapGesture { action(ClipboardRowPolicy.action(for: .click)) }
    .contextMenu { rowActions }
    .accessibilityElement(children: .contain)
    .accessibilityAction(named: Text(L10n.render("복사"))) { action(.copy) }
    .accessibilityAction(named: Text(L10n.render("편집"))) { action(.edit) }
    .accessibilityAction(named: Text(L10n.render("폰으로 보내기"))) { if canSend { action(.send) } }
    .accessibilityAction(named: Text(item.isPinned ? L10n.render("고정 해제") : L10n.render("고정"))) { action(.togglePin) }
    .accessibilityAction(named: Text(L10n.render("삭제"))) { action(.delete) }
  }

  private var toolsShown: Bool { hovering || selected }

  private var metadata: String {
    var parts = [item.source.title, RelayFormat.dayAndTime(item.createdAt)]
    if item.isPinned { parts.append(L10n.render("고정됨")) }
    if item.kind == .image { parts.append(RelayFormat.byteCount(Int64(item.byteCount))) }
    return parts.joined(separator: ", ")
  }

  @ViewBuilder private var rowActions: some View {
    Button(L10n.render("복사")) { action(.copy) }
    Button(L10n.render("편집")) { action(.edit) }
    Button(L10n.render("폰으로 보내기")) { action(.send) }.disabled(!canSend)
    Button(item.isPinned ? L10n.render("고정 해제") : L10n.render("고정")) { action(.togglePin) }
    Divider()
    Button(L10n.render("삭제"), role: .destructive) { action(.delete) }
  }

  private func rowButton(_ title: String, symbol: String, action value: ClipboardRowAction) -> some View {
    Button { action(value) } label: {
      Label(title, systemImage: symbol).labelStyle(.iconOnly)
        .frame(width: RelayMetrics.Size.iconLarge, height: RelayMetrics.Size.iconLarge)
    }
      .buttonStyle(.borderless).help(title).accessibilityLabel(title)
  }
}

struct ClipboardEditor: View {
  let item: ClipboardHistoryItem?
  let history: ClipboardHistoryStore
  @Binding var text: String
  let canSend: Bool
  let busy: Bool
  var localBusy: Bool? = nil
  var loadNote: String? = nil
  let loadMac: () -> Void
  let copy: () -> Void
  let send: () -> Void
  let close: () -> Void
  @FocusState private var textFocused: Bool

  var body: some View {
    VStack(alignment: .leading, spacing: RelayMetrics.Spacing.xl) {
      Text(item?.kind == .image ? L10n.render("이미지 미리보기") : L10n.render("클립보드 편집")).font(.headline)
      if let item, item.kind == .image {
        ClipboardThumbnail(item: item, history: history, edge: RelayMetrics.Size.clipboardPreview)
          .frame(maxWidth: .infinity, maxHeight: .infinity)
      } else {
        TextEditor(text: $text).font(.body).padding(RelayMetrics.Spacing.m)
          .overlay { RoundedRectangle(cornerRadius: RelayMetrics.Radius.medium).stroke(.quaternary) }
          .accessibilityLabel(L10n.render("현재 클립보드 텍스트"))
          .frame(minHeight: RelayMetrics.Size.clipboardTextMinHeight)
          .focused($textFocused)
        if let limit = ClipboardEditorLimits.notice(for: text) {
          Text(limit).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
      }
      ViewThatFits(in: .horizontal) {
        HStack(spacing: RelayMetrics.Spacing.m) { loadButton; Spacer(); editorActions.fixedSize() }
        VStack(alignment: .leading, spacing: RelayMetrics.Spacing.m) { loadButton; editorActions }
      }.controlSize(.regular)
    }.padding(RelayMetrics.Spacing.xxl)
      .frame(minWidth: RelayMetrics.Size.clipboardEditorMinWidth, idealWidth: RelayMetrics.Size.clipboardEditorIdealWidth,
        minHeight: RelayMetrics.Size.clipboardEditorMinHeight, idealHeight: RelayMetrics.Size.clipboardEditorIdealHeight)
      .onAppear { textFocused = item?.kind != .image }
  }

  @ViewBuilder private var loadButton: some View {
    if item?.kind != .image {
      HStack(spacing: RelayMetrics.Spacing.s) {
        Button(L10n.render("Mac 복사 내용 불러오기"), action: loadMac).disabled(localBusy ?? busy)
        if let loadNote {
          Text(loadNote).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
      }
    }
  }

  private var editorActions: some View {
    HStack(spacing: RelayMetrics.Spacing.m) {
      Button(L10n.render("닫기"), action: close).keyboardShortcut(.cancelAction)
      Button(L10n.render("Mac에 복사"), action: copy).disabled((localBusy ?? busy) || (item?.kind != .image && text.isEmpty))
      Button(L10n.render("폰으로 보내기"), action: send)
        .buttonStyle(.borderedProminent).keyboardShortcut(.return, modifiers: .command)
        .disabled(!canSend || busy || (item?.kind != .image && (text.isEmpty || ClipboardEditorLimits.exceedsTransfer(text))))
    }
  }
}
