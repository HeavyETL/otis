import AppKit
import ApplicationServices

/// Finds the on-screen caret position of the focused text element via the
/// Accessibility API (same permission the daemon already holds for key
/// injection). Returns nil when the focused app doesn't publish caret bounds
/// (some Electron apps, terminals); callers fall back to fading in place.
enum CaretLocator {
    /// Apps announced to this session, keyed by pid so a relaunched app
    /// gets the flag again.
    @MainActor private static var announcedPIDs: Set<pid_t> = []

    /// Caret rect in AppKit screen coordinates, nil if unavailable. On
    /// failure, announces this daemon as an assistive client to the focused
    /// app so gated accessibility trees (Chromium, Electron) light up for
    /// the next dictation.
    @MainActor
    static func caretRect() -> NSRect? {
        if let rect = lookup() { return rect }
        announceAssistiveClient()
        return nil
    }

    /// Chromium and Electron keep their accessibility tree dormant until an
    /// assistive client announces itself. Electron honors the documented
    /// AXManualAccessibility attribute; Chromium proper watches for
    /// AXEnhancedUserInterface, the flag VoiceOver sets. Set both - apps
    /// that don't know an attribute just refuse it. The tree builds
    /// asynchronously, so the first dictation into a fresh app still fades
    /// in place; darting starts on a later one.
    @MainActor
    private static func announceAssistiveClient() {
        guard let app = NSWorkspace.shared.frontmostApplication else { return }
        let pid = app.processIdentifier
        guard !announcedPIDs.contains(pid) else { return }
        announcedPIDs.insert(pid)
        let element = AXUIElementCreateApplication(pid)
        let manual = AXUIElementSetAttributeValue(
            element, "AXManualAccessibility" as CFString, kCFBooleanTrue
        )
        let enhanced = AXUIElementSetAttributeValue(
            element, "AXEnhancedUserInterface" as CFString, kCFBooleanTrue
        )
        let msg = "announced assistive client to"
            + " \(app.localizedName ?? "app")"
            + " (manual: \(manual.rawValue),"
            + " enhanced: \(enhanced.rawValue))"
        log(msg)
    }

    private static func lookup() -> NSRect? {
        let frontmost = NSWorkspace.shared.frontmostApplication
        let app = frontmost?.localizedName ?? "unknown app"
        // Ask the frontmost app for its focused element rather than the
        // system-wide element; Chromium answers the former more reliably.
        let root: AXUIElement = frontmost.map {
            AXUIElementCreateApplication(
                $0.processIdentifier
            )
        } ?? AXUIElementCreateSystemWide()
        var focusedRef: CFTypeRef?
        let focusErr = AXUIElementCopyAttributeValue(
            root, kAXFocusedUIElementAttribute as CFString, &focusedRef
        )
        guard focusErr == .success,
            let focusedRef, CFGetTypeID(focusedRef) == AXUIElementGetTypeID()
        else {
            log("no focused element in \(app) (AXError \(focusErr.rawValue))")
            return nil
        }
        let element = focusedRef as! AXUIElement

        var rangeRef: CFTypeRef?
        let rangeErr = AXUIElementCopyAttributeValue(
            element, kAXSelectedTextRangeAttribute as CFString, &rangeRef
        )
        guard rangeErr == .success,
            let rangeRef, CFGetTypeID(rangeRef) == AXValueGetTypeID()
        else {
            let msg = "exposes no selected text range"
                + " (AXError \(rangeErr.rawValue))"
            log("\(app) \(msg)")
            return nil
        }
        var range = CFRange()
        guard AXValueGetValue(rangeRef as! AXValue, .cfRange, &range) else {
            log("\(app) returned a non-range AXValue")
            return nil
        }

        // A zero-length range is the insertion point. Some apps return an
        // empty rect for it, so retry over the character just before it.
        if let rect = bounds(
            of: CFRange(location: range.location, length: 0),
            in: element,
            app: app
        ) {
            return rect
        }
        if range.location > 0,
           let rect = bounds(
               of: CFRange(
                   location: range.location - 1,
                   length: 1
               ),
               in: element,
               app: app
           ) {
            return rect
        }
        log("\(app) has no usable bounds at caret location \(range.location)")
        return nil
    }

    private static func log(_ reason: String) {
        FileHandle.standardError.write(Data("◌ caret: \(reason)\n".utf8))
    }

    private static func bounds(
        of range: CFRange,
        in element: AXUIElement,
        app: String
    ) -> NSRect? {
        var range = range
        guard let rangeValue = AXValueCreate(
            .cfRange, &range
        ) else { return nil }
        var boundsRef: CFTypeRef?
        let boundsErr = AXUIElementCopyParameterizedAttributeValue(
            element,
            kAXBoundsForRangeParameterizedAttribute as CFString,
            rangeValue,
            &boundsRef
        )
        guard boundsErr == .success,
            let boundsRef, CFGetTypeID(boundsRef) == AXValueGetTypeID()
        else {
            let msg = "bounds-for-range"
                + " (\(range.location),\(range.length))"
                + " failed"
                + " (AXError \(boundsErr.rawValue))"
            log("\(app) \(msg)")
            return nil
        }

        var rect = CGRect.zero
        guard AXValueGetValue(
            boundsRef as! AXValue, .cgRect, &rect
        ) else { return nil }
        guard rect.origin.x.isFinite,
              rect.origin.y.isFinite,
              rect.height > 0
        else {
            log("\(app) returned degenerate caret rect \(rect)")
            return nil
        }

        let flipped = flipToAppKit(rect)
        // Apps that don't really know the caret location tend to report a
        // rect at the screen origin or off-screen entirely; treat both as
        // unavailable rather than darting somewhere wrong. Caret rects are
        // legitimately zero-width and CGRect.intersects treats empty rects
        // as intersecting nothing, so test the midpoint instead.
        let center = NSPoint(x: flipped.midX, y: flipped.midY)
        guard NSScreen.screens.contains(where: {
            $0.frame.contains(center)
        }) else {
            log("\(app) caret rect off-screen after flip \(flipped)")
            return nil
        }
        return flipped
    }

    /// AX rects use top-left-origin global coordinates; AppKit uses
    /// bottom-left origin relative to the primary screen.
    static func flipToAppKit(
        _ rect: CGRect,
        primaryHeight: CGFloat? = nil
    ) -> NSRect {
        let height = primaryHeight
            ?? (NSScreen.screens.first?.frame.height ?? 0)
        return NSRect(
            x: rect.origin.x,
            y: height - rect.origin.y - rect.height,
            width: rect.width,
            height: rect.height
        )
    }
}
