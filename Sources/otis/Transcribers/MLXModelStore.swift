import Foundation
import HuggingFace

/// What an acquisition is doing; unpacking reports no byte counts, so
/// views need the stage to show something other than a stalled bar.
enum ModelDownloadStage: Equatable, Sendable {
    case downloading
    case verifying
    case unpacking
}

enum MLXModelStore {
    typealias DownloadProgress =
        @Sendable (String, Int64, Int64, ModelDownloadStage) -> Void
    typealias Transfer =
        @Sendable (
            URL,
            URL,
            Int64,
            (@Sendable (Int64) -> Void)?
        ) async throws -> Void

    struct Transport: Sendable {
        let xet: Transfer
        let direct: Transfer

        static let live = Transport(
            xet: { source, destination, size, onBytes in
                try await MLXModelStore.transferViaXet(
                    from: source,
                    to: destination,
                    expectedSize: size,
                    onBytes: onBytes
                )
            },
            direct: { source, destination, size, onBytes in
                try await MLXModelStore.transferDirectly(
                    from: source,
                    to: destination,
                    expectedSize: size,
                    onBytes: onBytes
                )
            }
        )
    }

    static func download(
        _ model: ModelSpec,
        onProgress: DownloadProgress? = nil
    ) async throws {
        guard let artifact = ModelArtifacts.primary(for: model) else {
            throw Error.missingArtifact(model.id)
        }
        try await download(artifact, onProgress: onProgress)
    }

    static func download(
        _ artifact: ModelArtifact,
        cacheRoot: URL = HubCache.default.cacheDirectory,
        onProgress: DownloadProgress? = nil,
        transport: Transport = .live
    ) async throws {
        let directory = artifactDir(for: artifact, cacheRoot: cacheRoot)
        if ModelArtifactVerification.isVerified(artifact, at: directory) {
            return
        }

        var verifiedPaths = Set<String>()
        for attempt in 0..<3 {
            try Task.checkCancellation()
            do {
                try await acquire(
                    artifact,
                    at: directory,
                    verifiedPaths: &verifiedPaths,
                    onProgress: onProgress,
                    transport: transport
                )
                return
            } catch {
                try Task.checkCancellation()
                guard attempt < 2,
                    let delay = retryDelay(for: error, attempt: attempt)
                else {
                    throw error
                }
                try await Task.sleep(for: .seconds(delay))
            }
        }
    }

    static func isDownloaded(_ model: ModelSpec) -> Bool {
        isDownloaded(model, cacheRoot: HubCache.default.cacheDirectory)
    }

    static func isDownloaded(_ model: ModelSpec, cacheRoot: URL) -> Bool {
        guard let primary = ModelArtifacts.primary(for: model),
            ModelArtifactVerification.isVerified(
                primary,
                at: artifactDir(for: primary, cacheRoot: cacheRoot)
            )
        else {
            return false
        }
        guard let tokenizer = ModelArtifacts.tokenizer(for: model) else {
            return true
        }
        return ModelArtifactVerification.isVerified(
            tokenizer,
            at: artifactDir(for: tokenizer, cacheRoot: cacheRoot)
        )
    }

    static func modelDir(for model: ModelSpec) -> URL {
        modelDir(for: model, cacheRoot: HubCache.default.cacheDirectory)
    }

    static func modelDir(for model: ModelSpec, cacheRoot: URL) -> URL {
        cacheRoot
            .appendingPathComponent("mlx-audio")
            .appendingPathComponent(
                cacheIdentity(
                    repo: model.engineID,
                    revision: model.revision
                )
            )
    }

    static func artifactDir(
        for artifact: ModelArtifact,
        cacheRoot: URL = HubCache.default.cacheDirectory
    ) -> URL {
        if isTokenizer(artifact) {
            return tokenizerCache(for: artifact, cacheRoot: cacheRoot)
                .cacheDirectory
                .appendingPathComponent("mlx-audio")
                .appendingPathComponent(
                    normalizedRepository(artifact.repository)
                        + "_tokenizer_only"
                )
        }
        return
            cacheRoot
            .appendingPathComponent("mlx-audio")
            .appendingPathComponent(
                cacheIdentity(
                    repo: artifact.repository,
                    revision: artifact.revision
                )
            )
    }

    static func tokenizerCache(
        for artifact: ModelArtifact,
        cacheRoot: URL = HubCache.default.cacheDirectory
    ) -> HubCache {
        HubCache(
            cacheDirectory:
                cacheRoot
                .appendingPathComponent("otis-tokenizers")
                .appendingPathComponent(
                    cacheIdentity(
                        repo: artifact.repository,
                        revision: artifact.revision
                    )
                )
        )
    }

