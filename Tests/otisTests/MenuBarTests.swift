import AppKit
import Combine
import XCTest
@testable import otis

@MainActor
final class MenuBarTests: XCTestCase {
    private struct Fixture {
        let bar: MenuBar
        let menu: NSMenu
    }

    @MainActor
    private final class Inventory {
        var devices: [AudioInputDevice] = []
    }

    func testModeChangesRefreshExclusiveChecksAndDispatchSelection()
        throws {
        let fixture = makeMenu()
        var selections: [DictationMode] = []
        fixture.bar.onAction = { [weak bar = fixture.bar] action in
            guard case let .modeChanged(mode) = action else {
                return XCTFail("Expected mode selection")
            }
            selections.append(mode)
            bar?.setMode(mode)
        }
        fixture.bar.setMode(.command)
        XCTAssertTrue(selections.isEmpty)
        assertModeChecks(.command, in: fixture.menu)

        let item = try XCTUnwrap(fixture.menu.items.first {
            ($0.representedObject as? DictationMode) == .verbatim
        })
        XCTAssertEqual(item.view?.accessibilityPerformPress(), true)
        XCTAssertEqual(selections, [.verbatim])
        XCTAssertEqual(fixture.bar.mode, .verbatim)
        assertModeChecks(.verbatim, in: fixture.menu)
    }

    func testRecordingBindingChangesClearPresetsAndRejectPhysicalConflict()
        throws {
        let fixture = makeMenu()
        let recording = try submenu(1, in: fixture.menu)
        var selections: [KeybindingListener.KeyBinding] = []
        fixture.bar.onAction = { action in
            guard case let .sourceChanged(binding) = action else {
                return XCTFail("Expected recording binding")
            }
            selections.append(binding)
        }
        fixture.bar.setRecordingBinding(.shift)
        XCTAssertEqual(
            recording.items.prefix(2).map(\.state), [.off, .off]
        )
        XCTAssertTrue(stateText(in: fixture.menu).contains("Shift"))
        XCTAssertEqual(
            recording.items[1].view?.accessibilityPerformPress(), true
        )
        XCTAssertEqual(selections, [.mic])
        XCTAssertEqual(recording.items[0].state, .off)
        XCTAssertEqual(recording.items[1].state, .on)

        fixture.bar.setModeSwitch(.fn)
        fixture.bar.selectRecordingBinding(.init(
            special: .fn, label: "Same physical key, different name"
        ))
        XCTAssertEqual(selections, [.mic])
        XCTAssertEqual(recording.items[1].state, .on)
        fixture.bar.setModeSwitch(.key23)
        XCTAssertEqual(
            recording.items[0].view?.accessibilityPerformPress(), true
        )
        XCTAssertEqual(selections, [.mic, .fn])
        XCTAssertEqual(recording.items[0].state, .on)
        XCTAssertEqual(recording.items[1].state, .off)
    }

    func testStateRowReplacesCaptureAndPermissionStates() {
        let fixture = makeMenu()
        fixture.bar.setRecording(true)
        XCTAssertEqual(stateText(in: fixture.menu), "Recording")
        fixture.bar.setRecording(true, toggle: true)
        XCTAssertEqual(stateText(in: fixture.menu), "Dictating")
        fixture.bar.setTranscribing()
        XCTAssertTrue(stateText(in: fixture.menu).contains("Transcribing"))
        fixture.bar.setPermissionLost(.accessibility)
        let lost = stateText(in: fixture.menu)
        XCTAssertTrue(lost.contains("Accessibility"))
        XCTAssertTrue(lost.contains("Setup"))
        fixture.bar.setRecordingBinding(.mic)
        let idle = stateText(in: fixture.menu)
        XCTAssertTrue(idle.contains("Idle"))
        XCTAssertTrue(idle.contains(KeybindingListener.KeyBinding.mic.label))
        XCTAssertFalse(idle.contains("Accessibility"))
    }

