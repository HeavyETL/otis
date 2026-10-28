import SwiftUI

struct PreferencesRootView: View {
    @ObservedObject var model: PreferencesModel

    var body: some View {
        VStack(spacing: 0) {
            HStack(alignment: .center, spacing: OtisTheme.spacingLarge) {
                HStack(spacing: OtisTheme.spacingSmall) {
                    LogoMark(size: 20)
                        .accessibilityHidden(true)
                    Text(SettingsCopy.appName)
                        .font(.headline)
                }
                .fixedSize()
                destinationPicker
                    .frame(maxWidth: .infinity, alignment: .center)
            }
            .padding(.horizontal, OtisTheme.spacingLarge)
            .padding(.top, OtisTheme.spacingLarge)
            .padding(.bottom, OtisTheme.spacingMedium)
            destinationContent
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(nsColor: .windowBackgroundColor))
    }

    private var destinationPicker: some View {
        Picker(
            SettingsCopy.sectionPickerLabel,
            selection: Binding(
                get: { model.selectedDestination },
                set: { model.selectDestination($0) }
            )
        ) {
            destinationLabel(
                SettingsCopy.General.title,
                systemImage: "gearshape",
                destination: .general
            )
            destinationLabel(
                SettingsCopy.Shortcuts.title,
                systemImage: "keyboard",
                destination: .shortcuts
            )
            destinationLabel(
                SettingsCopy.Models.title,
                systemImage: "cpu",
                destination: .models
            )
            destinationLabel(
                SettingsCopy.History.title,
                systemImage: "clock.arrow.circlepath",
                destination: .history
            )
            destinationLabel(
                SettingsCopy.About.title,
                systemImage: "info.circle",
                destination: .about
            )
        }
        .pickerStyle(.segmented)
        .labelsHidden()
        .accessibilityLabel(SettingsCopy.sectionPickerLabel)
    }

    private func destinationLabel(
        _ title: String,
        systemImage: String,
        destination: PreferencesDestination
    ) -> some View {
        Label(title, systemImage: systemImage)
            .tag(destination)
            .accessibilityLabel(title)
    }

    @ViewBuilder
    private var destinationContent: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: OtisTheme.spacingSmall) {
                Text(destinationTitle)
                    .font(.title.weight(.bold))
                Text(destinationSubtitle)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.horizontal, OtisTheme.spacingLarge)
            .padding(.top, OtisTheme.spacingSmall)
            .padding(.bottom, OtisTheme.spacingLarge)
            destinationView
        }
    }

    private var destinationSubtitle: String {
        switch model.selectedDestination {
        case .general:
            return SettingsCopy.General.subtitle
        case .shortcuts:
            return SettingsCopy.Shortcuts.subtitle
        case .models:
            return SettingsCopy.Models.subtitle
        case .history:
            return SettingsCopy.History.subtitle
        case .about:
            return SettingsCopy.About.subtitle
        }
    }

    private var destinationTitle: String {
        switch model.selectedDestination {
        case .general:
            return SettingsCopy.General.title
        case .shortcuts:
            return SettingsCopy.Shortcuts.title
        case .models:
            return SettingsCopy.Models.title
        case .history:
            return SettingsCopy.History.title
        case .about:
            return SettingsCopy.About.title
        }
    }

    @ViewBuilder
    private var destinationView: some View {
        switch model.selectedDestination {
        case .general:
            GeneralPreferencesView(model: model, loginItem: model.loginItem)
        case .shortcuts:
            ShortcutsPreferencesView(model: model)
        case .models:
            ModelsPreferencesView(model: model)
        case .history:
            HistoryPreferencesView(history: model.history)
        case .about:
            AboutPreferencesView()
        }
    }

}

struct PreferencesPage<Content: View>: View {
    @ViewBuilder let content: () -> Content

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: OtisTheme.spacingLarge) {
                content()
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, OtisTheme.spacingLarge)
            .padding(.bottom, OtisTheme.spacingLarge)
        }
    }
}

struct PreferencesSection<Content: View>: View {
    let title: String
    @ViewBuilder let content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: OtisTheme.spacingSmall) {
            Text(title)
                .font(.headline)
            VStack(alignment: .leading, spacing: OtisTheme.spacingMedium) {
                content()
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(OtisTheme.spacingMedium)
            .background(
                .background.secondary,
                in: RoundedRectangle(cornerRadius: OtisTheme.cornerRadius)
            )
        }
    }
}
