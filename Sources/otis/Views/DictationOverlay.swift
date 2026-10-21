import AppKit
import SwiftUI

/// Click-through indicator snapped to the top menu bar / notch area. Driven by
/// the daemon's hotkey + transcription lifecycle: a condensed scrolling
/// waveform
/// while recording, then at release a short traveling-wave beat, condense to a
/// dot, and a dart to the text caret.
///
/// The panel covers the whole screen and every movement (appear, condense,
/// dart) is SwiftUI animation on the indicator's position inside it.
@MainActor
final class DictationOverlay {
    enum State: Equatable {
        case hidden
        case recording
        case transcribing
        /// Capsule contracted to a dot, about to dart to the caret.
        case condensed
    }

    private static let springCurve = Animation
        .timingCurve(0.16, 1, 0.3, 1, duration: 0.3)
    private static let waveBeat: TimeInterval = 0.15
    private static let condenseDuration: TimeInterval = 0.18
    private static let dartDuration: TimeInterval = 0.28
    private static let dartCurve = Animation
        .timingCurve(
            0.55, 0, 0.15, 1,
            duration: dartDuration
        )
    static let inactivityThreshold: TimeInterval = 15 * 60

    nonisolated static let wingWidth: CGFloat = 44
    nonisolated static let lowerOuterCornerRadius: CGFloat = 16

    struct IslandGeometry: Equatable {
        let leftWing: NSRect
        let rightWing: NSRect
        let isNotched: Bool

        var center: CGPoint {
            CGPoint(
                x: (leftWing.minX + rightWing.maxX) / 2,
                y: leftWing.midY
            )
        }

        var wingGap: CGFloat {
            rightWing.minX - leftWing.maxX
        }
    }
    private var window: NSPanel?
    private var pillWindow: NSPanel?
    private var noticeWindow: NSPanel?
    private var noticeDismissal: Task<Void, Never>?
    private var noticeGeneration = 0
    private let model = OverlayModel()
    /// Bumped on every transition so stale animation completions bail
    /// instead of hiding a window a newer press has already re-shown.
    private var generation = 0
    /// When the dot lands at the caret; waitForDot() sleeps until then.
    private var dotDeadline: Date?
    private var lastUseUptime = ProcessInfo.processInfo.systemUptime
    private var pendingInvalidation = false
    private var observerTokens: [NSObjectProtocol] = []
    private var stopped = false

    private let appCenter: NotificationCenter
    private var screenToken: NSObjectProtocol?