    func testModelSelectionStaysIndependentOfActiveAndFailedModels()
        throws {
        let fixture = makeMenu()
        let models = try submenu(0, in: fixture.menu)
        XCTAssertEqual(
            models.items.compactMap {
                ($0.representedObject as? ModelSpec)?.id
            },
            Registry.all.map(\.id)
        )
        let active = Registry.all[0]
        let selected = Registry.all[1]
        let activeItem = try modelItem(active, in: models)
        let selectedItem = try modelItem(selected, in: models)
        fixture.bar.applyModelSnapshot(ModelMenuSnapshot(
            selectedModelID: selected.id, activeModelID: active.id,
            readyModelIDs: [active.id], failures: [selected.id: "offline"]
        ))
        XCTAssertEqual(activeItem.state, .off)
        XCTAssertEqual(selectedItem.state, .on)
        var requested: [String] = []
        fixture.bar.onAction = { action in
            guard case let .modelChanged(model) = action else {
                return XCTFail("Expected model selection")
            }
            requested.append(model.id)
        }
        XCTAssertEqual(selectedItem.view?.accessibilityPerformPress(), true)
        XCTAssertEqual(requested, [selected.id])
        fixture.bar.setDownloadFailed(selected.id)
        let failure = stateText(in: fixture.menu)
        XCTAssertTrue(failure.contains(selected.id))
        XCTAssertTrue(failure.contains(active.displayName))
        fixture.bar.applyModelSnapshot(ModelMenuSnapshot(
            selectedModelID: active.id, activeModelID: active.id
        ))
        XCTAssertEqual(activeItem.state, .on)
        XCTAssertEqual(selectedItem.state, .off)
        XCTAssertTrue(try modelItem(selected, in: models) === selectedItem)
    }

    func testDownloadRowsReplaceStaleFilesAndDisappearWhenFinished()
        throws {
        let fixture = makeMenu()
        let first = Registry.all[0]
        let second = Registry.all[1]
        let downloads = try XCTUnwrap(fixture.menu.items.first {
            $0.view is DownloadsContainerView
        })
        let container = try XCTUnwrap(downloads.view)
        XCTAssertTrue(container.subviews.isEmpty)
        fixture.bar.applyModelSnapshot(ModelMenuSnapshot(
            selectedModelID: second.id, activeModelID: first.id,
            downloads: [second.id: .init(
                file: "weights.bin", completedBytes: 25, totalBytes: 100
            )]
        ))
        XCTAssertFalse(downloads.isHidden)
        XCTAssertEqual(container.subviews.count, 1)
        XCTAssertTrue(text(in: container).contains("↓ weights.bin"))
        XCTAssertEqual(progress(in: container), [0.25])
        let models = try submenu(0, in: fixture.menu)
        XCTAssertEqual(try modelItem(second, in: models).state, .on)
        XCTAssertEqual(try modelItem(first, in: models).state, .off)

        fixture.bar.applyModelSnapshot(ModelMenuSnapshot(
            selectedModelID: second.id, activeModelID: first.id,
            downloads: [first.id: .init(
                file: "replacement.bin", completedBytes: 60, totalBytes: 100
            )]
        ))
        XCTAssertEqual(container.subviews.count, 1)
        XCTAssertFalse(text(in: container).contains("↓ weights.bin"))
        XCTAssertTrue(text(in: container).contains("↓ replacement.bin"))
        XCTAssertEqual(progress(in: container), [0.6])
        fixture.bar.applyModelSnapshot(ModelMenuSnapshot(
            selectedModelID: second.id, activeModelID: second.id
        ))
        XCTAssertTrue(downloads.isHidden)
        XCTAssertTrue(container.subviews.isEmpty)
    }

    func testConcurrentDownloadsRenderInOrderAndRemainSelectable()
        throws {
        let fixture = makeMenu()
        let choices = Array(Registry.all.prefix(2)).sorted { $0.id < $1.id }
        fixture.bar.applyModelSnapshot(ModelMenuSnapshot(
            selectedModelID: choices[0].id, activeModelID: nil,
            downloads: [
                choices[1].id: .init(
                    file: "second.bin", completedBytes: 75, totalBytes: 100
                ),
                choices[0].id: .init(
                    file: "first.bin", completedBytes: 20, totalBytes: 100
                ),
            ]
        ))
        let container = try XCTUnwrap(fixture.menu.items.compactMap {
            $0.view as? DownloadsContainerView
        }.first)
        let rows = container.subviews.sorted {
            $0.frame.minY > $1.frame.minY
        }
        XCTAssertEqual(rows.count, 2)
        XCTAssertEqual(rows.flatMap { progress(in: $0) }, [0.2, 0.75])
        for (row, choice) in zip(rows, choices) {
            XCTAssertTrue(text(in: row).contains(
                "Downloading \(choice.displayName)"
            ))
        }
        var requested: String?
        fixture.bar.onAction = { action in
            guard case let .modelChanged(model) = action else {
                return XCTFail("Expected model selection")
            }
            requested = model.id
        }
        let models = try submenu(0, in: fixture.menu)
        let item = try modelItem(choices[1], in: models)
        XCTAssertEqual(item.view?.accessibilityPerformPress(), true)
        XCTAssertEqual(requested, choices[1].id)
        XCTAssertEqual(item.state, .off)
        XCTAssertEqual(try modelItem(choices[0], in: models).state, .on)
    }

