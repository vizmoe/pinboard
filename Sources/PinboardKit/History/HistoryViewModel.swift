import AppKit

/// History actions shared by the menu bar list and detail page.
/// Renders annotated images headlessly via `ImageCompositor` without creating
/// `ImagePinView` instances.
final class HistoryViewModel {
    static let rowThumbnailMaxSize = CGSize(width: 280, height: 176)

    let store: HistoryStore
    let manager: PinWindowManager

    private let pasteboard: NSPasteboard
    private let thumbnailCache = NSCache<NSString, NSImage>()
    private var cachedThumbnailKeys: [UUID: (revision: UInt64, keys: Set<NSString>)] = [:]
    var onChange: (() -> Void)?
    var records: [HistoryRecord] { store.records }
    var corruptRecordCount: Int { store.corruptRecords.count }
    var hasClearableHistory: Bool { !records.isEmpty || !store.corruptRecords.isEmpty }
    var searchText = ""
    var selection: HistoryRecord.ID?

    var filtered: [HistoryRecord] { store.filtered(query: searchText) }

    init(
        store: HistoryStore = .shared,
        manager: PinWindowManager = .shared,
        pasteboard: NSPasteboard = .general
    ) {
        self.store = store
        self.manager = manager
        self.pasteboard = pasteboard
        thumbnailCache.countLimit = 80
        thumbnailCache.totalCostLimit = 16 * 1024 * 1024
        store.onChange = { [weak self] in
            guard let self else { return }
            self.reconcileThumbnailCache()
            if let selection = self.selection, self.store.record(id: selection) == nil { self.selection = nil }
            self.onChange?()
        }
    }

    func record(for id: HistoryRecord.ID?) -> HistoryRecord? {
        records.first { $0.id == id }
    }

    func rowThumbnail(for id: HistoryRecord.ID) -> NSImage? {
        guard let revision = store.revision(for: id) else { return nil }
        let appearance = NSAppearance.currentDrawing().name.rawValue
        let key = "\(id.uuidString):\(revision):\(appearance)" as NSString
        if let cached = thumbnailCache.object(forKey: key) { return cached }
        guard let entry = store.entry(id: id, reportError: false) else { return nil }
        guard let thumbnail = try? renderedImage(from: entry, fitting: Self.rowThumbnailMaxSize) else {
            return nil
        }
        let pixelSize = thumbnail.pixelSize
        let cost = max(1, Int(pixelSize.width * pixelSize.height * 4))
        thumbnailCache.setObject(thumbnail, forKey: key, cost: cost)
        if var existing = cachedThumbnailKeys[id], existing.revision == revision {
            existing.keys.insert(key)
            cachedThumbnailKeys[id] = existing
        } else {
            evictCachedThumbnails(for: id)
            cachedThumbnailKeys[id] = (revision: revision, keys: [key])
        }
        return thumbnail
    }

    func pinAgain(_ id: HistoryRecord.ID) {
        manager.repin(recordID: id)
    }

    func copy(_ id: HistoryRecord.ID) {
        guard let entry = store.entry(id: id) else { return }
        switch entry.content {
        case .text(let attributed):
            pasteboard.clearContents()
            if entry.textMode == .markdown || entry.textMode == .plainText {
                pasteboard.setString(attributed.string, forType: .string)
            } else {
                pasteboard.writeObjects([attributed])
            }
        case .image:
            let output: NSImage
            do {
                guard let rendered = try renderedImage(from: entry) else { return }
                output = rendered
            } catch {
                manager.onHistoryError?(error)
                return
            }
            pasteboard.clearContents()
            pasteboard.writeObjects([output])
        }
    }

    func renderedImage(from state: PinContentState, fitting maxSize: CGSize? = nil) throws -> NSImage? {
        guard case .image(let image) = state.content else { return nil }
        let payload = try state.annotationData.map(AnnotationStore.decode)
        return try ImageCompositor.renderImage(image, payload: payload, fitting: maxSize)
    }

    func delete(_ id: HistoryRecord.ID) {
        do {
            try store.delete(id: id)
            evictCachedThumbnails(for: id)
            manager.detachHistoryRecord(id)
            if selection == id { selection = nil }
        } catch {
            manager.onHistoryError?(error)
        }
    }

    func clearAll() {
        do {
            try store.clear(excluding: manager.liveHistoryRecordIDs)
            reconcileThumbnailCache()
        } catch {
            manager.onHistoryError?(error)
        }
        if let selection, self.store.record(id: selection) == nil { self.selection = nil }
    }

    func detail(for record: HistoryRecord) -> PinContentState? {
        store.entry(id: record.id)
    }

    private func reconcileThumbnailCache() {
        for (id, entry) in cachedThumbnailKeys {
            if store.revision(for: id) != entry.revision {
                evictCachedThumbnails(for: id)
            }
        }
    }

    private func evictCachedThumbnails(for id: UUID) {
        guard let removed = cachedThumbnailKeys.removeValue(forKey: id) else { return }
        for key in removed.keys {
            thumbnailCache.removeObject(forKey: key)
        }
    }
}
