import Foundation

@MainActor
final class ModelLifecycle {
    enum Phase {
        case idle
        case loading(ModelSpec)
        case downloading(
            ModelSpec,
            file: String,
            done: Int64,
            total: Int64,
            stage: ModelDownloadStage
        )
        case failed(ModelSpec, String)
    }

    typealias MakeTranscriber = (ModelSpec) -> MLXTranscriber
    typealias WarmUp = (MLXTranscriber) async throws -> Void
    typealias PersistActivation = @MainActor (String) -> Void

    typealias AdmissionCompleted = @MainActor (String) -> Void
    private struct SelectionTicket: Equatable {
        let id: String
        let generation: UInt64
    }

    private struct ActiveModel {
        let model: ModelSpec
        let transcriber: MLXTranscriber
    }

    private struct DownloadAttempt {
        let token: UUID
        let task: Task<Void, Never>
    }

    private let launchModel: ModelSpec
    private var pendingLaunchTranscriber: MLXTranscriber?
    private let downloadRegistry: ModelDownloadRegistry
    private let makeTranscriber: MakeTranscriber
    private let warmUp: WarmUp
    private let persistActivation: PersistActivation
    private let admissionCompleted: AdmissionCompleted

    private var selectedModel: ModelSpec
    private var selection: SelectionTicket
    private var active: ActiveModel?
    private var downloads: [String: ModelMenuSnapshot.Download] = [:]
    private var readyModelIDs: Set<String>
    private var failures: [String: String] = [:]
    private var attempts: [String: DownloadAttempt] = [:]
    private var runtimeActivationEnabled = false

    var onSnapshot: ((ModelMenuSnapshot) -> Void)? {
        didSet { onSnapshot?(snapshot) }
    }
    var onPhase: ((Phase) -> Void)? {
        didSet { onPhase?(phase) }
    }

    private(set) var phase: Phase = .idle {
        didSet { onPhase?(phase) }
    }

    var snapshot: ModelMenuSnapshot {
        ModelMenuSnapshot(
            selectedModelID: selection.id,
            activeModelID: active?.model.id,
            downloads: downloads,
            readyModelIDs: readyModelIDs,
            failures: failures
        )
    }

    var activeTranscriber: MLXTranscriber? {
        active?.transcriber
    }

    init(
        launchModel: ModelSpec,
        launchTranscriber: MLXTranscriber,
        readyModelIDs: Set<String>,
        downloadRegistry: ModelDownloadRegistry,
        makeTranscriber: @escaping MakeTranscriber = {
            MLXTranscriber(model: $0)
        },
        warmUp: @escaping WarmUp = { try await $0.warmUp() },
        persistActivation: @escaping PersistActivation = { id in
            UserDefaults.standard.set(id, forKey: "modelID")
        },
        admissionCompleted: @escaping AdmissionCompleted = { _ in }
    ) {
        self.launchModel = launchModel
        self.pendingLaunchTranscriber = launchTranscriber
        self.readyModelIDs = readyModelIDs
        self.downloadRegistry = downloadRegistry
        self.makeTranscriber = makeTranscriber
        self.warmUp = warmUp
        self.persistActivation = persistActivation
        self.admissionCompleted = admissionCompleted
        self.selectedModel = launchModel
        self.selection = SelectionTicket(
            id: launchModel.id,
            generation: 0
        )
        startAttempt(for: launchModel, showPlaceholder: true)
    }

    func select(_ model: ModelSpec) {
        if selection.id == model.id, failures[model.id] == nil {
            return
        }
        failures.removeValue(forKey: model.id)
        selection = SelectionTicket(
            id: model.id,
            generation: selection.generation &+ 1
        )
        selectedModel = model
        if active?.model.id == model.id {
            downloads.removeValue(forKey: model.id)
            publish()
            if runtimeActivationEnabled {
                phase = .idle
            }
            return
        }
        if attempts[model.id] == nil,
            !MLXModelStore.isDownloaded(model) {
            downloads[model.id] = .init(
                file: "model",
                completedBytes: 0,
                totalBytes: 0
            )
        }
        publish()
        startAttempt(
            for: model,
            showPlaceholder: !runtimeActivationEnabled
        )
        guard runtimeActivationEnabled else { return }
        phase = .loading(model)
        admit(selection, model: model)
    }

    func prepareInitialActivation() async throws {
        startAttempt(for: launchModel, showPlaceholder: true)
        if let attempt = attempts[launchModel.id] {
            await attempt.task.value
        }
        if let message = failures[launchModel.id] {
            throw InitialActivationError.acquisitionFailed(message)
        }
        guard let launchTranscriber = pendingLaunchTranscriber else {
            return
        }
        try await warmUp(launchTranscriber)
        active = ActiveModel(
            model: launchModel,
            transcriber: launchTranscriber
        )
        pendingLaunchTranscriber = nil
        downloads.removeValue(forKey: launchModel.id)
        failures.removeValue(forKey: launchModel.id)
        readyModelIDs.insert(launchModel.id)
        publish()
    }

