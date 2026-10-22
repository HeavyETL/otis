import SwiftUI

struct ModelsPreferencesView: View {
    @ObservedObject var model: PreferencesModel

    var body: some View {
        PreferencesPage {
            VStack(alignment: .leading, spacing: OtisTheme.spacingLarge) {
                if !currentModels.isEmpty {
                    modelGroup(SettingsCopy.Models.current, models: currentModels)
                }
                if !readyModels.isEmpty {
                    modelGroup(SettingsCopy.Models.downloaded, models: readyModels)
                }
                if !availableModels.isEmpty {
                    modelGroup(SettingsCopy.Models.available, models: availableModels)
                }
            }
        }
    }

    private var orderedModels: [ModelSpec] {
        let snapshot = model.modelSnapshot
        return Registry.all.sorted { lhs, rhs in
            rank(lhs, in: snapshot) < rank(rhs, in: snapshot)
        }
    }

    private var currentModels: [ModelSpec] {
        orderedModels.filter { spec in
            isCurrent(spec, in: model.modelSnapshot)
        }
    }

    private var readyModels: [ModelSpec] {
        orderedModels.filter { spec in
            let snapshot = model.modelSnapshot
            return !isCurrent(spec, in: snapshot)
                && isDownloaded(spec, in: snapshot)
        }
    }

    private var availableModels: [ModelSpec] {
        orderedModels.filter { spec in
            let snapshot = model.modelSnapshot
            return !isCurrent(spec, in: snapshot)
                && !isDownloaded(spec, in: snapshot)
        }
    }

    private func rank(
        _ spec: ModelSpec,
        in snapshot: ModelMenuSnapshot
    ) -> Int {
        if snapshot.activeModelID == spec.id {
            return 0
        }
        if snapshot.selectedModelID == spec.id,
           isDownloaded(spec, in: snapshot) {
            return 1
        }
        guard let index = Registry.all.firstIndex(of: spec) else {
            return Int.max
        }
        return index + 2
    }

    private func isCurrent(
        _ spec: ModelSpec,
        in snapshot: ModelMenuSnapshot
    ) -> Bool {
        snapshot.activeModelID == spec.id
            || (snapshot.selectedModelID == spec.id
                && isDownloaded(spec, in: snapshot))
    }

    private func isDownloaded(
        _ spec: ModelSpec,
        in snapshot: ModelMenuSnapshot
    ) -> Bool {
        snapshot.readyModelIDs.contains(spec.id)
            || snapshot.activeModelID == spec.id
    }

    private func modelGroup(
        _ title: String,
        models: [ModelSpec]
    ) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title)
                .font(.headline)
            VStack(spacing: OtisTheme.spacingSmall) {
                ForEach(models) { spec in
                    ModelCatalogRow(model: model, spec: spec)
                        .padding(OtisTheme.spacingMedium)
                        .background(
                            .background.secondary,
                            in: RoundedRectangle(cornerRadius: OtisTheme.cornerRadius)
                        )
                        .overlay {
                            RoundedRectangle(cornerRadius: OtisTheme.cornerRadius)
                                .strokeBorder(
                                    model.modelSnapshot.selectedModelID == spec.id
                                        ? OtisTheme.accent.opacity(0.4) : .clear,
                                    lineWidth: 1
                                )
                        }
                }
            }
        }
    }
}

private struct ModelCatalogRow: View {
    @ObservedObject var model: PreferencesModel
    let spec: ModelSpec