    init(appCenter: NotificationCenter = .default) {
        self.appCenter = appCenter
        let center = NSWorkspace.shared.notificationCenter
        observerTokens = [
            center.addObserver(
                forName: NSWorkspace.didWakeNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                Task { @MainActor in
                    self?.lifecycleNotification()
                }
            },
            center.addObserver(
                forName: NSWorkspace.sessionDidBecomeActiveNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                Task { @MainActor in
                    self?.lifecycleNotification()
                }
            },
        ]
        // An unplugged display strands the panel off-screen; show() only
        // repositions content inside an existing panel, never its frame,
        // so recreate it like after wake.
        screenToken = appCenter.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.screenParametersChanged()
            }
        }
    }

    deinit {
        let tokens = observerTokens
        let center = NSWorkspace.shared.notificationCenter
        tokens.forEach { center.removeObserver($0) }
        if let screenToken { appCenter.removeObserver(screenToken) }
    }

    func stop() {
        guard !stopped else { return }
        stopped = true
        dismissInjectionNotice()
        let center = NSWorkspace.shared.notificationCenter
        observerTokens.forEach { center.removeObserver($0) }
        observerTokens.removeAll()
        if let screenToken { appCenter.removeObserver(screenToken) }
        screenToken = nil
    }

    private func lifecycleNotification() {
        guard !stopped else { return }
        pendingInvalidation = true
        if !isWorkActive {
            invalidatePanel()
        }
    }

    private func screenParametersChanged() {
        guard !stopped else { return }
        lifecycleNotification()
        if isWorkActive { reframeActivePanel() }
    }

    /// Active work cannot be torn down, so move the live panel onto the
    /// current screen; the pending invalidation still recreates it later.
    private func reframeActivePanel() {
        guard let screen = NSScreen.main ?? NSScreen.screens.first else {
            return
        }
        window?.setFrame(screen.frame, display: false)
        applyIslandGeometry(on: screen)
        // A dart in flight owns its position; only the resting pill re-centers.
        if model.state == .recording {
            model.position = Self.restingPosition(on: screen)
        }
        syncPillWindow(on: screen)
    }

    private func applyIslandGeometry(on screen: NSScreen) {
        let geometry = Self.islandGeometry(on: screen)
        model.wingGap = geometry.wingGap
        model.wingHeight = geometry.leftWing.height
    }

    private var isWorkActive: Bool {
        model.state == .recording
            || model.state == .transcribing
            || model.state == .condensed
            || dotDeadline != nil
    }

    /// Discards the current panel and all transient model state. The next
    /// show() call recreates the panel lazily.
    func invalidatePanel() {
        guard !stopped else { return }
        dismissInjectionNotice()
        generation += 1
        dotDeadline = nil
        window?.orderOut(nil)
        window?.close()
        window = nil
        pillWindow?.orderOut(nil)
        pillWindow?.close()
        pillWindow = nil
        model.resetForRecovery()
        pendingInvalidation = false
    }
    func show(_ state: State) {
        let now = ProcessInfo.processInfo.systemUptime
        if !isWorkActive
            && (pendingInvalidation
                || now - lastUseUptime >= Self.inactivityThreshold) {
            invalidatePanel()
        } else if pendingInvalidation {
            reframeActivePanel()
        }
        lastUseUptime = now
        generation += 1
        let gen = generation
        dotDeadline = nil
        ensureWindow()
        guard let window,
              let screen = NSScreen.main
                  ?? NSScreen.screens.first
        else {
            FileHandle.standardError.write(Data(
                "⚠ overlay: no screen\n".utf8
            ))
            return
        }
        if state == .recording {
            model.resetLevels()
        }
        // A finish animation may be mid-flight; discard it and start clean.
        if model.state == .condensed || model.faded {
            window.orderOut(nil)
            model.state = .hidden
            model.faded = false
        }
        applyIslandGeometry(on: screen)
        if !window.isVisible {
            model.position = Self.restingPosition(on: screen)
            window.orderFrontRegardless()
        }
        if state == .transcribing {
            beginTranscribeFlight(window, gen: gen)
        } else {
            withAnimation(Self.springCurve) { model.state = state }
        }
        syncPillWindow(on: screen)
    }

    func showInjectionFailure(_ result: TextInjector.InjectionResult) {
        guard !stopped else { return }
        let title: String
        let message: String
        switch result {
        case .injected:
            return
        case .blocked:
            title = "Secure Input blocked dictation"
            message = "Leave the password field or disable Secure Keyboard "
                + "Entry, then try again."
        case .failed:
            title = "Dictation could not be fully inserted"
            message = "Check the text in the target app before trying again."
        }
        guard let screen = NSScreen.main ?? NSScreen.screens.first else {
            return
        }
        noticeDismissal?.cancel()
        noticeGeneration += 1
        let gen = noticeGeneration

        if noticeWindow == nil {
            let panel = NSPanel(
                contentRect: .zero,
                styleMask: [.borderless, .nonactivatingPanel],
                backing: .buffered,
                defer: false
            )
            panel.isFloatingPanel = true
            panel.level = .statusBar
            panel.isOpaque = false
            panel.backgroundColor = .clear
            panel.hasShadow = false
            panel.ignoresMouseEvents = true
            panel.collectionBehavior = [
                .canJoinAllSpaces, .stationary,
                .ignoresCycle, .fullScreenAuxiliary,
            ]
            panel.hidesOnDeactivate = false
            noticeWindow = panel
        }
        guard let panel = noticeWindow else { return }
        let host = NSHostingView(rootView: InjectionFailureNotice(
            title: title,
            message: message
        ))
        let size = host.fittingSize
        let top = min(
            screen.visibleFrame.maxY,
            screen.frame.maxY - screen.safeAreaInsets.top
        )
        panel.setFrame(
            NSRect(
                x: screen.frame.midX - size.width / 2,
                y: top - size.height - 8,
                width: size.width,
                height: size.height
            ),
            display: false
        )
        host.frame = NSRect(origin: .zero, size: size)
        host.autoresizingMask = [.width, .height]
        panel.contentView = host
        panel.orderFrontRegardless()

        noticeDismissal = Task { @MainActor [weak self] in
            do {
                try await Task.sleep(for: .seconds(6))
            } catch {
                return
            }
            guard let self, self.noticeGeneration == gen else { return }
            self.dismissInjectionNotice()
        }
    }

    private func dismissInjectionNotice() {
        noticeGeneration += 1
        noticeDismissal?.cancel()
        noticeDismissal = nil
        noticeWindow?.orderOut(nil)
        noticeWindow?.close()
        noticeWindow = nil
    }
    var isPanelAllocated: Bool {
        window != nil
    }

    var isPillPanelAllocated: Bool {
        pillWindow != nil
    }

    var isPillPanelVisible: Bool {
        pillWindow?.isVisible ?? false
    }

    var isWindowIgnoringMouseEvents: Bool {
        window?.ignoresMouseEvents ?? true
    }

    var isPillPanelIgnoringMouseEvents: Bool {
        pillWindow?.ignoresMouseEvents ?? false
    }

    var interactivePillView: InteractivePillView? {
        pillWindow?.contentView as? InteractivePillView
    }

    var pillPanelFrame: NSRect? {
        pillWindow?.frame
    }

    private(set) var pillPanelCreations = 0

    var isInvalidationPending: Bool {
        pendingInvalidation
    }

    var mainPanelFrame: NSRect? {
        window?.frame
    }

    /// Simulates a stale panel left by a display change.
    func setMainPanelFrameForTesting(_ frame: NSRect) {
        window?.setFrame(frame, display: false)
    }

    /// Wave beat, condense, dart, all overlapping the transcription so the
    /// dot is already pulsing at the caret when the transcript lands. The
    /// caret is queried now, before injection moves anything. Without caret
    /// bounds the pill just keeps dancing in place and finish() fades it.
    private func beginTranscribeFlight(_ window: NSPanel, gen: Int) {
        let caret = CaretLocator.caretRect()
        if let caret {
            FileHandle.standardError.write(Data(
                String(
                    format: "◌ caret at (%.0f, %.0f)\n",
                    caret.midX, caret.midY
                ).utf8
            ))
            dotDeadline = Date().addingTimeInterval(
                Self.waveBeat + Self.condenseDuration + Self.dartDuration
            )
        }
        withAnimation(
            .easeOut(duration: Self.waveBeat),
            completionCriteria: .logicallyComplete
        ) {
            model.state = .transcribing
        } completion: { [weak self] in
            guard let self, self.generation == gen, let caret else { return }
            withAnimation(
                .easeInOut(duration: Self.condenseDuration),
                completionCriteria: .logicallyComplete
            ) {
                self.model.state = .condensed
            } completion: { [weak self] in
                guard let self, self.generation == gen else { return }
                withAnimation(Self.dartCurve) {
                    self.model.position = Self.viewPoint(
                        NSPoint(x: caret.midX, y: caret.midY), in: window
                    )
                }
            }
        }
    }

    /// Suspends until the dot has landed at the caret (no-op when there is
    /// no flight). Callers inject text after this, so the words appear the
    /// moment the animation resolves instead of racing ahead of it.
    func waitForDot() async {
        guard let deadline = dotDeadline else { return }
        let remaining = deadline.timeIntervalSinceNow
        guard remaining > 0 else { return }
        try? await Task.sleep(for: .seconds(remaining))
    }

    /// Cancel path: shrink in place, no dart.
    func hide() {
        generation += 1
        let gen = generation
        dotDeadline = nil
        model.isToggle = false
        pillWindow?.orderOut(nil)
        guard let window, window.isVisible else {
            model.state = .hidden
            return
        }
        withAnimation(
            Self.springCurve,
            completionCriteria: .logicallyComplete
        ) {
            model.state = .hidden
        } completion: { [weak self] in
            guard let self,
                  self.generation == gen
            else { return }
            window.orderOut(nil)
            self.model.faded = false
        }
    }

    /// Success path, called as the text injects: the dot (already at the
    /// caret) dissolves; without a flight the pill fades in place.
    func finish() {
        dotDeadline = nil
        pillWindow?.orderOut(nil)
        guard let window, window.isVisible else {
            model.state = .hidden
            return
        }
        generation += 1
        let gen = generation
        let duration = model.state == .condensed ? 0.12 : 0.18
        withAnimation(
            .easeOut(duration: duration),
            completionCriteria: .logicallyComplete
        ) {
            model.faded = true
        } completion: { [weak self] in
            self?.cleanup(window, gen: gen)
        }
    }

    /// Thread-safe; dispatches to main.
    nonisolated func pushLevel(_ level: Float) {
        Task { @MainActor [weak self] in
            self?.model.pushLevel(level)
        }
    }

    /// Update the mode indicator on the pill.
    func setMode(_ mode: DictationMode) {
        model.mode = mode
    }

    var onDismiss: (() -> Void)? {
        get { model.onDismiss }
        set { model.onDismiss = newValue }
    }

    func setToggle(_ active: Bool) {
        model.isToggle = active
        if let screen = NSScreen.main ?? NSScreen.screens.first {
            syncPillWindow(on: screen)
        }
    }

    private func cleanup(_ window: NSPanel, gen: Int) {
        guard generation == gen else { return }
        pillWindow?.orderOut(nil)
        window.orderOut(nil)
        model.state = .hidden
        model.faded = false
    }
    private func ensureWindow() {
        if window != nil { return }
        let panel = NSPanel(
            contentRect: NSScreen.main?.frame
                ?? NSRect(
                    x: 0, y: 0,
                    width: 800, height: 600
                ),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.isFloatingPanel = true
        panel.level = .statusBar
        panel.isOpaque = false
        panel.backgroundColor = .clear
        // The pill draws its own SwiftUI shadow; a window shadow would get
        // recomputed on every shape change during the condense animation.
        panel.hasShadow = false
        panel.ignoresMouseEvents = true
        panel.collectionBehavior = [
            .canJoinAllSpaces, .stationary,
            .ignoresCycle, .fullScreenAuxiliary,
        ]
        panel.hidesOnDeactivate = false

        let host = NSHostingView(rootView: OverlayRoot(model: model))
        host.frame = panel.contentView?.bounds ?? .zero
        host.autoresizingMask = [.width, .height]
        panel.contentView = host

        window = panel
    }
    private func syncPillWindow(on screen: NSScreen) {
        let shouldShowPill = model.isToggle && model.state == .recording
        if shouldShowPill {
            ensurePillWindow()
            guard let pillWindow else { return }
            let geometry = Self.islandGeometry(on: screen)
            pillWindow.setFrame(geometry.leftWing, display: false)
            pillWindow.orderFrontRegardless()
        } else {
            pillWindow?.orderOut(nil)
        }
    }

    private func ensurePillWindow() {
        if pillWindow != nil { return }
        let panel = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: Self.wingWidth, height: 24),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.isFloatingPanel = true
        panel.level = .statusBar
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.ignoresMouseEvents = false
        panel.collectionBehavior = [
            .canJoinAllSpaces, .stationary,
            .ignoresCycle, .fullScreenAuxiliary,
        ]
        panel.hidesOnDeactivate = false

        let view = InteractivePillView()
        view.frame = NSRect(x: 0, y: 0, width: Self.wingWidth, height: 24)
        view.autoresizingMask = [.width, .height]
        view.onDismiss = { [weak self] in
            self?.model.onDismiss?()
        }
        panel.contentView = view

        pillWindow = panel
        pillPanelCreations += 1
    }

    static func islandGeometry(
        frame: NSRect,
        visibleFrame: NSRect,
        safeAreaInsets: NSEdgeInsets,
        auxiliaryTopLeftArea: NSRect?,
        auxiliaryTopRightArea: NSRect? = nil
    ) -> IslandGeometry {
        let menuBarHeight = frame.height - visibleFrame.height
            - (visibleFrame.minY - frame.minY)
        let wingHeight = min(32, menuBarHeight > 0 ? menuBarHeight : 24)
        let y = frame.maxY - wingHeight
        let hasNotch = safeAreaInsets.top > 0
            && auxiliaryTopLeftArea != nil

        let leftMaxX: CGFloat
        let rightMinX: CGFloat
        if hasNotch, let leftArea = auxiliaryTopLeftArea {
            leftMaxX = leftArea.maxX + 10
            rightMinX = (auxiliaryTopRightArea?.minX
                ?? (2 * frame.midX - leftArea.maxX)) - 10
        } else {
            leftMaxX = frame.midX
            rightMinX = frame.midX
        }

        return IslandGeometry(
            leftWing: NSRect(
                x: leftMaxX - wingWidth,
                y: y,
                width: wingWidth,
                height: wingHeight
            ),
            rightWing: NSRect(
                x: rightMinX,
                y: y,
                width: wingWidth,
                height: wingHeight
            ),
            isNotched: hasNotch
        )
    }

    private static func islandGeometry(on screen: NSScreen) -> IslandGeometry {
        islandGeometry(
            frame: screen.frame,
            visibleFrame: screen.visibleFrame,
            safeAreaInsets: screen.safeAreaInsets,
            auxiliaryTopLeftArea: screen.auxiliaryTopLeftArea,
            auxiliaryTopRightArea: screen.auxiliaryTopRightArea
        )
    }

    /// Cocoa screen point to the panel's top-left-origin view coordinates.
    private static func viewPoint(
        _ point: NSPoint,
        in window: NSWindow
    ) -> CGPoint {
        let frame = window.frame
        return CGPoint(x: point.x - frame.minX, y: frame.maxY - point.y)
    }

    private static func restingPosition(on screen: NSScreen) -> CGPoint {
        let center = islandGeometry(on: screen).center
        return CGPoint(
            x: center.x - screen.frame.minX,
            y: screen.frame.maxY - center.y
        )
    }
}

