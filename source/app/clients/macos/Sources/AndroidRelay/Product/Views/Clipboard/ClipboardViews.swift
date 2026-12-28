import AndroidRelayCore
import AppKit
import SwiftUI

struct ClipboardThumbnail: View {
    let item: ClipboardHistoryItem
    let history: ClipboardHistoryStore
    var edge: CGFloat = RelayMetrics.Size.thumbnail
    var width: CGFloat?
    var fitsContainer = false
    @Environment(\.displayScale) private var displayScale
    @State private var thumbnail: NSImage?
    @State private var failed = false
    private var thumbnailKey: ClipboardHistoryThumbnailCache.Key {
        ClipboardHistoryThumbnailCache.Key(id: item.id, pixels: Int(((width ?? edge) * displayScale).rounded(.up)))
    }

    var body: some View {
        Group {
            if let thumbnail {
                Image(nsImage: thumbnail).resizable().aspectRatio(contentMode: .fit)
            } else if failed {
                Image(systemName: "exclamationmark.triangle")
                    .font(.title3).foregroundStyle(.secondary).help(L10n.render("미리보기를 불러오지 못했어요"))
            } else {
                Image(systemName: item.kind == .image ? "photo" : "text.alignleft")
                    .font(.title3).foregroundStyle(.secondary)
            }
        }
        .frame(width: fitsContainer ? nil : width ?? edge, height: fitsContainer ? nil : edge)
        .frame(maxWidth: fitsContainer ? .infinity : nil, maxHeight: fitsContainer ? .infinity : nil)
        .clipShape(RoundedRectangle(cornerRadius: RelayMetrics.Radius.medium))
        .background(.quaternary.opacity(0.35), in: RoundedRectangle(cornerRadius: RelayMetrics.Radius.medium))
        .overlay { RoundedRectangle(cornerRadius: RelayMetrics.Radius.medium).stroke(.quaternary) }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(failed ? L10n.render("미리보기를 불러오지 못했어요") : "")
        .accessibilityHidden(!failed)
        .task(id: thumbnailKey) {
            thumbnail = nil
            failed = false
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
            .onChange(of: controller.messageRevision, initial: true) { _, _ in
                let message = controller.message
                guard !message.isEmpty else {
                    if !shown.isEmpty {
                        withdraw(shown)
                        shown = ""
                    }
                    return
                }
                guard controller.takeNotice() else { return }
                let line = ClipboardImageReceivePresentation.notice(
                    message: message, failure: controller.receiveFailure)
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
        if let notice = ClipboardHistoryLoadNotice.notice(for: history.loadState, operation: history.operationState) {
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .firstTextBaseline, spacing: RelayMetrics.Spacing.l) {
                    text(notice)
                    Spacer(minLength: 0)
                    retry
                }
                VStack(alignment: .leading, spacing: RelayMetrics.Spacing.m) {
                    text(notice)
                    retry
                }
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
        }.buttonStyle(RelayActionButtonStyle()).disabled(retrying)
    }
}

extension ClipboardHistoryItem {
    var rowPreview: String {
        String((previewText ?? "").prefix(ClipboardTuning.rowPreviewCharacters)).trimmingCharacters(in: .newlines)
    }
}

struct ClipboardHistoryRow: View {
    let item: ClipboardHistoryItem
    let history: ClipboardHistoryStore
    let copied: Bool
    let selected: Bool
    let canSend: Bool
    let previewOpen: Bool
    let action: (ClipboardRowAction) -> Void
    private var expandedText: Bool { previewOpen && selected && item.kind == .text }

