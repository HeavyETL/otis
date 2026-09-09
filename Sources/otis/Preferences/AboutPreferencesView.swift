import AppKit
import SwiftUI

struct AboutPreferencesView: View {
    private static let applicationName =
        Bundle.main.object(
            forInfoDictionaryKey: "CFBundleDisplayName"
        ) as? String
        ?? Bundle.main.object(
            forInfoDictionaryKey: "CFBundleName"
        ) as? String
        ?? SettingsCopy.appName

    private static let version =
        Bundle.main.object(
            forInfoDictionaryKey: "CFBundleShortVersionString"
        ) as? String
        ?? SettingsCopy.About.development

    private static let build = Bundle.main.object(
        forInfoDictionaryKey: "CFBundleVersion"
    ) as? String

    var body: some View {
        PreferencesPage {
            identitySection
            noticesSection
        }
    }

    private var identitySection: some View {
        PreferencesSection(title: SettingsCopy.About.madeForMac) {
            HStack(alignment: .center, spacing: 16) {
                LogoMark(size: 64)
                    .frame(width: 64, height: 64)
                    .accessibilityHidden(true)

                VStack(alignment: .leading, spacing: 4) {
                    Text(Self.applicationName)
                        .font(.title2)
                        .fontWeight(.semibold)
                    Text(versionDescription)
                        .foregroundStyle(.secondary)
                    Text(SettingsCopy.About.tagline)
                        .foregroundStyle(.secondary)
                }
            }
            .padding(.vertical, 4)
        }
    }

    private var noticesSection: some View {
        VStack(alignment: .leading, spacing: OtisTheme.spacingSmall) {
            PreferencesSection(title: SettingsCopy.About.legal) {
                LabeledContent(SettingsCopy.About.license) {
                    Text(SettingsCopy.About.licenseLocation)
                        .foregroundStyle(.secondary)
                }

                LabeledContent(SettingsCopy.About.thirdPartyNotices) {
                    Text(SettingsCopy.About.noticesLocation)
                        .foregroundStyle(.secondary)
                }
            }
            Text(SettingsCopy.About.noticesDescription)
            .font(.caption)
            .foregroundStyle(.secondary)
        }
    }

    private var versionDescription: String {
        SettingsCopy.About.version(Self.version, build: Self.build)
    }

}
