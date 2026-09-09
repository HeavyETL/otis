import AppKit

/// Custom menu row with a neutral Control Center-style hover state.
@MainActor
class MenuRowView: NSView {
    private var title: String
    private let icon: NSImage?
    private let trailingIcon: NSImage?
    private var displayedIcon: NSImage?
    private var value: String?
    private var permissionCount = 0
    private var checked: Bool
    private var enabled: Bool
    private let hasSubmenu: Bool
    private let reservesCheckmarkColumn: Bool
    private let onClick: (() -> Void)?
    private var isHovered = false
    private var trackingArea: NSTrackingArea?

    init(
        title: String,
        value: String? = nil,
        icon: NSImage? = nil,
        trailingIcon: NSImage? = nil,
        checked: Bool = false,
        enabled: Bool = true,
        hasSubmenu: Bool = false,
        reservesCheckmarkColumn: Bool = false,
        onClick: (() -> Void)? = nil
    ) {
        self.title = title
        self.value = value
        self.icon = icon
        self.trailingIcon = trailingIcon
        self.displayedIcon = icon
        self.checked = checked
        self.enabled = enabled
        self.hasSubmenu = hasSubmenu
        self.reservesCheckmarkColumn = reservesCheckmarkColumn
        self.onClick = onClick
        super.init(frame: NSRect(x: 0, y: 0, width: 250, height: 26))
        wantsLayer = true
        addTrackingAreaIfNeeded()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }
    func setChecked(_ checked: Bool) {
        guard self.checked != checked else { return }
        self.checked = checked
        needsDisplay = true
    }

    func setEnabled(_ enabled: Bool) {
        guard self.enabled != enabled else { return }
        self.enabled = enabled
        if !enabled {
            isHovered = false
        }
        needsDisplay = true
    }

    func setValue(_ value: String) {
        guard self.value != value else { return }
        self.value = value
        needsDisplay = true
    }

    func setPermissionCount(_ count: Int) {
        let count = max(0, count)
        guard permissionCount != count || !isAccessibilityElement() else {
            return
        }
        let permissions = count == 1 ? "permission" : "permissions"
        setAccessibilityElement(true)
        setAccessibilityRole(.menuItem)
        setAccessibilityLabel(
            count > 0
                ? "\(title), \(count) \(permissions) needed"
                : title
        )
        setAccessibilityChildren([])
        permissionCount = count
        needsDisplay = true
    }

    func setTitle(_ title: String) {
        guard self.title != title else { return }
        self.title = title
        needsDisplay = true
    }

    func setIconAvailable(_ available: Bool) {
        displayedIcon = available
            ? icon?.withSymbolConfiguration(
                .init(paletteColors: [
                    .selectedContentBackgroundColor
                        .withAlphaComponent(0.9)
                ])
            )
            : icon
        displayedIcon?.isTemplate = false
        needsDisplay = true
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        addTrackingAreaIfNeeded()
    }

    private func addTrackingAreaIfNeeded() {
        if let trackingArea { removeTrackingArea(trackingArea) }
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
        isHovered = enabled
        needsDisplay = true
    }

    override func mouseExited(with event: NSEvent) {
        isHovered = false
        needsDisplay = true
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        super.hitTest(point) == nil ? nil : self
    }

    override func mouseUp(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        guard enabled, bounds.contains(point) else { return }
        onClick?()
    }

