import Combine
import Foundation
import ServiceManagement

/// Launch-at-login via SMAppService, which keys off the signed app bundle
/// and shows up as a user-visible toggle in System Settings > General >
/// Login Items.
enum LoginItem {
    /// SMAppService registers Bundle.main, so the toggle is available
    /// only when running from the application bundle.
    static var isAvailable: Bool {
        Bundle.main.bundlePath.hasSuffix(".app")
    }

    static var isEnabled: Bool {
        SMAppService.mainApp.status == .enabled
    }

    static func setEnabled(_ enabled: Bool) throws {
        if enabled {
            if Bundle.main.bundleIdentifier == "dev.szup.otis" {
                removeLegacyLaunchAgent()
            }
            try SMAppService.mainApp.register()
        } else {
            try SMAppService.mainApp.unregister()
        }
    }

    /// Earlier releases could install a launch agent. Both mechanisms
    /// active would start two daemons at login, so enabling here retires
    /// the old agent. Only the plist is removed, no bootout: the running
    /// daemon may be the agent's own job, and booting it out would kill us
    /// mid-use. The loaded job lingers until logout; next login it's gone.
    private static func removeLegacyLaunchAgent() {
        let plist = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(
                "Library/LaunchAgents/dev.szup.otis.plist"
            )
        guard FileManager.default
            .fileExists(atPath: plist.path) else { return }
        try? FileManager.default
            .removeItem(at: plist)
        FileHandle.standardError
            .write(Data("⇄ retired legacy LaunchAgent \(plist.path)\n".utf8))
    }
}

@MainActor
final class LoginItemState: ObservableObject {
    struct WriteResult {
        let enabled: Bool
        let error: Error?

        init(enabled: Bool, error: Error? = nil) {
            self.enabled = enabled
            self.error = error
        }
    }

    let isAvailable: Bool
    @Published private(set) var isEnabled: Bool?
    @Published private(set) var error: String?

    private let readEnabled: @MainActor () async -> Bool
    private let applyEnabled: @MainActor (Bool) async -> WriteResult
    private var refreshTask: Task<Void, Never>?
    private var refreshGeneration: UInt = 0
    private var writeTask: Task<Void, Never>?
    private var pendingEnabled: Bool?

    init(
        isAvailable: Bool = LoginItem.isAvailable,
        readEnabled: @escaping @MainActor () async -> Bool = {
            await Task.detached {
                LoginItem.isEnabled
            }.value
        },
        applyEnabled: @escaping @MainActor (Bool) async -> WriteResult = {
            enabled in
            await Task.detached {
                var writeError: Error?
                do {
                    try LoginItem.setEnabled(enabled)
                } catch {
                    writeError = error
                }
                return WriteResult(
                    enabled: LoginItem.isEnabled,
                    error: writeError
                )
            }.value
        }
    ) {
        self.isAvailable = isAvailable
        self.readEnabled = readEnabled
        self.applyEnabled = applyEnabled
        refresh()
    }

    func refresh() {
        guard refreshTask == nil, writeTask == nil else { return }
        refreshGeneration &+= 1
        let generation = refreshGeneration
        refreshTask = Task { [weak self, readEnabled] in
            guard !Task.isCancelled else { return }
            let enabled = await readEnabled()
            guard let self,
                  self.refreshGeneration == generation
            else { return }
            self.refreshTask = nil
            self.isEnabled = enabled
        }
    }

    func setEnabled(_ enabled: Bool) {
        guard isAvailable else { return }
        // In-flight reads can finish despite cancellation. Neither they
        // nor presentation refreshes may replace the requested state.
        refreshGeneration &+= 1
        refreshTask?.cancel()
        refreshTask = nil
        isEnabled = enabled
        error = nil
        pendingEnabled = enabled
        guard writeTask == nil else { return }
        writeTask = Task { [weak self] in
            await self?.applyPendingChanges()
        }
    }

    private func applyPendingChanges() async {
        defer { writeTask = nil }
        while let enabled = pendingEnabled {
            pendingEnabled = nil
            let result = await applyEnabled(enabled)
            if let pending = pendingEnabled {
                // A newer intent owns the UI and any error. If the
                // actual state already satisfies it, no write is needed.
                guard pending == result.enabled else { continue }
                pendingEnabled = nil
                isEnabled = result.enabled
            } else {
                isEnabled = result.enabled
                error = result.error?.localizedDescription
                if let error = result.error {
                    let msg = "launch at login toggle failed: \(error)\n"
                    FileHandle.standardError.write(Data(msg.utf8))
                }
            }
        }
    }
}
