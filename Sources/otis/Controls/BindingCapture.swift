import AppKit

@MainActor
final class BindingCapture {
    enum Target {
        case hotkey
        case modeSwitch
    }

    private var alert: NSAlert?
    private var monitor: Any?
    private var activeTarget: Target?

    var isActive: Bool { activeTarget != nil }

    func begin(
        target: Target,
        conflict: KeybindingListener.KeyBinding,
        in window: NSWindow?,
        onCaptured: @escaping (
            KeybindingListener.KeyBinding
        ) -> Void
    ) {
        cancel()
        let alert = NSAlert()
        alert.messageText = target == .hotkey
            ? "Press a recording key or mouse button"
            : "Press a mode switch key"
        alert.informativeText = "Press Escape to cancel."
        alert.addButton(withTitle: "Cancel")
        self.alert = alert
        self.activeTarget = target
        monitor = NSEvent.addLocalMonitorForEvents(
            matching: target == .hotkey
                ? [.keyDown, .flagsChanged, .otherMouseDown]
                : [.keyDown, .flagsChanged]
        ) { [weak self] event in
            guard let self else { return event }
            if event.type == .otherMouseDown {
                self.finish(
                    .init(mouseButton: Int64(event.buttonNumber)),
                    conflict: conflict,
                    alert: alert,
                    onCaptured: onCaptured
                )
                return nil
            }
            if event.keyCode == 53 {
                self.cancel()
                return nil
            }
            guard event.type == .keyDown else {
                let key: String
                switch event.keyCode {
                case 63: key = "Fn"
                case 56, 60: key = "Shift"
                case 54, 55: key = "Command"
                case 58, 61: key = "Option"
                case 59, 62: key = "Control"
                case 57: key = "Caps Lock"
                default: key = "This key"
                }
                alert.informativeText = "\(key) can't be used here."
                return event
            }
            self.finish(
                KeybindingListener.KeyBinding(
                    keycode: Int64(event.keyCode),
                    label: KeybindingListener.KeyBinding
                        .keyName(for: event)
                ),
                conflict: conflict,
                alert: alert,
                onCaptured: onCaptured
            )
            return nil
        }
        alert.beginSheetModal(
            for: window ?? NSWindow()
        ) { [weak self, weak alert] _ in
            guard self?.alert === alert else { return }
            self?.clearState()
        }
    }

    private func finish(
        _ binding: KeybindingListener.KeyBinding,
        conflict: KeybindingListener.KeyBinding,
        alert: NSAlert,
        onCaptured: (KeybindingListener.KeyBinding) -> Void
    ) {
        if binding.hasSamePhysicalKey(as: conflict) {
            alert.informativeText = "That key is already in use."
            return
        }
        cancel()
        onCaptured(binding)
    }

    func cancel() {
        let a = alert
        clearState()
        a?.window.close()
    }

    private func clearState() {
        if let monitor {
            NSEvent.removeMonitor(monitor)
        }
        monitor = nil
        alert = nil
        activeTarget = nil
    }
}