    func testPermissionRefreshUpdatesBadgeBeforeSetupAction() throws {
        var microphone: CheckStatus = .fail("denied")
        var accessibility: CheckStatus = .warn("not trusted")
        let fixture = makeMenu(
            microphone: { microphone }, accessibility: { accessibility }
        )
        let setup = try XCTUnwrap(fixture.menu.items.compactMap(\.view)
            .first { $0.accessibilityLabel()?.contains("Setup") == true })
        XCTAssertEqual(
            setup.accessibilityLabel()?.filter(\.isNumber),
            "2"
        )
        fixture.bar.onRefreshPermissions = { microphone = .ok }
        fixture.bar.menuWillOpen(fixture.menu)
        defer { fixture.bar.menuDidClose(fixture.menu) }
        XCTAssertEqual(
            setup.accessibilityLabel()?.filter(\.isNumber),
            "1"
        )
        fixture.bar.menuDidClose(fixture.menu)
        accessibility = .ok
        fixture.bar.menuWillOpen(fixture.menu)
        XCTAssertEqual(
            setup.accessibilityLabel()?.filter(\.isNumber),
            ""
        )
        var openedSetup = false
        fixture.bar.onAction = { action in
            guard case .openSetup = action else {
                return XCTFail("Expected setup action")
            }
            openedSetup = true
        }
        XCTAssertTrue(setup.accessibilityPerformPress())
        XCTAssertTrue(openedSetup)
    }

    func testMicrophoneEnablementSurvivesInventoryRebuild() async throws {
        let inventory = Inventory()
        let device = AudioInputDevice(id: 1, uid: "usb", name: "USB mic")
        inventory.devices = [device]
        let microphones = makeMicrophones(inventory)
        let fixture = makeMenu(microphones: microphones)
        await loadInventory(microphones, expected: [device], refresh: false)
        let menu = try submenu(3, in: fixture.menu)
        let parent = try XCTUnwrap(fixture.menu.items.first {
            $0.submenu === menu
        })
        microphones.isSelectionEnabled = true
        XCTAssertTrue(parent.isEnabled)
        XCTAssertTrue(menu.items.allSatisfy(\.isEnabled))
        microphones.isSelectionEnabled = false
        XCTAssertFalse(parent.isEnabled)
        XCTAssertTrue(menu.items.allSatisfy { !$0.isEnabled })
        XCTAssertEqual(menu.items[1].view?.accessibilityPerformPress(), false)

        inventory.devices = []
        await loadInventory(microphones, expected: [])
        XCTAssertTrue(menu.items.allSatisfy { !$0.isEnabled })
        microphones.isSelectionEnabled = true
        XCTAssertTrue(parent.isEnabled)
        XCTAssertTrue(menu.items[0].isEnabled)
        XCTAssertFalse(try XCTUnwrap(menu.items.last).isEnabled)
        XCTAssertEqual(menu.items.last?.state, .on)
        XCTAssertEqual(
            menu.items.last?.view?.accessibilityPerformPress(), false
        )
    }

    func testDisconnectedMicrophoneRejoinsByUIDAndDispatchesDeviceChoice()
        async throws {
        let inventory = Inventory()
        let microphones = makeMicrophones(inventory)
        let fixture = makeMenu(microphones: microphones)
        await loadInventory(microphones, expected: [], refresh: false)
        microphones.isSelectionEnabled = true
        let menu = try submenu(3, in: fixture.menu)
        XCTAssertEqual(menu.items.map(\.state), [.off, .on])
        XCTAssertFalse(try XCTUnwrap(menu.items.last).isEnabled)
        let reconnected = AudioInputDevice(
            id: 99, uid: "usb", name: "Reconnected USB mic"
        )
        inventory.devices = [reconnected]
        await loadInventory(microphones, expected: [reconnected])
        XCTAssertEqual(menu.items.count, 2)
        let deviceItem = try XCTUnwrap(menu.items.first {
            ($0.representedObject as? AudioInputDevice) == reconnected
        })
        XCTAssertTrue(deviceItem.isEnabled)
        XCTAssertEqual(deviceItem.state, .on)
        var choices: [(String?, String?)] = []
        fixture.bar.onAction = { action in
            guard case let .micChanged(uid, name) = action else {
                return XCTFail("Expected microphone selection")
            }
            choices.append((uid, name))
            microphones.apply(uid: uid, name: name)
        }
        XCTAssertEqual(deviceItem.view?.accessibilityPerformPress(), true)
        XCTAssertEqual(
            menu.items[0].view?.accessibilityPerformPress(), true
        )
        XCTAssertEqual(choices.count, 2)
        XCTAssertEqual(choices.first?.0, reconnected.uid)
        XCTAssertEqual(choices.first?.1, reconnected.name)
        XCTAssertNil(choices.last?.0)
        XCTAssertNil(choices.last?.1)
        XCTAssertEqual(menu.items.map(\.state), [.on, .off])
    }

