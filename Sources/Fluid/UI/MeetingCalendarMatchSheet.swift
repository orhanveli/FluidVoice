import AppKit
import SwiftUI

/// Lists calendar events around a meeting's time so the user can pick the one it belongs to.
struct MeetingCalendarMatchSheet: View {
    let session: MeetingSession
    let onSelect: (MeetingCalendarEvent) -> Void
    let onCancel: () -> Void

    @Environment(\.theme) private var theme

    private enum Phase: Equatable {
        case loading
        case accessDenied
        case loaded([MeetingCalendarCandidate])
    }

    @State private var phase = Phase.loading
    @State private var selection: MeetingCalendarCandidate.ID?

    var body: some View {
        VStack(alignment: .leading, spacing: self.theme.metrics.spacing.lg) {
            Text("Match calendar event")
                .font(self.theme.typography.title)
            Text("Choose the event this meeting belongs to. Its title becomes the meeting title, and its attendees are offered as speaker names.")
                .font(self.theme.typography.body)
                .foregroundStyle(self.theme.palette.secondaryText)
                .fixedSize(horizontal: false, vertical: true)
            self.content
                .frame(height: 240)
            HStack {
                Button("Cancel", action: self.onCancel)
                    .meetingGlassAction()
                    .keyboardShortcut(.cancelAction)
                Spacer()
                Button("Use title", action: self.confirm)
                    .meetingGlassAction(prominent: true)
                    .keyboardShortcut(.defaultAction)
                    .disabled(self.selectedCandidate == nil)
            }
        }
        .padding(self.theme.metrics.spacing.xl)
        .frame(width: 460)
        .background(self.theme.palette.windowBackground)
        .task { await self.load() }
    }

    @ViewBuilder private var content: some View {
        switch self.phase {
        case .loading:
            ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
        case .accessDenied:
            VStack(spacing: self.theme.metrics.spacing.md) {
                Text("FluidVoice can’t read your calendars. Allow access in System Settings, then try again.")
                    .font(self.theme.typography.body)
                    .foregroundStyle(self.theme.palette.secondaryText)
                    .multilineTextAlignment(.center)
                Button("Open Calendar Privacy Settings") {
                    if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Calendars") {
                        NSWorkspace.shared.open(url)
                    }
                }
                .meetingGlassAction()
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        case let .loaded(candidates) where candidates.isEmpty:
            Text("No calendar events around this meeting’s time.")
                .font(self.theme.typography.body)
                .foregroundStyle(self.theme.palette.secondaryText)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        case let .loaded(candidates):
            List(candidates, selection: self.$selection) { candidate in
                VStack(alignment: .leading, spacing: 2) {
                    Text(candidate.event.title)
                        .font(self.theme.typography.body)
                        .lineLimit(1)
                    Text(Self.detail(for: candidate))
                        .font(self.theme.typography.caption)
                        .foregroundStyle(self.theme.palette.secondaryText)
                        .lineLimit(1)
                }
                .padding(.vertical, 2)
                .tag(candidate.id)
                .accessibilityElement(children: .combine)
            }
            .listStyle(.bordered(alternatesRowBackgrounds: false))
            .contextMenu(forSelectionType: MeetingCalendarCandidate.ID.self) { _ in } primaryAction: { _ in
                self.confirm()
            }
        }
    }

    private var selectedCandidate: MeetingCalendarCandidate? {
        guard case let .loaded(candidates) = self.phase else { return nil }
        return candidates.first { $0.id == self.selection }
    }

    private func confirm() {
        guard let candidate = self.selectedCandidate else { return }
        self.onSelect(candidate.event)
    }

    private func load() async {
        let interval = MeetingCalendarMatcher.searchInterval(
            startedAt: self.session.startedAt,
            endedAt: self.session.endedAt,
            slack: MeetingCalendarMatcher.manualSlack
        )
        switch await MeetingCalendarService.shared.events(in: interval, requestingAccess: true) {
        case .accessDenied:
            self.phase = .accessDenied
        case let .events(events):
            let ranked = MeetingCalendarMatcher.rankedCandidates(events, startedAt: self.session.startedAt, endedAt: self.session.endedAt)
            self.phase = .loaded(ranked)
            self.selection = ranked.first?.id
        }
    }

    private static func detail(for candidate: MeetingCalendarCandidate) -> String {
        let time = (candidate.event.start..<candidate.event.end).formatted(.interval.hour().minute())
        return [time, candidate.event.calendarTitle].filter { !$0.isEmpty }.joined(separator: " · ")
    }
}
