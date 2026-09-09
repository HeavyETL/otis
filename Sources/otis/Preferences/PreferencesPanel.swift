import AppKit
import SwiftUI

@MainActor
final class PreferencesPanel: FloatingPanel {

    private let model: PreferencesModel
    init(model: PreferencesModel) {
        self.model = model
        let contentSize = NSSize(width: 560, height: 660)
        super.init(
            contentRect: NSRect(origin: .zero, size: contentSize),
            title: SettingsCopy.windowTitle
        )
        animationBehavior = .none
        let hostingView = NSHostingView(
            rootView: PreferencesRootView(model: model)
        )
        // Keep SwiftUI's ideal scroll-view size from enlarging the panel.
        // Longer settings pages scroll within the same window bounds.
        hostingView.sizingOptions = []
        contentView = hostingView
        setContentSize(contentSize)
    }

    override func present() {
        present(destination: .general)
    }

    func present(destination: PreferencesDestination) {
        model.selectDestination(destination)
        model.refreshForPresentation()
        super.present()
    }
}
