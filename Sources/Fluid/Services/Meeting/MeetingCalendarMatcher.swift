import EventKit
import Foundation

/// A calendar event reduced to what meeting matching needs. Only title and attendee names are persisted.
nonisolated struct MeetingCalendarEvent: Equatable, Identifiable, Sendable {
    var id: String
    var title: String
    var start: Date
    var end: Date
    var calendarTitle: String
    var accountName: String = ""
    var attendees: [MeetingCalendarAttendee] = []
}

nonisolated struct MeetingCalendarCandidate: Equatable, Identifiable, Sendable {
    var event: MeetingCalendarEvent
    /// Seconds the recording and the event share.
    var overlap: TimeInterval

    var id: String {
        self.event.id
    }
}

/// Pure ranking so the matching rules stay testable without calendar access.
nonisolated enum MeetingCalendarMatcher {
    /// Recordings often start a little before or after the scheduled slot.
    static let automaticSlack: TimeInterval = 15 * 60
    /// Manual matching looks wider, since the user picks the event themselves.
    static let manualSlack: TimeInterval = 60 * 60

    static func searchInterval(startedAt: Date, endedAt: Date?, slack: TimeInterval) -> DateInterval {
        let end = max(endedAt ?? startedAt, startedAt)
        return DateInterval(start: startedAt.addingTimeInterval(-slack), end: end.addingTimeInterval(slack))
    }

    /// Most shared time first; ties go to the event that started closest to the recording.
    static func rankedCandidates(_ events: [MeetingCalendarEvent], startedAt: Date, endedAt: Date?) -> [MeetingCalendarCandidate] {
        let recording = DateInterval(start: startedAt, end: max(endedAt ?? startedAt, startedAt))
        return events
            .filter { $0.end > $0.start }
            .map { event in
                let overlap = recording.intersection(with: DateInterval(start: event.start, end: event.end))?.duration ?? 0
                return MeetingCalendarCandidate(event: event, overlap: overlap)
            }
            .sorted { lhs, rhs in
                if lhs.overlap != rhs.overlap {
                    return lhs.overlap > rhs.overlap
                }
                return abs(lhs.event.start.timeIntervalSince(startedAt)) < abs(rhs.event.start.timeIntervalSince(startedAt))
            }
    }

    /// The one event the recording clearly belongs to, or nil when the choice is the user's to make.
    /// Clear means it is the only overlapping event, or shares at least twice the runner-up's time.
    static func automaticMatch(_ events: [MeetingCalendarEvent], startedAt: Date, endedAt: Date?) -> MeetingCalendarEvent? {
        let ranked = self.rankedCandidates(events, startedAt: startedAt, endedAt: endedAt)
        guard let best = ranked.first, best.overlap > 0 else { return nil }
        guard ranked.count > 1 else { return best.event }
        return best.overlap >= ranked[1].overlap * 2 ? best.event : nil
    }

    /// Names for a one-on-one call's two voices, or none when anything is uncertain: the call must
    /// have exactly you plus one other attendee, one microphone voice, and one call-audio voice.
    /// Calendars say who was invited, not who spoke, so larger meetings only get name suggestions.
    static func oneOnOneSpeakerNames(
        attendees: [MeetingCalendarAttendee],
        speakers: [MeetingSessionSpeaker],
        mode: MeetingCaptureMode
    ) -> [SessionSpeakerID: String] {
        guard mode == .onlineCall, attendees.count == 2,
              let you = attendees.first(where: \.isCurrentUser),
              let other = attendees.first(where: { !$0.isCurrentUser })
        else { return [:] }
        let active = speakers.filter { $0.mergedIntoSpeakerID == nil }
        let microphone = active.filter { $0.trackKind == .microphone }
        let callAudio = active.filter { $0.trackKind == .applicationAudio }
        guard microphone.count == 1, callAudio.count == 1 else { return [:] }
        var names: [SessionSpeakerID: String] = [:]
        // A name the user already gave a speaker always wins.
        if self.isDefaultSpeakerName(microphone[0].displayName) {
            names[microphone[0].id] = you.name
        }
        if self.isDefaultSpeakerName(callAudio[0].displayName) {
            names[callAudio[0].id] = other.name
        }
        return names
    }

    /// shortcut: mirrors the placeholder names `MeetingProcessingPipeline` assigns; update both together.
    static func isDefaultSpeakerName(_ name: String) -> Bool {
        name.range(of: #"^((Microphone |Room )?Speaker \d+|Microphone / Unknown|Meeting [Aa]udio|You)$"#, options: .regularExpression) != nil
    }
}

nonisolated enum MeetingCalendarLookup: Equatable, Sendable {
    case events([MeetingCalendarEvent])
    case accessDenied
}

nonisolated enum MeetingCalendarAccess: Equatable, Sendable {
    case allowed
    case notDetermined
    case denied
}

/// One calendar the user can include in or leave out of matching.
nonisolated struct MeetingCalendarSource: Equatable, Identifiable, Sendable {
    var id: String
    var title: String
    var accountName: String
}

/// Turns a `{PLACEHOLDER}` template into a meeting title. Unknown placeholders stay as typed so a
/// typo is visible in the preview instead of silently vanishing. Dates use the event's scheduled start.
nonisolated enum MeetingCalendarTitleTemplate {
    static let defaultTemplate = "{EVENT_NAME}"

    /// Every supported placeholder name, in the order the settings menu lists them.
    static let placeholders = [
        "EVENT_NAME", "CALENDAR_EVENT_NAME", "CALENDAR_NAME", "CALENDAR_ACCOUNT_NAME",
        "DATE_SHORT", "DATE_FULL", "TIME", "WEEKDAY",
        "YYYY", "YY", "MM", "DD", "HH", "mm",
    ]

    /// Falls back to the event title when the template renders to nothing.
    static func render(
        _ template: String,
        event: MeetingCalendarEvent,
        calendar: Calendar = .current,
        locale: Locale = .current
    ) -> String {
        let values = self.values(for: event, calendar: calendar, locale: locale)
        var result = ""
        var rest = template[...]
        while let open = rest.firstIndex(of: "{"),
              let close = rest[open...].firstIndex(of: "}")
        {
            result += rest[..<open]
            let name = String(rest[rest.index(after: open)..<close])
            result += values[name] ?? String(rest[open...close])
            rest = rest[rest.index(after: close)...]
        }
        result += rest
        let trimmed = result.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? event.title : trimmed
    }

    private static func values(for event: MeetingCalendarEvent, calendar: Calendar, locale: Locale) -> [String: String] {
        let parts = calendar.dateComponents([.year, .month, .day, .hour, .minute], from: event.start)
        func padded(_ value: Int?) -> String {
            String(format: "%02d", value ?? 0)
        }
        func formatted(_ style: Date.FormatStyle) -> String {
            var style = style
            style.calendar = calendar
            style.timeZone = calendar.timeZone
            style.locale = locale
            return event.start.formatted(style)
        }
        let year = parts.year ?? 0
        // ISO 8601 order in the event's local time, so titles sort and read the same in every locale.
        let dateShort = "\(String(format: "%04d", year))-\(padded(parts.month))-\(padded(parts.day))"
        return [
            "EVENT_NAME": event.title,
            "CALENDAR_EVENT_NAME": event.title,
            "CALENDAR_NAME": event.calendarTitle,
            "CALENDAR_ACCOUNT_NAME": event.accountName,
            "DATE_SHORT": dateShort,
            "DATE_FULL": "\(dateShort) \(padded(parts.hour)):\(padded(parts.minute))",
            "TIME": formatted(Date.FormatStyle(date: .omitted, time: .shortened)),
            "WEEKDAY": formatted(Date.FormatStyle().weekday(.wide)),
            "YYYY": String(format: "%04d", year),
            "YY": padded(year % 100),
            "MM": padded(parts.month),
            "DD": padded(parts.day),
            "HH": padded(parts.hour),
            "mm": padded(parts.minute),
        ]
    }
}

/// Reads Apple Calendar through EventKit. Read-only; events never leave the device.
final class MeetingCalendarService {
    static let shared = MeetingCalendarService()

    private let store = EKEventStore()

    var access: MeetingCalendarAccess {
        switch EKEventStore.authorizationStatus(for: .event) {
        case .fullAccess: .allowed
        case .notDetermined: .notDetermined
        default: .denied
        }
    }

    /// Shows the system prompt when access was never decided; otherwise reports the current answer.
    func requestAccess() async -> MeetingCalendarAccess {
        guard self.access == .notDetermined else { return self.access }
        do {
            _ = try await self.store.requestFullAccessToEvents()
        } catch {
            DebugLogger.shared.warning("Calendar access request failed: \(error.localizedDescription)", source: "MeetingCalendar")
        }
        return self.access
    }

    /// Every event calendar, grouped by account then title. Empty without access.
    func calendars() -> [MeetingCalendarSource] {
        guard self.access == .allowed else { return [] }
        return self.store.calendars(for: .event)
            .map { MeetingCalendarSource(id: $0.calendarIdentifier, title: $0.title, accountName: $0.source?.title ?? "") }
            .sorted { ($0.accountName, $0.title) < ($1.accountName, $1.title) }
    }

    /// Events from calendars the user has not excluded in Settings.
    /// `requestingAccess` shows the system prompt once when access was never decided.
    func events(in interval: DateInterval, requestingAccess: Bool) async -> MeetingCalendarLookup {
        let access = requestingAccess ? await self.requestAccess() : self.access
        guard access == .allowed else { return .accessDenied }
        let excluded = SettingsStore.shared.meetingCalendarExcludedIDs
        let calendars = self.store.calendars(for: .event).filter { !excluded.contains($0.calendarIdentifier) }
        // An empty list would mean "every calendar" to EventKit.
        guard !calendars.isEmpty else { return .events([]) }
        let predicate = self.store.predicateForEvents(withStart: interval.start, end: interval.end, calendars: calendars)
        return .events(self.store.events(matching: predicate).compactMap(Self.meetingEvent))
    }

    /// Skips all-day, canceled, declined, and untitled events: none of them name a call.
    private static func meetingEvent(_ event: EKEvent) -> MeetingCalendarEvent? {
        guard !event.isAllDay, event.status != .canceled,
              event.attendees?.first(where: \.isCurrentUser)?.participantStatus != .declined,
              let title = event.title?.trimmingCharacters(in: .whitespacesAndNewlines), !title.isEmpty
        else { return nil }
        return MeetingCalendarEvent(
            // Recurring occurrences share an identifier, so the start keeps each one distinct.
            id: "\(event.eventIdentifier ?? UUID().uuidString)@\(event.startDate.timeIntervalSinceReferenceDate)",
            title: title,
            start: event.startDate,
            end: event.endDate,
            calendarTitle: event.calendar?.title ?? "",
            accountName: event.calendar?.source?.title ?? "",
            attendees: self.attendees(of: event)
        )
    }

    /// People only (no rooms or resources), minus anyone who declined; the organizer counts too.
    private static func attendees(of event: EKEvent) -> [MeetingCalendarAttendee] {
        var seen = Set<URL>()
        return ((event.attendees ?? []) + [event.organizer].compactMap(\.self)).compactMap { participant in
            guard seen.insert(participant.url).inserted,
                  participant.participantType == .person || participant.participantType == .unknown,
                  participant.participantStatus != .declined,
                  let name = self.displayName(participant)
            else { return nil }
            return MeetingCalendarAttendee(name: name, isCurrentUser: participant.isCurrentUser)
        }
    }

    /// Some calendars give only an address; its local part is kept so the full email is never stored.
    private static func displayName(_ participant: EKParticipant) -> String? {
        let raw = participant.name?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let fallback = raw.isEmpty ? participant.url.absoluteString.replacingOccurrences(of: "mailto:", with: "") : raw
        let name = fallback.split(separator: "@").first.map(String.init) ?? ""
        return name.isEmpty ? nil : name
    }
}

/// Names a just-finished recording after its calendar event when the match is unambiguous.
enum MeetingCalendarAutoNaming {
    static func nameIfMatched(sessionID: MeetingSessionID, coordinator: MeetingSessionCoordinator) async {
        // Only recordings still carrying their automatic name: a title the user typed always wins.
        guard SettingsStore.shared.meetingCalendarAutoMatchEnabled,
              let session = coordinator.latestCompletedSession, session.id == sessionID,
              session.defaultTitleBase != nil
        else { return }
        let interval = MeetingCalendarMatcher.searchInterval(
            startedAt: session.startedAt,
            endedAt: session.endedAt,
            slack: MeetingCalendarMatcher.automaticSlack
        )
        guard case let .events(events) = await MeetingCalendarService.shared.events(in: interval, requestingAccess: true),
              let match = MeetingCalendarMatcher.automaticMatch(events, startedAt: session.startedAt, endedAt: session.endedAt)
        else { return }
        // The user may have renamed it while the calendar was being read.
        guard coordinator.latestCompletedSession?.id == sessionID,
              coordinator.latestCompletedSession?.defaultTitleBase != nil
        else { return }
        do {
            try await coordinator.applyCalendarEvent(match, sessionID: sessionID)
        } catch {
            DebugLogger.shared.warning("Calendar naming skipped: \(error.localizedDescription)", source: "MeetingCalendar")
        }
    }
}
