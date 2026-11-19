import AppKit
import SwiftUI

/// Settings → Calendar: access, which calendars match meetings, and how matched meetings are titled.
struct MeetingCalendarSettingsView: View {
    @ObservedObject private var settings = SettingsStore.shared
    @Environment(\.theme) private var theme
    @Environment(\.colorScheme) private var colorScheme

    @State private var access = MeetingCalendarService.shared.access
    @State private var calendars: [MeetingCalendarSource] = []
    @State private var template = SettingsStore.shared.meetingCalendarTitleTemplate

    /// Stands in for a real event so the preview works before access is granted.
    private static let sampleEvent = MeetingCalendarEvent(
        id: "preview",
        title: "Weekly Product Sync",
        start: Calendar.current.date(bySettingHour: 10, minute: 30, second: 0, of: Date()) ?? Date(),
        end: Date(),
        calendarTitle: "Work",
        accountName: "iCloud"
    )

    var body: some View {
        VStack(spacing: 16) {
            self.card(title: "Calendar access", systemImage: "calendar") {
                self.accessRow
                Divider().opacity(0.2)
                self.toggleRow(
                    title: "Name meetings from your calendar",
                    description: "After a recording finishes, use the event it clearly overlaps for the title and attendees. Meetings you already renamed are left alone.",
                    isOn: self.$settings.meetingCalendarAutoMatchEnabled
                )
            }
            .settingsSearchTarget(.calendar)

            self.card(title: "Meeting title", systemImage: "textformat") {
                self.templateEditor
            }
            .settingsSearchTarget(.calendarTitleTemplate)

            if self.access == .allowed {
                self.card(title: "Calendars to match", systemImage: "checklist") {
                    self.calendarList
                }
                .settingsSearchTarget(.calendarSelection)
            }
        }
        .task { self.reload() }
        // Access can change in System Settings while FluidVoice stays open.
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            self.reload()
        }
    }

    // MARK: - Access

    private var accessRow: some View {
        HStack(alignment: .center) {
            VStack(alignment: .leading, spacing: 2) {
                Text(self.accessTitle)
                    .font(self.theme.typography.bodyStrong)
                    .foregroundStyle(self.titleText)
                Text("Calendar events are read on this Mac only. FluidVoice never changes your calendar.")
                    .font(self.theme.typography.bodySmall)
                    .foregroundStyle(self.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer()
            switch self.access {
            case .allowed:
                Label("Allowed", systemImage: "checkmark.circle.fill")
                    .foregroundStyle(self.theme.palette.success)
                    .labelStyle(.titleAndIcon)
            case .notDetermined:
                Button("Allow Access") {
                    Task {
                        _ = await MeetingCalendarService.shared.requestAccess()
                        self.reload()
                    }
                }
                .fluidOutlinedButton()
            case .denied:
                Button("Open Privacy Settings") {
                    if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Calendars") {
                        NSWorkspace.shared.open(url)
                    }
                }
                .fluidOutlinedButton()
            }
        }
    }

    private var accessTitle: String {
        switch self.access {
        case .allowed: "FluidVoice can read your calendars"
        case .notDetermined: "Allow FluidVoice to read your calendars"
        case .denied: "Calendar access is off"
        }
    }

    // MARK: - Title template

    private var templateEditor: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Used whenever a meeting is matched to a calendar event. Type text and add placeholders in braces, like {EVENT_NAME}. Dates and times come from the event’s scheduled start.")
                .font(self.theme.typography.bodySmall)
                .foregroundStyle(self.secondaryText)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 8) {
                TextField("Title template", text: self.$template, prompt: Text(MeetingCalendarTitleTemplate.defaultTemplate))
                    .textFieldStyle(.roundedBorder)
                    .font(.system(.body, design: .monospaced))
                    .accessibilityLabel("Meeting title template")
                    .onSubmit { self.saveTemplate() }
                    .onChange(of: self.template) { _, _ in self.saveTemplate() }
                Menu("Insert") {
                    ForEach(MeetingCalendarTitleTemplate.placeholders, id: \.self) { name in
                        let token = "{\(name)}"
                        Button("\(token)  →  \(MeetingCalendarTitleTemplate.render(token, event: Self.sampleEvent))") {
                            self.template += token
                        }
                    }
                }
                .fixedSize()
                .accessibilityLabel("Insert a placeholder")
                Button("Reset") { self.template = MeetingCalendarTitleTemplate.defaultTemplate }
                    .fluidOutlinedButton()
                    .disabled(self.template == MeetingCalendarTitleTemplate.defaultTemplate)
            }
            HStack(spacing: 6) {
                Text("Preview")
                    .font(self.theme.typography.bodySmall)
                    .foregroundStyle(self.secondaryText)
                Text(MeetingCalendarTitleTemplate.render(self.template, event: Self.sampleEvent))
                    .font(self.theme.typography.bodyStrong)
                    .foregroundStyle(self.titleText)
                    .textSelection(.enabled)
                    .lineLimit(2)
            }
            .accessibilityElement(children: .combine)
        }
    }

    private func saveTemplate() {
        let trimmed = self.template.trimmingCharacters(in: .whitespacesAndNewlines)
        self.settings.meetingCalendarTitleTemplate = trimmed.isEmpty ? MeetingCalendarTitleTemplate.defaultTemplate : self.template
    }

    // MARK: - Calendars

    @ViewBuilder private var calendarList: some View {
        if self.calendars.isEmpty {
            Text("No calendars found. Add an account in the Calendar app.")
                .font(self.theme.typography.bodySmall)
                .foregroundStyle(self.secondaryText)
        } else {
            VStack(alignment: .leading, spacing: 12) {
                ForEach(self.accountNames, id: \.self) { account in
                    VStack(alignment: .leading, spacing: 6) {
                        Text(account.isEmpty ? "Other" : account)
                            .font(self.theme.typography.bodySmall)
                            .foregroundStyle(self.secondaryText)
                        ForEach(self.calendars.filter { $0.accountName == account }) { calendar in
                            Toggle(calendar.title, isOn: self.inclusionBinding(for: calendar.id))
                                .toggleStyle(.checkbox)
                        }
                    }
                }
            }
        }
    }

    private var accountNames: [String] {
        self.calendars.reduce(into: [String]()) { names, calendar in
            if names.last != calendar.accountName {
                names.append(calendar.accountName)
            }
        }
    }

    private func inclusionBinding(for id: String) -> Binding<Bool> {
        Binding(
            get: { !self.settings.meetingCalendarExcludedIDs.contains(id) },
            set: { included in
                var excluded = self.settings.meetingCalendarExcludedIDs
                if included {
                    excluded.remove(id)
                } else {
                    excluded.insert(id)
                }
                self.settings.meetingCalendarExcludedIDs = excluded
            }
        )
    }

    // MARK: - Layout

    private func reload() {
        self.access = MeetingCalendarService.shared.access
        self.calendars = MeetingCalendarService.shared.calendars()
    }

    private func card(title: String, systemImage: String, @ViewBuilder content: () -> some View) -> some View {
        ThemedCard(style: .standard) {
            VStack(alignment: .leading, spacing: 14) {
                Label(title, systemImage: systemImage)
                    .font(.fluidSystem(.headline))
                    .foregroundStyle(.primary)
                content()
            }
            .padding(16)
        }
    }

    private func toggleRow(title: String, description: String, isOn: Binding<Bool>) -> some View {
        HStack(alignment: .center) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(self.theme.typography.bodyStrong)
                    .foregroundStyle(self.titleText)
                Text(description)
                    .font(self.theme.typography.bodySmall)
                    .foregroundStyle(self.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer()
            Toggle(title, isOn: isOn)
                .toggleStyle(.switch)
                .tint(self.theme.palette.accent)
                .labelsHidden()
                .accessibilityLabel(title)
        }
    }

    /// Matches SettingsView's text colors.
    private var titleText: Color {
        Color(nsColor: .labelColor)
    }

    private var secondaryText: Color {
        self.colorScheme == .light ? Color(nsColor: .labelColor).opacity(0.90) : self.theme.palette.primaryText.opacity(0.82)
    }
}
