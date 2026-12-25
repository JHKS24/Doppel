import AndroidRelayCore
import CoreGraphics
import CryptoKit
import Foundation
import ImageIO
import UniformTypeIdentifiers

enum HelperAttachmentKind: String, Codable, Sendable {
    case image
    case text
    case file
}

enum HelperAttachmentRedaction: String, Codable, Sendable {
    case appliedToText
    case unavailableForImage
    case unavailableForBinaryFile
}

enum HelperAttachmentAvailability: Equatable, Sendable {
    case ready
    case unavailable(code: String, reason: String)
}

struct HelperAttachmentPreview: Equatable, Sendable {
    let imageData: Data?
    let text: String?
}

struct HelperAttachmentDescriptor: Equatable, Sendable, Identifiable {
    let id: String
    let conversationID: String
    let turnID: String
    let name: String
    let kind: HelperAttachmentKind
    let sourceBytes: Int
    let preparedBytes: Int
    let pixelWidth: Int?
    let pixelHeight: Int?
    let preview: HelperAttachmentPreview
    let redaction: HelperAttachmentRedaction
    let availability: HelperAttachmentAvailability

    func withAvailability(_ value: HelperAttachmentAvailability) -> Self {
        .init(
            id: id, conversationID: conversationID, turnID: turnID, name: name, kind: kind,
            sourceBytes: sourceBytes, preparedBytes: preparedBytes, pixelWidth: pixelWidth,
            pixelHeight: pixelHeight, preview: preview, redaction: redaction, availability: value)
    }
}

enum HelperAttachmentPayload: Equatable, Sendable {
    case image(filename: String, mimeType: String, data: Data, width: Int, height: Int)
    case text(filename: String, text: String)
    case file(filename: String, mimeType: String, data: Data)
}

struct HelperAttachmentAddition: Sendable {
    let attachment: HelperAttachmentDescriptor
    let redactor: HelperRedactor
}

struct HelperAttachmentFailure: Error, Equatable, Sendable {
    let code: String
    let reason: String

    static let empty = Self(code: "attachment_empty", reason: "파일에 보낼 내용이 없어요.")
    static let unreadable = Self(code: "attachment_unreadable", reason: "파일을 읽지 못했어요.")
    static let unsupported = Self(code: "attachment_unsupported", reason: "이 파일 형식은 도우미에게 보낼 수 없어요.")
    static let invalidImage = Self(code: "attachment_invalid_image", reason: "이미지 파일을 읽지 못했어요.")
    static let imageTooLarge = Self(code: "attachment_image_too_large", reason: "이미지 크기가 너무 커요.")
    static let textTooLarge = Self(code: "attachment_text_too_large", reason: "텍스트 파일이 너무 커요.")
    static let fileTooLarge = Self(code: "attachment_file_too_large", reason: "파일이 너무 커요.")
    static let invalidText = Self(code: "attachment_invalid_text", reason: "UTF-8 텍스트 파일만 보낼 수 있어요.")
    static let turnTooLarge = Self(code: "attachment_turn_too_large", reason: "한 질문에 붙인 파일의 전체 크기가 너무 커요.")
    static let notFound = Self(code: "attachment_not_found", reason: "첨부 파일을 찾지 못했어요.")
    static let store = Self(code: "attachment_store_failed", reason: "첨부 파일을 저장하지 못했어요.")
    static let model = Self(code: "attachment_model_unsupported", reason: "선택한 모델은 사진이나 파일을 받을 수 없어요.")
    static let peer = Self(
        code: "attachment_peer_unsupported", reason: "연결된 Mac을 업데이트하거나 이 기기의 모델 경로를 선택해야 첨부를 보낼 수 있어요.")
}

enum HelperAttachmentSupport {
    static func availability(model: String) -> HelperAttachmentAvailability {
        do {
            try validate(model: model)
            return .ready
        } catch let failure as HelperAttachmentFailure {
            return .unavailable(code: failure.code, reason: failure.reason)
        } catch {
            return .unavailable(code: HelperAttachmentFailure.model.code, reason: HelperAttachmentFailure.model.reason)
        }
    }
    static func validate(model: String) throws {
        guard ["gpt-4o", "gpt-4.1", "gpt-5", "gpt-6"].contains(where: model.hasPrefix) else {
            throw HelperAttachmentFailure.model
        }
    }
}

