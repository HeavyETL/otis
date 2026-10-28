import AppKit
import Foundation

struct TranscriptEntry: Codable, Equatable, Identifiable, Sendable {
    let id: UUID
    let date: Date
    let mode: DictationMode
    let raw: String
    /// nil for Verbatim, which skips text processing.
    let outcome: TextProcessor.Outcome?

    /// Text worth copying: never the Return/Escape action itself.
    var copyText: String? {
        switch outcome {
        case .none, .drop: return raw
        case .inject(let body, _): return body
        case .escape: return nil
        }
    }
}

/// Recent transcripts, newest first, persisted as JSON.
@MainActor
final class TranscriptHistory: ObservableObject {
    static let entryLimitKey = "historyEntryLimit"
    static let entryLimitRange = 10...3000

    @Published private(set) var entries: [TranscriptEntry] = []
    @Published var entryLimit: Int {
        didSet {
            let clamped = Self.clamp(entryLimit)
            guard clamped == entryLimit else {
                entryLimit = clamped
                return
            }
            defaults.set(entryLimit, forKey: Self.entryLimitKey)
            if enforceLimits() { save() }
        }
    }

    var last: TranscriptEntry? { entries.first }

    private let store: Store
    private let byteLimit: Int
    private let defaults: UserDefaults
    private var loadTask: Task<Void, Never>?
    private var saveTask: Task<Void, Never>?
    private var clearedBeforeLoad = false

    init(
        fileURL: URL,
        byteLimit: Int = 1_000_000,
        defaults: UserDefaults = .standard
    ) {
        self.store = Store(fileURL: fileURL)
        self.byteLimit = byteLimit
        self.defaults = defaults
        let saved = defaults.object(forKey: Self.entryLimitKey) as? Int
        self.entryLimit = Self.clamp(
            saved ?? Self.entryLimitRange.upperBound
        )
        let store = self.store
        loadTask = Task { [weak self] in
            let loaded = await store.load()
            self?.merge(loaded)
        }
    }

    static func defaultFileURL() -> URL {
        let base = FileManager.default.urls(
            for: .applicationSupportDirectory, in: .userDomainMask
        )[0]
        let bundle = Bundle.main.bundleIdentifier ?? "dev.szup.otis"
        return base
            .appendingPathComponent(bundle, isDirectory: true)
            .appendingPathComponent("history.json")
    }

    /// Awaits the initial disk load; for tests.
    func waitUntilLoaded() async {
        await loadTask?.value
    }

    /// Awaits all pending disk writes; for tests.
    func flush() async {
        await loadTask?.value
        await saveTask?.value
    }

    func record(
        raw: String,
        mode: DictationMode,
        outcome: TextProcessor.Outcome?
    ) {
        guard !raw.allSatisfy(\.isWhitespace) else { return }
        let entry = TranscriptEntry(
            id: UUID(), date: Date(), mode: mode,
            raw: raw, outcome: outcome
        )
        entries.insert(entry, at: 0)
        enforceLimits()
        save()
    }

    func clear() {
        entries = []
        if loadTask != nil { clearedBeforeLoad = true }
        save()
    }

    // MARK: - Private

    private static func clamp(_ value: Int) -> Int {
        min(max(value, entryLimitRange.lowerBound),
            entryLimitRange.upperBound)
    }

    private func merge(_ loaded: [TranscriptEntry]) {
        loadTask = nil
        let recorded = !entries.isEmpty || clearedBeforeLoad
        if !loaded.isEmpty, !clearedBeforeLoad {
            let known = Set(entries.map(\.id))
            let combined =
                entries + loaded.filter { !known.contains($0.id) }
            entries = combined.sorted { $0.date > $1.date }
        }
        if enforceLimits() || recorded { save() }
    }

    /// Drops oldest entries until both limits hold.
    @discardableResult
    private func enforceLimits() -> Bool {
        var trimmed = entries
        if trimmed.count > entryLimit {
            trimmed.removeLast(trimmed.count - entryLimit)
        }
        var size = Self.encodedSize(trimmed)
        while size > byteLimit, !trimmed.isEmpty {
            // Removing in proportion to the overshoot keeps this
            // near linear for large histories.
            let excess = Double(size - byteLimit) / Double(size)
            let drop = max(1, Int(Double(trimmed.count) * excess))
            trimmed.removeLast(min(drop, trimmed.count))
            size = Self.encodedSize(trimmed)
        }
        guard trimmed.count != entries.count else { return false }
        entries = trimmed
        return true
    }

    private static func encodedSize(_ list: [TranscriptEntry]) -> Int {
        (try? Store.encoder.encode(list).count) ?? 0
    }

    private func save() {
        // A save before the load finishes would clobber the file;
        // merge() saves the combined list instead.
        guard loadTask == nil else { return }
        let snapshot = entries
        let store = store
        // Chained so writes land in call order.
        saveTask = Task { [previous = saveTask] in
            await previous?.value
            await store.save(snapshot)
        }
    }
}

/// Serializes disk access off the main actor.
private actor Store {
    static let encoder = JSONEncoder()

    let fileURL: URL

    init(fileURL: URL) { self.fileURL = fileURL }

    func load() -> [TranscriptEntry] {
        let data: Data
        do {
            data = try Data(contentsOf: fileURL)
        } catch CocoaError.fileReadNoSuchFile {
            return []
        } catch {
            Log.error(.ui, "history unreadable: \(error)")
            return []
        }
        let decoder = JSONDecoder()
        do {
            return try decoder.decode([TranscriptEntry].self, from: data)
        } catch {
            Log.error(.ui, "history corrupt, starting empty: \(error)")
            return []
        }
    }

    func save(_ entries: [TranscriptEntry]) {
        let manager = FileManager.default
        do {
            try manager.createDirectory(
                at: fileURL.deletingLastPathComponent(),
                withIntermediateDirectories: true,
                attributes: [.posixPermissions: 0o700]
            )
            let data = try Self.encoder.encode(entries)
            try data.write(to: fileURL, options: .atomic)
            try manager.setAttributes(
                [.posixPermissions: 0o600], ofItemAtPath: fileURL.path
            )
        } catch {
            Log.error(.ui, "history save failed: \(error)")
        }
    }
}

enum TranscriptClipboard {
    /// Marked concealed so clipboard managers skip transcripts.
    @MainActor
    static func copy(_ text: String) {
        let board = NSPasteboard.general
        board.clearContents()
        board.declareTypes(
            [.string,
             NSPasteboard.PasteboardType("org.nspasteboard.ConcealedType")],
            owner: nil
        )
        board.setString(text, forType: .string)
        board.setString(
            "",
            forType: NSPasteboard.PasteboardType(
                "org.nspasteboard.ConcealedType"
            )
        )
    }
}
