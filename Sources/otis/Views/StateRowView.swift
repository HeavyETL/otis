import AppKit

/// Status line row ("Recording", "Idle · Hold Fn to
/// dictate"). A custom view keeps its width out of the
/// shared title column (see stateLabel).
@MainActor
final class StateRowView: NSView {
    private let label = NSTextField(
        labelWithString: ""
    )
    private let insetX: CGFloat = 14
    private let verticalPadding: CGFloat = 8
    private let width: CGFloat = 300

    init() {
        super.init(frame: NSRect(
            x: 0, y: 0, width: 250, height: 32
        ))
        label.font = .menuFont(ofSize: 0)
        label.textColor = .secondaryLabelColor
        label.alignment = .left
        label.maximumNumberOfLines = 0
        label.lineBreakMode = .byWordWrapping
        addSubview(label)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError()
    }

    func setText(_ text: String) {
        label.stringValue = text
        let textWidth = width - insetX * 2
        let size = label.sizeThatFits(NSSize(
            width: textWidth,
            height: .greatestFiniteMagnitude
        ))
        label.frame = NSRect(
            x: insetX,
            y: verticalPadding,
            width: textWidth,
            height: ceil(size.height)
        )
        setFrameSize(NSSize(
            width: width,
            height: label.frame.height + verticalPadding * 2
        ))
    }
}