enum HelperAttachmentReference {
    static let idKey = "_doppel_attachment_id"
    static let estimatedTokensKey = "_doppel_estimated_tokens"

    static func annotated(_ part: HelperJSON, id: String, estimatedTokens: Int64? = nil) -> HelperJSON {
        var result = part.setting(idKey, .string(id))
        if let estimatedTokens { result = result.setting(estimatedTokensKey, .int(estimatedTokens)) }
        return result
    }

    static func providerCopy(_ value: HelperJSON) -> HelperJSON {
        if let object = value.object {
            return .object(
                object.reduce(into: [:]) { result, entry in
                    guard entry.key != idKey, entry.key != estimatedTokensKey else { return }
                    result[entry.key] = providerCopy(entry.value)
                })
        }
        if let array = value.array { return .array(array.map(providerCopy)) }
        return value
    }

    static func redactedProviderInput(
        _ value: HelperJSON, redactor: inout HelperRedactor, known: [String: String] = [:]
    ) -> HelperJSON {
        func stripped(_ item: HelperJSON) -> HelperJSON {
            if let object = item.object {
                return .object(
                    object.reduce(into: [:]) { result, entry in
                        guard entry.key != idKey, entry.key != estimatedTokensKey else { return }
                        result[entry.key] = stripped(entry.value)
                    })
            }
            if let array = item.array { return .array(array.map(stripped)) }
            return item
        }
        return preservingIdentity(value, in: redactor.redactProviderInput(stripped(value), known: known))
    }

    static func preservingIdentity(_ original: HelperJSON, in masked: HelperJSON) -> HelperJSON {
        if let source = original.object, var result = masked.object {
            for key in [idKey, estimatedTokensKey] { if let value = source[key] { result[key] = value } }
            for (key, value) in source where key != idKey && key != estimatedTokensKey {
                if let redacted = result[key] { result[key] = preservingIdentity(value, in: redacted) }
            }
            return .object(result)
        }
        if let source = original.array, let result = masked.array, source.count == result.count {
            return .array(zip(source, result).map { preservingIdentity($0.0, in: $0.1) })
        }
        return masked
    }

    static func storageCopy(_ value: HelperJSON) -> HelperJSON {
        if let object = value.object, let id = object[idKey]?.string {
            var kept: [String: HelperJSON] = [
                "type": object["type"] ?? .string("input_file"),
                idKey: .string(id),
            ]
            for key in ["filename", "detail", estimatedTokensKey] {
                if let item = object[key] { kept[key] = item }
            }
            return .object(kept)
        }
        if let object = value.object { return .object(object.mapValues(storageCopy)) }
        if let array = value.array { return .array(array.map(storageCopy)) }
        return value
    }
}

struct HelperPreparedImage: Sendable {
    let data: Data
    let preview: Data
    let width: Int
    let height: Int
    let sourceWidth: Int
    let sourceHeight: Int
    let mimeType: String
    let filenameExtension: String
}

protocol HelperAttachmentImagePreparing: Sendable {
    func prepare(_ data: Data) throws -> HelperPreparedImage
}