    @State private var showsLanguages = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 12) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(spec.displayName)
                        .font(.headline)
                    Text(spec.description)
                        .foregroundStyle(.secondary)
                    HStack(spacing: 8) {
                        statusLabel
                        Text(spec.downloadSizeText)
                    }
                    .font(.caption)
                    .foregroundStyle(.secondary)
                }
                Spacer(minLength: 12)
                Button(actionTitle) {
                    model.selectModel(spec)
                }
                .accessibilityLabel(
                    "\(actionTitle) \(spec.displayName)"
                )
                .disabled(isDownloading || (isLoaded && isSelected))
            }
            if let download = snapshot.downloads[spec.id] {
                Group {
                    if download.stage == .unpacking {
                        ProgressView()
                    } else {
                        ProgressView(
                            value: download.totalBytes > 0
                                ? min(max(Double(download.completedBytes)
                                    / Double(download.totalBytes), 0), 1)
                                : 0
                        )
                    }
                }
                .progressViewStyle(.linear)
                .accessibilityLabel(
                    SettingsCopy.Models.downloadProgress(spec.displayName)
                )
                .accessibilityValue(statusText)
            }
            if !isDownloading, let failure = snapshot.failures[spec.id] {
                Text(failure)
                    .font(.caption)
                    .foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
            }
            ModelDetailsView(
                spec: spec,
                showsLanguages: $showsLanguages
            )
        }
    }

    private var snapshot: ModelMenuSnapshot {
        model.modelSnapshot
    }

    private var isDownloading: Bool {
        snapshot.downloads[spec.id] != nil
    }

    private var isLoaded: Bool {
        snapshot.activeModelID == spec.id
    }

    private var isSelected: Bool {
        snapshot.selectedModelID == spec.id
    }

    private var isReady: Bool {
        snapshot.readyModelIDs.contains(spec.id)
    }

    private var actionTitle: String {
        if !isDownloading, snapshot.failures[spec.id] != nil {
            return SettingsCopy.Models.retry
        }
        if isLoaded && !isSelected {
            return SettingsCopy.Models.revert
        }
        return isReady || isLoaded ? SettingsCopy.Models.use : SettingsCopy.Models.download
    }

    private var statusLabel: some View {
        Label(statusText, systemImage: statusSymbol)
            .foregroundStyle(statusColor)
    }

    private var statusText: String {
        if isDownloading {
            return PreferencesModel.modelStatus(
                for: spec,
                in: snapshot
            )
        }
        if snapshot.failures[spec.id] != nil {
            return SettingsCopy.Models.failed
        }
        if isLoaded {
            return SettingsCopy.Models.loaded
        }
        if isSelected {
            return SettingsCopy.Models.pending
        }
        if isReady {
            return SettingsCopy.Models.ready
        }
        return SettingsCopy.Models.notDownloaded
    }

    private var statusSymbol: String {
        if isDownloading {
            return "arrow.down.circle"
        }
        if snapshot.failures[spec.id] != nil {
            return "exclamationmark.triangle"
        }
        if isLoaded {
            return "checkmark.circle.fill"
        }
        if isReady {
            return "checkmark.circle"
        }
        return "icloud.and.arrow.down"
    }

    private var statusColor: Color {
        if snapshot.failures[spec.id] != nil { return .red }
        return isLoaded || isSelected ? OtisTheme.accent : .secondary
    }
}

private struct ModelDetailsView: View {
    let spec: ModelSpec
    @Binding var showsLanguages: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Grid(
                alignment: .leading,
                horizontalSpacing: 12,
                verticalSpacing: 6
            ) {
                GridRow(alignment: .top) {
                    detailLabel(SettingsCopy.Models.repository)
                    Link(spec.engineID, destination: repositoryURL)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .help(spec.engineID)
                }
                detailRow(
                    SettingsCopy.Models.license,
                    spec.license.identifier ?? SettingsCopy.Models.unspecified
                )
                detailRow(
                    SettingsCopy.Models.parameters,
                    spec.parameterCountText
                )
            }
            languageSection
            noticeSection
        }
        .font(.caption)
        .textSelection(.enabled)
    }

    @ViewBuilder
    private var noticeSection: some View {
        if let notice = spec.license.notice {
            VStack(alignment: .leading, spacing: 4) {
                Text(SettingsCopy.Models.notice)
                Text(notice)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .accessibilityElement(children: .combine)
        }
    }

    @ViewBuilder
    private var languageSection: some View {
        if spec.languages.count == 1 {
            HStack {
                Text(SettingsCopy.Models.languages)
                Spacer()
                Text(spec.languageLabel)
                    .foregroundStyle(.secondary)
            }
            .accessibilityElement(children: .combine)
        } else {
            VStack(alignment: .leading, spacing: 6) {
                Button {
                    withAnimation(.easeOut(duration: 0.12)) {
                        showsLanguages.toggle()
                    }
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "chevron.right")
                            .rotationEffect(
                                showsLanguages ? .degrees(90) : .zero
                            )
                        Text(SettingsCopy.Models.languages)
                        Spacer()
                        Text(spec.languageLabel)
                            .foregroundStyle(.secondary)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(
                    SettingsCopy.Models.supportedLanguages(spec.displayName)
                )
                .accessibilityValue(
                    showsLanguages ? SettingsCopy.Models.expanded : SettingsCopy.Models.collapsed
                )

                if showsLanguages {
                    Text(spec.fullLanguageLabel)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .transition(.opacity)
                }
            }
        }
    }

    private var languageNames: [String] {
        spec.languages.map { code in
            Locale.autoupdatingCurrent.localizedString(
                forLanguageCode: code
            ) ?? code
        }
    }

    @ViewBuilder
    private func detailRow(_ label: String, _ value: String) -> some View {
        GridRow(alignment: .top) {
            detailLabel(label)
            Text(value)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func detailLabel(_ label: String) -> some View {
        Text(label)
            .foregroundStyle(.secondary)
    }

    private var repositoryURL: URL {
        URL(string: "https://huggingface.co/\(spec.engineID)")!
    }

}
