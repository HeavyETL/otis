import CoreGraphics
import XCTest
@testable import otis

final class KeybindingListenerTests: XCTestCase {
    func testRecoveryReleasesHeldF5Once() {
        let listener = KeybindingListener(source: .mic)
        var events: [String] = []
        listener.onEvent = {
            switch $0 {
            case .pressed: events.append("pressed")
            case .released: events.append("released")
            case .modeSwitch: events.append("modeSwitch")
            }
        }

        listener.handleDictationKey(pressed: true)
        listener.recoverPressedState()
        listener.recoverPressedState()

        XCTAssertEqual(events, ["pressed", "released"])
    }

    func testBindingsEncodeAndDecodeWithReadableLabels() throws {
        let binding = KeybindingListener.KeyBinding(
            keycode: 23,
            label: "5"
        )
        let data = try PropertyListEncoder().encode(binding)
        let decoded = try PropertyListDecoder().decode(
            KeybindingListener.KeyBinding.self,
            from: data
        )
        XCTAssertEqual(decoded, binding)
    }

    func testPhysicalBindingCollisionIgnoresDisplayLabel() {
        let source = KeybindingListener.KeyBinding(
            keycode: 23,
            label: "5"
        )
        let modeSwitch = KeybindingListener.KeyBinding(
            keycode: 23,
            label: "Five"
        )
        XCTAssertTrue(source.hasSamePhysicalKey(as: modeSwitch))

        let listener = KeybindingListener(
            source: source,
            modeSwitch: modeSwitch
        )
        var events: [KeybindingListener.Event] = []
        listener.onEvent = { events.append($0) }

        XCTAssertTrue(listener.routeKeyEvent(type: .keyDown, keycode: 23))
        XCTAssertTrue(listener.routeKeyEvent(type: .keyUp, keycode: 23))
        XCTAssertEqual(events.count, 2)
        guard events.count == 2 else { return }
        guard case .pressed = events[0] else {
            return XCTFail("physical source collision did not press")
        }
        guard case .released = events[1] else {
            return XCTFail("physical source collision did not release")
        }
    }

    func testMouseSourceSwallowsOnlyItsButtonAndAllowsModeSwitch() {
        let listener = KeybindingListener(
            source: .init(mouseButton: 2),
            modeSwitch: .key23
        )
        var events: [String] = []
        listener.onEvent = {
            switch $0 {
            case .pressed: events.append("pressed")
            case .released: events.append("released")
            case .modeSwitch: events.append("modeSwitch")
            }
        }

        XCTAssertFalse(
            listener.routeMouseEvent(type: .otherMouseDown, button: 3)
        )
        XCTAssertTrue(
            listener.routeMouseEvent(type: .otherMouseDown, button: 2)
        )
        XCTAssertTrue(listener.routeKeyEvent(type: .keyDown, keycode: 23))
        XCTAssertTrue(listener.routeKeyEvent(type: .keyUp, keycode: 23))
        XCTAssertTrue(
            listener.routeMouseEvent(type: .otherMouseUp, button: 2)
        )
        XCTAssertFalse(listener.routeKeyEvent(type: .keyDown, keycode: 2))

        XCTAssertEqual(events, ["pressed", "modeSwitch", "released"])
    }