    static func requireDownloaded(
        _ model: ModelSpec,
        cacheRoot: URL = HubCache.default.cacheDirectory
    ) throws -> URL {
        guard let primary = ModelArtifacts.primary(for: model) else {
            throw Error.missingArtifact(model.id)
        }
        let primaryDirectory = artifactDir(
            for: primary,
            cacheRoot: cacheRoot
        )
        guard
            ModelArtifactVerification.isVerified(
                primary,
                at: primaryDirectory
            )
        else {
            throw Error.notDownloaded(model.id)
        }
        if let tokenizer = ModelArtifacts.tokenizer(for: model) {
            let tokenizerDirectory = artifactDir(
                for: tokenizer,
                cacheRoot: cacheRoot
            )
            guard
                ModelArtifactVerification.isVerified(
                    tokenizer,
                    at: tokenizerDirectory
                )
            else {
                throw Error.notDownloaded(tokenizer.id)
            }
        }
        if let unpack = primary.unpack {
            return primaryDirectory.appendingPathComponent(unpack.directory)
        }
        return primaryDirectory
    }

    static func cacheIdentity(repo: String, revision: String) -> String {
        "\(normalizedRepository(repo))@\(revision)"
    }

    static func resolveURL(
        for file: ModelArtifact.File,
        repository: String,
        revision: String
    ) -> URL? {
        let encodedPath = file.path
            .split(separator: "/", omittingEmptySubsequences: false)
            .map { component in
                String(component).addingPercentEncoding(
                    withAllowedCharacters: .urlPathAllowed
                ) ?? String(component)
            }
            .joined(separator: "/")
        let encodedRevision =
            revision.addingPercentEncoding(
                withAllowedCharacters: .urlPathAllowed
            ) ?? revision
        return URL(
            string: "https://huggingface.co/\(repository)"
                + "/resolve/\(encodedRevision)/\(encodedPath)"
        )
    }

    static func retryDelay(for error: Swift.Error, attempt: Int) -> Double? {
        let status: Int
        var retryAfter: Double?
        switch error {
        case HTTPClientError.responseError(let response, _):
            status = response.statusCode
            if let header = response.value(forHTTPHeaderField: "Retry-After") {
                retryAfter = Double(header)
                if retryAfter == nil {
                    let formatter = DateFormatter()
                    formatter.locale = Locale(identifier: "en_US_POSIX")
                    formatter.timeZone = TimeZone(secondsFromGMT: 0)
                    formatter.dateFormat = "EEE, dd MMM yyyy HH:mm:ss z"
                    retryAfter =
                        formatter.date(from: header)?
                        .timeIntervalSinceNow
                }
            }
        case Error.downloadFailed(_, let statusCode):
            status = statusCode
            if status == 0 {
                return attempt == 0 ? 2 : nil
            }
        case ModelArtifactVerification.Error.sizeMismatch,
            ModelArtifactVerification.Error.checksumMismatch,
            ModelArtifactVerification.Error.missingFile:
            return attempt < 2 ? min(30, 2 * pow(2, Double(attempt))) : nil
        default:
            return nil
        }
        guard status == 429 || (500...599).contains(status) else {
            return nil
        }
        return max(
            retryAfter ?? 0,
            min(30, 2 * pow(2, Double(attempt)))
        )
    }

    static func failureDescription(for error: Swift.Error) -> String {
        if case HTTPClientError.responseError(let response, let detail) = error,
            response.statusCode == 429 {
            return "Hugging Face is busy or rate-limiting downloads "
                + "(HTTP 429). Please wait a moment and retry. \(detail)"
        }
        if let error = error as? HTTPClientError {
            return error.description
        }
        switch error {
        case ModelArtifactVerification.Error.missingFile(let path):
            return "Required artifact file is missing: \(path)."
        case ModelArtifactVerification.Error.sizeMismatch(
            let
                path,
            let
                expected,
            let
                actual
        ):
            return "\(path) has \(actual) bytes; expected \(expected)."
        case ModelArtifactVerification.Error.checksumMismatch(let path):
            return "Checksum verification failed for \(path)."
        case ModelArtifactVerification.Error.emptyInventory:
            return "The pinned artifact inventory is empty."
        default:
            return error.localizedDescription
        }
    }

