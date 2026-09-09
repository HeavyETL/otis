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
            ? "Press a recording key"
            : "Press a mode switch key"
        alert.informativeText = "Press Escape to cancel."
        alert.addButton(withTitle: "Cancel")
        self.alert = alert
        self.activeTarget = target
        monitor = NSEvent.addLocalMonitorForEvents(
            matching: [.keyDown, .flagsChanged]
        ) { [weak self] event in
            guard let self else { return event }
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
            let binding = KeybindingListener.KeyBinding(
                keycode: Int64(event.keyCode),
                label: KeybindingListener.KeyBinding
                    .keyName(for: event)
            )
            if binding.hasSamePhysicalKey(as: conflict) {
                alert.informativeText =
                    "That key is already in use."
                return nil
            }
            self.cancel()
            onCaptured(binding)
            return nil
        }
        alert.beginSheetModal(
            for: window ?? NSWindow()
        ) { [weak self, weak alert] _ in
            guard self?.alert === alert else { return }
            self?.clearState()
        }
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
