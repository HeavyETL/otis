import SwiftUI

struct HistoryPreferencesView: View {
    @ObservedObject var history: TranscriptHistory

    var body: some View {
        PreferencesPage {
            controls
            if history.entries.isEmpty {
                Text(SettingsCopy.History.empty)
                    .foregroundStyle(.secondary)
            } else {
                // Lazy so a few thousand entries do not all lay out.
                LazyVStack(
                    alignment: .leading,
                    spacing: OtisTheme.spacingLarge
                ) {
                    ForEach(days) { day in
                        PreferencesSection(title: day.title) {
                            VStack(alignment: .leading, spacing: 0) {
                                ForEach(day.entries) { entry in
                                    HistoryEntryRow(entry: entry)
                                    if entry.id != day.entries.last?.id {
                                        Divider()
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }
    }

    private var controls: some View {
        HStack(spacing: OtisTheme.spacingSmall) {
            Text(SettingsCopy.History.keepLastLabel)
            TextField(
                SettingsCopy.History.entryLimitField,
                value: limitBinding,
                format: .number.grouping(.never)
            )
            .labelsHidden()
            .multilineTextAlignment(.trailing)
            .frame(width: 56)
            Stepper(
                SettingsCopy.History.keepLast(history.entryLimit),
                value: limitBinding,
                in: TranscriptHistory.entryLimitRange
            )
            .labelsHidden()
            Spacer()
            Button(SettingsCopy.History.clear) {
                history.clear()
            }
            .disabled(history.entries.isEmpty)
        }
        .accessibilityElement(children: .contain)
        .accessibilityValue(
            SettingsCopy.History.keepLast(history.entryLimit)
        )
    }

    private var limitBinding: Binding<Int> {
        Binding(
            get: { history.entryLimit },
            set: { history.entryLimit = $0 }
        )
    }

    private struct Day: Identifiable {
        let id: Date
        let title: String
        var entries: [TranscriptEntry]
    }

    /// Entries are newest first, so consecutive runs share a day.
    private var days: [Day] {
        let calendar = Calendar.current
        var result: [Day] = []
        for entry in history.entries {
            let start = calendar.startOfDay(for: entry.date)
            if result.last?.id == start {
                result[result.count - 1].entries.append(entry)
            } else {
                result.append(Day(
                    id: start,
                    title: Self.title(for: start, calendar: calendar),
                    entries: [entry]
                ))
            }
        }
        return result
    }

    private static func title(
        for day: Date,
        calendar: Calendar
    ) -> String {
        if calendar.isDateInToday(day) {
            return SettingsCopy.History.today
        }
        if calendar.isDateInYesterday(day) {
            return SettingsCopy.History.yesterday
        }
        return day.formatted(date: .abbreviated, time: .omitted)
    }
}

private struct HistoryEntryRow: View {
    let entry: TranscriptEntry

    var body: some View {
        HStack(
            alignment: .firstTextBaseline,
            spacing: OtisTheme.spacingMedium
        ) {
            VStack(alignment: .leading, spacing: 2) {
                Text(entry.date, format: .dateTime.hour().minute())
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                Text(entry.mode.menuTitle)
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
            }
            .frame(width: 64, alignment: .leading)
            VStack(alignment: .leading, spacing: 2) {
                primary
                if let heard {
                    Text("\(SettingsCopy.History.heard) \(heard)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 0)
            Button {
                if let text = entry.copyText {
                    TranscriptClipboard.copy(text)
                }
            } label: {
                Image(systemName: "doc.on.doc")
            }
            .buttonStyle(.borderless)
            .help(SettingsCopy.History.copy)
            .accessibilityLabel(SettingsCopy.History.copy)
            .disabled(entry.copyText == nil)
        }
        .padding(.vertical, OtisTheme.spacingSmall)
    }

    @ViewBuilder
    private var primary: some View {
        switch entry.outcome {
        case nil:
            transcript(entry.raw)
        case .inject(let typed, let send):
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                transcript(typed)
                if send {
                    Text(SettingsCopy.History.send)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        case .escape:
            Text(SettingsCopy.History.escape)
                .foregroundStyle(.secondary)
        case .drop:
            Text(SettingsCopy.History.dropped)
                .italic()
                .foregroundStyle(.secondary)
        }
    }

    /// Only shown when it adds information beyond the typed line.
    private var heard: String? {
        switch entry.outcome {
        case nil:
            return nil
        case .inject(let typed, _):
            return typed == entry.raw ? nil : entry.raw
        case .escape, .drop:
            return entry.raw
        }
    }

    private func transcript(_ text: String) -> some View {
        Text(text)
            .textSelection(.enabled)
            .fixedSize(horizontal: false, vertical: true)
    }
}
