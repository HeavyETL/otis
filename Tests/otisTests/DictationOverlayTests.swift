import XCTest
@testable import otis

final class OverlayModelTests: XCTestCase {
    @MainActor
    func testPushLevelScrollsLeft() {
        let model = OverlayModel()
        model.pushLevel(1.0)
        XCTAssertEqual(model.levels.count, OverlayModel.barCount)
        XCTAssertEqual(model.levels.last, 1.0)
        XCTAssertEqual(model.levels.dropLast().max(), 0)

        model.pushLevel(0.0)
        XCTAssertEqual(model.levels.count, OverlayModel.barCount)
        // the first push moved one slot to the left
        XCTAssertEqual(model.levels[OverlayModel.barCount - 2], 1.0)
        XCTAssertEqual(model.levels.last, 0)
    }

    @MainActor
    func testPushLevelClampsAndShapes() {
        let model = OverlayModel()
        model.pushLevel(5.0)
        XCTAssertEqual(model.levels.last, 1.0)
        model.pushLevel(-1.0)
        XCTAssertEqual(model.levels.last, 0)
        // quiet speech gets boosted above raw RMS
        model.pushLevel(0.01)
        XCTAssertEqual(model.levels.last ?? 0, 0.45, accuracy: 0.001)
    }

    @MainActor
    func testResetLevelsClearsHistory() {
        let model = OverlayModel()
        for _ in 0..<OverlayModel.barCount { model.pushLevel(1.0) }
        model.resetLevels()
        XCTAssertEqual(
            model.levels,
            Array(repeating: 0, count: OverlayModel.barCount)
        )
    }

    @MainActor
    func testResetRestoresAllOverlayModelState() {
        let model = OverlayModel()
        model.state = .condensed
        model.mode = .dictation
        model.isToggle = true
        model.faded = true
        model.position = CGPoint(x: 42, y: 24)
        model.pushLevel(1.0)

        model.resetForRecovery()

        XCTAssertEqual(model.state, .hidden)
        XCTAssertEqual(model.mode, .dictation)
        XCTAssertFalse(model.isToggle)
        XCTAssertFalse(model.faded)
        XCTAssertEqual(model.position, .zero)
        XCTAssertEqual(
            model.levels,
            Array(repeating: 0, count: OverlayModel.barCount)
        )
    }

    @MainActor
    func testResetForRecoveryPreservesDismissActionAndMode() {
        let model = OverlayModel()
        var dismissed = false
        model.onDismiss = { dismissed = true }
        model.mode = .dictation

        model.resetForRecovery()

        XCTAssertEqual(model.mode, .dictation)
        model.onDismiss?()
        XCTAssertTrue(dismissed)
    }
}

final class DictationOverlayInteractionTests: XCTestCase {
    /// The observer hops through a main-actor Task, so drain it before
    /// asserting.
    @MainActor
    private func postScreenChange(
        _ center: NotificationCenter,
        until done: () -> Bool
    ) async {
        center.post(
            name: NSApplication.didChangeScreenParametersNotification,
            object: nil
        )
        for _ in 0..<100 where !done() {
            await Task.yield()
        }
    }

    @MainActor
    func testScreenParameterChangeWhileIdleInvalidatesPanel() async {
        let center = NotificationCenter()
        let overlay = DictationOverlay(appCenter: center)
        defer { overlay.invalidatePanel(); overlay.stop() }

        overlay.show(.recording)
        overlay.hide()
        XCTAssertTrue(overlay.isPanelAllocated)

        await postScreenChange(center) { !overlay.isPanelAllocated }
        XCTAssertFalse(overlay.isPanelAllocated)
        XCTAssertFalse(overlay.isInvalidationPending)

        overlay.show(.recording)
        XCTAssertTrue(overlay.isPanelAllocated)
    }