@MainActor
final class OverlayModel: ObservableObject {
    static let barCount = 12
    static let displayedBarCount = 6

    @Published var state: DictationOverlay.State = .hidden
    @Published var mode: DictationMode = .command
    @Published var isToggle = false
    @Published var faded = false
    /// Pill center in the panel's view coordinates.
    @Published var wingGap: CGFloat = 0
    @Published var wingHeight: CGFloat = 24
    @Published var position: CGPoint = .zero
    /// Scrolling history: newest sample enters on the right and drifts left.
    @Published private(set) var levels: [Float] = Array(
        repeating: 0, count: barCount
    )
    var onDismiss: (() -> Void)?

    func pushLevel(_ level: Float) {
        // sqrt compresses the dynamic range so quiet speech still registers;
        // the gain is tuned so normal speech peaks near full bar height.
        let shaped = min(1.0, sqrt(max(0, level)) * 4.5)
        var next = Array(levels.dropFirst())
        next.append(shaped)
        levels = next
    }

    func resetLevels() {
        levels = Array(repeating: 0, count: Self.barCount)
    }

    // Mode and onDismiss are owned by the controller and set once, so
    // recovery must keep them or the pill shows the wrong mode and its
    // dismiss click goes nowhere.
    func resetForRecovery() {
        state = .hidden
        isToggle = false
        faded = false
        wingGap = 0
        wingHeight = 24
        position = .zero
        resetLevels()
    }
}

