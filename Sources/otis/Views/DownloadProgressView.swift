import AppKit

@MainActor
final class DownloadsContainerView: NSView {
    private static let rowHeight: CGFloat = 82
    private var children: [String: DownloadProgressView] = [:]
    private var orderedIDs: [String] = []

    init() {
        super.init(frame: NSRect(x: 0, y: 0, width: 300, height: 0))
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    @discardableResult
    func apply(
        _ entries: [ModelMenuSnapshot.DownloadEntry],
        name: (String) -> String
    ) -> Bool {
        let previousCount = orderedIDs.count
        let ids = entries.map(\.modelID)
        for id in orderedIDs where !ids.contains(id) {
            children[id]?.removeFromSuperview()
            children.removeValue(forKey: id)
        }
        orderedIDs = ids
        for (index, entry) in entries.enumerated() {
            let child = children[entry.modelID] ?? {
                let view = DownloadProgressView()
                children[entry.modelID] = view
                addSubview(view)
                return view
            }()
            child.update(
                name: name(entry.modelID), file: entry.download.file,
                done: entry.download.completedBytes,
                total: entry.download.totalBytes,
                stage: entry.download.stage
            )
            child.frame.origin = NSPoint(
                x: 0,
                y: CGFloat(entries.count - index - 1) * Self.rowHeight
            )
        }
        setFrameSize(NSSize(
            width: frame.width,
            height: CGFloat(entries.count) * Self.rowHeight
        ))
        return previousCount != entries.count
    }
}

/// Menu row for an in-flight model download.
@MainActor
final class DownloadProgressView: NSView {
    private let fileLabel = NSTextField(labelWithString: "")
    private let label = NSTextField(labelWithString: "")
    private let titleLabel = NSTextField(labelWithString: "")
    private let bar = NSProgressIndicator()
    private var lastBytes: Int64 = 0
    private var lastAt: Date?
    private var smoothedSpeed: Double = 0

    init() {
        super.init(frame: NSRect(x: 0, y: 0, width: 300, height: 82))
        titleLabel.frame = NSRect(x: 14, y: 62, width: 272, height: 18)
        fileLabel.frame = NSRect(x: 14, y: 41, width: 272, height: 18)
        label.frame = NSRect(x: 14, y: 24, width: 272, height: 18)
        bar.style = .bar
        bar.isIndeterminate = false
        bar.minValue = 0
        bar.maxValue = 1
        bar.frame = NSRect(x: 14, y: 8, width: 272, height: 12)
        addSubview(titleLabel)
        addSubview(fileLabel)
        addSubview(label)
        addSubview(bar)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    func update(
        name: String, file: String, done: Int64, total: Int64,
        stage: ModelDownloadStage = .downloading
    ) {
        if stage == .unpacking {
            showUnpacking(name: name)
            return
        }
        if bar.isIndeterminate {
            bar.stopAnimation(nil)
            bar.isIndeterminate = false
        }
        let now = Date()
        if let lastAt, done >= lastBytes {
            let dt = now.timeIntervalSince(lastAt)
            if dt > 0.05 {
                let instant = Double(done - lastBytes) / dt
                smoothedSpeed = smoothedSpeed == 0 ? instant
                    : smoothedSpeed * 0.7 + instant * 0.3
            }
        }
        lastAt = now
        lastBytes = done
        titleLabel.stringValue = "Downloading \(name)"
        fileLabel.stringValue = "↓ \(file)"
        label.stringValue = String(
            format: "%.0f of %.0f MB · %.1f MB/s",
            Double(done) / 1_000_000, Double(total) / 1_000_000,
            smoothedSpeed / 1_000_000
        )
        bar.doubleValue = total > 0 ? Double(done) / Double(total) : 0
    }

    private func showUnpacking(name: String) {
        // Unpack events carry no bytes; feeding them to the smoother
        // would drag the speed toward zero for the next download.
        lastAt = nil
        lastBytes = 0
        smoothedSpeed = 0
        titleLabel.stringValue = "Unpacking \(name)"
        fileLabel.stringValue = ""
        label.stringValue = "Preparing weights…"
        guard !bar.isIndeterminate else { return }
        bar.isIndeterminate = true
        // Menus track in a modal run loop; threaded animation keeps the
        // bar moving while the menu is open.
        bar.usesThreadedAnimation = true
        bar.startAnimation(nil)
    }
}
