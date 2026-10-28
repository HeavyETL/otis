import AppKit
import Combine
import Sparkle
import SwiftUI

/// Only control surface: .accessory hides the dock icon and main window.
/// Flat layout (no submenus) because there are few enough options.
@MainActor
final class MenuBar: NSObject {
    private enum Section: CaseIterable {
        case hotkey, modeSwitch, mode, mic, model
    }

    private let statusItem: NSStatusItem?
    private let menu: NSMenu
    private let checkMicrophone: () -> Check
    private let checkAccessibility: () -> Check
    // NSMenu adds the badge column after its longest native title, so a
    // status line as a native item would widen every badge row. View rows
    // do not count as titles.
    private let stateLabel: NSMenuItem
    private let history: TranscriptHistory
    private let stateView = StateRowView()
    // Persistent model rows keep identity while an open menu receives ticks.
    private var modelItems: [String: NSMenuItem] = [:]
    private var modelViews: [String: MenuRowView] = [:]
    private var modelSnapshot = ModelMenuSnapshot(
        selectedModelID: nil, activeModelID: nil
    )
    private var modelParentView: MenuRowView?
    private let downloadsView = DownloadsContainerView()
    private let downloadsItem = NSMenuItem()
    private var downloadsVisible = false
    // Persistent so the switch can animate; a per-rebuild view would reset it.
    private let loginState: LoginItemState
    private let loginView: LoginRowView
    private let loginItem = NSMenuItem()
    private var checkForUpdatesView: MenuRowView?
    private var copyLastView: MenuRowView?
    private var setupView: MenuRowView?
    private var permissionTimer: Timer?
    private var canCheckForUpdatesObservation: NSKeyValueObservation?
    private lazy var bindingHotkeyView = MenuRowView(
        title: "Set your own...",
        value: Self.isPresetBinding(source)
            ? "" : source.menuTitle,
        icon: Self.symbol("keyboard"),
        checked: !Self.isPresetBinding(source),
        reservesCheckmarkColumn: true
    ) { [weak self] in
        self?.captureBinding(for: .hotkey)
    }
    private let bindingHotkeyItem = NSMenuItem()
    private var hotkeyPresetItems:
        [(KeybindingListener.KeyBinding, NSMenuItem)] = []
    private var hotkeyParentView: MenuRowView?
    private var modeSwitchParentView: MenuRowView?
    private lazy var bindingModeSwitchView = MenuRowView(
        title: "Mode switch key",
        value: modeSwitch.menuTitle,
        icon: Self.symbol("keyboard")
    ) { [weak self] in
        self?.captureBinding(for: .modeSwitch)
    }
    private let bindingModeSwitchItem = NSMenuItem()
    private var model: ModelSpec
    private var source: KeybindingListener.KeyBinding
    private var modeSwitch: KeybindingListener.KeyBinding
    private(set) var mode: DictationMode
    private let microphones: MicrophoneSelection
    private let micSubmenu = NSMenu()
    private var micParentView: MenuRowView?
    private var micParentItem: NSMenuItem?
    private var micUnavailableItem: NSMenuItem?
    private var microphoneSink: AnyCancellable?
    private var microphoneAvailabilitySink: AnyCancellable?
    private let bindingCapture = BindingCapture()
    private let updater: SPUUpdater?
    var onAction: ((SettingsAction) -> Void)?
    var onRefreshPermissions: (() -> Void)?

    convenience init(
        loginItem: LoginItemState,
        model: ModelSpec,
        source: KeybindingListener.KeyBinding,
        modeSwitch: KeybindingListener.KeyBinding = .key23,
        mode: DictationMode,
        microphones: MicrophoneSelection,
        history: TranscriptHistory,
        updater: SPUUpdater?
    ) {
        self.init(
            loginItem: loginItem, model: model, source: source,
            modeSwitch: modeSwitch, mode: mode, microphones: microphones,
            history: history,
            updater: updater, menu: NSMenu(),
            statusItem: NSStatusBar.system.statusItem(
                withLength: NSStatusItem.variableLength
            ),
            checkMicrophone: Diagnostics.checkMicrophone,
            checkAccessibility: Diagnostics.checkAccessibility
        )
    }