private struct InjectionFailureNotice: View {
    let title: String
    let message: String

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            VStack(spacing: 8) {
                LogoMark(size: 20)
                    .foregroundStyle(.white)
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(.yellow)
                    .font(.system(size: 12))
            }
            VStack(alignment: .leading, spacing: 4) {
                Text(title)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.white)
                Text(message)
                    .font(.system(size: 12))
                    .foregroundStyle(.white.opacity(0.85))
            }
            .fixedSize(horizontal: false, vertical: true)
        }
        .padding(14)
        .frame(width: 360, alignment: .leading)
        .background(.black, in: RoundedRectangle(cornerRadius: 16))
        .shadow(color: .black.opacity(0.25), radius: 4, y: 1)
        .padding(8)
        .allowsHitTesting(false)
    }
}

private struct OverlayRoot: View {
    @ObservedObject var model: OverlayModel

    var body: some View {
        TimelineView(.animation(
            minimumInterval: nil,
            paused: model.state != .condensed
        )) { context in
            let t = context.date.timeIntervalSinceReferenceDate
            OverlayPill(model: model)
                .scaleEffect(
                    model.state == .condensed
                        ? 1 + 0.12 * sin(t * 11) : 1
                )
                .opacity(model.faded ? 0 : 1)
                .position(model.position)
        }
    }
}
private struct OverlayPill: View {
    @ObservedObject var model: OverlayModel

