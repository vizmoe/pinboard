import AppKit

/// Pure filesystem I/O helpers for `HistoryStore`: atomic staging commits,
/// directory validation, and corrupt/orphan record scanning.
enum HistoryStoreIO {
    enum PreparedPayload {
        case text(PinPayloadCodec.EncodedText, deferredImages: [DeferredImages.PersistedMetadata])
        case image(image: NSImage, annotationData: Data?, reuseExistingBaseImage: Bool)
    }

    enum StoreError: LocalizedError {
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

    static func isOwnedRecordDirectory(_ url: URL) -> Bool {
        guard let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey]) else {
            return false
        }
        return values.isDirectory == true && values.isSymbolicLink != true
    }

    @discardableResult
    static func commitPreparedWrite(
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
                guard let png = encodeImage(image) else { throw StoreError.encodingFailed(.image) }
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

    struct OrphanDirectory {
        let id: UUID
        let url: URL
    }

    static func orphanRecordDirectories(
        in directory: URL,
        knownValidIDs: Set<UUID>,
        trackedCorruptIDs: [UUID],
        excluding liveIDs: Set<UUID>,
        olderThan cutoff: Date?
    ) -> [OrphanDirectory] {
        var onDiskByID: [UUID: URL] = [:]
        if let entries = try? FileManager.default.contentsOfDirectory(atPath: directory.path) {
            for name in entries {
                guard let id = UUID(uuidString: name) else { continue }
                let itemURL = directory.appendingPathComponent(name, isDirectory: true)
                if isOwnedRecordDirectory(itemURL) {
                    onDiskByID[id] = itemURL
                }
            }
        }
        let trackedSet = Set(trackedCorruptIDs)
        let candidateIDs = trackedSet.union(onDiskByID.keys)
        var results: [OrphanDirectory] = []
        for id in candidateIDs where !knownValidIDs.contains(id) && !liveIDs.contains(id) {
            if let itemURL = onDiskByID[id] {
                if let cutoff {
                    let mtime = (try? itemURL.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
                    guard let mtime, mtime < cutoff else { continue }
                }
                results.append(OrphanDirectory(id: id, url: itemURL))
            } else if trackedSet.contains(id) {
                // Tracked corrupt directory was already removed externally; include so
                // removeRecords purges the stale corruptRecords entry on `.fileNoSuchFile`.
                results.append(OrphanDirectory(
                    id: id,
                    url: directory.appendingPathComponent(id.uuidString, isDirectory: true)
                ))
            }
        }
        return results
    }
}
