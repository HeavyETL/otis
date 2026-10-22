import Foundation

private enum ModelDownloadRegistryError: Error {
    case conflictingRevision(id: String, requested: String, existing: String)
}

/// Owns shared acquisition operations without retaining loaded models.
actor ModelDownloadRegistry {
    typealias Progress =
        @Sendable (String, Int64, Int64, ModelDownloadStage) -> Void
    typealias Download =
        @Sendable (ModelSpec, MLXModelStore.DownloadProgress?) async throws ->
        Void
    typealias ArtifactDownload =
        @Sendable (ModelArtifact, MLXModelStore.DownloadProgress?) async throws
        -> Void
    private final class ProgressRelay: @unchecked Sendable {
        private let lock = NSLock()
        private var subscribers: [Progress] = []

        func add(_ subscriber: @escaping Progress) {
            lock.lock()
            subscribers.append(subscriber)
            lock.unlock()
        }

        func publish(
            id: String, done: Int64, total: Int64,
            stage: ModelDownloadStage
        ) {
            lock.lock()
            let current = subscribers
            lock.unlock()
            for subscriber in current { subscriber(id, done, total, stage) }
        }
    }

    private final class AggregateProgress: @unchecked Sendable {
        private let lock = NSLock()
        private let id: String
        private let relay: ProgressRelay
        private var completed: Int64 = 0
        private var stageDone: Int64 = 0
        private var stageTotal: Int64 = 0

        init(id: String, relay: ProgressRelay) {
            self.id = id
            self.relay = relay
        }

        func receive(
            stageDone: Int64, stageTotal: Int64, stage: ModelDownloadStage
        ) {
            guard stageTotal > 0 else {
                relay.publish(id: id, done: 0, total: 0, stage: stage)
                return
            }
            lock.lock()
            self.stageDone = max(self.stageDone, stageDone)
            self.stageTotal = max(self.stageTotal, stageTotal)
            let done = completed + self.stageDone
            let total = completed + self.stageTotal
            lock.unlock()
            let percent = Double(done) / Double(total) * 100
            if percent.rounded() >= 100 {
                relay.publish(id: id, done: 0, total: 0, stage: stage)
            } else {
                relay.publish(id: id, done: done, total: total, stage: stage)
            }
        }

        func completeStage() {
            lock.lock()
            completed += stageTotal
            stageDone = 0
            stageTotal = 0
            lock.unlock()
            relay.publish(id: id, done: 0, total: 0, stage: .downloading)
        }

        var done: Int64 {
            lock.lock()
            let value = completed
            lock.unlock()
            return value
        }
    }

    private struct ArtifactSession {
        let token: UUID
        let task: Task<Void, Error>
        let relay: ProgressRelay
        var completed: Bool
    }

    private struct Session {
        let revision: String
        let token: UUID
        let task: Task<Void, Error>
        let relay: ProgressRelay
        var completed: Bool
    }

    private let artifactDownload: ArtifactDownload?
    private let onSubscriberAdded: (@Sendable (String) -> Void)?
    private let download: Download
    private var sessions: [String: Session] = [:]
    private var artifactSessions: [String: ArtifactSession] = [:]

    init(
        artifactDownload: ArtifactDownload?,
        onSubscriberAdded: (@Sendable (String) -> Void)? = nil,
        download: @escaping Download
    ) {
        self.artifactDownload = artifactDownload
        self.onSubscriberAdded = onSubscriberAdded
        self.download = download
    }

    init(
        download: @escaping Download,
        onSubscriberAdded: (@Sendable (String) -> Void)? = nil
    ) {
        self.init(
            artifactDownload: nil, onSubscriberAdded: onSubscriberAdded,
            download: download)
    }

    func ensureDownloaded(_ model: ModelSpec, onProgress: Progress? = nil)
        async throws {
        let id = model.id
        if let session = sessions[id] {
            guard session.revision == model.revision else {
                throw ModelDownloadRegistryError.conflictingRevision(
                    id: id, requested: model.revision,
                    existing: session.revision)
            }
            if session.completed { return }
            if let onProgress {
                session.relay.add(onProgress)
                onSubscriberAdded?(id)
            }
            do { try await session.task.value } catch {
                removeFailedSession(id: id, token: session.token)
                throw error
            }
            return
        }

        let token = UUID()
        let relay = ProgressRelay()
        if let onProgress { relay.add(onProgress) }
        let artifactDownload = artifactDownload
        let tokenizer =
            artifactDownload == nil ? nil : ModelArtifacts.tokenizer(for: model)
        let aggregate = AggregateProgress(id: id, relay: relay)
        let task = Task { [download, relay] in
            let progress: MLXModelStore.DownloadProgress = {
                _, done, total, stage in
                if artifactDownload == nil {
                    relay.publish(
                        id: id, done: done, total: total, stage: stage)
                } else {
                    aggregate.receive(
                        stageDone: done, stageTotal: total, stage: stage)
                }
            }
            try await download(model, progress)
            guard let artifactDownload else { return }
            aggregate.completeStage()
            if let tokenizer {
                try await self.ensureArtifact(
                    tokenizer, download: artifactDownload, aggregate: aggregate)
                aggregate.completeStage()
            }
            do {
                try await self.ensureArtifact(
                    ModelArtifacts.silero, download: artifactDownload,
                    aggregate: aggregate)
                aggregate.completeStage()
            } catch {
                let detail = MLXModelStore.failureDescription(for: error)
                Log.error(.model, "optional Silero VAD unavailable: \(detail)")
            }
            let done = aggregate.done
            relay.publish(id: id, done: done, total: done, stage: .downloading)
        }
        sessions[id] = Session(
            revision: model.revision, token: token, task: task, relay: relay,
            completed: false)
        do {
            try await task.value
            if var session = sessions[id], session.token == token {
                session.completed = true
                sessions[id] = session
            }
        } catch {
            removeFailedSession(id: id, token: token)
            throw error
        }
    }

    private func ensureArtifact(
        _ artifact: ModelArtifact, download: @escaping ArtifactDownload,
        aggregate: AggregateProgress
    ) async throws {
        if let session = artifactSessions[artifact.id] {
            if session.completed { return }
            session.relay.add { _, done, total, stage in
                aggregate.receive(
                    stageDone: done, stageTotal: total, stage: stage)
            }
            do { try await session.task.value } catch {
                removeFailedArtifactSession(
                    id: artifact.id, token: session.token)
                throw error
            }
            return
        }

        let token = UUID()
        let relay = ProgressRelay()
        relay.add { _, done, total, stage in
            aggregate.receive(stageDone: done, stageTotal: total, stage: stage)
        }
        let task = Task {
            let progress: MLXModelStore.DownloadProgress = {
                file, done, total, stage in
                relay.publish(id: file, done: done, total: total, stage: stage)
            }
            try await download(artifact, progress)
        }
        artifactSessions[artifact.id] = ArtifactSession(
            token: token, task: task, relay: relay, completed: false)
        do {
            try await task.value
            if var session = artifactSessions[artifact.id],
                session.token == token {
                session.completed = true
                artifactSessions[artifact.id] = session
            }
        } catch {
            removeFailedArtifactSession(id: artifact.id, token: token)
            throw error
        }
    }

    private func removeFailedArtifactSession(id: String, token: UUID) {
        if artifactSessions[id]?.token == token { artifactSessions[id] = nil }
    }

    private func removeFailedSession(id: String, token: UUID) {
        if sessions[id]?.token == token { sessions[id] = nil }
    }
}