    init(
        loginItem: LoginItemState,
        model: ModelSpec,
        source: KeybindingListener.KeyBinding,
        modeSwitch: KeybindingListener.KeyBinding = .key23,
        mode: DictationMode,
        microphones: MicrophoneSelection,
        history: TranscriptHistory,
        updater: SPUUpdater?,
        menu: NSMenu,
        statusItem: NSStatusItem?,
        checkMicrophone: @escaping () -> Check,
        checkAccessibility: @escaping () -> Check
    ) {
        self.menu = menu
        self.checkMicrophone = checkMicrophone
        self.checkAccessibility = checkAccessibility
        loginState = loginItem
        loginView = LoginRowView(loginItem: loginItem)
        self.model = model
        self.source = source
        self.modeSwitch = modeSwitch
        self.mode = mode
        self.microphones = microphones
        self.history = history
        self.updater = updater
        self.statusItem = statusItem
        StartupTiming.mark("menu-bar item created")
        self.stateLabel = NSMenuItem()
        super.init()
        stateLabel.view = stateView
        bindingHotkeyItem.view = bindingHotkeyView
        bindingModeSwitchItem.view = bindingModeSwitchView
        self.loginItem.view = loginView
        downloadsItem.view = downloadsView
        menu.autoenablesItems = false
        menu.delegate = self

        statusItem?.menu = menu
        configureButton(for: mode)
        StartupTiming.mark("menu-bar icon assigned")
        canCheckForUpdatesObservation = updater?.observe(
            \.canCheckForUpdates,
            options: [.new]
        ) { [weak self] updater, _ in
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    self?.checkForUpdatesView?.setEnabled(
                        updater.canCheckForUpdates
                    )
                }
            }
        }
        rebuild()
        microphoneSink = microphones.$snapshot
            .removeDuplicates()
            .dropFirst()
            .sink { [weak self] snapshot in
                self?.refreshMicRows(snapshot)
            }
        microphoneAvailabilitySink = microphones.$isSelectionEnabled
            .removeDuplicates()
            .dropFirst()
            .sink { [weak self] enabled in
                self?.setMicSelectionEnabled(enabled)
            }
        StartupTiming.mark("menu construction complete")
        setRecording(false)
    }

    deinit {
        permissionTimer?.invalidate()
    }

    func captureRecordingBinding() {
        captureBinding(for: .hotkey)
    }
    func cancelRecordingBindingCapture() {
        guard bindingCapture.isActive else { return }
        bindingCapture.cancel()
    }
    func setRecording(
        _ recording: Bool,
        toggle: Bool = false
    ) {
        if toggle {
            stateView.setText("Dictating")
        } else {
            stateView.setText(
                recording
                    ? "Recording"
                    : "Idle · \(source.idleHint)"
            )
        }
    }
    func setTranscribing() {
        stateView.setText("Transcribing…")
    }

    func setPermissionLost(_ permission: DaemonState.Permission) {
        let name = switch permission {
        case .microphone: "Microphone"
        case .accessibility: "Accessibility"
        }
        stateView.setText("\(name) permission required · Open Setup…")
    }

    func setLoadingModel(_ id: String) {
        stateView.setText("Loading \(id)…")
    }

    func setMode(_ mode: DictationMode) {
        self.mode = mode
        configureButton(for: mode)
        for modeItem in menu.items {
            guard let represented = modeItem.representedObject
                as? DictationMode else { continue }
            let selected = represented == mode
            modeItem.state = selected ? .on : .off
            (modeItem.view as? MenuRowView)?.setChecked(selected)
        }
    }

    private func updateModeAvailability() {
        let supportsVerbatim = modelSnapshot.activeModelID
            .flatMap(Registry.find)?.supportsVerbatim ?? true
        for modeItem in menu.items {
            guard let represented = modeItem.representedObject
                as? DictationMode else { continue }
            modeItem.isHidden = !DictationMode.available(
                supportsVerbatim: supportsVerbatim
            ).contains(represented)
        }
    }

    func applyModelSnapshot(_ snapshot: ModelMenuSnapshot) {
        modelSnapshot = snapshot
        updateModeAvailability()
        guard let selectedID = snapshot.selectedModelID,
              let selected = Registry.find(selectedID) else {
            return
        }
        model = selected
        modelParentView?.setValue(selected.displayName)
        for choice in modelChoices {
            guard let view = modelViews[choice.id] else { continue }
            updateModelView(view, choice: choice, snapshot: snapshot)
        }
        let countChanged = downloadsView.apply(
            snapshot.orderedDownloads
        ) { id in
            Registry.find(id)?.displayName ?? id
        }
        updateDownloadsVisibility()
        if countChanged {
            let h = downloadsView.frame.height
            downloadsItem.view?.setFrameSize(
                NSSize(
                    width: downloadsView.frame.width,
                    height: h
                )
            )
            menu.update()
        }
    }

    private func updateDownloadsVisibility() {
        let hasDownloads = !modelSnapshot.orderedDownloads.isEmpty
        guard hasDownloads != downloadsVisible else { return }
        downloadsVisible = hasDownloads
        downloadsItem.isHidden = !hasDownloads
    }

    private var modelChoices: [ModelSpec] {
        Registry.all
    }

    private func updateModelView(
        _ view: MenuRowView,
        choice: ModelSpec,
        snapshot: ModelMenuSnapshot
    ) {
        let selected = snapshot.selectedModelID == choice.id
        let active = snapshot.activeModelID == choice.id
        let status: String
        if let download = snapshot.downloads[choice.id] {
            status = Self.downloadStatus(download)
        } else if let failure = snapshot.failures[choice.id] {
            status = "Failed · \(failure)"
        } else if active {
            status = "Loaded"
        } else if snapshot.readyModelIDs.contains(choice.id) {
            status = "Ready"
        } else {
            status = ModelMenuSnapshot.formattedDownloadBytes(
                choice.downloadBytes
            )
        }
        view.setValue(status)
        view.setChecked(selected)
        view.setIconAvailable(
            active || snapshot.readyModelIDs.contains(choice.id)
        )
        if let item = modelItems[choice.id] {
            item.state = selected ? .on : .off
        }
    }

    static func downloadStatus(
        _ download: ModelMenuSnapshot.Download
    ) -> String {
        if download.stage == .unpacking { return "Unpacking…" }
        let percent = download.totalBytes > 0
            ? Int(Double(download.completedBytes)
                / Double(download.totalBytes) * 100)
            : 0
        return "Downloading \(percent)%"
    }

    /// Lives on the status item itself, so it renders with the menu closed;
    /// deliberately not gated on capture state because users dictate while
    /// models download.
    func setDownloadBadge(
        done: Int64, total: Int64, stage: ModelDownloadStage
    ) {
        let badge: String
        if stage == .unpacking {
            // Unpacking has no byte counts; a fixed glyph replaces the
            // stale last percent once instead of freezing at "99%".
            badge = "…"
        } else {
            // No badge until the total is known; a transient " 0%"
            // resizes the status item and flashes the menu bar.
            guard total > 0 else { return }
            badge = "\(Int(Double(done) / Double(total) * 100))%"
        }
        let title = Self.buttonTitle(badge: badge)
        // Repeated unpack events must not re-layout the status item.
        guard statusItem?.button?.title != title else { return }
        statusItem?.button?.title = title
    }

    func clearDownloadBadge() {
        statusItem?.button?.title = Self.buttonTitle()
    }

    func setDownloadFailed(_ id: String) {
        let activeID = modelSnapshot.activeModelID
        let activeName = activeID.flatMap { Registry.find($0)?.displayName }
            ?? model.displayName
        stateView.setText("Couldn't load \(id) · Still on \(activeName)")
    }

    private func rebuild() {
        if menu.items.isEmpty {
            buildMenu()
        }
        updateModeAvailability()
        updateDownloadsVisibility()
        checkForUpdatesView?.setEnabled(
            updater?.canCheckForUpdates ?? false
        )
        copyLastView?.setEnabled(history.last?.copyText != nil)
        resizeCustomRows(in: menu)
    }

    private func buildMenu() {
        menu.addItem(stateLabel)
        menu.addItem(downloadsItem)
        menu.addItem(Self.separatorItem())
        menu.addItem(Self.headerItem(headerTitle(for: .mode)))
        for item in buildOptions(for: .mode) {
            menu.addItem(item)
        }

        menu.addItem(Self.separatorItem())
        let sections: [Section] = [.model, .hotkey, .modeSwitch, .mic]
        for section in sections {
            let parent = NSMenuItem()
            let parentView = MenuRowView(
                title: headerTitle(for: section),
                value: currentValue(for: section),
                icon: Self.symbol(
                    section == .model ? "cpu" : "mic"
                ),
                hasSubmenu: true
            )
            parent.view = parentView
            if section == .model { modelParentView = parentView }
            if section == .hotkey { hotkeyParentView = parentView }
            if section == .modeSwitch { modeSwitchParentView = parentView }
            if section == .mic {
                micParentView = parentView
                micParentItem = parent
            }
            let submenu = section == .mic ? micSubmenu : NSMenu()
            submenu.autoenablesItems = false
            for item in buildOptions(for: section) {
                submenu.addItem(item)
            }
            menu.setSubmenu(submenu, for: parent)
            menu.addItem(parent)
        }
        menu.addItem(Self.separatorItem())
        if loginState.isAvailable {
            menu.addItem(loginItem)
        }
        let setupView = MenuRowView(
            title: "Setup…",
            icon: Self.symbol("wand.and.sparkles"),
            onClick: { [weak self] in self?.openSetupClicked() }
        )
        self.setupView = setupView
        refreshSetupPermissions()
        let setup = NSMenuItem()
        setup.view = setupView
        menu.addItem(setup)
        if let updater {
            let updatesView = MenuRowView(
                title: "Check for Updates…",
                icon: Self.symbol("arrow.triangle.2.circlepath"),
                enabled: updater.canCheckForUpdates,
                onClick: { [weak self] in
                    self?.checkForUpdatesClicked()
                }
            )
            let updates = NSMenuItem()
            updates.view = updatesView
            checkForUpdatesView = updatesView
            menu.addItem(updates)
        }
        let historyView = MenuRowView(
            title: "History…",
            icon: Self.symbol("clock.arrow.circlepath"),
            onClick: { [weak self] in self?.openHistoryClicked() }
        )
        let historyItem = NSMenuItem()
        historyItem.view = historyView
        menu.addItem(historyItem)
        // Entries load asynchronously after the menu is built, so
        // rebuild() refreshes enablement on every open.
        let copyLastView = MenuRowView(
            title: "Copy Last",
            icon: Self.symbol("doc.on.doc"),
            enabled: history.last?.copyText != nil,
            onClick: { [weak self] in self?.copyLastClicked() }
        )
        let copyLast = NSMenuItem()
        copyLast.view = copyLastView
        menu.addItem(copyLast)
        self.copyLastView = copyLastView
        let prefsView = MenuRowView(
            title: "Preferences...",
            value: "",
            icon: Self.symbol("gearshape"),
            onClick: { [weak self] in
                self?.openPreferencesClicked()
            }
        )
        let prefs = NSMenuItem()
        prefs.view = prefsView
        menu.addItem(prefs)
        let quitView = MenuRowView(
            title: "Quit \(Diagnostics.grantTarget)",
            value: "⌘Q",
            icon: Self.symbol("power"),
            onClick: { [weak self] in self?.quitClicked() }
        )
        let quit = NSMenuItem()
        quit.view = quitView
        menu.addItem(quit)
        Self.applyCheckmarks(menu)
        setMicSelectionEnabled(microphones.isSelectionEnabled)
    }

    private func refreshSetupPermissions() {
        onRefreshPermissions?()
        var count = 2
        if case .ok = checkMicrophone().status {
            count -= 1
        }
        if case .ok = checkAccessibility().status {
            count -= 1
        }
        setupView?.setPermissionCount(count)
    }

    private static func applyCheckmarks(_ menu: NSMenu) {
        for item in menu.items {
            item.onStateImage = checkmark
            if let submenu = item.submenu {
                applyCheckmarks(submenu)
            }
        }
    }

    /// Custom-view rows, not disabled items. View rows stay out of the shared
    /// title/badge column layout (see stateLabel) and do not highlight.
    private static func headerItem(_ title: String) -> NSMenuItem {
        let label = NSTextField(labelWithString: title)
        label.font = .systemFont(ofSize: 13, weight: .semibold)
        label.textColor = .secondaryLabelColor
        label.alignment = .left
        label.sizeToFit()

        let container = NSView(frame: NSRect(
            x: 0, y: 0, width: 250, height: 28
        ))
        label.setFrameOrigin(NSPoint(x: 14, y: 8))
        container.addSubview(label)

        let item = NSMenuItem()
        item.view = container
        return item
    }

    private static func separatorItem() -> NSMenuItem {
        let item = NSMenuItem()
        item.view = MenuSeparatorView()
        return item
    }

    // Values sampled from the Sound panel option icons.
    private static let iconGray = NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            ? NSColor(white: 0xAC / 255.0, alpha: 1)
            : NSColor(white: 0x11 / 255.0, alpha: 1)
    }

    // Not template: the menu would tint template images to full label white.
    private static func symbol(_ name: String) -> NSImage? {
        let image = NSImage(
            systemSymbolName: name,
            accessibilityDescription: nil
        )?
            .withSymbolConfiguration(.init(paletteColors: [iconGray]))
        image?.isTemplate = false
        return image
    }

    // The mode logos are single-path currentColor SVGs; NSImage
    // rasterizes currentColor as black, so tint to the icon gray.
    private static func modeLogo(for mode: DictationMode) -> NSImage? {
        guard let base = Logo.image(mode, pointSize: 16)
        else { return nil }
        base.isTemplate = false
        let image = NSImage(size: base.size, flipped: false) { rect in
            base.draw(
                in: rect, from: .zero,
                operation: .sourceOver, fraction: 1
            )
            iconGray.set()
            rect.fill(using: .sourceAtop)
            return true
        }
        return image
    }

    /// The stock NSMenu state glyph is thinner and smaller than this;
    /// the padding keeps the check clear of the icon.
    private static let checkmark: NSImage? = {
        guard let base = NSImage(
            systemSymbolName: "checkmark",
            accessibilityDescription: nil
        )?
            .withSymbolConfiguration(
                .init(pointSize: 12, weight: .semibold)
            )
        else { return nil }
        let pad: CGFloat = 2
        let size = NSSize(
            width: base.size.width + pad * 2,
            height: base.size.height
        )
        let image = NSImage(
            size: size, flipped: false
        ) { _ in
            base.draw(
                at: NSPoint(x: pad, y: 0),
                from: .zero,
                operation: .sourceOver,
                fraction: 1
            )
            return true
        }
        image.isTemplate = true
        return image
    }()

    private func headerTitle(for section: Section) -> String {
        switch section {
        case .hotkey: return "Recording key"
        case .modeSwitch: return "Mode switch key"
        case .mode: return "Mode"
        case .mic: return "Microphone"
        case .model: return "Model"
        }
    }
    private func currentValue(for section: Section) -> String {
        switch section {
        case .hotkey: return source.menuTitle
        case .modeSwitch: return modeSwitch.menuTitle
        case .mode: return mode.menuTitle
        case .mic: return micLabel(microphones.snapshot)
        case .model: return model.displayName
        }
    }
    private func micLabel(
        _ snapshot: MicrophoneSelection.Snapshot
    ) -> String {
        snapshot.isDisconnected
            ? "Disconnected · \(snapshot.displayName)"
            : snapshot.displayName
    }

    private func buildOptions(for section: Section) -> [NSMenuItem] {
        switch section {
        case .mode:
            return DictationMode.allCases.map { choice in
                customItem(
                    title: choice.menuTitle,
                    icon: Self.symbol(choice.symbolName),
                    trailingIcon: Self.modeLogo(for: choice),
                    checked: choice == mode,
                    object: choice
                ) { [weak self] in
                    self?.modeItemClicked(choice)
                }
            }
        case .mic:
            return buildMicOptions(microphones.snapshot)
        case .model:
            return buildModelOptions()
        case .hotkey:
            return buildHotkeyOptions()
        case .modeSwitch:
            return [bindingModeSwitchItem]
        }
    }

    private static let presetBindings:
        [KeybindingListener.KeyBinding] = [.fn, .mic]

    private static func isPresetBinding(
        _ binding: KeybindingListener.KeyBinding
    ) -> Bool {
        presetBindings.contains(binding)
    }

    private func buildHotkeyOptions() -> [NSMenuItem] {
        hotkeyPresetItems = Self.presetBindings.map { choice in
            (choice, customItem(
                title: choice.menuTitle,
                icon: Self.symbol(
                    choice == .fn ? "globe" : "mic"
                ),
                checked: choice == source
            ) { [weak self] in
                self?.hotkeyPresetClicked(choice)
            })
        }
        return hotkeyPresetItems.map(\.1) + [bindingHotkeyItem]
    }

    func selectRecordingBinding(
        _ binding: KeybindingListener.KeyBinding
    ) {
        guard !binding.hasSamePhysicalKey(as: modeSwitch)
        else { return }
        setRecordingBinding(binding)
        onAction?(.sourceChanged(binding))
    }

    func setRecordingBinding(
        _ binding: KeybindingListener.KeyBinding
    ) {
        source = binding
        refreshHotkeyRows()
        setRecording(false)
    }

    func setModeSwitch(
        _ binding: KeybindingListener.KeyBinding
    ) {
        modeSwitch = binding
        bindingModeSwitchView.setValue(binding.menuTitle)
        modeSwitchParentView?.setValue(binding.menuTitle)
    }

    private func hotkeyPresetClicked(
        _ binding: KeybindingListener.KeyBinding
    ) {
        selectRecordingBinding(binding)
    }

    private func refreshHotkeyRows() {
        for (binding, item) in hotkeyPresetItems {
            let selected = binding == source
            item.state = selected ? .on : .off
            (item.view as? MenuRowView)?.setChecked(selected)
        }
        let custom = !Self.isPresetBinding(source)
        bindingHotkeyView.setValue(custom ? source.menuTitle : "")
        bindingHotkeyView.setChecked(custom)
        hotkeyParentView?.setValue(source.menuTitle)
    }

    private func buildModelOptions() -> [NSMenuItem] {
        var items: [NSMenuItem] = []
        for choice in modelChoices {
            let item = modelItems[choice.id]
                ?? makeModelItem(choice)
            modelItems[choice.id] = item
            items.append(item)
            if let view = item.view as? MenuRowView {
                modelViews[choice.id] = view
                updateModelView(
                    view, choice: choice, snapshot: modelSnapshot
                )
            }
        }
        items.append(Self.separatorItem())
        items.append(customItem(
            title: "Manage Models…",
            icon: Self.symbol("slider.horizontal.3"),
            checked: false
        ) { [weak self] in
            self?.openModelsPreferencesClicked()
        })
        return items
    }
    private func makeModelItem(
        _ choice: ModelSpec
    ) -> NSMenuItem {
        customItem(
            title: choice.displayName,
            value: nil,
            icon: Self.symbol("cpu"),
            checked: modelSnapshot.selectedModelID == choice.id,
            enabled: true,
            object: choice
        ) { [weak self] in
            self?.modelItemClicked(choice)
        }
    }
    private func customItem(
        title: String,
        value: String? = nil,
        icon: NSImage?,
        trailingIcon: NSImage? = nil,
        checked: Bool,
        enabled: Bool = true,
        object: Any? = nil,
        onClick: @escaping () -> Void
    ) -> NSMenuItem {
        let item = NSMenuItem()
        item.representedObject = object
        item.state = checked ? .on : .off
        item.view = MenuRowView(
            title: title,
            value: value,
            icon: icon,
            trailingIcon: trailingIcon,
            checked: checked,
            enabled: enabled,
            reservesCheckmarkColumn: true,
            onClick: onClick
        )
        return item
    }

    private func buildMicOptions(
        _ snapshot: MicrophoneSelection.Snapshot
    ) -> [NSMenuItem] {
        var items: [NSMenuItem] = []
        micUnavailableItem = nil
        items.append(customItem(
            title: "System default",
            icon: Self.symbol("mic"),
            checked: snapshot.selectedUID == nil
        ) { [weak self] in self?.micItemClicked(nil) })
        for device in snapshot.devices {
            items.append(customItem(
                title: device.name,
                icon: Self.symbol("mic"),
                checked: device.uid == snapshot.selectedUID,
                object: device
            ) { [weak self] in self?.micItemClicked(device) })
        }
        if let uid = snapshot.selectedUID,
           !snapshot.devices.contains(where: { $0.uid == uid }) {
            let item = customItem(
                title: micLabel(snapshot),
                icon: Self.symbol(
                    snapshot.isDisconnected ? "mic.slash" : "mic"
                ),
                checked: true,
                enabled: false
            ) {}
            item.isEnabled = false
            micUnavailableItem = item
            items.append(item)
        }
        return items
    }

    private func refreshMicRows(
        _ snapshot: MicrophoneSelection.Snapshot
    ) {
        micParentView?.setValue(micLabel(snapshot))
        micSubmenu.removeAllItems()
        for item in buildMicOptions(snapshot) {
            micSubmenu.addItem(item)
        }
        Self.applyCheckmarks(micSubmenu)
        setMicSelectionEnabled(microphones.isSelectionEnabled)
        micSubmenu.update()
        resizeCustomRows(in: micSubmenu)
    }

    private func setMicSelectionEnabled(_ enabled: Bool) {
        micParentItem?.isEnabled = enabled
        micParentView?.setEnabled(enabled)
        for item in micSubmenu.items {
            let selectable = enabled && item !== micUnavailableItem
            item.isEnabled = selectable
            (item.view as? MenuRowView)?.setEnabled(selectable)
        }
    }

    private func resizeCustomRows(in menu: NSMenu) {
        for item in menu.items {
            if let view = item.view {
                view.setFrameSize(NSSize(
                    width: menu.size.width,
                    height: view.frame.height
                ))
            }
            if let submenu = item.submenu {
                resizeCustomRows(in: submenu)
            }
        }
    }
    private func captureBinding(
        for target: BindingCapture.Target
    ) {
        menu.cancelTracking()
        let conflict: KeybindingListener.KeyBinding =
            target == .hotkey ? modeSwitch : source
        bindingCapture.begin(
            target: target,
            conflict: conflict,
            in: statusItem?.button?.window
        ) { [weak self] binding in
            guard let self else { return }
            if target == .hotkey {
                self.source = binding
                self.refreshHotkeyRows()
                self.setRecording(false)
                self.onAction?(
                    .sourceChanged(binding)
                )
            } else {
                self.modeSwitch = binding
                self.bindingModeSwitchView
                    .setValue(binding.menuTitle)
                self.modeSwitchParentView?
                    .setValue(binding.menuTitle)
                self.onAction?(
                    .modeSwitchChanged(binding)
                )
            }
        }
    }

    private func micItemClicked(_ device: AudioInputDevice?) {
        guard microphones.isSelectionEnabled else { return }
        onAction?(.micChanged(uid: device?.uid, name: device?.name))
    }

    private func modelItemClicked(_ choice: ModelSpec) {
        Log.notice(.ui, "menu model selected: \(choice.id)")
        onAction?(.modelChanged(choice))
    }

    private func modeItemClicked(_ choice: DictationMode) {
        mode = choice
        onAction?(.modeChanged(choice))
    }

    private func configureButton(for mode: DictationMode) {
        guard let button = statusItem?.button else { return }
        let image = Logo.image(mode, pointSize: 16)
        button.image = image
        button.imagePosition = .imageLeft
        button.title = Self.buttonTitle()
    }

    private static func buttonTitle(badge: String? = nil) -> String {
        guard let badge else { return "" }
        return " \(badge)"
    }

    private func openSetupClicked() {
        menu.cancelTracking()
        onAction?(.openSetup)
    }

    private func openModelsPreferencesClicked() {
        openPreferences(.models)
    }

    private func openHistoryClicked() {
        openPreferences(.history)
    }

    private func copyLastClicked() {
        menu.cancelTracking()
        guard let text = history.last?.copyText else { return }
        TranscriptClipboard.copy(text)
    }

    private func openPreferencesClicked() {
        openPreferences(.general)
    }

    private func openPreferences(_ destination: PreferencesDestination) {
        menu.cancelTracking()
        // cancelTracking requests dismissal; the custom row's mouse event
        // still needs to return. Wait until normal event processing resumes
        // before presenting a window and changing the app's activation policy.
        RunLoop.main.perform(inModes: [.default]) { [weak self] in
            MainActor.assumeIsolated {
                self?.onAction?(.openPreferences(destination))
            }
        }
    }
    private func checkForUpdatesClicked() {
        guard let updater, updater.canCheckForUpdates else { return }
        menu.cancelTracking()
        RunLoop.main.perform(inModes: [.default]) {
            updater.checkForUpdates()
        }
    }

    private func quitClicked() {
        NSApp.terminate(nil)
    }
}

