import Foundation

/// Coordinates live pin windows with `HistoryStore`: launch adoption, debounced
/// upserts, flush-on-close/terminate, user deletion detachment, re-pinning, and retention pruning.
final class PinHistoryCoordinator {
    var historyStore: HistoryStore? {
        didSet {
            cancelAllPendingWrites()
            historyStore?.onReadError = { [weak self] error in self?.onHistoryError?(error) }
            adoptRecordlessPins()
        }
    }

    var onHistoryError: ((Error) -> Void)?
    var writeDelay: TimeInterval = 2.0

    private let pinsProvider: () -> [PinWindowController]
    private let preferences: Preferences
    private var pendingWrites: [UUID: DispatchWorkItem] = [:]
    private var lastPrune: Date = .distantPast

    init(pins: @escaping () -> [PinWindowController], preferences: Preferences = .shared) {
        self.pinsProvider = pins
        self.preferences = preferences
    }

    var liveRecordIDs: Set<UUID> {
        Set(pinsProvider().compactMap(\.historyRecordID))
    }

    func register(_ controller: PinWindowController) {
        guard historyStore != nil else { return }
        controller.markHistoryTracked(id: UUID(), isDirty: true)
        write(for: controller)
        pruneIfDue()
    }

    func scheduleWrite(for controller: PinWindowController) {
        guard case .tracked(let id, _) = controller.historyState, historyStore != nil else { return }
        controller.markHistoryDirty(true)
        pendingWrites[id]?.cancel()
        let item = DispatchWorkItem { [weak self, weak controller] in
            guard let self, let controller else { return }
            self.pendingWrites.removeValue(forKey: id)
            self.write(for: controller)
        }
        pendingWrites[id] = item
        DispatchQueue.main.asyncAfter(deadline: .now() + writeDelay, execute: item)
    }

    func flush(for controller: PinWindowController) {
        guard let id = controller.historyRecordID else { return }
        pendingWrites.removeValue(forKey: id)?.cancel()
        write(for: controller)
    }

    func finishClosing(_ controller: PinWindowController) {
        flush(for: controller)
        if let id = controller.historyRecordID {
            pendingWrites.removeValue(forKey: id)?.cancel()
        }
        controller.markHistoryDirty(false)
    }

    func flushAll() {
        for controller in pinsProvider() {
            controller.endEditing()
            flush(for: controller)
        }
    }

    func detachRecord(_ id: UUID) {
        pendingWrites.removeValue(forKey: id)?.cancel()
        for controller in pinsProvider() where controller.historyRecordID == id {
            controller.detachHistory()
        }
    }

    func repin(
        recordID: UUID,
        createPin: (PinContent, Data?, TextContentMode?) throws -> PinWindowController
    ) -> PinWindowController? {
        guard let entry = historyStore?.entry(id: recordID) else { return nil }
        do {
            return try createPin(entry.content, entry.annotationData, entry.textMode)
        } catch {
            onHistoryError?(error)
            return nil
        }
    }

    func pruneIfDue(force: Bool = false) {
        guard let store = historyStore else { return }
        guard force || Date().timeIntervalSince(lastPrune) > 3600 else { return }
        guard let cutoff = preferences.historyRetentionCutoff else {
            lastPrune = Date()
            return
        }
        do {
            try store.prune(olderThan: cutoff, excluding: liveRecordIDs)
            lastPrune = Date()
        } catch {
            onHistoryError?(error)
        }
    }

    private func adoptRecordlessPins() {
        guard historyStore != nil else { return }
        for controller in pinsProvider() where controller.historyState == .unregistered {
            register(controller)
        }
    }

    private func cancelAllPendingWrites() {
        pendingWrites.values.forEach { $0.cancel() }
        pendingWrites.removeAll()
    }

    private func write(for controller: PinWindowController) {
        guard case .tracked(let id, isDirty: true) = controller.historyState,
              let store = historyStore else { return }
        controller.markHistoryDirty(false)
        let state = controller.contentView.captureState()
        do {
            try store.upsert(
                id: id,
                content: state.content,
                annotationData: state.annotationData,
                textMode: state.textMode
            )
        } catch {
            controller.markHistoryDirty(true)
            onHistoryError?(error)
        }
    }
}
