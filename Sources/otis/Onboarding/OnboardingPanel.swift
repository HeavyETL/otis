import Combine
import SwiftUI

@MainActor
final class OnboardingPanel: FloatingPanel {
    private let model: OnboardingModel
    private let hostingView: NSHostingView<OnboardingRootView>
    private var pageSink: AnyCancellable?

    init(model: OnboardingModel) {
        self.model = model
        self.hostingView = NSHostingView(
            rootView: OnboardingRootView(model: model)
        )
        super.init(
            contentRect: NSRect(
                x: 0, y: 0,
                width: OnboardingTheme.panelWidth,
                height: OnboardingTheme.panelHeight
            ),
            title: "Set Up Otis"
        )
        contentView = hostingView

        pageSink = model.$page
            .dropFirst()
            .removeDuplicates()
            .sink { [weak self] _ in
                guard let self, isVisible else {
                    return
                }
                self.presentForPageChange()
            }
    }

    override func present() {
        if model.page == .done { model.loginItem.refresh() }
        super.present()
    }

    private func presentForPageChange() {
        super.present()
    }

}

struct OnboardingRootView: View {
    @ObservedObject var model: OnboardingModel

    var body: some View {
        Group {
            switch model.page {
            case .welcome:
                WelcomePage(model: model)
            case .microphone:
                MicrophonePage(model: model)
            case .accessibility:
                AccessibilityPage(model: model)
            case .dictationKey:
                DictationKeyPage(model: model)
            case .model:
                ModelPage(model: model)
            case .done:
                DonePage(model: model, loginItem: model.loginItem)
            }
        }
        .id(model.page)
        .transition(.opacity)
        .animation(
            .easeInOut(duration: 0.2),
            value: model.page
        )
        .frame(
            width: OnboardingTheme.panelWidth,
            height: OnboardingTheme.panelHeight
        )
        .background(
            Color(nsColor: .windowBackgroundColor)
        )
    }
}

enum OnboardingTheme {
    static let panelWidth: CGFloat = 560
    static let panelHeight: CGFloat = 580
}

struct OnboardingStepHeader: View {
    let page: OnboardingModel.Page

    var body: some View {
        HStack {
            LogoMark(size: 20)
                .foregroundStyle(.primary)
            Text("Otis")
                .font(.headline)
            Spacer()
            HStack(spacing: 6) {
                ForEach(
                    0..<OnboardingModel.Page.stepCount,
                    id: \.self
                ) { index in
                    stepDot(index: index)
                }
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(
            "Step \(page.stepIndex + 1)"
                + " of \(OnboardingModel.Page.stepCount)"
        )
    }

    @ViewBuilder
    private func stepDot(index: Int) -> some View {
        let current = page.stepIndex
        if index < current {
            Circle()
                .fill(.secondary)
                .frame(width: 6, height: 6)
        } else if index == current {
            Capsule()
                .fill(OtisTheme.accent)
                .frame(width: 16, height: 6)
        } else {
            Circle()
                .stroke(
                    .secondary.opacity(0.5),
                    lineWidth: 1
                )
                .frame(width: 6, height: 6)
        }
    }
}

struct OnboardingPage<
    Content: View, Footer: View
>: View {
    let page: OnboardingModel.Page
    let title: String
    let subtitle: String
    @ViewBuilder let content: () -> Content
    @ViewBuilder let footer: () -> Footer

    var body: some View {
        VStack(
            alignment: .leading,
            spacing: OtisTheme.spacingLarge
        ) {
            OnboardingStepHeader(page: page)
            VStack(
                alignment: .leading,
                spacing: OtisTheme.spacingSmall
            ) {
                Text(title)
                    .font(.title.weight(.bold))
                Text(subtitle)
                    .font(.body)
                    .foregroundStyle(.secondary)
                    .fixedSize(
                        horizontal: false,
                        vertical: true
                    )
            }
            content()
                .frame(
                    maxWidth: .infinity,
                    maxHeight: .infinity,
                    alignment: .topLeading
                )
                .layoutPriority(1)
            footer()
                .frame(
                    maxWidth: .infinity,
                    alignment: .trailing
                )
        }
        .padding(OtisTheme.spacingLarge)
    }
}

struct PermissionStatusView: View {
    let check: Check
    let grantedText: String
    let waitingText: String

    var body: some View {
        HStack(alignment: .top, spacing: OtisTheme.spacingMedium) {
            Image(systemName: symbol)
                .foregroundStyle(color)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: OtisTheme.spacingSmall) {
                Text(headline)
                    .font(.headline)
                if let detail {
                    Text(detail)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
            }
            Spacer()
            if isWaiting {
                ProgressView()
                    .controlSize(.small)
                    .accessibilityHidden(true)
            }
        }
        .padding(OtisTheme.spacingMedium)
        .background(.background.secondary, in: RoundedRectangle(
            cornerRadius: OtisTheme.cornerRadius
        ))
        .accessibilityElement(children: .combine)
        .accessibilityLabel(accessibilityLabel)
    }

    private var isNeutral: Bool {
        if case .fail("not yet requested") = check.status {
            return true
        }
        return false
    }

    private var isWaiting: Bool {
        if case .ok = check.status { return false }
        if isNeutral { return false }
        return true
    }

    private var symbol: String {
        if isNeutral { return "circle.dashed" }
        switch check.status {
        case .ok:
            return "checkmark.circle.fill"
        case .warn:
            return "exclamationmark.circle.fill"
        case .fail:
            return "xmark.circle.fill"
        }
    }

    private var color: Color {
        if isNeutral { return .secondary }
        switch check.status {
        case .ok: return .green
        case .warn: return .orange
        case .fail: return .red
        }
    }

    private var headline: String {
        if isNeutral { return waitingText }
        switch check.status {
        case .ok:
            return grantedText
        case .warn, .fail:
            return waitingText
        }
    }

    private var detail: String? {
        if isNeutral { return nil }
        switch check.status {
        case .ok:
            return nil
        case .warn(let message),
            .fail(let message):
            return check.remediation ?? message
        }
    }

    private var accessibilityLabel: String {
        detail.map { "\(headline). \($0)" } ?? headline
    }
}
