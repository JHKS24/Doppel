import AndroidRelayCore
import AppKit
import PhotosUI
import SwiftUI
import UniformTypeIdentifiers

extension HelperWords {
    static func attachmentKind(_ kind: HelperAttachmentItem.Kind) -> String {
        switch kind {
        case .image: return L10n.render("사진|item")
        case .text: return L10n.render("텍스트 파일")
        case .file: return L10n.render("파일|item")
        }
    }

    @MainActor static func bytes(_ count: Int) -> String { RelayFormat.byteCount(Int64(count)) }

    static func pixels(_ item: HelperAttachmentItem) -> String? {
        guard let width = item.pixelWidth, let height = item.pixelHeight else { return nil }
        return "\(width)×\(height)"
    }

    @MainActor static func attachmentLine(_ item: HelperAttachmentItem) -> String { bytes(item.preparedBytes) }

    @MainActor static func attachmentSizes(_ item: HelperAttachmentItem) -> String {
        let source = bytes(item.sourceBytes)
        let prepared = bytes(item.preparedBytes)
        return source == prepared ? source : L10n.render("원본 \(source), 보낼 크기 \(prepared)")
    }

    static func attachmentMasking(_ item: HelperAttachmentItem) -> String {
        switch item.masking {
        case .masked: return L10n.render("질문처럼 개인 정보를 가려서 보내요")
        case .imageAsIs: return L10n.render("사진 속 내용은 가리지 못해요")
        case .fileAsIs: return L10n.render("파일 속 내용은 가리지 못해요")
        }
    }

    @MainActor static func attachmentHelp(_ item: HelperAttachmentItem) -> String {
        var lines = [
            item.name,
            [attachmentKind(item.kind), pixels(item), attachmentSizes(item)].compactMap { $0 }.joined(separator: ", "),
            attachmentMasking(item),
        ]
        if let blocked = item.blocked { lines.append(blocked.reason) }
        return lines.joined(separator: "\n")
    }

    static func attachmentProblem(_ problem: HelperAttachmentProblem) -> String {
        problem.name.map { L10n.render("\($0): \(problem.reason)") } ?? problem.reason
    }

    static func sentAttachmentName(_ attachment: HelperEngineMapping.SentAttachment) -> String {
        attachment.name ?? attachmentKind(attachment.kind)
    }

    static func earlierAttachments(photos: Int, files: Int) -> String? {
        switch (photos, files) {
        case (0, 0): return nil
        case (_, 0): return L10n.render("앞선 질문의 사진 \(photos)장도 함께 보내요")
        case (0, _): return L10n.render("앞선 질문의 파일 \(files)개도 함께 보내요")
        default: return L10n.render("앞선 질문의 사진 \(photos)장과 파일 \(files)개도 함께 보내요")
        }
    }

    static func imageName(_ base: String, number: Int?, extension ext: String) -> String {
        (number.map { "\(base) \($0)" } ?? base) + "." + ext
    }
}

struct HelperAttachmentThumbnail: View {
    let item: HelperAttachmentItem
    let size: CGFloat
    @State private var image: NSImage?

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: RelayMetrics.Radius.small, style: .continuous).fill(HelperLook.fill2)
            if let image {
                Image(nsImage: image).resizable().scaledToFill()
            } else {
                Image(systemName: Self.symbol(item.kind)).font(.system(size: size * 0.45)).foregroundStyle(.secondary)
            }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: RelayMetrics.Radius.small, style: .continuous))
        .accessibilityHidden(true)
        .task(id: item.id) { image = item.thumbnail.flatMap(NSImage.init(data:)) }
    }

    static func symbol(_ kind: HelperAttachmentItem.Kind) -> String {
        switch kind {
        case .image: return "photo"
        case .text: return "doc.text"
        case .file: return "doc"
        }
    }
}

struct HelperAttachmentTile: View {
    let item: HelperAttachmentItem
    let removable: Bool
    let remove: () -> Void

