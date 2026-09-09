import Foundation
import HuggingFace
import XCTest

@testable import otis

final class MLXModelStoreCacheTests: XCTestCase {
    func testDownloadErrorsPreserveDetailsForSettings() {
        let incomplete = MLXModelStore.Error.downloadFailed(
            "downloaded model is incomplete",
            statusCode: 0
        )
        XCTAssertTrue(
            incomplete.localizedDescription.contains(
                "downloaded model is incomplete"
            )
        )
        let http = MLXModelStore.Error.downloadFailed(
            "config.json",
            statusCode: 404
        )
        XCTAssertTrue(http.localizedDescription.contains("config.json"))
        XCTAssertTrue(http.localizedDescription.contains("HTTP 404"))
        XCTAssertTrue(
            MLXModelStore.Error.invalidRepo("bad-repo")
                .localizedDescription
                .contains("bad-repo")
        )
    }

    func testHubOverloadPreservesDetailsAndHonorsRetryAfter() throws {
        let error = try hubError(
            status: 429,
            headers: ["Retry-After": "15"]
        )
        let message = MLXModelStore.failureDescription(for: error)
        XCTAssertTrue(message.contains("HTTP 429"))
        XCTAssertTrue(message.contains("maximum queue size reached"))
        XCTAssertEqual(MLXModelStore.retryDelay(for: error, attempt: 0), 15)
    }

    func testHubTransientErrorsBackOffButPermanentErrorsDoNotRetry()
        throws {
        for status in [429, 503] {
            let error = try hubError(status: status)
            XCTAssertEqual(
                MLXModelStore.retryDelay(for: error, attempt: 0),
                2
            )
            XCTAssertEqual(
                MLXModelStore.retryDelay(for: error, attempt: 1),
                4
            )
        }
        for status in [401, 403, 404] {
            let error = try hubError(status: status)
            XCTAssertNil(
                MLXModelStore.retryDelay(for: error, attempt: 0)
            )
            XCTAssertTrue(
                MLXModelStore.failureDescription(for: error)
                    .contains(String(status))
            )
        }
        XCTAssertNil(
            MLXModelStore.retryDelay(
                for: CancellationError(),
                attempt: 0
            )
        )
    }

    func testHubRetryAfterHTTPDate() throws {
        let date = Date().addingTimeInterval(60)
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "EEE, dd MMM yyyy HH:mm:ss z"
        let header = formatter.string(from: date)
        let retryDate = try XCTUnwrap(formatter.date(from: header))
        let error = try hubError(
            status: 503,
            headers: ["Retry-After": header]
        )
        let before = Date()
        let result = MLXModelStore.retryDelay(for: error, attempt: 0)
        let after = Date()
        let delay = try XCTUnwrap(result)
        XCTAssertGreaterThanOrEqual(
            delay, max(2, retryDate.timeIntervalSince(after))
        )
        XCTAssertLessThanOrEqual(
            delay, max(2, retryDate.timeIntervalSince(before))
        )
    }

    func testCacheIdentityIncludesRepositoryAndRevision() {
        let first = MLXModelStore.cacheIdentity(
            repo: "owner/model",
            revision: "1111111111111111111111111111111111111111"
        )
        let second = MLXModelStore.cacheIdentity(
            repo: "owner/model",
            revision: "2222222222222222222222222222222222222222"
        )
        let otherRepo = MLXModelStore.cacheIdentity(
            repo: "other/model",
            revision: "1111111111111111111111111111111111111111"
        )

        XCTAssertNotEqual(first, second)
        XCTAssertNotEqual(first, otherRepo)
        XCTAssertFalse(first.contains("/"))
        XCTAssertTrue(
            first.contains("1111111111111111111111111111111111111111")
        )
    }

    func testResolveURLUsesPinnedRevisionAndEscapesPath() throws {
        let file = ModelArtifact.File(
            path: "weights/model file.safetensors",
            size: 1,
            checksum: .sha256(String(repeating: "0", count: 64))
        )
        let revision = "1234567890abcdef1234567890abcdef12345678"

        let url = try XCTUnwrap(
            MLXModelStore.resolveURL(
                for: file,
                repository: "owner/model",
                revision: revision
            )
        )

        XCTAssertEqual(
            url.absoluteString,
            "https://huggingface.co/owner/model/resolve/\(revision)"
                + "/weights/model%20file.safetensors"
        )
        XCTAssertFalse(url.absoluteString.contains("/resolve/main/"))
    }

    func testTokenizerUsesExactSharedCacheLayout() {
        let root = URL(fileURLWithPath: "/tmp/otis-store-test")
        let artifact = ModelArtifacts.englishTokenizer
        let cache = MLXModelStore.tokenizerCache(
            for: artifact,
            cacheRoot: root
        )
        let expectedRoot =
            root
            .appendingPathComponent("otis-tokenizers")
            .appendingPathComponent(
                "openai_whisper-medium.en@\(artifact.revision)"
            )
        XCTAssertEqual(cache.cacheDirectory, expectedRoot)
        XCTAssertEqual(
            MLXModelStore.artifactDir(for: artifact, cacheRoot: root),
            expectedRoot
                .appendingPathComponent("mlx-audio")
                .appendingPathComponent(
                    "openai_whisper-medium.en_tokenizer_only"
                )
        )
    }

    private func hubError(
        status: Int,
        headers: [String: String] = [:]
    ) throws -> HTTPClientError {
        let response = try XCTUnwrap(
            HTTPURLResponse(
                url: URL(
                    string: "https://huggingface.co/api/models/example/model"
                )!,
                statusCode: status,
                httpVersion: nil,
                headerFields: headers
            )
        )
        return .responseError(
            response: response,
            detail: "maximum queue size reached"
        )
    }
}