    var body: some View {
        let condensed = model.state == .condensed
        ZStack {
            if model.wingGap == 0 {
                compactNotch
            } else {
                notchedWings
            }
        }
        .frame(
            width: condensed
                ? 12
                : DictationOverlay.wingWidth * 2 + model.wingGap,
            height: condensed ? 12 : model.wingHeight
        )
        .clipShape(MorphingNotchShape(
            wingGap: condensed ? 0 : model.wingGap,
            cornerProgress: condensed ? 1 : 0
        ))
        .compositingGroup()
        .shadow(color: .black.opacity(0.25), radius: 4, y: 1)
        .scaleEffect(model.state == .hidden ? 0 : 1)
        .allowsHitTesting(false)
    }

    private var compactNotch: some View {
        UnevenRoundedRectangle(
            topLeadingRadius: 0,
            bottomLeadingRadius: DictationOverlay.lowerOuterCornerRadius,
            bottomTrailingRadius: DictationOverlay.lowerOuterCornerRadius,
            topTrailingRadius: 0
        )
        .fill(.black)
        .overlay {
            if model.isToggle {
                HStack(spacing: 8) {
                    DismissMark()
                        .frame(width: 12, height: 12)
                    Wave(model: model, barCount: OverlayModel.barCount)
                        .frame(width: 54, height: 24)
                }
            } else {
                Wave(model: model, barCount: OverlayModel.barCount)
                    .frame(width: 60, height: 24)
            }
        }
    }

