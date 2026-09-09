import Foundation
import XCTest

@testable import otis

final class MLXLocalLoadingTests: XCTestCase {
    private var cacheRoots: [URL] = []

    override func tearDown() {
        for root in cacheRoots { try? FileManager.default.removeItem(at: root) }
        cacheRoots.removeAll()
        super.tearDown()
    }

    func testWarmUpWithMissingPrimaryReceiptNeverRequestsNetwork() async throws {
        let model = try XCTUnwrap(Registry.find("whisper-base.en"))
        let cacheRoot = try makeCacheRoot()
        let trap = DenyingURLProtocolTrap()

        await trap.installed {
            let transcriber = MLXTranscriber(model: model, cacheRoot: cacheRoot)
            do {
                try await transcriber.warmUp()
                XCTFail("warmUp unexpectedly loaded an unacquired model")
            } catch {
                XCTAssertTrue(
                    error.localizedDescription.contains(model.id),
                    "unexpected error: \(error)")
            }
        }

        XCTAssertEqual(trap.requestCount, 0)
    }

    private func makeCacheRoot() throws -> URL {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("mlx-local-loading-\(UUID().uuidString)")
        try FileManager.default.createDirectory(
            at: root, withIntermediateDirectories: true)
        cacheRoots.append(root)
        return root
    }
}

final class DenyingURLProtocolTrap: URLProtocol, @unchecked Sendable {
    private static let lock = NSLock()
    private static var activeTrap: DenyingURLProtocolTrap?
    private var count = 0

    var requestCount: Int { Self.lock.withLock { count } }

    func installed<T>(_ operation: () async throws -> T) async rethrows -> T {
        Self.lock.withLock {
            count = 0
            Self.activeTrap = self
        }
        _ = URLProtocol.registerClass(Self.self)
        defer {
            URLProtocol.unregisterClass(Self.self)
            Self.lock.withLock { Self.activeTrap = nil }
        }
        return try await operation()
    }

    override class func canInit(with _: URLRequest) -> Bool {
        lock.withLock {
            guard let trap = activeTrap else { return false }
            trap.count += 1
            return true
        }
    }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        client?.urlProtocol(
            self, didFailWithError: URLError(.networkConnectionLost))
    }

    override func stopLoading() {}
}