    @MainActor
    func testScreenParameterChangeDuringWorkDefersToNextIdleShow() async throws {
        let screen = try XCTUnwrap(NSScreen.main ?? NSScreen.screens.first)
        let expectedPill = DictationOverlay.islandGeometry(
            frame: screen.frame,
            visibleFrame: screen.visibleFrame,
            safeAreaInsets: screen.safeAreaInsets,
            auxiliaryTopLeftArea: screen.auxiliaryTopLeftArea,
            auxiliaryTopRightArea: screen.auxiliaryTopRightArea
        ).leftWing
        let center = NotificationCenter()
        let overlay = DictationOverlay(appCenter: center)
        defer { overlay.invalidatePanel(); overlay.stop() }
        var dismissed = false
        overlay.onDismiss = { dismissed = true }

        overlay.show(.recording)
        overlay.setToggle(true)
        let createdBefore = overlay.pillPanelCreations
        await postScreenChange(center) { overlay.isInvalidationPending }
        XCTAssertTrue(overlay.isPanelAllocated)
        XCTAssertTrue(overlay.isInvalidationPending)
        XCTAssertEqual(overlay.pillPanelCreations, createdBefore)
        XCTAssertEqual(overlay.pillPanelFrame, expectedPill)

        overlay.hide()
        overlay.show(.recording)
        XCTAssertFalse(overlay.isInvalidationPending)
        XCTAssertTrue(overlay.isPanelAllocated)
        overlay.setToggle(true)
        XCTAssertEqual(overlay.pillPanelCreations, createdBefore + 1)
        overlay.onDismiss?()
        XCTAssertTrue(dismissed)
    }

    @MainActor
    func testScreenParameterChangeDuringWorkReframesMainPanel() async throws {
        let screen = try XCTUnwrap(NSScreen.main ?? NSScreen.screens.first)
        let center = NotificationCenter()
        let overlay = DictationOverlay(appCenter: center)
        defer { overlay.invalidatePanel(); overlay.stop() }

        overlay.show(.recording)
        overlay.setMainPanelFrameForTesting(
            NSRect(x: -5000, y: -5000, width: 400, height: 300)
        )
        await postScreenChange(center) { overlay.isInvalidationPending }
        XCTAssertEqual(overlay.mainPanelFrame, screen.frame)
        XCTAssertTrue(overlay.isInvalidationPending)
    }

    @MainActor
    func testShowWithPendingInvalidationDuringWorkReframes() async throws {
        let screen = try XCTUnwrap(NSScreen.main ?? NSScreen.screens.first)
        let center = NotificationCenter()
        let overlay = DictationOverlay(appCenter: center)
        defer { overlay.invalidatePanel(); overlay.stop() }

        overlay.show(.recording)
        await postScreenChange(center) { overlay.isInvalidationPending }
        overlay.setMainPanelFrameForTesting(
            NSRect(x: -5000, y: -5000, width: 400, height: 300)
        )
        overlay.show(.recording)
        XCTAssertEqual(overlay.mainPanelFrame, screen.frame)
        XCTAssertTrue(overlay.isInvalidationPending)
    }

    @MainActor
    func testFullScreenWindowAlwaysIgnoresMouseEvents() {
        let overlay = DictationOverlay()
        defer { overlay.invalidatePanel(); overlay.stop() }

        overlay.show(.recording)
        XCTAssertTrue(overlay.isPanelAllocated)
        XCTAssertTrue(overlay.isWindowIgnoringMouseEvents)

        overlay.setToggle(true)
        XCTAssertTrue(overlay.isPanelAllocated)
        XCTAssertTrue(overlay.isWindowIgnoringMouseEvents)

        overlay.setToggle(false)
        XCTAssertTrue(overlay.isPanelAllocated)
        XCTAssertTrue(overlay.isWindowIgnoringMouseEvents)

        overlay.show(.transcribing)
        XCTAssertTrue(overlay.isPanelAllocated)
        XCTAssertTrue(overlay.isWindowIgnoringMouseEvents)

        overlay.hide()
        XCTAssertTrue(overlay.isPanelAllocated)
        XCTAssertTrue(overlay.isWindowIgnoringMouseEvents)
    }