    private var notchedWings: some View {
        HStack(spacing: model.wingGap) {
            IslandWing(side: .left, height: model.wingHeight) {
                if model.isToggle, model.state == .recording {
                    DismissMark()
                        .frame(width: 14, height: 14)
                        .offset(x: -3)
                } else {
                    Wave(model: model)
                        .frame(width: 26, height: 24)
                        .scaleEffect(x: -1)
                        .offset(x: -3)
                }
            }
            IslandWing(side: .right, height: model.wingHeight) {
                Wave(model: model)
                    .frame(width: 26, height: 24)
                    .offset(x: 3)
            }
        }
        .frame(height: model.wingHeight)
    }
}

private struct MorphingNotchShape: Shape {
    var wingGap: CGFloat
    var cornerProgress: CGFloat

    var animatableData: AnimatablePair<CGFloat, CGFloat> {
        get { AnimatablePair(wingGap, cornerProgress) }
        set {
            wingGap = newValue.first
            cornerProgress = newValue.second
        }
    }

    func path(in rect: CGRect) -> Path {
        let progress = min(max(0, cornerProgress), 1)
        let radius = min(rect.width, rect.height) * progress / 2
        let gap = min(max(0, wingGap), rect.width)
        guard gap > 0.5 else {
            return Path(roundedRect: rect, cornerRadius: radius)
        }

        let wingWidth = (rect.width - gap) / 2
        var path = Path()
        path.addPath(wingPath(
            in: CGRect(
                x: rect.minX,
                y: rect.minY,
                width: wingWidth,
                height: rect.height
            ),
            side: .left,
            topRadius: radius
        ))
        path.addPath(wingPath(
            in: CGRect(
                x: rect.maxX - wingWidth,
                y: rect.minY,
                width: wingWidth,
                height: rect.height
            ),
            side: .right,
            topRadius: radius
        ))
        return path
    }

    private func wingPath(
        in rect: CGRect,
        side: WingSide,
        topRadius: CGFloat
    ) -> Path {
        UnevenRoundedRectangle(
            topLeadingRadius: topRadius,
            bottomLeadingRadius: side == .left
                ? DictationOverlay.lowerOuterCornerRadius : topRadius,
            bottomTrailingRadius: side == .right
                ? DictationOverlay.lowerOuterCornerRadius : topRadius,
            topTrailingRadius: topRadius
        ).path(in: rect)
    }
}

private enum WingSide {
    case left
    case right
}

private struct IslandWing<Content: View>: View {
    let side: WingSide
    let height: CGFloat
    @ViewBuilder let content: Content