    var body: some View {
        HStack(spacing: RelayMetrics.Spacing.m) {
            HelperAttachmentThumbnail(item: item, size: 28)
            VStack(alignment: .leading, spacing: 0) {
                Text(item.name).lineLimit(1).truncationMode(.middle)
                Text(HelperWords.attachmentLine(item)).foregroundStyle(.secondary).lineLimit(1).monospacedDigit()
            }
            .font(HelperLook.caption)
            Button(action: remove) {
                Image(systemName: "xmark").font(.system(size: RelayMetrics.Size.symbolTiny, weight: .bold))
                    .foregroundStyle(.secondary)
                    .frame(width: 16, height: 16).contentShape(Circle())
            }
            .buttonStyle(.plain)
            .help(L10n.render("빼기"))
            .accessibilityLabel(L10n.render("\(item.name) 빼기"))
            .disabled(!removable)
        }
        .padding(.leading, RelayMetrics.Spacing.xs).padding(.trailing, RelayMetrics.Spacing.m)
        .frame(height: 36)
        .frame(maxWidth: 176, alignment: .leading)
        .background(HelperLook.fill2, in: RoundedRectangle(cornerRadius: RelayMetrics.Radius.medium))
        .overlay {
            if item.blocked != nil {
                RoundedRectangle(cornerRadius: RelayMetrics.Radius.medium).strokeBorder(
                    RelayStatusColor.warning, lineWidth: 1)
            }
        }
        .help(HelperWords.attachmentHelp(item))
        .accessibilityElement(children: .combine)
    }
}

struct HelperAttachmentStrip: View {
    @ObservedObject var model: HelperScreenModel

