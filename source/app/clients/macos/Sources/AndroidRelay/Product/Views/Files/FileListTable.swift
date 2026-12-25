import AndroidRelayCore
import AppKit
import SwiftUI

struct FileListTable<Rows: View>: View {
    enum Source { case files, phonePhotos, savedPhotos }
    let width: CGFloat
    let source: Source
    let columnSort: FileBrowserSort?
    let descending: Bool
    let selectSort: (FileBrowserSort) -> Void
    @ViewBuilder let rows: (FileListColumns) -> Rows
    @AppStorage("fileList.nameEnd") private var nameEnd = 0.46
    @AppStorage("fileList.dateEnd") private var dateEnd = 0.71
    @AppStorage("fileList.sizeShare") private var sizeShare = 0.13
    @State private var columnDrag: (column: FileBrowserSort, origin: FileListColumns, current: FileListColumns)?

    var body: some View {
        let widths =
            columnDrag?.current
            ?? FileListColumns(
                width: width, nameEnd: nameEnd,
                dateEnd: dateEnd, sizeShare: sizeShare)
        VStack(spacing: 0) {
            columns(widths)
            rows(widths)
        }
    }

    private func title(_ sort: FileBrowserSort) -> String {
        source == .savedPhotos && sort == .modified ? L10n.render("저장 날짜") : sort.title
    }

    private func columns(_ widths: FileListColumns) -> some View {
        HStack(spacing: 0) {
            column(.name).padding(
                .leading, (source == .files ? RelayMetrics.Size.iconMedium : 32) + RelayMetrics.Spacing.m
            )
            .frame(width: widths.name, alignment: .leading)
            boundary(after: .name, widths: widths)
            column(.modified).frame(width: widths.modified, alignment: .leading)
            boundary(after: .modified, widths: widths)
            if widths.showsKind {
                column(.kind).frame(width: widths.kind, alignment: .leading)
                boundary(after: .kind, widths: widths)
            }
            column(.size).frame(width: widths.size, alignment: .trailing)
        }
        .lineLimit(1).font(.callout.weight(.medium)).foregroundStyle(.secondary).buttonStyle(.plain)
        .frame(maxWidth: .infinity, minHeight: 34)
        .background(Color.primary.opacity(0.07))
    }

    private func boundary(after column: FileBrowserSort, widths: FileListColumns) -> some View {
        Rectangle().fill(columnDrag?.column == column ? Color.accentColor : Color(nsColor: .separatorColor))
            .frame(width: 1, height: 16).frame(width: RelayMetrics.Spacing.l, height: 28)
            .contentShape(Rectangle()).onHover { inside in
                if inside { NSCursor.resizeLeftRight.push() } else { NSCursor.pop() }
            }
            .gesture(
                DragGesture(minimumDistance: 1, coordinateSpace: .global)
                    .onChanged { value in
                        let origin = columnDrag?.origin ?? widths
                        var updated = origin
                        updated.resize(after: column, translation: value.translation.width)
                        columnDrag = (column, origin, updated)
                    }.onEnded { _ in
                        if let result = columnDrag?.current { keep(result) }
                        columnDrag = nil
                    }
            )
            .focusable(interactions: .activate)
            .onKeyPress(keys: [.leftArrow, .rightArrow]) { press in
                step(after: column, wider: press.key == .rightArrow, widths: widths)
                return .handled
            }
            .accessibilityLabel(L10n.render("\(title(column)) 열 너비"))
            .accessibilityAdjustableAction { step(after: column, wider: $0 == .increment, widths: widths) }
    }

    private func step(after column: FileBrowserSort, wider: Bool, widths: FileListColumns) {
        var updated = widths
        updated.resize(after: column, translation: wider ? RelayMetrics.Spacing.xxl : -RelayMetrics.Spacing.xxl)
        keep(updated)
    }

    private func keep(_ result: FileListColumns) {
        guard result.available > 0 else { return }
        nameEnd = result.name / result.available
        if result.showsKind { dateEnd = (result.name + result.modified) / result.available }
        sizeShare = result.size / result.available
    }

    @ViewBuilder private func column(_ sort: FileBrowserSort) -> some View {
        if source != .files && sort.photoSort == nil {
            Text(title(sort))
        } else {
            Button {
                selectSort(sort)
            } label: {
                HStack(spacing: RelayMetrics.Spacing.xs) {
                    Text(title(sort))
                    if columnSort == sort {
                        Image(systemName: descending ? "chevron.down" : "chevron.up").font(.caption2)
                    }
                }
            }.help(title(sort))
                .accessibilityValue(columnSort != sort ? "" : descending ? L10n.render("내림차순") : L10n.render("오름차순"))
        }
    }
}