    private static func acquire(
        _ artifact: ModelArtifact,
        at directory: URL,
        verifiedPaths: inout Set<String>,
        onProgress: DownloadProgress?,
        transport: Transport
    ) async throws {
        guard !artifact.files.isEmpty else {
            throw ModelArtifactVerification.Error.emptyInventory
        }
        try FileManager.default.createDirectory(
            at: directory,
            withIntermediateDirectories: true
        )
        try ModelArtifactVerification.removeRecord(at: directory)

        var pending: [ModelArtifact.File] = []
        for file in artifact.files where !verifiedPaths.contains(file.path) {
            try Task.checkCancellation()
            onProgress?("Verifying \(file.path)", 0, 0, .verifying)
            let destination = directory.appendingPathComponent(file.path)
            do {
                try ModelArtifactVerification.verifyFile(
                    file,
                    at: destination
                )
                verifiedPaths.insert(file.path)
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                try? FileManager.default.removeItem(at: destination)
                pending.append(file)
            }
        }

        let transferTotal = pending.reduce(Int64(0)) {
            $0 + $1.size
        }
        var transferredBytes: Int64 = 0
        onProgress?(
            "Downloading \(artifact.repository)", 0, transferTotal,
            .downloading
        )
        for file in pending {
            try Task.checkCancellation()
            let destination = directory.appendingPathComponent(file.path)
            try FileManager.default.createDirectory(
                at: destination.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            guard
                let url = resolveURL(
                    for: file,
                    repository: artifact.repository,
                    revision: artifact.revision
                )
            else {
                throw Error.invalidRepo(artifact.repository)
            }
            let base = transferredBytes
            let progress: @Sendable (Int64) -> Void = { written in
                let completed = min(transferTotal, base + written)
                let percent =
                    Double(completed) / Double(transferTotal) * 100
                let visibleTotal =
                    percent.rounded() < 100 ? transferTotal : 0
                onProgress?(file.path, completed, visibleTotal, .downloading)
            }
            try await transfer(
                file,
                from: url,
                to: destination,
                onBytes: progress,
                transport: transport
            )
            do {
                onProgress?("Verifying \(file.path)", 0, 0, .verifying)
                try ModelArtifactVerification.verifyFile(
                    file,
                    at: destination
                )
            } catch {
                try? FileManager.default.removeItem(at: destination)
                throw error
            }
            verifiedPaths.insert(file.path)
            transferredBytes += file.size
        }

        if let unpack = artifact.unpack {
            try Task.checkCancellation()
            onProgress?("Unpacking…", 0, 0, .unpacking)
            try await unpackOutput(unpack, in: directory)
        }

        onProgress?("Saving verification receipt", 0, 0, .verifying)
        try Task.checkCancellation()
        try ModelArtifactVerification.writeRecord(
            artifact,
            at: directory
        )
        onProgress?(
            "Downloaded \(artifact.repository)",
            transferredBytes,
            transferTotal,
            .downloading
        )
    }

    /// Builds the derived output into a scratch directory and renames it
    /// into place, so readers never see a partial folder. The receipt is
    /// written only afterwards and covers the output's file sizes.
    static func unpackOutput(
        _ unpack: ModelArtifact.Unpack,
        in directory: URL
    ) async throws {
        let fm = FileManager.default
        let output = directory.appendingPathComponent(unpack.directory)
        let scratchPrefix = ".\(unpack.directory).partial-"
        let stale = (try? fm.contentsOfDirectory(atPath: directory.path)) ?? []
        for name in stale where name.hasPrefix(scratchPrefix) {
            try? fm.removeItem(at: directory.appendingPathComponent(name))
        }
        // Without a receipt an existing output cannot be trusted.
        if fm.fileExists(atPath: output.path) {
            try fm.removeItem(at: output)
        }
        let scratch = directory.appendingPathComponent(
            scratchPrefix + UUID().uuidString
        )
        Log.notice(.model, "unpacking \(directory.lastPathComponent)")
        let started = ContinuousClock.now
        let work = Task.detached(priority: .utility) {
            switch unpack {
            case .bark4Bit:
                try BarkUnpacker.unpack(
                    bark: directory.appendingPathComponent("model.bark"),
                    mlxDirectory: directory.appendingPathComponent("mlx"),
                    output: scratch
                )
            }
        }
        do {
            try await withTaskCancellationHandler {
                try await work.value
            } onCancel: {
                work.cancel()
            }
            try fm.moveItem(at: scratch, to: output)
            Log.notice(
                .model,
                "unpacked in \(started.duration(to: .now))"
            )
        } catch {
            try? fm.removeItem(at: scratch)
            Log.error(.model, "unpack failed: \(error)")
            throw error
        }
    }

    private static func transfer(
        _ file: ModelArtifact.File,
        from url: URL,
        to destination: URL,
        onBytes: @escaping @Sendable (Int64) -> Void,
        transport: Transport
    ) async throws {
        if file.size >= 16 * 1024 * 1024 {
            do {
                try await transport.xet(
                    url,
                    destination,
                    file.size,
                    onBytes
                )
                return
            } catch {
                try Task.checkCancellation()
                let message =
                    "xet unavailable for \(file.path) (\(error));"
                    + " using direct download"
                Log.error(.model, message)
            }
        }
        try Task.checkCancellation()
        try await transport.direct(
            url,
            destination,
            file.size,
            onBytes
        )
    }

    private static func isTokenizer(_ artifact: ModelArtifact) -> Bool {
        artifact == ModelArtifacts.englishTokenizer
            || artifact == ModelArtifacts.multilingualTokenizer
    }

    private static func normalizedRepository(_ repository: String) -> String {
        repository.replacingOccurrences(of: "/", with: "_")
    }

    private static func transferViaXet(
        from url: URL,
        to destination: URL,
        expectedSize: Int64,
        onBytes: (@Sendable (Int64) -> Void)?
    ) async throws {
        let components = url.pathComponents
        guard let resolveIndex = components.firstIndex(of: "resolve"),
            resolveIndex >= 3,
            components.count > resolveIndex + 2
        else {
            throw Error.invalidRepo(url.absoluteString)
        }
        let repository = components[(resolveIndex - 2)..<resolveIndex]
            .joined(separator: "/")
        let revision = components[resolveIndex + 1]
        let path = components[(resolveIndex + 2)...]
            .joined(separator: "/")
        guard let repoID = Repo.ID(rawValue: repository) else {
            throw Error.invalidRepo(repository)
        }
        let client = HubClient(cache: nil)
        let poller = Task.detached {
            while !Task.isCancelled {
                let size =
                    (try? FileManager.default
                        .attributesOfItem(atPath: destination.path)[.size]
                        as? Int64) ?? 0
                if size > 0 {
                    onBytes?(size)
                }
                try? await Task.sleep(for: .milliseconds(250))
            }
        }
        do {
            _ = try await client.downloadFile(
                at: path,
                from: repoID,
                to: destination,
                revision: revision,
                transport: .xet
            )
        } catch {
            poller.cancel()
            await poller.value
            throw error
        }
        poller.cancel()
        await poller.value
        onBytes?(expectedSize)
    }

    private static func transferDirectly(
        from url: URL,
        to destination: URL,
        expectedSize _: Int64,
        onBytes: (@Sendable (Int64) -> Void)?
    ) async throws {
        let delegate = FileDownloadDelegate(
            name: destination.lastPathComponent,
            destination: destination,
            onBytes: onBytes
        )
        let session = URLSession(
            configuration: .default,
            delegate: delegate,
            delegateQueue: nil
        )
        defer { session.finishTasksAndInvalidate() }
        let task = session.downloadTask(with: url)
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                delegate.continuation = continuation
                task.resume()
            }
        } onCancel: {
            task.cancel()
        }
    }

    enum Error: LocalizedError {
        case invalidRepo(String)
        case missingArtifact(String)
        case notDownloaded(String)
        case downloadFailed(String, statusCode: Int)

        var errorDescription: String? {
            switch self {
            case .invalidRepo(let repo):
                return "Invalid model repository: \(repo)."
            case .missingArtifact(let id):
                return "No pinned artifact inventory exists for \(id)."
            case .notDownloaded(let id):
                return "Verified model artifact is unavailable: \(id)."
            case .downloadFailed(let detail, let statusCode):
                if statusCode > 0 {
                    return "Could not download \(detail) (HTTP \(statusCode)). "
                        + "Try again."
                }
                return "Model download failed: \(detail). Try again."
            }
        }
    }
}