    var body: some View {
        ScrollsWhenTall(maximum: HelperLook.attachmentRoom) {
            VStack(alignment: .leading, spacing: RelayMetrics.Spacing.m) {
                if !model.attachments.isEmpty || model.attachmentsAdding > 0 {
                    HelperFlowLayout(spacing: RelayMetrics.Spacing.m) {
                        ForEach(model.attachments) { item in
                            HelperAttachmentTile(item: item, removable: !model.isWorking) {
                                model.actions?.removeAttachment(item.id)
                            }
                        }
                        ForEach(0..<model.attachmentsAdding, id: \.self) { _ in adding }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                ForEach(blockedReasons, id: \.code) { blocked in
                    line(blocked.reason, help: blocked.code)
                }
                ForEach(Array(model.attachmentProblems.enumerated()), id: \.offset) { _, problem in
                    line(HelperWords.attachmentProblem(problem), help: problem.code)
                }
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(L10n.render("함께 보내는 사진과 파일"))
    }

    private var blockedReasons: [HelperAttachmentItem.Blocked] {
        var seen = Set<String>()
        return model.attachments.compactMap(\.blocked).filter { seen.insert($0.code).inserted }
    }

    private var adding: some View {
        HStack(spacing: RelayMetrics.Spacing.m) {
            ProgressView().controlSize(.small).frame(width: 28, height: 28)
            Text(L10n.render("넣는 중")).font(HelperLook.caption).foregroundStyle(.secondary)
        }
        .padding(.leading, RelayMetrics.Spacing.xs).padding(.trailing, RelayMetrics.Spacing.l)
        .frame(height: 36)
        .background(HelperLook.fill2, in: RoundedRectangle(cornerRadius: RelayMetrics.Radius.medium))
    }

    private func line(_ text: String, help: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: RelayMetrics.Spacing.xs) {
            Image(systemName: "exclamationmark.triangle").foregroundStyle(RelayStatusColor.warning).accessibilityHidden(
                true)
            Text(text).fixedSize(horizontal: false, vertical: true)
        }
        .font(HelperLook.caption)
        .help(help)
    }
}

struct HelperTurnAttachments: View {
    let items: [HelperAttachmentItem]

    var body: some View {
        HStack(spacing: 0) {
            Spacer(minLength: 128)
            HelperFlowLayout(spacing: RelayMetrics.Spacing.xs, trailing: true) {
                ForEach(items) { item in
                    HStack(spacing: RelayMetrics.Spacing.xs) {
                        HelperAttachmentThumbnail(item: item, size: 20)
                        Text(item.name).font(HelperLook.caption).foregroundStyle(.secondary).lineLimit(1)
                            .truncationMode(.middle)
                    }
                    .padding(.leading, RelayMetrics.Spacing.xxs).padding(.trailing, RelayMetrics.Spacing.m)
                    .frame(height: 24)
                    .frame(maxWidth: 160, alignment: .leading)
                    .background(HelperLook.fill, in: RoundedRectangle(cornerRadius: RelayMetrics.Radius.medium))
                    .help(HelperWords.attachmentHelp(item))
                }
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(L10n.render("함께 보낸 것: \(items.map(\.name).joined(separator: ", "))"))
    }
}

struct HelperAttachmentList: View {
    let items: [HelperAttachmentItem]

    var body: some View {
        VStack(alignment: .leading, spacing: RelayMetrics.Spacing.l) {
            ForEach(items) { item in
                HStack(alignment: .top, spacing: RelayMetrics.Spacing.l) {
                    HelperAttachmentThumbnail(item: item, size: 48)
                    VStack(alignment: .leading, spacing: RelayMetrics.Spacing.xxs) {
                        Text(item.name).fontWeight(.semibold).lineLimit(2).truncationMode(.middle)
                        Text(
                            [
                                HelperWords.attachmentKind(item.kind), HelperWords.pixels(item),
                                HelperWords.attachmentSizes(item),
                            ]
                            .compactMap { $0 }.joined(separator: ", ")
                        )
                        .font(HelperLook.caption).foregroundStyle(.secondary).monospacedDigit()
                        if item.kind == .image, max(item.pixelWidth ?? 0, item.pixelHeight ?? 0) > 2048 {
                            Text(L10n.render("긴 변 2,048 px로 줄여서 보내요")).font(HelperLook.caption).foregroundStyle(
                                .secondary)
                        }
                        Text(HelperWords.attachmentMasking(item)).font(HelperLook.caption).foregroundStyle(.secondary)
                        if let excerpt = item.excerpt, !excerpt.isEmpty {
                            HelperMaskedTextView(text: .parse(excerpt)).font(HelperLook.mono).lineLimit(6)
                                .padding(.vertical, RelayMetrics.Spacing.m).padding(.horizontal, RelayMetrics.Spacing.m)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .background(
                                    HelperLook.fill, in: RoundedRectangle(cornerRadius: RelayMetrics.Radius.medium)
                                )
                                .padding(.top, RelayMetrics.Spacing.xs)
                        }
                        if let blocked = item.blocked {
                            HStack(alignment: .firstTextBaseline, spacing: RelayMetrics.Spacing.xs) {
                                Image(systemName: "exclamationmark.triangle").foregroundStyle(RelayStatusColor.warning)
                                    .accessibilityHidden(true)
                                Text(blocked.reason).fixedSize(horizontal: false, vertical: true)
                            }
                            .font(HelperLook.caption).help(blocked.code)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .accessibilityElement(children: .combine)
            }
        }
    }
}

struct HelperAttachButton: View {
    let actions: HelperScreenActions?
    @State private var choosingPhotos = false
    @State private var choosingFiles = false
    @State private var photos: [PhotosPickerItem] = []

    var body: some View {
        Menu {
            Button(L10n.render("사진 보관함에서 고르기")) { choosingPhotos = true }
            Button(L10n.render("파일 고르기")) { choosingFiles = true }
        } label: {
            Image(systemName: "paperclip").font(.system(size: RelayMetrics.Size.symbolSmall, weight: .medium))
                .foregroundStyle(.secondary)
                .frame(width: 28, height: 28).contentShape(Circle())
        }
        .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
        .help(L10n.render("사진이나 파일 넣기"))
        .accessibilityLabel(L10n.render("사진이나 파일 넣기"))
        .photosPicker(
            isPresented: $choosingPhotos, selection: $photos, maxSelectionCount: 10, selectionBehavior: .ordered,
            matching: .images, preferredItemEncoding: .current
        )
        .fileImporter(isPresented: $choosingFiles, allowedContentTypes: [.data], allowsMultipleSelection: true) {
            result in
            if case .success(let urls) = result { actions?.addAttachments(urls.map { url in .file { url } }) }
        }
        .onChange(of: photos) { _, items in
            guard !items.isEmpty else { return }
            photos = []
            actions?.addAttachments(HelperAttachmentIntake.photoSources(items))
        }
    }
}

@MainActor enum HelperAttachmentIntake {
    nonisolated static let directImageTypes: [(UTType, String)] = [
        (.png, "png"), (.jpeg, "jpg"), (.heic, "heic"), (.heif, "heif"),
        (.webP, "webp"), (.gif, "gif"), (.tiff, "tiff"),
    ]

    static func imageFormat(_ types: [UTType]) -> (type: UTType, ext: String)? {
        for (direct, ext) in directImageTypes {
            if let type = types.first(where: { $0.conforms(to: direct) }) { return (type, ext) }
        }
        let images = types.filter { $0.conforms(to: .image) }
        return (images.first { $0 != .image } ?? images.first).map { ($0, $0.preferredFilenameExtension ?? "png") }
    }

    static func photoSources(_ items: [PhotosPickerItem]) -> [HelperAttachmentSource] {
        let base = L10n.render("사진|item")
        return items.enumerated().map { index, item in
            let ext = imageFormat(item.supportedContentTypes)?.ext ?? "png"
            return .image(name: HelperWords.imageName(base, number: items.count > 1 ? index + 1 : nil, extension: ext))
            {
                guard let data = try await item.loadTransferable(type: Data.self) else {
                    throw HelperAttachmentFailure.unreadable
                }
                return data
            }
        }
    }

    static func isPaste(_ event: NSEvent) -> Bool {
        guard event.modifierFlags.intersection([.command, .shift, .control, .option]) == .command else { return false }
        let key = event.charactersIgnoringModifiers?.lowercased()
        return key == "v" || (event.keyCode == 9 && !(key?.first?.isASCII ?? false))
    }

    static func paste(_ board: NSPasteboard, into actions: HelperScreenActions) -> Bool {
        let urls =
            (board.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL]) ?? []
        if !urls.isEmpty {
            actions.addAttachments(urls.map { url in .file { url } })
            return true
        }
        guard board.string(forType: .string) == nil, let image = pastedImage(board) else { return false }
        actions.addAttachments([.image(name: image.name) { image.data }])
        return true
    }

    private static func pastedImage(_ board: NSPasteboard) -> (data: Data, name: String)? {
        let base = L10n.render("붙여넣은 이미지")
        for (type, ext) in directImageTypes {
            if let data = board.data(forType: NSPasteboard.PasteboardType(type.identifier)) {
                return (data, HelperWords.imageName(base, number: nil, extension: ext))
            }
        }
        return nil
    }

    static func drop(_ providers: [NSItemProvider]) -> Bool {
        guard let actions = HelperScreenModel.shared.actions else { return false }
        let sources = providers.compactMap { provider -> HelperAttachmentSource? in
            let file = provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier)
            let image = imageFormat(provider.registeredTypeIdentifiers.compactMap(UTType.init))
            guard let type = file ? UTType.fileURL : image?.type else { return nil }
            let (read, sink) = AsyncStream.makeStream(of: Data.self)
            _ = provider.loadDataRepresentation(forTypeIdentifier: type.identifier) { data, _ in
                if let data { sink.yield(data) }
                sink.finish()
            }
            let load: @Sendable () async throws -> Data = {
                for await bytes in read { return bytes }
                throw HelperAttachmentFailure.unreadable
            }
            if file {
                return .file {
                    guard let url = URL(dataRepresentation: try await load(), relativeTo: nil), url.isFileURL else {
                        throw HelperAttachmentFailure.unreadable
                    }
                    return url
                }
            }
            let name = HelperWords.imageName(L10n.render("끌어 온 이미지"), number: nil, extension: image?.ext ?? "png")
            return .image(name: name, load: load)
        }
        guard !sources.isEmpty else { return false }
        actions.addAttachments(sources)
        return true
    }
}
