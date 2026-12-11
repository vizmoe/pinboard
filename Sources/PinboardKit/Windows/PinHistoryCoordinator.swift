import Foundation

/// Coordinates live pin windows with `HistoryStore`: launch adoption, debounced
/// async upserts, revision-tracked dirty state, flush-on-close/terminate, user
/// deletion detachment, re-pinning, and retention pruning.
final class PinHistoryCoordinator {
    var historyStore: HistoryStore? {
        didSet {
            oldValue?.cancelAllPendingWrites()
            cancelAllPendingWrites()
            persistedBaseImageIDs.removeAll()
            historyStore?.onReadError = { [weak self] error in self?.onHistoryError?(error) }
            adoptRecordlessPins()
        }
    }

    var onHistoryError: ((Error) -> Void)?
    var writeDelay: TimeInterval = 2.0

    private let pinsProvider: () -> [PinWindowController]
    private let preferences: Preferences
    private var pendingWrites: [UUID: DispatchWorkItem] = [:]
    private var persistedBaseImageIDs: Set<UUID> = []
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
        _ = writeSynchronously(for: controller)
        pruneIfDue()
    }

    func scheduleWrite(for controller: PinWindowController) {
        guard case .tracked(let id, _) = controller.historyState, historyStore != nil else { return }
        controller.bumpHistoryRevision()
        controller.markHistoryDirty(true)
        enqueueDebouncedWrite(for: controller, recordID: id)
    }

    @discardableResult
    func flush(for controller: PinWindowController) -> Result<Void, Error> {
        guard let id = controller.historyRecordID else { return .success(()) }
        pendingWrites.removeValue(forKey: id)?.cancel()
        return writeSynchronously(for: controller)
    }

    func finishClosing(_ controller: PinWindowController) -> Result<Void, Error> {
        let outcome = flush(for: controller)
        if case .success = outcome {
            if let id = controller.historyRecordID {
                pendingWrites.removeValue(forKey: id)?.cancel()
                persistedBaseImageIDs.remove(id)
            }
            controller.markHistoryDirty(false)
        }
        return outcome
    }

    func discardPendingWrites(for controller: PinWindowController) {
        if let id = controller.historyRecordID {
            pendingWrites.removeValue(forKey: id)?.cancel()
            historyStore?.cancelPendingWrites(for: id)
            persistedBaseImageIDs.remove(id)
        }
        controller.markHistoryDirty(false)
    }

    @discardableResult
    func flushAll() -> [(controller: PinWindowController, error: Error)] {
        var failures: [(PinWindowController, Error)] = []
        for controller in pinsProvider() {
            controller.endEditing()
            if case .failure(let error) = flush(for: controller) {
                failures.append((controller, error))
            }
        }
        return failures
    }

    func detachRecord(_ id: UUID) {
        pendingWrites.removeValue(forKey: id)?.cancel()
        historyStore?.cancelPendingWrites(for: id)
        persistedBaseImageIDs.remove(id)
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

    private func enqueueDebouncedWrite(for controller: PinWindowController, recordID id: UUID) {
        pendingWrites[id]?.cancel()
        let item = DispatchWorkItem { [weak self, weak controller] in
            guard let self, let controller else { return }
            self.pendingWrites.removeValue(forKey: id)
            self.writeAsynchronously(for: controller)
        }
        pendingWrites[id] = item
        DispatchQueue.main.asyncAfter(deadline: .now() + writeDelay, execute: item)
    }

    private func writeAsynchronously(for controller: PinWindowController) {
        guard case .tracked(let id, isDirty: true) = controller.historyState,
              let store = historyStore else { return }
        let capturedRevision = controller.historyRevision
        let state = controller.contentView.captureState()
        let reuseBaseImage = state.content.kind == .image && persistedBaseImageIDs.contains(id)
        store.upsertAsync(
            id: id,
            content: state.content,
            annotationData: state.annotationData,
            textMode: state.textMode,
            reuseExistingBaseImage: reuseBaseImage
        ) { [weak self, weak controller, weak store] result, cancelled in
            guard let self, let controller, let store,
                  self.historyStore === store,
                  controller.historyRecordID == id,
                  !cancelled else { return }
            switch result {
            case .success:
                if state.content.kind == .image {
                    self.persistedBaseImageIDs.insert(id)
                }
                if controller.historyRevision == capturedRevision {
                    controller.markHistoryDirty(false)
                } else {
                    controller.markHistoryDirty(true)
                    if self.pendingWrites[id] == nil {
                        self.enqueueDebouncedWrite(for: controller, recordID: id)
                    }
                }
            case .failure(let error):
                controller.markHistoryDirty(true)
                self.onHistoryError?(error)
            }
        }
    }

    @discardableResult
    private func writeSynchronously(for controller: PinWindowController) -> Result<Void, Error> {
        guard case .tracked(let id, isDirty: true) = controller.historyState,
              let store = historyStore else { return .success(()) }
        let capturedRevision = controller.historyRevision
        let state = controller.contentView.captureState()
        let reuseBaseImage = state.content.kind == .image && persistedBaseImageIDs.contains(id)
        do {
            try store.upsert(
                id: id,
                content: state.content,
                annotationData: state.annotationData,
                textMode: state.textMode,
                reuseExistingBaseImage: reuseBaseImage
            )
            if state.content.kind == .image {
                persistedBaseImageIDs.insert(id)
            }
            if controller.historyRevision == capturedRevision {
                controller.markHistoryDirty(false)
            }
            return .success(())
        } catch {
            controller.markHistoryDirty(true)
            onHistoryError?(error)
            return .failure(error)
        }
    }
}
