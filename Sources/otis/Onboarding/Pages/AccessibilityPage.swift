import AppKit
import SwiftUI

struct AccessibilityPage: View {
    @ObservedObject var model: OnboardingModel

    var body: some View {
        OnboardingPage(
            page: .accessibility,
            title: "Allow Accessibility access",
            subtitle: "Otis needs permission to type "
                + "your transcript into other apps."
        ) {
            VStack(
                alignment: .leading,
                spacing: OtisTheme.spacingMedium
            ) {
                DraggableAppCard(
                    enabled: !isGranted,
                    appName: Diagnostics.grantTarget
                )
                Text(
                    "Drag this app into the Accessibility list, or open "
                        + "System Settings and enable it there."
                )
                .font(.callout)
                .foregroundStyle(.secondary)

                if model.staleAccessibilityRow {
                    Label {
                        Text(
                            "This build no longer matches the existing row. "
                                + "Remove the old row, then add Otis again."
                        )
                    } icon: {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .foregroundStyle(.orange)
                    }
                    .accessibilityElement(children: .combine)
                }

                PermissionStatusView(
                    check: model.accessibilityStatus,
                    grantedText: "Accessibility access granted",
                    waitingText: "Waiting for Accessibility access"
                )
            }
        } footer: {
            HStack(spacing: OtisTheme.spacingMedium) {
                Button("Back") {
                    model.goBack()
                }
                Spacer()
                if isGranted {
                    ProgressView()
                        .controlSize(.small)
                        .accessibilityLabel(
                            "Accessibility granted, continuing"
                        )
                } else {
                    Button("Open System Settings") {
                        model.openSettings(
                            pane: "Privacy_Accessibility"
                        )
                    }
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
                    .accessibilityHint(
                        "Open Privacy and Security settings "
                            + "for Accessibility"
                    )
                }
            }
        }
    }

    private var isGranted: Bool {
        if case .ok = model.accessibilityStatus.status {
            return true
        }
        return false
    }
}

private struct DraggableAppCard: View {
    let enabled: Bool
    let appName: String
    @State private var isHovering = false
    @State private var cursorPushed = false

    var body: some View {
        card
            .padding(OtisTheme.spacingMedium)
            .background(
                .background.secondary,
                in: RoundedRectangle(
                    cornerRadius: OtisTheme.cornerRadius
                )
            )
            .overlay {
                cardBorder
            }
            .contentShape(Rectangle())
            .onDrag {
                NSItemProvider(object: Bundle.main.bundleURL as NSURL)
            }
            .onHover { hovering in
                setHovering(hovering && enabled)
            }
            .onDisappear {
                setHovering(false)
            }
            .allowsHitTesting(enabled)
            .opacity(enabled ? 1 : 0.7)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("\(appName) app")
            .accessibilityHint(
                "Drag into the Accessibility list in System Settings"
            )
    }

    private var card: some View {
        HStack(spacing: OtisTheme.spacingMedium) {
            Image(nsImage: appIcon)
                .resizable()
                .frame(width: 56, height: 56)
                .shadow(radius: 2, y: 1)
                .accessibilityHidden(true)
            VStack(
                alignment: .leading,
                spacing: OtisTheme.spacingSmall
            ) {
                Text(appName)
                    .font(.headline)
                Text(
                    enabled
                        ? "Drag into System Settings "
                            + "> Accessibility"
                        : "Access granted"
                )
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            statusImage
        }
    }

    private var statusImage: some View {
        Image(
            systemName: enabled
                ? "arrow.up.right.square"
                : "checkmark.circle.fill"
        )
        .foregroundStyle(enabled ? Color.secondary : Color.green)
        .accessibilityHidden(true)
    }

    private var cardBorder: some View {
        RoundedRectangle(cornerRadius: OtisTheme.cornerRadius)
            .stroke(
                isHovering
                    ? OtisTheme.accent
                    : Color.secondary.opacity(0.4),
                style: StrokeStyle(lineWidth: 1, dash: [6, 4])
            )
    }

    private var appIcon: NSImage {
        NSWorkspace.shared.icon(forFile: Bundle.main.bundleURL.path)
    }

    private func setHovering(_ hovering: Bool) {
        isHovering = hovering
        if hovering, !cursorPushed {
            NSCursor.openHand.push()
            cursorPushed = true
        } else if !hovering, cursorPushed {
            NSCursor.pop()
            cursorPushed = false
        }
    }
}
