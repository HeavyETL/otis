import AppKit
import ApplicationServices
import CoreGraphics
import Foundation

final class KeybindingListener {
    enum Event { case pressed, released, modeSwitch }
    enum ListenerError: Error { case tapCreateFailed }

    struct KeyBinding: Equatable, Hashable, Codable {
        enum Special: String, Codable {
            case fn
            case shift
        }

        let special: Special?
        let keycode: Int64?
        let mouseButton: Int64?
        let label: String

        init(special: Special, label: String? = nil) {
            self.special = special
            self.keycode = nil
            self.mouseButton = nil
            self.label = label ?? (special == .fn ? "Fn (Globe)" : "Shift")
        }

        init(keycode: Int64, label: String) {
            self.special = nil
            self.keycode = keycode
            self.mouseButton = nil
            self.label = label
        }

        // Buttons 0 and 1 are refused by capture: binding them would
        // swallow primary/secondary clicks system-wide.
        init(mouseButton: Int64) {
            self.special = nil
            self.keycode = nil
            self.mouseButton = mouseButton
            self.label = mouseButton == 2
                ? "Middle Mouse Button"
                : "Mouse Button \(mouseButton + 1)"
        }

        static let fn = KeyBinding(special: .fn)
        static let shift = KeyBinding(special: .shift)
        static let mic = KeyBinding(keycode: 176, label: "F5 (Mic key)")
        static let key23 = KeyBinding(keycode: 23, label: "5")

        var menuTitle: String { label }
        var idleHint: String {
            "Hold \(label) to dictate"
        }
        func hasSamePhysicalKey(as other: KeyBinding) -> Bool {
            special == other.special && keycode == other.keycode
                && mouseButton == other.mouseButton
        }

        static func keyName(for event: NSEvent) -> String {
            if let chars = event.charactersIgnoringModifiers,
               !chars.isEmpty,
               chars.unicodeScalars.allSatisfy({
                   !CharacterSet.controlCharacters.contains($0)
               }) {
                return chars
            }
            let code = event.keyCode
            let names: [UInt16: String] = [
                36: "Return", 48: "Tab", 49: "Space", 51: "Delete",
                53: "Escape", 55: "Command", 54: "Right Command",
                56: "Shift", 60: "Right Shift", 57: "Caps Lock",
                58: "Option", 61: "Right Option", 59: "Control",
                62: "Right Control", 71: "Keypad Clear", 76: "Keypad Enter",
                117: "Forward Delete", 115: "Home", 119: "End",
                116: "Page Up", 121: "Page Down", 123: "Left Arrow",
                124: "Right Arrow", 125: "Down Arrow", 126: "Up Arrow",
                122: "F1", 120: "F2", 99: "F3", 118: "F4",
                96: "F5", 97: "F6", 98: "F7", 100: "F8",
                101: "F9", 109: "F10", 103: "F11", 111: "F12",
                105: "F13", 107: "F14", 113: "F15", 106: "F16",
                65: "Keypad .", 67: "Keypad *", 69: "Keypad +",
                75: "Keypad /", 78: "Keypad -", 81: "Keypad ="
            ]
            return names[code] ?? "Key \(code)"
        }
    }

    static let defaultModeSwitch: KeyBinding = .key23

    private let mask: CGEventFlags
    var onEvent: ((Event) -> Void)?
    var onFailure: ((ListenerError) -> Void)?
    private var tap: CFMachPort?
    private var runLoopSource: CFRunLoopSource?
    private var isPressed = false
    private var isFnPressed = false
    private var isShiftPressed = false
    private var isModeSwitchPressed = false
    fileprivate var isDictationKeyPressed = false
    fileprivate var source: KeyBinding
    fileprivate var modeSwitch: KeyBinding

    init(
        mask: CGEventFlags = .maskSecondaryFn,
        source: KeyBinding = .fn,
        modeSwitch: KeyBinding = .key23
    ) {
        self.mask = mask
        self.source = source
        self.modeSwitch = modeSwitch
    }

    // Release first: switching mid-hold would otherwise leave the old
    // source's press with no matching release, stuck recording forever.
    func setSource(_ source: KeyBinding) {
        resetPressedState()
        self.source = source
    }

    func setModeSwitch(_ modeSwitch: KeyBinding) {
        resetPressedState()
        self.modeSwitch = modeSwitch
    }