    func enableRuntimeActivation() {
        guard !runtimeActivationEnabled else { return }
        runtimeActivationEnabled = true
        guard selection.id != active?.model.id else {
            phase = .idle
            return
        }
        let ticket = selection
        let model = selectedModel
        if failures[model.id] != nil {
            failures.removeValue(forKey: model.id)
            attempts.removeValue(forKey: model.id)
            startAttempt(for: model, showPlaceholder: true)
        }
        phase = .loading(model)
        admit(ticket, model: model)
    }

    private func startAttempt(
        for model: ModelSpec,
        showPlaceholder: Bool
    ) {
        guard attempts[model.id] == nil else { return }
        // An attempt means the weights are being (re)fetched: drop stale
        // readiness so progress rows render instead of a silent "Ready".
        readyModelIDs.remove(model.id)
        if showPlaceholder {
            downloads[model.id] = .init(
                file: "model",
                completedBytes: 0,
                totalBytes: 0
            )
            publish()
        }
        let token = UUID()
        let registry = downloadRegistry
        let task = Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                try await registry.ensureDownloaded(
                    model,
                    onProgress: { [weak self] id, done, total, stage in
                        guard let self else { return }
                        Task { @MainActor in
                            self.handleProgress(
                                id: id,
                                token: token,
                                done: done,
                                total: total,
                                stage: stage
                            )
                        }
                    }
                )
                handleDownloadSuccess(model, token: token)
            } catch {
                handleDownloadFailure(
                    model,
                    token: token,
                    error: error
                )
            }
        }
        attempts[model.id] = DownloadAttempt(token: token, task: task)
    }

    private func handleProgress(
        id: String,
        token: UUID,
        done: Int64,
        total: Int64,
        stage: ModelDownloadStage
    ) {
        guard attempts[id]?.token == token,
            active?.model.id != id,
            !readyModelIDs.contains(id),
            failures[id] == nil
        else { return }
        downloads[id] = .init(
            file: "model",
            completedBytes: done,
            totalBytes: total,
            stage: stage
        )
        publish()
        guard runtimeActivationEnabled,
            selection.id == id,
            let model = Registry.find(id)
        else { return }
        phase = .downloading(
            model,
            file: "model",
            done: done,
            total: total,
            stage: stage
        )
    }

    private func handleDownloadSuccess(
        _ model: ModelSpec,
        token: UUID
    ) {
        guard attempts[model.id]?.token == token else { return }
        downloads.removeValue(forKey: model.id)
        failures.removeValue(forKey: model.id)
        readyModelIDs.insert(model.id)
        publish()
    }

    private func handleDownloadFailure(
        _ model: ModelSpec,
        token: UUID,
        error: Error
    ) {
        guard attempts[model.id]?.token == token else { return }
        attempts.removeValue(forKey: model.id)
        downloads.removeValue(forKey: model.id)
        let message = MLXModelStore.failureDescription(for: error)
        failures[model.id] = message
        publish()
        guard runtimeActivationEnabled,
            selection.id == model.id
        else { return }
        phase = .failed(model, message)
    }

    private func admit(_ ticket: SelectionTicket, model: ModelSpec) {
        startAttempt(for: model, showPlaceholder: false)
        guard let attempt = attempts[model.id] else { return }
        Task { @MainActor [weak self] in
            await attempt.task.value
            guard let self else { return }
            defer { self.admissionCompleted(model.id) }
            guard self.isCurrent(ticket),
                self.failures[model.id] == nil
            else { return }
            let transcriber = self.makeTranscriber(model)
            do {
                try await self.warmUp(transcriber)
            } catch {
                guard self.isCurrent(ticket) else { return }
                let message = MLXModelStore.failureDescription(for: error)
                self.failures[model.id] = message
                self.downloads.removeValue(forKey: model.id)
                self.publish()
                self.phase = .failed(model, message)
                return
            }
            guard self.isCurrent(ticket) else { return }
            self.active = ActiveModel(
                model: model,
                transcriber: transcriber
            )
            self.downloads.removeValue(forKey: model.id)
            self.failures.removeValue(forKey: model.id)
            self.readyModelIDs.insert(model.id)
            self.persistActivation(model.id)
            self.publish()
            self.phase = .idle
            Log.notice(.model, "⇄ model: \(model.id)")
        }
    }

    private func isCurrent(_ ticket: SelectionTicket) -> Bool {
        runtimeActivationEnabled && selection == ticket
    }

    private func publish() {
        onSnapshot?(snapshot)
    }
}

private enum InitialActivationError: LocalizedError {
    case acquisitionFailed(String)

    var errorDescription: String? {
        switch self {
        case .acquisitionFailed(let message):
            message
        }
    }
}