    var body: some View {
        content
            .frame(
                width: DictationOverlay.wingWidth,
                height: height
            )
            .background(.black)
            .clipShape(shape)
    }

    private var shape: UnevenRoundedRectangle {
        let radius = DictationOverlay.lowerOuterCornerRadius
        return UnevenRoundedRectangle(
            topLeadingRadius: 0,
            bottomLeadingRadius: side == .left ? radius : 0,
            bottomTrailingRadius: side == .right ? radius : 0,
            topTrailingRadius: 0
        )
    }
}

private struct DismissMark: View {
    var body: some View {
        ZStack {
            Circle()
                .fill(.red.opacity(0.9))
            GeometryReader { proxy in
                let center = CGPoint(
                    x: proxy.size.width / 2,
                    y: proxy.size.height / 2
                )
                let arm = min(proxy.size.width, proxy.size.height) * 0.18
                Path { path in
                    path.move(to: CGPoint(
                        x: center.x - arm, y: center.y - arm
                    ))
                    path.addLine(to: CGPoint(
                        x: center.x + arm, y: center.y + arm
                    ))
                    path.move(to: CGPoint(
                        x: center.x + arm, y: center.y - arm
                    ))
                    path.addLine(to: CGPoint(
                        x: center.x - arm, y: center.y + arm
                    ))
                }
                .stroke(
                    .white,
                    style: StrokeStyle(lineWidth: 1.25, lineCap: .round)
                )
            }

        }
    }
}

struct Wave: View {
    @ObservedObject var model: OverlayModel
    let barCount: Int

    init(
        model: OverlayModel,
        barCount: Int = 6
    ) {
        self.model = model
        self.barCount = barCount
    }

    var body: some View {
        let processing = model.state == .transcribing
            || model.state == .condensed
        TimelineView(.animation(
            minimumInterval: nil,
            paused: !processing
        )) { context in
            Bars(
                levels: displayedLevels(
                    processing
                        ? Self.travelingWave(
                            context.date.timeIntervalSinceReferenceDate,
                            count: barCount
                        )
                        : model.levels
                ),
                smoothed: !processing
            )
            .opacity(processing ? 0.55 : 1)
        }
    }

    private func displayedLevels(_ levels: [Float]) -> [Float] {
        Array(levels.suffix(barCount))
    }

    static func travelingWave(_ t: TimeInterval, count: Int = 6) -> [Float] {
        (0..<count).map { i in
            0.32 + 0.28 * Float(
                sin(t * 5.5 - Double(i) * 0.85)
            )
        }
    }
}

private struct Bars: View {
    let levels: [Float]
    /// Recording levels arrive per audio buffer and need easing between
    /// pushes; the traveling wave is computed per frame and re-animating it
    /// on top of that flattens the motion.
    let smoothed: Bool

    var body: some View {
        HStack(alignment: .center, spacing: 2.5) {
            ForEach(Array(levels.enumerated()), id: \.offset) { _, level in
                Capsule()
                    .fill(.white.opacity(0.9))
                    .frame(width: 2.5)
                    .frame(maxHeight: .infinity)
                    .scaleEffect(
                        y: max(0.15, CGFloat(level)),
                        anchor: .center
                    )
                    .animation(
                        smoothed
                            ? .easeOut(duration: 0.09)
                            : nil,
                        value: level
                    )
            }
        }
    }
}

@MainActor
final class InteractivePillView: NSView {
    var onDismiss: (() -> Void)?

    var dismissButtonRect: NSRect {
        bounds
    }

    private var isTrackingDismissPress = false

    override func resetCursorRects() {
        super.resetCursorRects()
        addCursorRect(dismissButtonRect, cursor: .pointingHand)
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        if bounds.contains(point) {
            return self
        }
        return nil
    }

    override func mouseDown(with event: NSEvent) {
        let loc = convert(event.locationInWindow, from: nil)
        isTrackingDismissPress = dismissButtonRect.contains(loc)
    }

    override func mouseUp(with event: NSEvent) {
        defer { isTrackingDismissPress = false }
        guard isTrackingDismissPress else { return }
        let loc = convert(event.locationInWindow, from: nil)
        if dismissButtonRect.contains(loc) {
            onDismiss?()
        }
    }
}