    var body: some View {
        HStack(alignment: .top, spacing: RelayMetrics.Spacing.l) {
            HStack(alignment: .top, spacing: RelayMetrics.Spacing.l) {
                ClipboardThumbnail(item: item, history: history, edge: 44, width: 76)
                VStack(alignment: .leading, spacing: RelayMetrics.Spacing.xs) {
                    HStack(spacing: RelayMetrics.Spacing.xs) {
                        if expandedText {
                            let full = Text(item.previewText ?? "").font(.body).textSelection(.enabled)
                                .fixedSize(horizontal: false, vertical: true).frame(
                                    maxWidth: .infinity, alignment: .leading)
                            ViewThatFits(in: .vertical) {
                                full
                                ScrollView { full }.frame(height: 240)
                            }.frame(maxHeight: 240, alignment: .top).fixedSize(horizontal: false, vertical: true)
                                .padding(RelayMetrics.Spacing.l)
                                .background(
                                    .quaternary.opacity(0.5),
                                    in: RoundedRectangle(cornerRadius: RelayMetrics.Radius.medium))
                        } else {
                            Text(
                                item.kind == .text
                                    ? item.rowPreview
                                    : L10n.render("이미지") + "  " + RelayFormat.byteCount(Int64(item.byteCount))
                            )
                            .font(.body.weight(.medium)).lineLimit(ClipboardTuning.rowPreviewLines).frame(
                                maxWidth: .infinity, alignment: .leading)
                        }
                    }
                    Text(metadata).font(.callout).foregroundStyle(RelayStatusColor.supporting).lineLimit(1)
                        .help(RelayFormat.dayAndTime(item.createdAt))
                }.frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            }.contentShape(Rectangle())
                .onTapGesture(count: 2) { action(ClipboardRowPolicy.action(for: .doubleClick)) }
                .onTapGesture { action(ClipboardRowPolicy.action(for: .click, previewOpen: previewOpen)) }
            Group {
                if copied {
                    Label(L10n.render("복사됨"), systemImage: "checkmark")
                        .font(.caption.weight(.medium)).foregroundStyle(RelayStatusColor.success)
                        .padding(.horizontal, RelayMetrics.Spacing.m).padding(.vertical, RelayMetrics.Spacing.xs)
                        .background(RelayStatusColor.success.opacity(0.09), in: Capsule())
                        .onAppear { announceGuide(L10n.render("복사됨")) }
                } else if item.id == history.current?.item.id {
                    Text(L10n.render("현재")).font(.callout).foregroundStyle(.secondary)
                }
            }.frame(height: 44)
            HStack(spacing: RelayMetrics.Spacing.m) {
                rowButton(L10n.render("복사"), symbol: "doc.on.doc", action: .copy)
                rowButton(
                    item.isPinned ? L10n.render("고정 해제") : L10n.render("고정"),
                    symbol: item.isPinned ? "pin.fill" : "pin", action: .togglePin)
                Menu {
                    rowActions
                } label: {
                    Label(L10n.render("더 보기"), systemImage: "ellipsis").labelStyle(.iconOnly)
                        .frame(width: 30, height: 30).contentShape(Rectangle())
                }.menuStyle(.button).menuIndicator(.hidden).buttonStyle(.plain).foregroundStyle(.primary).fixedSize()
                    .help(L10n.render("더 보기")).accessibilityLabel(L10n.render("더 보기"))
            }
            .fixedSize(horizontal: true, vertical: false).frame(height: 44)
        }
        .padding(.vertical, RelayMetrics.Spacing.m)
        .contentShape(Rectangle())
        .contextMenu { rowActions }
        .accessibilityElement(children: .contain)
        .accessibilityAction(named: Text(L10n.render("미리보기"))) { action(.preview) }
        .accessibilityAction(named: Text(L10n.render("복사"))) { action(.copy) }
        .accessibilityAction(named: Text(item.kind == .text ? L10n.render("편집") : L10n.render("이미지 미리보기"))) {
            action(.edit)
        }
        .modifier(OptionalAccessibilityAction(name: L10n.render("폰으로 보내기"), action: canSend ? { action(.send) } : nil))
        .accessibilityAction(named: Text(item.isPinned ? L10n.render("고정 해제") : L10n.render("고정"))) {
            action(.togglePin)
        }
        .accessibilityAction(named: Text(L10n.render("삭제"))) { action(.delete) }
    }

    private var metadata: String {
        let stamp = RelayFormat.listDate(item.createdAt)
        let source = item.source == .phone ? L10n.render("폰") : item.source == .mac ? "Mac" : item.source.title
        return stamp + "  " + source
    }

    @ViewBuilder private var rowActions: some View {
        Button(L10n.render("미리보기")) { action(.preview) }
        Button(L10n.render("복사")) { action(.copy) }
        if item.kind == .text { Button(L10n.render("편집")) { action(.edit) } }
        Button(L10n.render("폰으로 보내기")) { action(.send) }.disabled(!canSend)
        Button(item.isPinned ? L10n.render("고정 해제") : L10n.render("고정")) { action(.togglePin) }
        Divider()
        Button(L10n.render("삭제"), role: .destructive) { action(.delete) }
    }

    private func rowButton(_ title: String, symbol: String, action value: ClipboardRowAction) -> some View {
        Button {
            action(value)
        } label: {
            Label(title, systemImage: symbol).labelStyle(.iconOnly)
                .frame(width: 30, height: 30).contentShape(Rectangle())
        }
        .buttonStyle(.plain).foregroundStyle(value == .togglePin && item.isPinned ? Color.accentColor : Color.primary)
        .help(title).accessibilityLabel(title)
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
                HStack(spacing: RelayMetrics.Spacing.m) {
                    loadButton
                    Spacer()
                    editorActions.fixedSize()
                }
                VStack(alignment: .leading, spacing: RelayMetrics.Spacing.m) {
                    loadButton
                    editorActions
                }
            }.controlSize(.regular)
        }.padding(RelayMetrics.Spacing.xxl)
            .frame(
                minWidth: RelayMetrics.Size.clipboardEditorMinWidth,
                idealWidth: RelayMetrics.Size.clipboardEditorIdealWidth,
                minHeight: RelayMetrics.Size.clipboardEditorMinHeight,
                idealHeight: RelayMetrics.Size.clipboardEditorIdealHeight
            )
            .onAppear { textFocused = item?.kind != .image }
            .staysWhenChanged(text)
    }

    @ViewBuilder private var loadButton: some View {
        if item?.kind != .image {
            HStack(spacing: RelayMetrics.Spacing.xs) {
                Button(L10n.render("Mac 복사 내용 불러오기"), action: loadMac).disabled(localBusy ?? busy)
                if let loadNote {
                    Text(loadNote).font(.caption).foregroundStyle(.secondary).fixedSize(
                        horizontal: false, vertical: true)
                }
            }
        }
    }

    private var editorActions: some View {
        HStack(spacing: RelayMetrics.Spacing.m) {
            Button(L10n.render("닫기"), action: close).relayCancelAction()
            Button(L10n.render("Mac에 복사"), action: copy).disabled(
                (localBusy ?? busy) || (item?.kind != .image && text.isEmpty))
            Button(L10n.render("폰으로 보내기"), action: send)
                .buttonStyle(RelayActionButtonStyle(prominent: true)).keyboardShortcut(.return, modifiers: .command)
                .disabled(
                    !canSend || busy
                        || (item?.kind != .image && (text.isEmpty || ClipboardEditorLimits.exceedsTransfer(text))))
        }
    }
}