    func testKeyBindingsSavedBeforeMouseSupportStillDecode() throws {
        let legacy = Data(#"{"keycode":23,"label":"5"}"#.utf8)
        let decoded = try JSONDecoder().decode(
            KeybindingListener.KeyBinding.self,
            from: legacy
        )
        XCTAssertTrue(decoded.hasSamePhysicalKey(as: .key23))
        XCTAssertFalse(
            decoded.hasSamePhysicalKey(as: .init(mouseButton: 23))
        )
    }

    func testGestureStateHeldLossSuppressesMatchingRelease() {
        var state = DictationGestureState()
        let start = Date(timeIntervalSince1970: 10)
        state.press(at: start)
        XCTAssertTrue(state.hasActiveCapture)
        state.recordingLost()
        XCTAssertFalse(state.hasActiveCapture)
        XCTAssertEqual(
            state.release(
                at: start.addingTimeInterval(1),
                tapThreshold: 0.3
            ),
            .ignored
        )
    }

    func testGestureStateToggleLossDoesNotSuppressNextRelease() {
        var state = DictationGestureState()
        let start = Date(timeIntervalSince1970: 20)
        state.press(at: start)
        XCTAssertEqual(
            state.release(
                at: start.addingTimeInterval(0.1),
                tapThreshold: 0.3
            ),
            .toggleOn
        )
        XCTAssertTrue(state.hasActiveCapture)
        state.recordingLost()
        XCTAssertFalse(state.toggleActive)
        XCTAssertFalse(state.ignoredRelease)
        XCTAssertEqual(
            state.release(
                at: start.addingTimeInterval(1),
                tapThreshold: 0.3
            ),
            .ignored
        )
        state.press(at: start.addingTimeInterval(2))
        XCTAssertEqual(
            state.release(
                at: start.addingTimeInterval(2.1),
                tapThreshold: 0.3
            ),
            .toggleOn
        )
    }

    func testGestureStateHeldManualFinalizeSuppressesMatchingRelease() {
        var state = DictationGestureState()
        let start = Date(timeIntervalSince1970: 30)
        state.press(at: start)
        state.finalizedManually()
        XCTAssertEqual(
            state.release(
                at: start.addingTimeInterval(1),
                tapThreshold: 0.3
            ),
            .ignored
        )
    }

    func testGestureStateToggleManualFinalizeDoesNotSuppressNextRelease() {
        var state = DictationGestureState()
        let start = Date(timeIntervalSince1970: 40)
        state.press(at: start)
        XCTAssertEqual(
            state.release(
                at: start.addingTimeInterval(0.1),
                tapThreshold: 0.3
            ),
            .toggleOn
        )
        state.finalizedManually()
        XCTAssertFalse(state.ignoredRelease)
        XCTAssertEqual(
            state.release(
                at: start.addingTimeInterval(1),
                tapThreshold: 0.3
            ),
            .ignored
        )
        state.press(at: start.addingTimeInterval(2))
        XCTAssertEqual(
            state.release(
                at: start.addingTimeInterval(2.1),
                tapThreshold: 0.3
            ),
            .toggleOn
        )
        XCTAssertTrue(state.hasActiveCapture)
        XCTAssertTrue(state.toggleActive)
    }

    func testGestureStateNormalTapAndHoldRemainIndependent() {
        var state = DictationGestureState()
        let start = Date(timeIntervalSince1970: 50)
        state.press(at: start)
        XCTAssertEqual(
            state.release(
                at: start.addingTimeInterval(0.1),
                tapThreshold: 0.3
            ),
            .toggleOn
        )
        state.recordingLost()
        state.press(at: start.addingTimeInterval(1))
        XCTAssertEqual(
            state.release(
                at: start.addingTimeInterval(2),
                tapThreshold: 0.3
            ),
            .finishHold
        )
    }

    func testGestureStateToggleStopsOnNextPressAndRelease() {
        var state = DictationGestureState()
        let start = Date(timeIntervalSince1970: 60)

        state.press(at: start)
        XCTAssertEqual(
            state.release(
                at: start.addingTimeInterval(0.1),
                tapThreshold: 0.3
            ),
            .toggleOn
        )
        XCTAssertTrue(state.hasActiveCapture)
        XCTAssertTrue(state.toggleActive)

        state.press(at: start.addingTimeInterval(1))
        XCTAssertEqual(
            state.release(
                at: start.addingTimeInterval(1.1),
                tapThreshold: 0.3
            ),
            .stopToggle
        )
        XCTAssertFalse(state.hasActiveCapture)
        XCTAssertFalse(state.toggleActive)
        XCTAssertNil(state.pressedAt)
    }
    func testModeSwitchRequiresHeldRecordingKey() {
        let listener = KeybindingListener(
            source: .mic,
            modeSwitch: .key23
        )
        var count = 0
        listener.onEvent = {
            if case .modeSwitch = $0 { count += 1 }
        }

        listener.handleModeSwitchKey()
        XCTAssertEqual(count, 0)

        listener.handleDictationKey(pressed: true)
        listener.handleModeSwitchKey()
        XCTAssertEqual(count, 1)
    }

    func testModeSwitchKeyRepeatAndReleaseRepress() {
        let listener = KeybindingListener(
            source: .mic,
            modeSwitch: .key23
        )
        var count = 0
        listener.onEvent = {
            if case .modeSwitch = $0 { count += 1 }
        }

        listener.handleDictationKey(pressed: true)
        listener.handleModeSwitchKey()
        listener.handleModeSwitchKey()
        XCTAssertEqual(count, 1)

        listener.handleModeSwitchKey(pressed: false)
        listener.handleModeSwitchKey()
        XCTAssertEqual(count, 2)
    }

    func testModeSwitchStopsAfterRecordingRelease() {
        let listener = KeybindingListener(
            source: .mic,
            modeSwitch: .key23
        )
        var count = 0
        listener.onEvent = {
            if case .modeSwitch = $0 { count += 1 }
        }

        listener.handleDictationKey(pressed: true)
        listener.handleModeSwitchKey()
        listener.handleDictationKey(pressed: false)
        listener.handleModeSwitchKey(pressed: false)
        listener.handleModeSwitchKey()

        XCTAssertEqual(count, 1)
    }

    func testChangingModeSwitchReleasesHeldRecordingBeforeReset() {
        let listener = KeybindingListener(
            source: .mic,
            modeSwitch: .key23
        )
        var events: [KeybindingListener.Event] = []
        listener.onEvent = { events.append($0) }

        listener.handleDictationKey(pressed: true)
        listener.handleModeSwitchKey()
        listener.setModeSwitch(.shift)
        listener.handleModeSwitchKey()

        XCTAssertEqual(events.count, 3)
        guard events.count == 3 else { return }
        guard case .pressed = events[0] else {
            return XCTFail("recording did not start")
        }
        guard case .modeSwitch = events[1] else {
            return XCTFail("mode switch was not delivered before reset")
        }
        guard case .released = events[2] else {
            return XCTFail("held recording was not released by reset")
        }
    }
    func testVoyagerChordRoutesSynchronouslyAndConsumesActiveKeys() {
        let listener = KeybindingListener(
            source: .init(keycode: 118, label: "F4"),
            modeSwitch: .init(keycode: 96, label: "F5")
        )
        var events: [KeybindingListener.Event] = []
        listener.onEvent = { events.append($0) }

        XCTAssertTrue(listener.routeKeyEvent(type: .keyDown, keycode: 118))
        XCTAssertTrue(listener.routeKeyEvent(type: .keyDown, keycode: 118))
        XCTAssertTrue(listener.routeKeyEvent(type: .keyDown, keycode: 96))
        XCTAssertTrue(listener.routeKeyEvent(type: .keyDown, keycode: 96))
        XCTAssertTrue(listener.routeKeyEvent(type: .keyUp, keycode: 96))
        XCTAssertTrue(listener.routeKeyEvent(type: .keyUp, keycode: 118))

        XCTAssertEqual(
            events.map {
                switch $0 {
                case .pressed: return "pressed"
                case .released: return "released"
                case .modeSwitch: return "modeSwitch"
                }
            },
            ["pressed", "modeSwitch", "released"]
        )
        let alone = KeybindingListener(
            source: .init(keycode: 118, label: "F4"),
            modeSwitch: .init(keycode: 96, label: "F5")
        )
        XCTAssertFalse(
            alone.routeKeyEvent(type: .keyDown, keycode: 96)
        )
        XCTAssertFalse(
            alone.routeKeyEvent(type: .keyUp, keycode: 96)
        )
    }

    func testFnFiveChordPreservesOrderingAndConsumesUntilKeyUp() {
        let listener = KeybindingListener(
            source: .fn,
            modeSwitch: .key23
        )
        var events: [KeybindingListener.Event] = []
        listener.onEvent = { events.append($0) }

        XCTAssertFalse(route(listener, .flagsChanged, 63, .maskSecondaryFn))
        XCTAssertTrue(route(listener, .keyDown, 23, .maskSecondaryFn))
        XCTAssertTrue(
            route(listener, .keyDown, 23, .maskSecondaryFn, repeatKey: true)
        )
        XCTAssertEqual(eventNames(events), ["pressed", "modeSwitch"])

        XCTAssertFalse(route(listener, .flagsChanged, 63))
        XCTAssertTrue(route(listener, .keyDown, 23, repeatKey: true))
        XCTAssertTrue(route(listener, .keyUp, 23))
        XCTAssertFalse(route(listener, .keyDown, 23))
        XCTAssertFalse(route(listener, .keyUp, 23))
        XCTAssertEqual(
            eventNames(events),
            ["pressed", "modeSwitch", "released"]
        )
    }

    func testMicShiftSwitchesOnlyOnModifierPressEdges() {
        let listener = KeybindingListener(
            source: .mic,
            modeSwitch: .shift
        )
        var events: [KeybindingListener.Event] = []
        listener.onEvent = { events.append($0) }

        XCTAssertTrue(route(listener, .keyDown, 176))
        XCTAssertFalse(route(listener, .flagsChanged, 56, .maskShift))
        XCTAssertFalse(
            route(listener, .flagsChanged, 59, [.maskShift, .maskControl])
        )
        XCTAssertFalse(route(listener, .flagsChanged, 59, .maskShift))
        XCTAssertFalse(route(listener, .flagsChanged, 56))
        XCTAssertFalse(route(listener, .flagsChanged, 56, .maskShift))
        XCTAssertEqual(
            eventNames(events),
            ["pressed", "modeSwitch", "modeSwitch"]
        )

        XCTAssertTrue(route(listener, .keyUp, 176, .maskShift))
        XCTAssertFalse(route(listener, .flagsChanged, 56))
        XCTAssertFalse(route(listener, .flagsChanged, 56, .maskShift))
        XCTAssertEqual(
            eventNames(events),
            ["pressed", "modeSwitch", "modeSwitch", "released"]
        )
    }

    func testMicFnSwitchesWithoutReleasingRecording() {
        let listener = KeybindingListener(
            source: .mic,
            modeSwitch: .fn
        )
        var events: [KeybindingListener.Event] = []
        listener.onEvent = { events.append($0) }

        XCTAssertTrue(route(listener, .keyDown, 176))
        XCTAssertFalse(route(listener, .flagsChanged, 63, .maskSecondaryFn))
        XCTAssertFalse(
            route(
                listener,
                .flagsChanged,
                56,
                [.maskSecondaryFn, .maskShift]
            )
        )
        XCTAssertFalse(route(listener, .flagsChanged, 56, .maskSecondaryFn))
        XCTAssertFalse(route(listener, .flagsChanged, 63))
        XCTAssertEqual(eventNames(events), ["pressed", "modeSwitch"])
        XCTAssertFalse(route(listener, .flagsChanged, 63, .maskSecondaryFn))
        XCTAssertTrue(route(listener, .keyUp, 176, .maskSecondaryFn))
        XCTAssertFalse(route(listener, .flagsChanged, 63))
        XCTAssertFalse(route(listener, .flagsChanged, 63, .maskSecondaryFn))
        XCTAssertEqual(
            eventNames(events),
            ["pressed", "modeSwitch", "modeSwitch", "released"]
        )
    }

    func testCustomSourceDoesNotSwitchForPreviouslyHeldModifier() {
        let listener = KeybindingListener(
            source: .init(keycode: 118, label: "F4"),
            modeSwitch: .shift
        )
        var events: [KeybindingListener.Event] = []
        listener.onEvent = { events.append($0) }

        XCTAssertFalse(route(listener, .flagsChanged, 56, .maskShift))
        XCTAssertEqual(eventNames(events), [])
        XCTAssertTrue(route(listener, .keyDown, 118, .maskShift))
        XCTAssertFalse(
            route(listener, .flagsChanged, 59, [.maskShift, .maskControl])
        )
        XCTAssertFalse(route(listener, .flagsChanged, 59, .maskShift))
        XCTAssertEqual(eventNames(events), ["pressed"])
        XCTAssertFalse(route(listener, .flagsChanged, 56))
        XCTAssertFalse(route(listener, .flagsChanged, 56, .maskShift))
        XCTAssertTrue(route(listener, .keyUp, 118, .maskShift))
        XCTAssertEqual(
            eventNames(events),
            ["pressed", "modeSwitch", "released"]
        )
    }

    private func route(
        _ listener: KeybindingListener,
        _ type: CGEventType,
        _ keycode: CGKeyCode,
        _ flags: CGEventFlags = [],
        repeatKey: Bool = false
    ) -> Bool {
        let event = CGEvent(
            keyboardEventSource: nil,
            virtualKey: keycode,
            keyDown: type == .keyDown
        )!
        event.type = type
        event.flags = flags
        event.setIntegerValueField(
            .keyboardEventAutorepeat,
            value: repeatKey ? 1 : 0
        )
        return listener.routeEvent(type: type, event: event)
    }

    private func eventNames(
        _ events: [KeybindingListener.Event]
    ) -> [String] {
        events.map {
            switch $0 {
            case .pressed: return "pressed"
            case .released: return "released"
            case .modeSwitch: return "modeSwitch"
            }
        }
    }
}
