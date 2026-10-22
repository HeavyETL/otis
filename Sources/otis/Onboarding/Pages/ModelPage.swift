import SwiftUI

struct ModelPage: View {
    @ObservedObject var model: OnboardingModel
    @State private var showsOtherModels: Bool

    init(model: OnboardingModel, initiallyExpanded: Bool = false) {
        self.model = model
        _showsOtherModels = State(initialValue: initiallyExpanded)
    }
    var body: some View {
        OnboardingPage(
            page: .model,
            title: "Choose a transcription model",
            subtitle: "Models run privately on your Mac. The first use may "
                + "download the selected model."
        ) {
            VStack(spacing: OtisTheme.spacingSmall) {
                HStack(spacing: OtisTheme.spacingSmall) {
                    Image(systemName: "memorychip")
                        .accessibilityHidden(true)
                    Text("Installed unified memory")
                    Spacer()
                    Text(model.physicalMemoryText)
                        .monospacedDigit()
                }
                .font(.callout)
                .foregroundStyle(.secondary)
                .padding(.horizontal, OtisTheme.spacingSmall)
                .accessibilityElement(children: .combine)

                ScrollView(.vertical) {
                    LazyVStack(spacing: OtisTheme.spacingSmall) {
                        ForEach(presentation.curated, id: \.id) { spec in
                            modelCard(for: spec)
                        }

                        Button {
                            showsOtherModels.toggle()
                        } label: {
                            Label(
                                showsOtherModels ? "Hide all" : "Show all",
                                systemImage: showsOtherModels
                                    ? "chevron.up"
                                    : "chevron.down"
                            )
                            .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.borderless)
                        .accessibilityLabel(
                            showsOtherModels
                                ? "Hide other models"
                                : "Show all other models"
                        )
                        .accessibilityValue(
                            showsOtherModels ? "Expanded" : "Collapsed"
                        )

                        if presentation.isExpanded {
                            ForEach(presentation.other, id: \.id) { spec in
                                modelCard(for: spec)
                            }
                        } else if let selected = presentation.selectedOther {
                            SelectedModelSummary(spec: selected)
                        }
                    }
                }
                .scrollDisabled(!presentation.isExpanded)
            }
        } footer: {
            modelFooter
        }
    }

    private var presentation: ModelSelectionPresentation {
        ModelSelectionPresentation(
            selectedID: model.selectedModelID,
            isExpanded: showsOtherModels
        )
    }

    private func modelCard(for spec: ModelSpec) -> some View {
        ModelChoiceCard(
            spec: spec,
            isRecommended: model.recommendedModelID == spec.id,
            isSelected: model.selectedModelID == spec.id,
            phase: model.modelPhase
        ) {
            model.selectModel(spec)
        }
    }

    @ViewBuilder
    private var modelFooter: some View {
        HStack(spacing: OtisTheme.spacingMedium) {
            Button("Back") {
                model.goBack()
            }
            Spacer()
            Group {
                switch model.modelPhase {
                case .idle:
                    Button("Continue") {
                        model.advance()
                    }
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
                case .loading(let spec):
                    HStack(spacing: OtisTheme.spacingSmall) {
                        ProgressView()
                            .controlSize(.small)
                        Text("Preparing \(spec.displayName)…")
                            .foregroundStyle(.secondary)
                    }
                    .accessibilityElement(children: .combine)
                case .downloading(let spec, _, let done, let total, let stage):
                    if stage == .unpacking {
                        HStack(spacing: OtisTheme.spacingSmall) {
                            ProgressView()
                                .controlSize(.small)
                            Text(SettingsCopy.Models.unpacking)
                                .foregroundStyle(.secondary)
                        }
                        .accessibilityElement(children: .combine)
                    } else {
                        DownloadStatus(
                            spec: spec,
                            done: done,
                            total: total
                        )
                    }
                case .failed(let spec, let message):
                    VStack(
                        alignment: .trailing,
                        spacing: OtisTheme.spacingSmall
                    ) {
                        Label(
                            message,
                            systemImage: "exclamationmark.triangle.fill"
                        )
                        .foregroundStyle(.red)
                        .accessibilityLabel(
                            "Download of \(spec.displayName) failed: "
                                + message
                        )
                        Button("Try Again") {
                            model.selectModel(spec)
                        }
                        .buttonStyle(.borderedProminent)
                        .keyboardShortcut(.defaultAction)
                    }
                }
            }
        }
    }
}

