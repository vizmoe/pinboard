import AppKit

/// Metadata for one pinned item. The heavy payloads (RTF, PNG, annotations)
/// live as sibling files in the record's own directory, so a damaged record
/// can only break itself.
struct HistoryRecord: Codable, Identifiable, Equatable {
    var id: UUID
    var kind: PinKind
    var createdAt: Date
    var updatedAt: Date

    /// Full plain text for text records — used for search and the list preview.
    /// For Markdown records it is the raw source.
    var text: String?
    var imagePixelSize: CGSize?
    var hasAnnotations: Bool
    /// nil for records written before text modes existed (treated as rich text).
    var textMode: TextContentMode? = nil

    var preview: String {
        switch kind {
        case .text:
            let snippet = (text ?? "").replacingOccurrences(of: "\n", with: " ")
            return snippet.isEmpty ? "Empty Text" : String(snippet.prefix(120))
        case .image:
            return hasAnnotations ? "Annotated Image" : "Image"
        }
    }
}

/// Local, file-based pin history. One directory per record under
/// `Application Support/Pinboard/History`:
///
///     <uuid>/record.json        metadata (loaded eagerly)
///     <uuid>/content.rtf[d]     rich text payload (raw Markdown source for
///                               Markdown records, stored as plain text RTF)
///     <uuid>/image.png          original image pixels
///     <uuid>/annotations.json   editable annotation state
///
/// Records keep the *latest* edited state — `upsert` rewrites the payload in
/// place instead of appending copies, and `updatedAt` is what retention is
/// measured against.
final class HistoryStore {
    static let shared = HistoryStore()

    private enum PreparedPayload {
        case text(PinPayloadCodec.EncodedText, deferredImages: [DeferredImages.PersistedMetadata])
        case image(image: NSImage, annotationData: Data?, reuseExistingBaseImage: Bool)
    }

    let directory: URL
    private(set) var records: [HistoryRecord] = []
    private var recordRevisions: [UUID: UInt64] = [:]
    private var nextRevision: UInt64 = 1
    var onChange: (() -> Void)?
    var onReadError: ((Error) -> Void)?
    /// Injectable PNG encoder seam (defaults to `PinPayloadCodec.encodeImage`).
    var encodeImage: (NSImage) -> Data? = PinPayloadCodec.encodeImage
    /// Test hook invoked on `ioQueue` before committing an async staged record.
    var onAsyncStageReady: ((UUID) -> Void)?

    private let ioQueue = DispatchQueue(label: "com.pinboard.history-store.io", qos: .utility)
    private let tokenLock = NSLock()
    private var writeTokens: [UUID: UInt64] = [:]