    @MainActor
    func testInteractivePillSurfaceLifecycleInToggleMode() {
        let overlay = DictationOverlay()
        defer { overlay.invalidatePanel(); overlay.stop() }

        overlay.show(.recording)
        XCTAssertFalse(overlay.isPillPanelVisible)

        overlay.setToggle(true)
        XCTAssertTrue(overlay.isPillPanelAllocated)
        XCTAssertTrue(overlay.isPillPanelVisible)
        XCTAssertFalse(overlay.isPillPanelIgnoringMouseEvents)

        overlay.setToggle(false)
        XCTAssertFalse(overlay.isPillPanelVisible)

        overlay.setToggle(true)
        XCTAssertTrue(overlay.isPillPanelVisible)

        overlay.show(.transcribing)
        XCTAssertFalse(overlay.isPillPanelVisible)

        overlay.show(.recording)
        XCTAssertTrue(overlay.isPillPanelVisible)

        overlay.hide()
        XCTAssertFalse(overlay.isPillPanelVisible)

        // Verify reverse ordering: setToggle(true) before show(.recording)
        overlay.setToggle(true)
        XCTAssertFalse(overlay.isPillPanelVisible)
        overlay.show(.recording)
        XCTAssertTrue(overlay.isPillPanelVisible)
        overlay.hide()
        XCTAssertFalse(overlay.isPillPanelVisible)
    }

    @MainActor
    func testInteractivePillDismissClickTriggersCallback() throws {
        let overlay = DictationOverlay()
        defer { overlay.invalidatePanel(); overlay.stop() }

        var dismissed = false
        overlay.onDismiss = {
            dismissed = true
        }
        overlay.show(.recording)
        overlay.setToggle(true)

        let view = try XCTUnwrap(overlay.interactivePillView)
        let click = NSPoint(x: view.bounds.midX, y: view.bounds.midY)
        let downEvent = NSEvent.mouseEvent(
            with: .leftMouseDown,
            location: click,
            modifierFlags: [],
            timestamp: 0,
            windowNumber: 1,
            context: nil,
            eventNumber: 1,
            clickCount: 1,
            pressure: 1.0
        )!
        let upEvent = NSEvent.mouseEvent(
            with: .leftMouseUp,
            location: click,
            modifierFlags: [],
            timestamp: 0,
            windowNumber: 1,
            context: nil,
            eventNumber: 2,
            clickCount: 1,
            pressure: 1.0
        )!

        view.mouseDown(with: downEvent)
        view.mouseUp(with: upEvent)

        XCTAssertTrue(dismissed)
    }

    @MainActor
    func testInteractivePillHitTestingPassesThroughOutsideBounds() {
        let view = InteractivePillView(
            frame: NSRect(x: 0, y: 0, width: 100, height: 100)
        )

        XCTAssertNotNil(view.hitTest(NSPoint(x: 50, y: 50)))
        XCTAssertNil(view.hitTest(NSPoint(x: -1, y: 50)))
        XCTAssertNil(view.hitTest(NSPoint(x: 101, y: 50)))
        XCTAssertNil(view.hitTest(NSPoint(x: 50, y: -1)))
        XCTAssertNil(view.hitTest(NSPoint(x: 50, y: 101)))
    }
}

final class CaretLocatorTests: XCTestCase {
    func testFlipToAppKitInvertsY() {
        let ax = CGRect(x: 100, y: 50, width: 2, height: 18)
        let flipped = CaretLocator.flipToAppKit(ax, primaryHeight: 1000)
        XCTAssertEqual(flipped.origin.x, 100)
        XCTAssertEqual(flipped.origin.y, 1000 - 50 - 18)
        XCTAssertEqual(flipped.size, ax.size)
    }

    func testFlipIsInvolution() {
        let ax = CGRect(x: 10, y: 20, width: 0, height: 16)
        let twice = CaretLocator.flipToAppKit(
            CaretLocator.flipToAppKit(ax, primaryHeight: 900),
            primaryHeight: 900
        )
        XCTAssertEqual(twice, ax)
    }
}
