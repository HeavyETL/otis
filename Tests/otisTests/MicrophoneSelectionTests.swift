import Combine
import XCTest
@testable import otis

@MainActor
final class MicrophoneSelectionTests: XCTestCase {
    func testPinnedUIDSurvivesUnplugAndReplugWithNewDeviceID() async throws {
        let original = AudioInputDevice(
            id: 10, uid: "studio", name: "Studio microphone"
        )
        let reconnected = AudioInputDevice(
            id: 91, uid: "studio", name: "Studio microphone USB"
        )
        let other = AudioInputDevice(
            id: 20, uid: "headset", name: "Headset microphone"
        )
        let inventory = SuspendedInventory(requestCount: 3)
        let microphones = makeSelection(
            uid: original.uid,
            name: "Saved studio microphone",
            inventory: inventory
        )
        XCTAssertFalse(microphones.snapshot.isDisconnected)

        let connected = try await complete(
            0, with: [original], inventory: inventory,
            microphones: microphones
        )
        XCTAssertEqual(connected.selectedUID, original.uid)
        XCTAssertEqual(connected.displayName, original.name)
        XCTAssertFalse(connected.isDisconnected)

        microphones.refresh()
        let unplugged = try await complete(
            1, with: [other], inventory: inventory,
            microphones: microphones
        )
        XCTAssertEqual(unplugged.selectedUID, original.uid)
        XCTAssertEqual(unplugged.displayName, "Saved studio microphone")
        XCTAssertTrue(unplugged.isDisconnected)

        microphones.refresh()
        let restored = try await complete(
            2, with: [reconnected], inventory: inventory,
            microphones: microphones
        )
        XCTAssertEqual(restored.selectedUID, original.uid)
        XCTAssertEqual(restored.displayName, reconnected.name)
        XCTAssertFalse(restored.isDisconnected)
    }

    func testConnectionsNeverStealPinOrExplicitDefault() async throws {
        let pinned = AudioInputDevice(
            id: 10, uid: "studio", name: "Studio microphone"
        )
        let other = AudioInputDevice(
            id: 20, uid: "headset", name: "Headset microphone"
        )
        let third = AudioInputDevice(
            id: 30, uid: "webcam", name: "Webcam microphone"
        )
        let inventory = SuspendedInventory(requestCount: 3)
        let microphones = makeSelection(
            uid: pinned.uid, name: pinned.name, inventory: inventory
        )
        _ = try await complete(
            0, with: [pinned], inventory: inventory,
            microphones: microphones
        )

        microphones.refresh()
        let additional = try await complete(
            1, with: [other, pinned], inventory: inventory,
            microphones: microphones
        )
        XCTAssertEqual(additional.selectedUID, pinned.uid)
        XCTAssertEqual(additional.displayName, pinned.name)
        XCTAssertFalse(additional.isDisconnected)

        microphones.apply(uid: nil, name: nil)
        microphones.refresh()
        let systemDefault = try await complete(
            2, with: [third, other, pinned], inventory: inventory,
            microphones: microphones
        )
        XCTAssertNil(systemDefault.selectedUID)
        XCTAssertEqual(systemDefault.displayName, "System default")
        XCTAssertFalse(systemDefault.isDisconnected)
    }

    func testEventDuringSuspendedRefreshPublishesLatestInventory()
        async throws {
        let previous = AudioInputDevice(
            id: 10, uid: "studio", name: "Studio microphone"
        )
        let latest = AudioInputDevice(
            id: 20, uid: "headset", name: "Headset microphone"
        )
        let inventory = SuspendedInventory(requestCount: 2)
        let microphones = makeSelection(
            uid: previous.uid, name: previous.name, inventory: inventory
        )
        let started = await inventory.startedExpectation(0)
        await fulfillment(of: [started], timeout: 1)

        // Device-list callbacks enter through refresh; no listener is used.
        microphones.refresh()
        microphones.refresh()
        microphones.apply(uid: latest.uid, name: latest.name)
        let stale = try await complete(
            0, with: [previous], inventory: inventory,
            microphones: microphones
        )
        XCTAssertEqual(stale.selectedUID, latest.uid)
        XCTAssertTrue(stale.isDisconnected)

        let current = try await complete(
            1, with: [latest], inventory: inventory,
            microphones: microphones
        )
        XCTAssertEqual(current.devices, [latest])
        XCTAssertEqual(current.selectedUID, latest.uid)
        XCTAssertEqual(current.displayName, latest.name)
        XCTAssertFalse(current.isDisconnected)
        XCTAssertEqual(microphones.snapshot, current)
    }

    private func makeSelection(
        uid: String?,
        name: String?,
        inventory: SuspendedInventory
    ) -> MicrophoneSelection {
        addTeardownBlock { await inventory.finishAll() }
        return MicrophoneSelection(
            uid: uid,
            name: name,
            loadDevices: { await inventory.load() },
            observeDeviceChanges: false
        )
    }

    private func complete(
        _ request: Int,
        with devices: [AudioInputDevice],
        inventory: SuspendedInventory,
        microphones: MicrophoneSelection
    ) async throws -> MicrophoneSelection.Snapshot {
        let started = await inventory.startedExpectation(request)
        await fulfillment(of: [started], timeout: 1)
        let published = expectation(description: "inventory published")
        var result: MicrophoneSelection.Snapshot?
        let observation = microphones.$snapshot
            .dropFirst()
            .prefix(1)
            .sink { snapshot in
                result = snapshot
                published.fulfill()
            }
        await inventory.complete(request, with: devices)
        await fulfillment(of: [published], timeout: 1)
        withExtendedLifetime(observation) {}
        return try XCTUnwrap(result)
    }
}

private actor SuspendedInventory {
    private let requestCount: Int
    private var startObservers: [Int: [XCTestExpectation]] = [:]
    private var nextRequest = 0
    private var isFinished = false
    private var pending:
        [Int: CheckedContinuation<[AudioInputDevice], Never>] = [:]

    init(requestCount: Int) {
        self.requestCount = requestCount
    }

    func startedExpectation(_ request: Int) -> XCTestExpectation {
        let expectation = XCTestExpectation(
            description: "inventory request \(request)"
        )
        if request < nextRequest {
            expectation.fulfill()
        } else {
            startObservers[request, default: []].append(expectation)
        }
        return expectation
    }

    func load() async -> [AudioInputDevice] {
        guard !isFinished else { return [] }
        let request = nextRequest
        nextRequest += 1
        guard request < requestCount else {
            XCTFail("Unexpected inventory refresh")
            return []
        }
        XCTAssertTrue(pending.isEmpty, "Inventory queries must not overlap")
        return await withCheckedContinuation { continuation in
            pending[request] = continuation
            let observers = startObservers.removeValue(forKey: request) ?? []
            observers.forEach { $0.fulfill() }
        }
    }

    func complete(_ request: Int, with devices: [AudioInputDevice]) {
        guard let continuation = pending.removeValue(forKey: request) else {
            XCTFail("Inventory request did not start")
            return
        }
        continuation.resume(returning: devices)
    }

    func finishAll() {
        isFinished = true
        let continuations = pending.values
        pending.removeAll()
        for continuation in continuations {
            continuation.resume(returning: [])
        }
    }
}