private final class FileDownloadDelegate:
    NSObject,
    URLSessionDownloadDelegate,
    @unchecked Sendable {
    private let name: String
    private let destination: URL
    private let onBytes: (@Sendable (Int64) -> Void)?
    var continuation: CheckedContinuation<Void, Swift.Error>?
    private var moveError: Swift.Error?

    init(
        name: String,
        destination: URL,
        onBytes: (@Sendable (Int64) -> Void)?
    ) {
        self.name = name
        self.destination = destination
        self.onBytes = onBytes
    }

    func urlSession(
        _: URLSession,
        downloadTask: URLSessionDownloadTask,
        didWriteData _: Int64,
        totalBytesWritten written: Int64,
        totalBytesExpectedToWrite _: Int64
    ) {
        onBytes?(written)
    }

    func urlSession(
        _: URLSession,
        downloadTask: URLSessionDownloadTask,
        didFinishDownloadingTo location: URL
    ) {
        let response = downloadTask.response as? HTTPURLResponse
        let status = response?.statusCode ?? 0
        guard (200..<300).contains(status) else {
            moveError = MLXModelStore.Error.downloadFailed(
                name,
                statusCode: status
            )
            return
        }
        do {
            try? FileManager.default.removeItem(at: destination)
            try FileManager.default.moveItem(at: location, to: destination)
        } catch {
            moveError = error
        }
    }

    func urlSession(
        _: URLSession,
        task _: URLSessionTask,
        didCompleteWithError error: Swift.Error?
    ) {
        if let failure = error ?? moveError {
            continuation?.resume(throwing: failure)
        } else {
            continuation?.resume()
        }
        continuation = nil
    }
}