    private let decoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }()

    init(directory: URL? = nil) {
        let base = directory ?? FileManager.default
            .urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Pinboard/History", isDirectory: true)
        self.directory = base
        load()
    }

    // MARK: - Reading

    private func load() {
        let fileManager = FileManager.default
        guard let ids = try? fileManager.contentsOfDirectory(atPath: directory.path) else {
            records = []
            recordRevisions = [:]
            return
        }
        records = ids.compactMap { name in
            if name.hasPrefix(".staging-") {
                try? fileManager.removeItem(at: directory.appendingPathComponent(name))
                return nil
            }
            guard let id = UUID(uuidString: name) else { return nil }
            let file = directory.appendingPathComponent(name).appendingPathComponent("record.json")
            guard let data = try? Data(contentsOf: file),
                  let record = try? decoder.decode(HistoryRecord.self, from: data),
                  record.id == id else {
                return nil // a corrupt record loses only itself
            }
            return record
        }.sorted { $0.updatedAt > $1.updatedAt }
        recordRevisions = [:]
        for record in records {
            recordRevisions[record.id] = bumpRevision()
        }
    }

    func record(id: UUID) -> HistoryRecord? {
        records.first { $0.id == id }
    }

    func revision(for id: UUID) -> UInt64? {
        recordRevisions[id]
    }

    /// Rebuilds the pin payload: content plus editable annotation data.
    func entry(id: UUID, reportError: Bool = true) -> PinContentState? {
        guard let record = record(id: id) else { return nil }
        let dir = recordDirectory(id)
        switch record.kind {
        case .text:
            let mode = record.textMode ?? .richText
            let rtfd = try? Data(contentsOf: dir.appendingPathComponent("content.rtfd"))
            let rtf = rtfd == nil ? (try? Data(contentsOf: dir.appendingPathComponent("content.rtf"))) : nil
            guard var text = PinPayloadCodec.decodeText(rtfd: rtfd, rtf: rtf, plainText: record.text) else {
                return nil
            }
            if let deferredData = try? Data(contentsOf: dir.appendingPathComponent("deferred-images.json")),
               let metadata = try? decoder.decode([DeferredImages.PersistedMetadata].self, from: deferredData) {
                text = DeferredImages.restorePersistedMetadata(metadata, into: text)
            }
            return PinContentState(content: .text(text), textMode: mode)
        case .image:
            do {
                let data = try Data(contentsOf: dir.appendingPathComponent("image.png"))
                guard let image = PinPayloadCodec.decodeImage(data) else {
                    throw SaveError.corruptPayload(.image)
                }
                let annotations = record.hasAnnotations
                    ? try Data(contentsOf: dir.appendingPathComponent("annotations.json")) : nil
                return PinContentState(content: .image(image), annotationData: annotations)
            } catch {
                NSLog("Pinboard history payload could not be read: %@", error.localizedDescription)
                if reportError { onReadError?(error) }
                return nil
            }
        }
    }

    func filtered(query: String) -> [HistoryRecord] {
        let needle = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !needle.isEmpty else { return records }
        return records.filter {
            ($0.text ?? "").localizedCaseInsensitiveContains(needle)
                || $0.preview.localizedCaseInsensitiveContains(needle)
        }
    }

    // MARK: - Writing

    /// Creates or replaces a record's payload synchronously. `createdAt` survives
    /// updates; `updatedAt` moves to now, which is what retention counts from. A
    /// failed save throws without publishing changes or destroying the previous
    /// payload.
    ///
    /// `textMode` describes text payloads. Omitting it keeps the record's
    /// existing mode, so a caller that does not care about modes never
    /// downgrades a Markdown record.
    @discardableResult
    func upsert(
        id: UUID = UUID(),
        content: PinContent,
        annotationData: Data? = nil,
        textMode: TextContentMode? = nil,
        reuseExistingBaseImage: Bool = false
    ) throws -> UUID {
        let (record, payload) = try prepareWrite(
            id: id,
            content: content,
            annotationData: annotationData,
            textMode: textMode,
            reuseExistingBaseImage: reuseExistingBaseImage
        )
        let token = advanceWriteToken(for: id)
        let imageEncoder = encodeImage
        let baseDirectory = directory
        try ioQueue.sync {
            _ = try Self.commitPreparedWrite(
                record: record,
                payload: payload,
                in: baseDirectory,
                encodeImage: imageEncoder,
                shouldCommit: { self.isWriteTokenCurrent(token, for: id) }
            )
        }
        publish(record)
        return id
    }

    /// Encodes and stages a record on the serial background I/O queue, then
    /// publishes metadata on the main thread if not superseded or cancelled.
    func upsertAsync(
        id: UUID = UUID(),
        content: PinContent,
        annotationData: Data? = nil,
        textMode: TextContentMode? = nil,
        reuseExistingBaseImage: Bool = false,
        completion: @escaping (Result<UUID, Error>, Bool) -> Void
    ) {
        let prepared: (HistoryRecord, PreparedPayload)
        do {
            prepared = try prepareWrite(
                id: id,
                content: content,
                annotationData: annotationData,
                textMode: textMode,
                reuseExistingBaseImage: reuseExistingBaseImage
            )
        } catch {
            completion(.failure(error), false)
            return
        }
        let (record, payload) = prepared
        let token = advanceWriteToken(for: id)
        let imageEncoder = encodeImage
        let stageHook = onAsyncStageReady
        let baseDirectory = directory
        ioQueue.async { [weak self] in
            guard let self else { return }
            let outcome: Result<Bool, Error> = Result {
                try Self.commitPreparedWrite(
                    record: record,
                    payload: payload,
                    in: baseDirectory,
                    encodeImage: imageEncoder,
                    beforeCommit: { stageHook?(id) },
                    shouldCommit: { self.isWriteTokenCurrent(token, for: id) }
                )
            }
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                guard self.isWriteTokenCurrent(token, for: id) else {
                    completion(.success(id), true)
                    return
                }
                switch outcome {
                case .success(let committed):
                    guard committed else {
                        completion(.success(id), true)
                        return
                    }
                    self.publish(record, beforeNotify: {
                        completion(.success(id), false)
                    })
                case .failure(let error):
                    completion(.failure(error), false)
                }
            }
        }
    }

    /// Invalidates any in-flight async writes for `id` without touching disk.
    func cancelPendingWrites(for id: UUID) {
        _ = advanceWriteToken(for: id)
    }

    /// Invalidates all in-flight async writes for this store.
    func cancelAllPendingWrites() {
        tokenLock.lock()
        for key in writeTokens.keys {
            writeTokens[key] = (writeTokens[key] ?? 0) &+ 1
        }
        tokenLock.unlock()
    }

    private func prepareWrite(
        id: UUID,
        content: PinContent,
        annotationData: Data?,
        textMode: TextContentMode?,
        reuseExistingBaseImage: Bool
    ) throws -> (HistoryRecord, PreparedPayload) {
        var record = record(id: id) ?? HistoryRecord(
            id: id, kind: content.kind, createdAt: Date(), updatedAt: Date(),
            text: nil, imagePixelSize: nil, hasAnnotations: false
        )
        record.updatedAt = Date()
        record.kind = content.kind

        switch content {
        case .text(let attributed):
            record.text = attributed.string
            record.textMode = textMode ?? record.textMode ?? .richText
            record.imagePixelSize = nil
            record.hasAnnotations = false
            guard let encoded = PinPayloadCodec.encodeText(attributed) else {
                throw SaveError.encodingFailed(.text)
            }
            let deferred = DeferredImages.extractPersistedMetadata(from: attributed)
            return (record, .text(encoded, deferredImages: deferred))
        case .image(let image):
            record.text = nil
            record.textMode = nil
            record.imagePixelSize = image.pixelSize
            record.hasAnnotations = annotationData != nil
            return (record, .image(
                image: image,
                annotationData: annotationData,
                reuseExistingBaseImage: reuseExistingBaseImage
            ))
        }
    }

    @discardableResult
    private static func commitPreparedWrite(
        record: HistoryRecord,
        payload: PreparedPayload,
        in directory: URL,
        encodeImage: (NSImage) -> Data?,
        beforeCommit: (() -> Void)? = nil,
        shouldCommit: () -> Bool
    ) throws -> Bool {
        guard shouldCommit() else { return false }
        let fileManager = FileManager.default
        let staged = directory.appendingPathComponent(".staging-\(UUID().uuidString)", isDirectory: true)
        try fileManager.createDirectory(at: staged, withIntermediateDirectories: true)
        defer { try? fileManager.removeItem(at: staged) }

        let destination = directory.appendingPathComponent(record.id.uuidString, isDirectory: true)
        switch payload {
        case .text(let encoded, let deferredImages):
            switch encoded {
            case .rtfd(let data): try data.write(to: staged.appendingPathComponent("content.rtfd"))
            case .rtf(let data): try data.write(to: staged.appendingPathComponent("content.rtf"))
            }
            if !deferredImages.isEmpty {
                let deferredData = try JSONEncoder().encode(deferredImages)
                try deferredData.write(to: staged.appendingPathComponent("deferred-images.json"))
            }
        case .image(let image, let annotationData, let reuseExistingBaseImage):
            let stagedImage = staged.appendingPathComponent("image.png")
            let existingImage = destination.appendingPathComponent("image.png")
            if reuseExistingBaseImage, fileManager.fileExists(atPath: existingImage.path) {
                do {
                    try fileManager.linkItem(at: existingImage, to: stagedImage)
                } catch {
                    try fileManager.copyItem(at: existingImage, to: stagedImage)
                }
            } else {
                guard let png = encodeImage(image) else { throw SaveError.encodingFailed(.image) }
                try png.write(to: stagedImage)
            }
            if let annotationData {
                try annotationData.write(to: staged.appendingPathComponent("annotations.json"))
            }
        }

        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        try encoder.encode(record).write(to: staged.appendingPathComponent("record.json"))

        beforeCommit?()
        guard shouldCommit() else { return false }

        // Commit the whole record on the same volume. Readers see either the
        // previous record or the complete replacement, never mixed payloads.
        if fileManager.fileExists(atPath: destination.path) {
            _ = try fileManager.replaceItemAt(destination, withItemAt: staged)
        } else {
            try fileManager.moveItem(at: staged, to: destination)
        }
        return true
    }

    private func publish(_ record: HistoryRecord, beforeNotify: (() -> Void)? = nil) {
        if let index = records.firstIndex(where: { $0.id == record.id }) {
            records[index] = record
        } else {
            records.append(record)
        }
        recordRevisions[record.id] = bumpRevision()
        records.sort { $0.updatedAt > $1.updatedAt }
        beforeNotify?()
        onChange?()
    }

    private func advanceWriteToken(for id: UUID) -> UInt64 {
        tokenLock.lock()
        let next = (writeTokens[id] ?? 0) &+ 1
        writeTokens[id] = next
        tokenLock.unlock()
        return next
    }

    private func isWriteTokenCurrent(_ token: UInt64, for id: UUID) -> Bool {
        tokenLock.lock()
        let current = writeTokens[id] == token
        tokenLock.unlock()
        return current
    }

    private enum SaveError: LocalizedError {
        case encodingFailed(PinKind)
        case corruptPayload(PinKind)

        var errorDescription: String? {
            switch self {
            case .encodingFailed(.text): return "The rich text could not be saved."
            case .encodingFailed(.image): return "The image could not be saved as PNG."
            case .corruptPayload(.text): return "The saved text could not be read."
            case .corruptPayload(.image): return "The saved image could not be read."
            }
        }
    }

    func delete(id: UUID) throws {
        try removeRecords { $0.id == id }
    }

    func clear(excluding liveIDs: Set<UUID> = []) throws {
        try removeRecords { !liveIDs.contains($0.id) }
    }

    /// Drops records untouched since `cutoff`. Records still attached to an
    /// open pin are always kept.
    func prune(olderThan cutoff: Date, excluding liveIDs: Set<UUID> = []) throws {
        try removeRecords { $0.updatedAt < cutoff && !liveIDs.contains($0.id) }
    }

    /// Publish only successful removals. A batch may partially succeed; failed
    /// records stay visible and the first error is reported after the batch.
    private func removeRecords(where shouldRemove: (HistoryRecord) -> Bool) throws {
        let targets = records.filter(shouldRemove).map(\.id)
        for id in targets { _ = advanceWriteToken(for: id) }
        var removed: Set<UUID> = []
        var firstError: Error?
        let baseDirectory = directory
        ioQueue.sync {
            let fileManager = FileManager.default
            for id in targets {
                let targetDir = baseDirectory.appendingPathComponent(id.uuidString, isDirectory: true)
                do {
                    try fileManager.removeItem(at: targetDir)
                    removed.insert(id)
                } catch let error as CocoaError where error.code == .fileNoSuchFile {
                    removed.insert(id)
                } catch {
                    if firstError == nil { firstError = error }
                }
            }
        }
        if !removed.isEmpty {
            records.removeAll { removed.contains($0.id) }
            for id in removed { recordRevisions.removeValue(forKey: id) }
            onChange?()
        }
        if let firstError { throw firstError }
    }

    private func bumpRevision() -> UInt64 {
        let value = nextRevision
        nextRevision &+= 1
        return value
    }

    private func recordDirectory(_ id: UUID) -> URL {
        directory.appendingPathComponent(id.uuidString, isDirectory: true)
    }
}