@MainActor
private final class MenuSeparatorView: NSView {
    private let line = NSBox()

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        line.boxType = .separator
        line.translatesAutoresizingMaskIntoConstraints = false
        addSubview(line)
        NSLayoutConstraint.activate([
            line.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 10),
            line.trailingAnchor.constraint(
                equalTo: trailingAnchor,
                constant: -10
            ),
            line.centerYAnchor.constraint(equalTo: centerYAnchor),
            line.heightAnchor.constraint(equalToConstant: 1)
        ])
        setFrameSize(NSSize(width: 250, height: 12))
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError()
    }
}

extension MenuBar: NSMenuDelegate {
    func menuWillOpen(_ menu: NSMenu) {
        refreshSetupPermissions()
        permissionTimer?.invalidate()
        let timer = Timer(timeInterval: 1, repeats: true) { [weak self] _ in
            // assumeIsolated crashed inside the runtime's executor check on
            // the menu-tracking stack (CodexBar #2250 has the same trace);
            // a Task starts inside a real main-actor job instead.
            Task { @MainActor [weak self] in
                // A tick queued before menuDidClose can still run after it.
                guard let self, self.permissionTimer != nil else { return }
                self.refreshSetupPermissions()
            }
        }
        permissionTimer = timer
        RunLoop.main.add(timer, forMode: .eventTracking)
    }

    func menuDidClose(_ menu: NSMenu) {
        permissionTimer?.invalidate()
        permissionTimer = nil
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        microphones.refresh()
        loginState.refresh()
        rebuild()
    }
}