    override func accessibilityPerformPress() -> Bool {
        guard enabled, let onClick else { return false }
        onClick()
        return true
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        let inset = bounds.insetBy(dx: 10, dy: 2)
        if isHovered {
            let path = NSBezierPath(
                roundedRect: inset,
                xRadius: 11,
                yRadius: 11
            )
            NSColor.selectedContentBackgroundColor
                .withAlphaComponent(0.16)
                .setFill()
            path.fill()
        }

        let font = NSFont.menuFont(ofSize: 0)
        let textY = (bounds.height - font.capHeight) / 2 - 4
        let checkX: CGFloat = 22
        let iconX: CGFloat = reservesCheckmarkColumn ? 42 : 14
        let titleX = iconX + 28
        let trailingInset: CGFloat = 20
        let columnGap: CGFloat = 8
        let iconRect = NSRect(
            x: iconX, y: (bounds.height - 16) / 2,
            width: 16, height: 16
        )
        displayedIcon?.draw(
            in: iconRect, from: .zero,
            operation: .sourceOver, fraction: enabled ? 1 : 0.45
        )

        if checked {
            let check = NSImage(
                systemSymbolName: "checkmark",
                accessibilityDescription: nil
            )?.withSymbolConfiguration(
                .init(pointSize: 14, weight: .semibold)
                    .applying(.init(paletteColors: [.labelColor]))
            )
            check?.draw(
                in: NSRect(
                    x: checkX - 1, y: (bounds.height - 14) / 2,
                    width: 14, height: 14
                ), from: .zero, operation: .sourceOver,
                fraction: enabled ? 1 : 0.45
            )
        }

        let color = enabled
            ? NSColor.labelColor
            : NSColor.disabledControlTextColor
        let titleAttributes: [NSAttributedString.Key: Any] = [
            .font: font, .foregroundColor: color,
            .paragraphStyle: Self.paragraphStyle(alignment: .left)
        ]
        let trailingFont = permissionCount > 0
            ? NSFont.menuFont(ofSize: 11)
            : font
        let trailingValue = permissionCount > 0
            ? "Permissions needed"
            : value
        let badgeSize: CGFloat = 18
        let badgeSpace: CGFloat = permissionCount > 0 ? badgeSize + 6 : 0
        let trailingAttributes: [NSAttributedString.Key: Any] = [
            .font: trailingFont,
            .foregroundColor: enabled
                ? NSColor.secondaryLabelColor
                : NSColor.disabledControlTextColor,
            .paragraphStyle: Self.paragraphStyle(alignment: .right)
        ]
        let availableWidth = max(
            0, bounds.width - titleX - columnGap - trailingInset
                - badgeSpace
        )
        let naturalTitleWidth = (title as NSString).size(
            withAttributes: titleAttributes
        ).width
        let minimumTitleWidth = min(naturalTitleWidth, availableWidth)
        let trailingWidth: CGFloat
        if let trailingValue {
            let naturalWidth = (trailingValue as NSString).size(
                withAttributes: trailingAttributes
            ).width
            trailingWidth = min(
                naturalWidth,
                max(0, availableWidth - minimumTitleWidth)
            ) + badgeSpace
        } else {
            trailingWidth = hasSubmenu ? 12 : (trailingIcon == nil ? 0 : 16)
        }
        let trailingX = bounds.width - trailingInset - trailingWidth
        let titleWidth = max(0, trailingX - columnGap - titleX)
        (title as NSString).draw(
            in: NSRect(
                x: titleX, y: textY,
                width: titleWidth, height: font.pointSize + 4
            ),
            withAttributes: titleAttributes
        )

        if let trailingValue {
            let trailingTextY = (bounds.height - trailingFont.capHeight)
                / 2 - 4
            (trailingValue as NSString).draw(
                in: NSRect(
                    x: trailingX, y: trailingTextY,
                    width: trailingWidth - badgeSpace,
                    height: trailingFont.pointSize + 4
                ),
                withAttributes: trailingAttributes
            )
        } else if let trailingIcon {
            trailingIcon.draw(
                in: NSRect(
                    x: trailingX, y: (bounds.height - 16) / 2,
                    width: 16, height: 16
                ), from: .zero, operation: .sourceOver,
                fraction: enabled ? 1 : 0.45
            )
        } else if hasSubmenu {
            let arrow = NSImage(
                systemSymbolName: "chevron.right",
                accessibilityDescription: nil
            )
            arrow?.draw(
                in: NSRect(
                    x: trailingX, y: (bounds.height - 12) / 2,
                    width: 12, height: 12
                ), from: .zero, operation: .sourceOver,
                fraction: enabled ? 1 : 0.45
            )
        }

        if permissionCount > 0 {
            let badgeRect = NSRect(
                x: bounds.width - trailingInset - badgeSize,
                y: (bounds.height - badgeSize) / 2,
                width: badgeSize, height: badgeSize
            )
            NSColor.systemRed.setFill()
            NSBezierPath(ovalIn: badgeRect).fill()
            let count = "\(permissionCount)" as NSString
            let attributes: [NSAttributedString.Key: Any] = [
                .font: NSFont.systemFont(ofSize: 11, weight: .semibold),
                .foregroundColor: NSColor.white
            ]
            let size = count.size(withAttributes: attributes)
            count.draw(
                at: NSPoint(
                    x: badgeRect.midX - size.width / 2,
                    y: badgeRect.midY - size.height / 2
                ),
                withAttributes: attributes
            )
        }
    }

    private static func paragraphStyle(
        alignment: NSTextAlignment
    ) -> NSParagraphStyle {
        let style = NSMutableParagraphStyle()
        style.alignment = alignment
        style.lineBreakMode = .byTruncatingTail
        return style
    }

}