struct HelperMacAttachmentImagePreparer: HelperAttachmentImagePreparing {
    static let maximumInputBytes = 32 * 1_024 * 1_024
    static let maximumSourceEdge = 30_000
    static let maximumSourcePixels = 120_000_000
    static let maximumOutputBytes = 4 * 1_024 * 1_024
    static let largestEdge = 2_048
    static let previewEdge = 256
    func prepare(_ data: Data) throws -> HelperPreparedImage {
        guard !data.isEmpty else { throw HelperAttachmentFailure.empty }
        guard data.count <= Self.maximumInputBytes else { throw HelperAttachmentFailure.fileTooLarge }
        guard
            let source = CGImageSourceCreateWithData(
                data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary),
            CGImageSourceGetCount(source) > 0,
            let sourceType = CGImageSourceGetType(source) as String?, UTType(sourceType)?.conforms(to: .image) == true,
            let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
            let width = (properties[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue,
            let height = (properties[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue,
            width > 0, height > 0
        else { throw HelperAttachmentFailure.invalidImage }
        guard width <= Self.maximumSourceEdge, height <= Self.maximumSourceEdge,
            Int64(width) * Int64(height) <= Int64(Self.maximumSourcePixels)
        else { throw HelperAttachmentFailure.imageTooLarge }

        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: Self.largestEdge,
        ]
        guard let oriented = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
            throw HelperAttachmentFailure.invalidImage
        }
        let candidates: [(Int, CGFloat)] = [
            (2_048, 0.88), (2_048, 0.78), (1_600, 0.82), (1_280, 0.80), (1_024, 0.78),
        ]
        var prepared: (Data, Int, Int)?
        for (edge, quality) in candidates {
            let encoded = try Self.jpeg(oriented, maximumEdge: edge, quality: quality)
            if encoded.0.count <= Self.maximumOutputBytes {
                prepared = encoded
                break
            }
        }
        guard let prepared else { throw HelperAttachmentFailure.imageTooLarge }
        let preview = try Self.jpeg(oriented, maximumEdge: Self.previewEdge, quality: 0.72).0
        return .init(
            data: prepared.0, preview: preview, width: prepared.1, height: prepared.2,
            sourceWidth: width, sourceHeight: height, mimeType: "image/jpeg", filenameExtension: "jpg")
    }

    private static func jpeg(_ image: CGImage, maximumEdge: Int, quality: CGFloat) throws -> (Data, Int, Int) {
        let scale = min(1, CGFloat(maximumEdge) / CGFloat(max(image.width, image.height)))
        let width = max(1, Int((CGFloat(image.width) * scale).rounded()))
        let height = max(1, Int((CGFloat(image.height) * scale).rounded()))
        guard let colorSpace = CGColorSpace(name: CGColorSpace.sRGB),
            let context = CGContext(
                data: nil, width: width, height: height, bitsPerComponent: 8,
                bytesPerRow: 0, space: colorSpace,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { throw HelperAttachmentFailure.invalidImage }
        context.setFillColor(CGColor(gray: 1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        context.interpolationQuality = .high
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        guard let rendered = context.makeImage() else { throw HelperAttachmentFailure.invalidImage }
        let output = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(output, "public.jpeg" as CFString, 1, nil) else {
            throw HelperAttachmentFailure.invalidImage
        }
        CGImageDestinationAddImage(
            destination, rendered,
            [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary)
        guard CGImageDestinationFinalize(destination), output.length > 0 else {
            throw HelperAttachmentFailure.invalidImage
        }
        return (output as Data, width, height)
    }
}

struct HelperAttachmentPolicy: Sendable {
    var maximumTextBytes = 40 * 1_024 * 1_024
    var maximumFileBytes = 40 * 1_024 * 1_024
    var maximumPreparedBytesPerTurn = 40 * 1_024 * 1_024

    static let textExtensions: Set<String> = [
        "asm", "astro", "awk", "bat", "c", "cc", "clj", "cljs", "cmake", "conf", "cpp", "cs", "css", "cxx", "dart",
        "def", "dic", "diff", "dockerfile",
        "eex", "el", "eml", "erb", "erl", "ex", "exs", "go", "gradle", "graphql", "groovy", "h", "hbs", "hcl", "hh",
        "hs", "htm", "html", "ics", "ifb", "in", "ini", "java", "js", "json", "json5", "jsx", "kt",
        "ksh", "kts", "less", "liquid", "list", "log", "lua", "markdown", "md", "mht", "mhtml", "mime", "mjs", "mm",
        "m", "mustache", "nws", "ndjson", "patch", "php", "pl", "properties", "proto", "ps1", "pug", "py", "r", "rb",
        "rst", "rs", "s", "sass", "scala", "scss", "sh", "sql", "srt", "swift", "tex", "text",
        "toml", "ts", "tsx", "twig", "txt", "vcf", "vtt", "xml", "yaml", "yml", "zsh", "csv", "tsv",
    ]
    static let binaryMIMETypes: [String: String] = [
        "pdf": "application/pdf", "doc": "application/msword", "dot": "application/msword",
        "docx": "application/vnd.openxmlformats-officedocument.wordprocessingml.document",
        "rtf": "application/rtf", "odt": "application/vnd.oasis.opendocument.text",
        "ppt": "application/vnd.ms-powerpoint", "pot": "application/vnd.ms-powerpoint",
        "ppa": "application/vnd.ms-powerpoint", "pps": "application/vnd.ms-powerpoint",
        "pwz": "application/vnd.ms-powerpoint", "wiz": "application/vnd.ms-powerpoint",
        "pptx": "application/vnd.openxmlformats-officedocument.presentationml.presentation",
        "xls": "application/vnd.ms-excel", "xla": "application/vnd.ms-excel",
        "xlb": "application/vnd.ms-excel", "xlc": "application/vnd.ms-excel",
        "xlm": "application/vnd.ms-excel", "xlt": "application/vnd.ms-excel", "xlw": "application/vnd.ms-excel",
        "xlsx": "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet",
        "iif": "application/x-iif", "pages": "application/vnd.apple.pages", "key": "application/vnd.apple.keynote",
    ]
}

actor HelperAttachmentStore {
    private struct Record: Codable {
        let id: String
        let conversationID: String
        let turnID: String
        let name: String
        let kind: HelperAttachmentKind
        let sourceBytes: Int
        let preparedBytes: Int
        let pixelWidth: Int?
        let pixelHeight: Int?
        let preparedWidth: Int?
        let preparedHeight: Int?
        let mimeType: String
        let payloadFilename: String
        let dataFilename: String
        let previewFilename: String?
        let previewText: String?
        let redaction: HelperAttachmentRedaction
        let estimatedTokens: Int64?
    }

    private let root: URL
    private let policy: HelperAttachmentPolicy
    private let imagePreparer: any HelperAttachmentImagePreparing
    private let makeID: @Sendable () -> String
    private let files = FileManager.default

    init(
        root: URL, policy: HelperAttachmentPolicy = .init(),
        imagePreparer: any HelperAttachmentImagePreparing = HelperMacAttachmentImagePreparer(),
        makeID: @escaping @Sendable () -> String = { UUID().uuidString.lowercased() }
    ) throws {
        self.root = root.appendingPathComponent("attachments", isDirectory: true)
        self.policy = policy
        self.imagePreparer = imagePreparer
        self.makeID = makeID
        try FileManager.default.createDirectory(
            at: self.root, withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700])
    }

    func addFile(
        _ url: URL, conversationID: String, turnID: String,
        redactor: HelperRedactor = .init()
    ) throws -> HelperAttachmentAddition {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey, .nameKey])
        guard values?.isRegularFile == true else { throw HelperAttachmentFailure.unreadable }
        let ceiling = max(policy.maximumFileBytes, HelperMacAttachmentImagePreparer.maximumInputBytes)
        if let size = values?.fileSize, size > ceiling { throw HelperAttachmentFailure.fileTooLarge }
        let data = try Self.boundedRead(url, maximum: ceiling)
        return try add(
            data: data, name: values?.name ?? url.lastPathComponent, mimeType: nil,
            conversationID: conversationID, turnID: turnID, redactor: redactor)
    }

    func addImageBytes(_ data: Data, name: String, conversationID: String, turnID: String) throws
        -> HelperAttachmentAddition
    {
        try add(
            data: data, name: name, mimeType: "image/unknown", conversationID: conversationID,
            turnID: turnID, redactor: .init(), forceImage: true)
    }

    func add(
        data: Data, name rawName: String, mimeType: String?, conversationID: String, turnID: String,
        redactor initialRedactor: HelperRedactor = .init(), forceImage: Bool = false
    ) throws -> HelperAttachmentAddition {
        guard !data.isEmpty else { throw HelperAttachmentFailure.empty }
        let name = Self.displayName(rawName)
        let ext = name.lowercased() == "dockerfile" ? "dockerfile" : (name as NSString).pathExtension.lowercased()
        var redactor = initialRedactor
        let kind = try Self.kind(data: data, extension: ext, mimeType: mimeType, forceImage: forceImage)
        let id = makeID()
        let directory = try conversationDirectory(conversationID, create: true)
        var record: Record
        var payload: Data
        var preview: Data?

        switch kind {
        case .image:
            let image = try imagePreparer.prepare(data)
            payload = image.data
            preview = image.preview
            let stem = (name as NSString).deletingPathExtension
            record = .init(
                id: id, conversationID: conversationID, turnID: turnID, name: name, kind: .image,
                sourceBytes: data.count, preparedBytes: payload.count,
                pixelWidth: image.sourceWidth, pixelHeight: image.sourceHeight,
                preparedWidth: image.width, preparedHeight: image.height,
                mimeType: image.mimeType, payloadFilename: Self.displayName(stem) + "." + image.filenameExtension,
                dataFilename: "\(id).bin", previewFilename: "\(id).preview", previewText: nil,
                redaction: .unavailableForImage, estimatedTokens: 3_000)
        case .text:
            guard data.count <= policy.maximumTextBytes else { throw HelperAttachmentFailure.textTooLarge }
            guard var text = String(data: data, encoding: .utf8), !text.contains("\0") else {
                throw HelperAttachmentFailure.invalidText
            }
            if text.hasPrefix("\u{feff}") { text.removeFirst() }
            guard !text.isEmpty else { throw HelperAttachmentFailure.empty }
            let masked = redactor.redact(text)
            payload = Data(masked.utf8)
            preview = nil
            record = .init(
                id: id, conversationID: conversationID, turnID: turnID, name: name, kind: .text,
                sourceBytes: data.count, preparedBytes: payload.count, pixelWidth: nil, pixelHeight: nil,
                preparedWidth: nil, preparedHeight: nil,
                mimeType: "text/plain; charset=utf-8", payloadFilename: name, dataFilename: "\(id).bin",
                previewFilename: nil, previewText: String(masked.prefix(600)), redaction: .appliedToText,
                estimatedTokens: nil)
        case .file:
            guard data.count <= policy.maximumFileBytes else { throw HelperAttachmentFailure.fileTooLarge }
            payload = data
            preview = nil
            let binaryMIME = Self.binaryMIME(data: data, extension: ext, supplied: mimeType)
            record = .init(
                id: id, conversationID: conversationID, turnID: turnID, name: name, kind: .file,
                sourceBytes: data.count, preparedBytes: data.count, pixelWidth: nil, pixelHeight: nil,
                preparedWidth: nil, preparedHeight: nil,
                mimeType: binaryMIME, payloadFilename: name, dataFilename: "\(id).bin",
                previewFilename: nil, previewText: nil, redaction: .unavailableForBinaryFile,
                estimatedTokens: Self.fileTokenEstimate(data: data, mimeType: binaryMIME))
        }

        var records = try loadRecords(conversationID)
        let turnRecords = records.filter { $0.turnID == turnID }
        guard turnRecords.reduce(payload.count, { $0 + $1.preparedBytes }) <= policy.maximumPreparedBytesPerTurn else {
            throw HelperAttachmentFailure.turnTooLarge
        }
        do {
            try payload.write(to: directory.appendingPathComponent(record.dataFilename), options: [.atomic])
            if let preview, let previewFilename = record.previewFilename {
                try preview.write(to: directory.appendingPathComponent(previewFilename), options: [.atomic])
            }
            records.append(record)
            try saveRecords(records, conversationID: conversationID)
        } catch {
            try? files.removeItem(at: directory.appendingPathComponent(record.dataFilename))
            if let previewFilename = record.previewFilename {
                try? files.removeItem(at: directory.appendingPathComponent(previewFilename))
            }
            throw HelperAttachmentFailure.store
        }
        return .init(attachment: try descriptor(record, directory: directory), redactor: redactor)
    }

    func textFilenames(conversationID: String, request: HelperJSON) throws -> [String: String] {
        let ids = Set(
            (request["input"].array ?? []).flatMap { $0["content"].array ?? [] }.compactMap {
                $0["type"].string == "input_text" ? $0[HelperAttachmentReference.idKey].string : nil
            })
        guard !ids.isEmpty else { return [:] }
        return try loadRecords(conversationID).reduce(into: [:]) { names, record in
            if record.kind == .text, ids.contains(record.id) { names[record.id] = record.payloadFilename }
        }
    }
    func list(conversationID: String, turnID: String? = nil) throws -> [HelperAttachmentDescriptor] {
        let directory = try conversationDirectory(conversationID, create: false)
        return try loadRecords(conversationID).filter { turnID == nil || $0.turnID == turnID }
            .map { try descriptor($0, directory: directory) }
    }

    func payload(conversationID: String, attachmentID: String) throws -> HelperAttachmentPayload {
        let directory = try conversationDirectory(conversationID, create: false)
        guard let record = try loadRecords(conversationID).first(where: { $0.id == attachmentID }) else {
            throw HelperAttachmentFailure.notFound
        }
        let data: Data
        do {
            data = try Data(contentsOf: directory.appendingPathComponent(record.dataFilename), options: [.mappedIfSafe])
        } catch { throw HelperAttachmentFailure.store }
        switch record.kind {
        case .image:
            return .image(
                filename: record.payloadFilename, mimeType: record.mimeType, data: data,
                width: record.preparedWidth ?? 0, height: record.preparedHeight ?? 0)
        case .text:
            guard let text = String(data: data, encoding: .utf8) else { throw HelperAttachmentFailure.store }
            return .text(filename: record.payloadFilename, text: text)
        case .file:
            return .file(filename: record.payloadFilename, mimeType: record.mimeType, data: data)
        }
    }

    func providerParts(conversationID: String, attachmentIDs: [String], model: String) throws -> [HelperJSON] {
        guard !attachmentIDs.isEmpty else { return [] }
        try HelperAttachmentSupport.validate(model: model)
        guard Set(attachmentIDs).count == attachmentIDs.count else { throw HelperAttachmentFailure.notFound }
        let records = try loadRecords(conversationID)
        return try attachmentIDs.map { id in
            guard let record = records.first(where: { $0.id == id }) else { throw HelperAttachmentFailure.notFound }
            switch try payload(conversationID: conversationID, attachmentID: id) {
            case .image(_, let mimeType, let data, _, _):
                return HelperAttachmentReference.annotated(
                    .object([
                        "type": .string("input_image"), "detail": .string("high"),
                        "image_url": .string("data:\(mimeType);base64,\(data.base64EncodedString())"),
                    ]), id: id, estimatedTokens: record.estimatedTokens ?? 3_000)
            case .text(let filename, let text):
                return HelperAttachmentReference.annotated(
                    .object([
                        "type": .string("input_text"),
                        "text": .string("Doppel attachment: \(filename)\n\(text)"),
                    ]), id: id)
            case .file(let filename, let mimeType, let data):
                var part = HelperJSON.object([
                    "type": .string("input_file"), "filename": .string(filename),
                    "file_data": .string("data:\(mimeType);base64,\(data.base64EncodedString())"),
                ])
                if mimeType == "application/pdf" { part = part.setting("detail", .string("high")) }
                return HelperAttachmentReference.annotated(
                    part, id: id,
                    estimatedTokens: record.estimatedTokens ?? Self.fileTokenEstimate(data: data, mimeType: mimeType))
            }
        }
    }

    func remove(conversationID: String, attachmentID: String) throws {
        let directory = try conversationDirectory(conversationID, create: false)
        var records = try loadRecords(conversationID)
        guard let index = records.firstIndex(where: { $0.id == attachmentID }) else {
            throw HelperAttachmentFailure.notFound
        }
        let record = records.remove(at: index)
        do {
            try saveRecords(records, conversationID: conversationID)
            try removeFiles(for: [record], directory: directory)
        } catch { throw HelperAttachmentFailure.store }
    }

    func deleteTurn(conversationID: String, turnID: String) throws {
        let directory = try conversationDirectory(conversationID, create: false)
        let all = try loadRecords(conversationID)
        let removed = all.filter { $0.turnID == turnID }
        guard !removed.isEmpty else { return }
        do {
            try saveRecords(all.filter { $0.turnID != turnID }, conversationID: conversationID)
            try removeFiles(for: removed, directory: directory)
        } catch { throw HelperAttachmentFailure.store }
    }

    func deleteConversation(_ conversationID: String) throws {
        let directory = root.appendingPathComponent(Self.conversationKey(conversationID), isDirectory: true)
        do { if files.fileExists(atPath: directory.path) { try files.removeItem(at: directory) } } catch {
            throw HelperAttachmentFailure.store
        }
    }

    func pruneOrphans(retaining references: [String: Set<String>?]) throws {
        let retained = Dictionary(uniqueKeysWithValues: references.map { (Self.conversationKey($0.key), $0.value) })
        do {
            for url in try files.contentsOfDirectory(
                at: root, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles])
            where (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true {
                guard let attachmentIDs = retained[url.lastPathComponent] ?? [] else { continue }
                if attachmentIDs.isEmpty {
                    try files.removeItem(at: url)
                    continue
                }
                let manifest = url.appendingPathComponent("manifest.json")
                guard files.fileExists(atPath: manifest.path) else {
                    try files.removeItem(at: url)
                    continue
                }
                guard let records = try? JSONDecoder().decode([Record].self, from: Data(contentsOf: manifest)) else {
                    continue
                }
                let kept = records.filter { attachmentIDs.contains($0.id) }
                if kept.count != records.count {
                    let data = try JSONEncoder().encode(kept)
                    try data.write(to: manifest, options: [.atomic])
                }
                let referenced = Set(
                    kept.flatMap { record in
                        [record.dataFilename] + (record.previewFilename.map { [$0] } ?? [])
                    } + ["manifest.json"])
                for item in try files.contentsOfDirectory(
                    at: url, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])
                where !referenced.contains(item.lastPathComponent) {
                    try files.removeItem(at: item)
                }
            }
        } catch { throw HelperAttachmentFailure.store }
    }

    private func removeFiles(for records: [Record], directory: URL) throws {
        for record in records {
            let urls =
                [directory.appendingPathComponent(record.dataFilename)]
                + (record.previewFilename.map { [directory.appendingPathComponent($0)] } ?? [])
            for url in urls where files.fileExists(atPath: url.path) { try files.removeItem(at: url) }
        }
    }

    private func descriptor(_ record: Record, directory: URL) throws -> HelperAttachmentDescriptor {
        let previewData: Data?
        if let filename = record.previewFilename {
            do { previewData = try Data(contentsOf: directory.appendingPathComponent(filename)) } catch {
                throw HelperAttachmentFailure.store
            }
        } else {
            previewData = nil
        }
        return .init(
            id: record.id, conversationID: record.conversationID, turnID: record.turnID, name: record.name,
            kind: record.kind, sourceBytes: record.sourceBytes, preparedBytes: record.preparedBytes,
            pixelWidth: record.pixelWidth, pixelHeight: record.pixelHeight,
            preview: .init(imageData: previewData, text: record.previewText), redaction: record.redaction,
            availability: .ready)
    }

    private func loadRecords(_ conversationID: String) throws -> [Record] {
        let directory = root.appendingPathComponent(Self.conversationKey(conversationID), isDirectory: true)
        let manifest = directory.appendingPathComponent("manifest.json")
        guard files.fileExists(atPath: manifest.path) else { return [] }
        do { return try JSONDecoder().decode([Record].self, from: Data(contentsOf: manifest)) } catch {
            throw HelperAttachmentFailure.store
        }
    }

    private func saveRecords(_ records: [Record], conversationID: String) throws {
        let directory = try conversationDirectory(conversationID, create: true)
        let data = try JSONEncoder().encode(records)
        try data.write(to: directory.appendingPathComponent("manifest.json"), options: [.atomic])
    }

    private func conversationDirectory(_ conversationID: String, create: Bool) throws -> URL {
        let directory = root.appendingPathComponent(Self.conversationKey(conversationID), isDirectory: true)
        if create {
            do {
                try files.createDirectory(
                    at: directory, withIntermediateDirectories: true,
                    attributes: [.posixPermissions: 0o700])
            } catch { throw HelperAttachmentFailure.store }
        }
        return directory
    }

    private static func boundedRead(_ url: URL, maximum: Int) throws -> Data {
        do {
            let handle = try FileHandle(forReadingFrom: url)
            defer { try? handle.close() }
            var data = Data()
            while data.count <= maximum {
                let count = min(64 * 1_024, maximum + 1 - data.count)
                guard count > 0, let chunk = try handle.read(upToCount: count), !chunk.isEmpty else { break }
                data.append(chunk)
            }
            guard data.count <= maximum else { throw HelperAttachmentFailure.fileTooLarge }
            return data
        } catch let failure as HelperAttachmentFailure { throw failure } catch {
            throw HelperAttachmentFailure.unreadable
        }
    }

    private static func kind(data: Data, extension ext: String, mimeType: String?, forceImage: Bool) throws
        -> HelperAttachmentKind
    {
        if forceImage { return .image }
        if HelperAttachmentPolicy.textExtensions.contains(ext) || mimeType?.hasPrefix("text/") == true
            || mimeType == "application/json"
        {
            return .text
        }
        let bytes = [UInt8](data.prefix(16))
        let imageMagic =
            bytes.starts(with: [0x89, 0x50, 0x4e, 0x47]) || bytes.starts(with: [0xff, 0xd8, 0xff])
            || data.prefix(6) == Data("GIF87a".utf8) || data.prefix(6) == Data("GIF89a".utf8)
            || (data.count >= 12 && data.prefix(4) == Data("RIFF".utf8)
                && data.dropFirst(8).prefix(4) == Data("WEBP".utf8))
            || (bytes.count >= 12 && bytes[0] == 0 && bytes[4..<8].elementsEqual("ftyp".utf8)
                && ["heic", "heix", "hevc", "hevx", "mif1", "msf1"].contains(
                    String(decoding: bytes[8..<12], as: UTF8.self)))
        let imageExt = ["png", "jpg", "jpeg", "heic", "heif", "webp", "gif", "tif", "tiff"].contains(ext)
        if imageMagic || imageExt || mimeType?.hasPrefix("image/") == true { return .image }
        if data.prefix(5) == Data("%PDF-".utf8) { return .file }
        if ext == "pdf" || mimeType == "application/pdf" { throw HelperAttachmentFailure.unsupported }
        if HelperAttachmentPolicy.binaryMIMETypes[ext] != nil { return .file }
        throw HelperAttachmentFailure.unsupported
    }

    private static func binaryMIME(data: Data, extension ext: String, supplied: String?) -> String {
        if data.prefix(5) == Data("%PDF-".utf8) { return "application/pdf" }
        return HelperAttachmentPolicy.binaryMIMETypes[ext] ?? supplied ?? "application/octet-stream"
    }

    private static func fileTokenEstimate(data: Data, mimeType: String) -> Int64 {
        if mimeType == "application/pdf" {
            let text = String(data: data, encoding: .isoLatin1) ?? ""
            let pages =
                (try? NSRegularExpression(pattern: #"/Type\s*/Page(?!s)\b"#)
                    .numberOfMatches(in: text, range: NSRange(text.startIndex..., in: text))) ?? 0
            let counts =
                (try? NSRegularExpression(pattern: #"/Count\s+([0-9]+)"#)
                    .matches(in: text, range: NSRange(text.startIndex..., in: text)).compactMap { match -> Int? in
                        guard let range = Range(match.range(at: 1), in: text) else { return nil }
                        return Int(text[range])
                    }.max()) ?? 0
            let pageTokens = Int64(min(10_000, max(1, max(pages, counts)))) * 3_000
            return pageTokens + min(131_072, max(1_024, Int64((data.count + 3) / 4)))
        }
        return min(131_072, max(1_024, Int64((data.count + 3) / 4)))
    }

    private static func displayName(_ raw: String) -> String {
        let cleaned = raw.unicodeScalars.filter { !CharacterSet.controlCharacters.contains($0) && $0.value != 0x202e }
            .map { "/\\:".unicodeScalars.contains($0) ? "_" : String($0) }
            .joined().trimmingCharacters(in: .whitespacesAndNewlines)
        let name = cleaned.isEmpty ? "attachment" : cleaned
        let ext = (name as NSString).pathExtension
        let tail = (1...12).contains(ext.utf8.count) ? "." + ext : ""
        var stem = name.dropLast(tail.count)
        while stem.utf8.count + tail.utf8.count > 180 { stem.removeLast() }
        return stem + tail
    }

    private static func conversationKey(_ conversationID: String) -> String {
        SHA256.hash(data: Data(conversationID.utf8)).map { String(format: "%02x", $0) }.joined()
    }
}