    private func makeMicrophones(_ inventory: Inventory)
        -> MicrophoneSelection {
        MicrophoneSelection(
            uid: "usb", name: "USB mic",
            loadDevices: { await inventory.devices },
            observeDeviceChanges: false
        )
    }

    private func loadInventory(
        _ microphones: MicrophoneSelection,
        expected: [AudioInputDevice],
        refresh: Bool = true
    ) async {
        let loaded = expectation(description: "Inventory published")
        let subscription = microphones.$snapshot
            .filter { $0.hasLoaded && $0.devices == expected }
            .prefix(1)
            .sink { _ in loaded.fulfill() }
        if refresh { microphones.refresh() }
        await fulfillment(of: [loaded], timeout: 2)
        withExtendedLifetime(subscription) {}
    }

    private func makeMenu(
        microphones: MicrophoneSelection? = nil,
        microphone: @escaping () -> CheckStatus = { .ok },
        accessibility: @escaping () -> CheckStatus = { .ok }
    ) -> Fixture {
        _ = NSApplication.shared
        let menu = NSMenu()
        let bar = MenuBar(
            loginItem: LoginItemState(
                isAvailable: false,
                readEnabled: { false },
                applyEnabled: { .init(enabled: $0) }
            ),
            model: Registry.all[0], source: .fn, mode: .dictation,
            microphones: microphones ?? MicrophoneSelection(
                uid: nil, name: nil, loadDevices: { [] },
                observeDeviceChanges: false
            ),
            history: TranscriptHistory(
                fileURL: FileManager.default.temporaryDirectory
                    .appendingPathComponent(UUID().uuidString)
                    .appendingPathComponent("history.json")
            ),
            updater: nil, menu: menu, statusItem: nil,
            checkMicrophone: {
                Check(
                    name: "microphone",
                    status: microphone(),
                    remediation: nil
                )
            },
            checkAccessibility: {
                Check(
                    name: "accessibility", status: accessibility(),
                    remediation: nil
                )
            }
        )
        return Fixture(bar: bar, menu: menu)
    }

    private func submenu(_ index: Int, in menu: NSMenu) throws -> NSMenu {
        let submenus = menu.items.compactMap(\.submenu)
        XCTAssertEqual(submenus.count, 4)
        return try XCTUnwrap(submenus.indices.contains(index)
            ? submenus[index] : nil)
    }

    private func modelItem(_ model: ModelSpec, in menu: NSMenu)
        throws -> NSMenuItem {
        try XCTUnwrap(menu.items.first {
            ($0.representedObject as? ModelSpec)?.id == model.id
        })
    }

    private func assertModeChecks(_ selected: DictationMode, in menu: NSMenu) {
        let modes = menu.items.filter { $0.representedObject is DictationMode }
        XCTAssertEqual(modes.count, DictationMode.allCases.count)
        for item in modes {
            let mode = item.representedObject as? DictationMode
            XCTAssertEqual(item.state, mode == selected ? .on : .off)
        }
    }

    private func stateText(in menu: NSMenu) -> String {
        menu.items.compactMap { $0.view as? StateRowView }
            .flatMap { text(in: $0) }.joined()
    }

    private func text(in view: NSView) -> [String] {
        if let label = view as? NSTextField { return [label.stringValue] }
        return view.subviews.flatMap { text(in: $0) }
    }

    private func progress(in view: NSView) -> [Double] {
        if let bar = view as? NSProgressIndicator { return [bar.doubleValue] }
        return view.subviews.flatMap { progress(in: $0) }
    }
}