    private func resetPressedState() {
        if isPressed {
            isPressed = false
            onEvent?(.released)
        }
        if isDictationKeyPressed {
            isDictationKeyPressed = false
            onEvent?(.released)
        }
        isModeSwitchPressed = false
    }
    func start() throws {
        guard tap == nil else { return }
        let mask: CGEventMask =
            (1 << CGEventType.flagsChanged.rawValue)
            | (1 << CGEventType.keyDown.rawValue)
            | (1 << CGEventType.keyUp.rawValue)
            | (1 << CGEventType.otherMouseDown.rawValue)
            | (1 << CGEventType.otherMouseUp.rawValue)
        let userInfo = Unmanaged.passUnretained(self).toOpaque()

        // .defaultTap (not .listenOnly): needed to swallow the mic key.
        guard
            let tap = CGEvent.tapCreate(
                tap: .cgSessionEventTap,
                place: .headInsertEventTap,
                options: .defaultTap,
                eventsOfInterest: mask,
                callback: keybindingCallback,
                userInfo: userInfo
            )
        else {
            throw ListenerError.tapCreateFailed
        }
        let source = CFMachPortCreateRunLoopSource(
            kCFAllocatorDefault,
            tap,
            0
        )
        CFRunLoopAddSource(
            CFRunLoopGetMain(),
            source,
            .commonModes
        )
        CGEvent.tapEnable(tap: tap, enable: true)
        self.tap = tap
        self.runLoopSource = source
    }
    func stop() {
        if let tap {
            CGEvent.tapEnable(tap: tap, enable: false)
        }
        if let source = runLoopSource {
            CFRunLoopRemoveSource(
                CFRunLoopGetMain(),
                source,
                .commonModes
            )
        }
        tap = nil
        runLoopSource = nil
    }
    @discardableResult
    func routeEvent(type: CGEventType, event: CGEvent) -> Bool {
        if type == .flagsChanged {
            handle(type: type, event: event)
            return false
        }
        if type == .otherMouseDown || type == .otherMouseUp {
            return routeMouseEvent(
                type: type,
                button: event.getIntegerValueField(.mouseEventButtonNumber)
            )
        }
        return routeKeyEvent(
            type: type,
            keycode: event.getIntegerValueField(.keyboardEventKeycode)
        )
    }

    @discardableResult
    func routeMouseEvent(type: CGEventType, button: Int64) -> Bool {
        guard source.mouseButton == button else { return false }
        handleDictationKey(pressed: type == .otherMouseDown)
        return true
    }

    @discardableResult
    func routeKeyEvent(
        type: CGEventType,
        keycode: Int64
    ) -> Bool {
        guard type == .keyDown || type == .keyUp else { return false }
        let pressed = type == .keyDown
        if source.keycode == keycode {
            handleDictationKey(pressed: pressed)
            return true
        }
        guard modeSwitch.keycode == keycode else { return false }
        guard isModeSwitchPressed
            || (pressed && (isPressed || isDictationKeyPressed))
        else { return false }
        handleModeSwitchKey(pressed: pressed)
        return true
    }

    fileprivate func handle(type: CGEventType, event: CGEvent) {
        guard type == .flagsChanged else { return }
        let fn = event.flags.contains(mask)
        let shift = event.flags.contains(.maskShift)
        let fnChanged = fn != isFnPressed
        let shiftChanged = shift != isShiftPressed
        isFnPressed = fn
        isShiftPressed = shift

        if source.special == .fn, fnChanged, fn != isPressed {
            isPressed = fn
            onEvent?(fn ? .pressed : .released)
            return
        }
        guard isPressed || isDictationKeyPressed else { return }
        switch modeSwitch.special {
        case .shift where shift && shiftChanged:
            onEvent?(.modeSwitch)
        case .fn where fn && fnChanged:
            onEvent?(.modeSwitch)
        default:
            break
        }
    }

    func handleDictationKey(pressed: Bool) {
        guard pressed != isDictationKeyPressed else { return }
        isDictationKeyPressed = pressed
        onEvent?(pressed ? .pressed : .released)
    }

    func handleModeSwitchKey(pressed: Bool = true) {
        guard !pressed || isDictationKeyPressed || isPressed else { return }
        guard pressed != isModeSwitchPressed else { return }
        isModeSwitchPressed = pressed
        if pressed {
            onEvent?(.modeSwitch)
        }
    }

    func recoverPressedState() {
        resetPressedState()
        let flags = CGEventSource.flagsState(.combinedSessionState)
        isFnPressed = flags.contains(mask)
        isShiftPressed = flags.contains(.maskShift)
    }
    fileprivate func handleDisabledTap() {
        recoverPressedState()
        guard AXIsProcessTrusted() else {
            stop()
            onFailure?(.tapCreateFailed)
            return
        }
        guard let tap else { return }
        CGEvent.tapEnable(tap: tap, enable: true)
        FileHandle.standardError.write(Data("↻ hotkey tap re-enabled\n".utf8))
    }
}
private func keybindingCallback(
    proxy: CGEventTapProxy,
    type: CGEventType,
    event: CGEvent,
    userInfo: UnsafeMutableRawPointer?
) -> Unmanaged<CGEvent>? {
    guard let userInfo else { return Unmanaged.passUnretained(event) }
    let monitor = Unmanaged<KeybindingListener>
        .fromOpaque(userInfo)
        .takeUnretainedValue()
    if type == .tapDisabledByTimeout
        || type == .tapDisabledByUserInput {
        DispatchQueue.main.async {
            monitor.handleDisabledTap()
        }
        return Unmanaged.passUnretained(event)
    }
    if monitor.routeEvent(type: type, event: event) {
        return nil
    }
    return Unmanaged.passUnretained(event)
}
