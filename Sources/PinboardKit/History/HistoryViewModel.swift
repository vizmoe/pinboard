import AppKit

/// History actions shared by the menu bar list and detail page.
/// Renders annotated images headlessly via `ImageCompositor` without creating
/// `ImagePinView` instances.
final class HistoryViewModel {
    let store: HistoryStore
    let manager: PinWindowManager

    private let pasteboard: NSPasteboard
    private let thumbnailCache = NSCache<NSUUID, NSImage>()
    var onChange: (() -> Void)?
    var records: [HistoryRecord] { store.records }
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
        store.onChange = { [weak self] in
            guard let self else { return }
            self.thumbnailCache.removeAllObjects()
            if let selection = self.selection, self.store.record(id: selection) == nil { self.selection = nil }
            self.onChange?()
        }
    }

    func record(for id: HistoryRecord.ID?) -> HistoryRecord? {
        records.first { $0.id == id }
    }

    func rowThumbnail(for id: HistoryRecord.ID) -> NSImage? {
        let key = id as NSUUID
        if let cached = thumbnailCache.object(forKey: key) { return cached }
        guard let image = store.image(id: id) else { return nil }
        thumbnailCache.setObject(image, forKey: key)
        return image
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
        if maxSize == nil, state.annotationData == nil { return image }
        let payload = try state.annotationData.map(AnnotationStore.decode)
        return ImageCompositor.renderImage(image, payload: payload, fitting: maxSize)
    }

    func delete(_ id: HistoryRecord.ID) {
        do {
            try store.delete(id: id)
            thumbnailCache.removeObject(forKey: id as NSUUID)
            manager.detachHistoryRecord(id)
            if selection == id { selection = nil }
        } catch {
            manager.onHistoryError?(error)
        }
    }

    func clearAll() {
        do {
            try store.clear(excluding: manager.liveHistoryRecordIDs)
            thumbnailCache.removeAllObjects()
        } catch {
            manager.onHistoryError?(error)
        }
        if let selection, self.store.record(id: selection) == nil { self.selection = nil }
    }

    func detail(for record: HistoryRecord) -> PinContentState? {
        store.entry(id: record.id)
    }
}