private struct ModelChoiceCard: View {
    let spec: ModelSpec
    let isRecommended: Bool
    let isSelected: Bool
    let phase: ModelLifecycle.Phase
    let select: () -> Void

    var body: some View {
        Button(action: select) {
            HStack(
                alignment: .center,
                spacing: OtisTheme.spacingMedium
            ) {
                Image(systemName: isSelected
                    ? "checkmark.circle.fill"
                    : "circle")
                    .font(.title3)
                    .foregroundStyle(
                        isSelected ? OtisTheme.accent : .secondary
                    )
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: OtisTheme.spacingSmall) {
                        Text(spec.displayName)
                            .font(.headline)
                            .lineLimit(1)
                        if isRecommended {
                            Text("Recommended")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(OtisTheme.accent)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(
                                    OtisTheme.accentSoft,
                                    in: Capsule()
                                )
                        }
                        Spacer()
                        if let tier = spec.curatedTier {
                            Text(tier.displayName)
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.secondary)
                        }
                    }
                    HStack(spacing: OtisTheme.spacingSmall) {
                        Text(spec.description)
                            .lineLimit(1)
                        Spacer()
                        Text(spec.languageLabel)
                        Text(spec.downloadSizeText)
                            .monospacedDigit()
                    }
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    if let tier = spec.curatedTier {
                        Text("Suggested RAM: \(tier.recommendedRAMText)")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .padding(.horizontal, OtisTheme.spacingMedium)
            .padding(.vertical, 10)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .background(.background.secondary, in: RoundedRectangle(
            cornerRadius: OtisTheme.cornerRadius
        ))
        .overlay {
            RoundedRectangle(cornerRadius: OtisTheme.cornerRadius)
                .stroke(
                    isSelected
                        ? OtisTheme.accent
                        : Color.secondary.opacity(0.3),
                    lineWidth: isSelected ? 2 : 1
                )
        }
        .disabled(isBusy && !isSelected)
        .accessibilityLabel(accessibilityLabel)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .accessibilityHint("Select this transcription model")
    }

    private var accessibilityLabel: String {
        var details = [
            spec.displayName,
            spec.curatedTier.map { "\($0.displayName) tier" },
            spec.curatedTier.map { "Suggested RAM: \($0.recommendedRAMText)" },
            isSelected ? "selected" : "not selected",
        ].compactMap { $0 }
        if isRecommended {
            details.append("recommended")
        }
        details.append(spec.languageLabel)
        return details.joined(separator: ", ")
            + ", \(spec.accessibilityResourceSummaryText). "
            + spec.description
    }

    private var isBusy: Bool {
        switch phase {
        case .idle, .failed:
            return false
        case .loading, .downloading:
            return true
        }
    }
}

private struct SelectedModelSummary: View {
    let spec: ModelSpec

    var body: some View {
        HStack(spacing: OtisTheme.spacingSmall) {
            Image(systemName: "checkmark.circle.fill")
                .foregroundStyle(OtisTheme.accent)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text("Selected model")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Text(spec.displayName)
                    .font(.headline)
                Text(spec.resourceSummaryText)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            }
            Spacer()
        }
        .padding(.horizontal, OtisTheme.spacingMedium)
        .padding(.vertical, 10)
        .background(
            .background.secondary,
            in: RoundedRectangle(
                cornerRadius: OtisTheme.cornerRadius
            )
        )
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilityLabel)
    }

    private var accessibilityLabel: String {
        [
            "Selected model",
            spec.displayName,
            spec.languageLabel,
            spec.accessibilityResourceSummaryText,
        ].joined(separator: ", ")
    }
}

private struct DownloadStatus: View {
    let spec: ModelSpec
    let done: Int64
    let total: Int64

    var body: some View {
        VStack(alignment: .leading, spacing: OtisTheme.spacingSmall) {
            HStack {
                Text("Downloading \(spec.displayName)")
                Spacer()
                Text(percentText)
                    .monospacedDigit()
            }
            ProgressView(value: progress)
                .accessibilityLabel("Download progress")
                .accessibilityValue(percentText)
        }
        .frame(maxWidth: .infinity)
    }

    private var progress: Double {
        guard total > 0 else { return 0 }
        return min(max(Double(done) / Double(total), 0), 1)
    }

    private var percentText: String {
        total > 0 ? "\(Int((progress * 100).rounded()))%" : "Starting…"
    }
}
