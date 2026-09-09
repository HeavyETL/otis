import AppKit
import Combine
import SwiftUI

/// "Launch at login" row observing the shared service status.
@MainActor
final class LoginRowView: NSView {

    // Hand-drawn. NSSwitch and the SwiftUI switch style
    // draw gray in a menu: the app is an accessory and
    // never active, and inactive apps get the dimmed
    // control style, with no public override. Geometry
    // and colors sampled from the Wi-Fi panel toggle.
    private struct LoginSwitch: View {
        @ObservedObject var model: LoginItemState

        var body: some View {
            Group {
                if let isEnabled = model.isEnabled {
                    Capsule()
                        .fill(
                            isEnabled
                                ? Color(
                                    nsColor: .controlAccentColor
                                  )
                                : Color.primary.opacity(0.2)
                        )
                        .frame(width: 54, height: 24)
                        .overlay(
                            alignment: isEnabled
                                ? .trailing : .leading
                        ) {
                            Capsule()
                                .fill(
                                    isEnabled
                                        ? Color(
                                            red: 0.882,
                                            green: 0.922,
                                            blue: 0.996
                                          )
                                        : .white
                                )
                                .frame(
                                    width: 32,
                                    height: 20
                                )
                                .padding(2)
                                .shadow(
                                    color: .black
                                        .opacity(0.25),
                                    radius: 1,
                                    y: 0.5
                                )
                        }
                        .animation(
                            .easeOut(duration: 0.15),
                            value: isEnabled
                        )
                }
            }
            .frame(width: 54, height: 24)
        }
    }

    private enum Layout {
        static let rowHeight: CGFloat = 26
        static let contentInset: CGFloat = 14
        static let hoverHorizontalInset: CGFloat = 10
        static let hoverVerticalInset: CGFloat = 2
        static let hoverRadius: CGFloat = 11
        static let titleX: CGFloat = 38
    }
    private let label = NSTextField(
        labelWithString: "Launch at login"
    )
    private let model: LoginItemState
    private let host: NSHostingView<LoginSwitch>
    private var isHovered = false
    private var trackingArea: NSTrackingArea?
    private var statusSink: AnyCancellable?

    init(loginItem: LoginItemState) {
        model = loginItem
        host = NSHostingView(
            rootView: LoginSwitch(model: model)
        )
        // 250 is a floor; rebuild() widens the row
        // to the final menu width.
        super.init(
            frame: NSRect(
                x: 0, y: 0,
                width: 250, height: Layout.rowHeight
            )
        )
        label.font = .menuFont(ofSize: 0)
        label.sizeToFit()
        label.setFrameOrigin(NSPoint(
            x: Layout.titleX,
            y: (Layout.rowHeight - label.frame.height) / 2
        ))
        let size = host.fittingSize
        host.frame = NSRect(
            x: frame.width - size.width - Layout.contentInset,
            y: (Layout.rowHeight - size.height) / 2,
            width: size.width,
            height: size.height
        )
        host.autoresizingMask = [.minXMargin]
        addSubview(label)
        addSubview(host)
        setAccessibilityElement(true)
        setAccessibilityRole(.checkBox)
        setAccessibilityLabel(label.stringValue)
        setAccessibilityChildren([])
        statusSink = model.$isEnabled
            .sink { [weak self] enabled in
                guard let self else { return }
                let canToggle = model.isAvailable && enabled != nil
                label.textColor = canToggle
                    ? .labelColor : .disabledControlTextColor
                host.isHidden = enabled == nil
                if !canToggle { isHovered = false }
                setAccessibilityEnabled(canToggle)
                setAccessibilityValue(
                    enabled.map { NSNumber(value: $0) }
                )
                needsDisplay = true
            }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError()
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let trackingArea {
            removeTrackingArea(trackingArea)
        }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.activeAlways, .mouseEnteredAndExited],
            owner: self,
            userInfo: nil
        )
        trackingArea = area
        addTrackingArea(area)
    }

    override func mouseEntered(with event: NSEvent) {
        guard model.isAvailable, model.isEnabled != nil else { return }
        isHovered = true
        needsDisplay = true
    }

    override func mouseExited(with event: NSEvent) {
        isHovered = false
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        guard isHovered, model.isAvailable,
              model.isEnabled != nil
        else { return }
        let inset = bounds.insetBy(
            dx: Layout.hoverHorizontalInset,
            dy: Layout.hoverVerticalInset
        )
        let path = NSBezierPath(
            roundedRect: inset,
            xRadius: Layout.hoverRadius,
            yRadius: Layout.hoverRadius
        )
        NSColor.selectedContentBackgroundColor
            .withAlphaComponent(0.16)
            .setFill()
        path.fill()
    }


    // Menu tracking does not send clicks to the
    // hosting view, so the row must take them.
    override func hitTest(
        _ point: NSPoint
    ) -> NSView? {
        super.hitTest(point) == nil ? nil : self
    }

    override func mouseUp(with event: NSEvent) {
        let point = convert(
            event.locationInWindow, from: nil
        )
        guard host.frame
            .insetBy(dx: -4, dy: -4)
            .contains(point)
        else { return }
        _ = toggle()
    }

    override func accessibilityPerformPress() -> Bool {
        toggle()
    }

    private func toggle() -> Bool {
        guard model.isAvailable, let isEnabled = model.isEnabled
        else { return false }
        model.setEnabled(!isEnabled)
        return true
    }
}
