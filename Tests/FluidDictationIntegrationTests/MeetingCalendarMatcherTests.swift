@testable import FluidVoice_Debug
import Foundation
import XCTest

final class MeetingCalendarMatcherTests: XCTestCase {
    private let base = Date(timeIntervalSinceReferenceDate: 800_000_000)

    private func at(_ minutes: Double) -> Date {
        self.base.addingTimeInterval(minutes * 60)
    }

    private func event(_ id: String, _ start: Double, _ end: Double) -> MeetingCalendarEvent {
        MeetingCalendarEvent(id: id, title: id, start: self.at(start), end: self.at(end), calendarTitle: "Work")
    }

    func testSingleOverlappingEventIsMatched() {
        let match = MeetingCalendarMatcher.automaticMatch([self.event("Standup", 0, 15)], startedAt: self.at(2), endedAt: self.at(14))
        XCTAssertEqual(match?.title, "Standup")
    }

    func testBackToBackEventsPickTheOneMostOfTheRecordingFallsIn() {
        let events = [self.event("Planning", -60, 0), self.event("Review", 0, 60)]
        let match = MeetingCalendarMatcher.automaticMatch(events, startedAt: self.at(-2), endedAt: self.at(30))
        XCTAssertEqual(match?.title, "Review")
    }

    func testOverlappingEventsOfSimilarShareAreLeftToTheUser() {
        let events = [self.event("Sync A", 0, 30), self.event("Sync B", 0, 30)]
        XCTAssertNil(MeetingCalendarMatcher.automaticMatch(events, startedAt: self.at(0), endedAt: self.at(30)))
        XCTAssertEqual(MeetingCalendarMatcher.rankedCandidates(events, startedAt: self.at(0), endedAt: self.at(30)).count, 2)
    }

    func testEventThatOnlyFallsInsideTheSlackIsNotAutoMatched() {
        let events = [self.event("Later", 40, 70)]
        XCTAssertNil(MeetingCalendarMatcher.automaticMatch(events, startedAt: self.at(0), endedAt: self.at(30)))
    }

    func testRankingPrefersOverlapThenClosestStart() {
        let events = [self.event("Far", -120, 120), self.event("Near", 1, 31), self.event("None", 50, 60)]
        let ranked = MeetingCalendarMatcher.rankedCandidates(events, startedAt: self.at(0), endedAt: self.at(30))
        XCTAssertEqual(ranked.map(\.event.title), ["Far", "Near", "None"])
        // A zero-length recording overlaps nothing, so the closest start wins.
        let tied = [self.event("Distant", 20, 40), self.event("Close", -5, -1)]
        XCTAssertEqual(
            MeetingCalendarMatcher.rankedCandidates(tied, startedAt: self.at(0), endedAt: self.at(0)).map(\.event.title),
            ["Close", "Distant"]
        )
    }

    private func speaker(_ name: String, _ kind: MeetingAudioTrackKind) -> MeetingSessionSpeaker {
        MeetingSessionSpeaker(
            id: UUID(),
            displayName: name,
            diarizationClusterID: nil,
            trackKind: kind,
            isLocalUser: false,
            identityCandidates: []
        )
    }

    private let oneOnOne = [
        MeetingCalendarAttendee(name: "Orhan", isCurrentUser: true),
        MeetingCalendarAttendee(name: "Ayşe", isCurrentUser: false),
    ]

    func testOneOnOneCallNamesMicrophoneAsYouAndCallAudioAsTheOther() {
        let mic = self.speaker("Microphone Speaker 1", .microphone)
        let remote = self.speaker("Speaker 1", .applicationAudio)
        let names = MeetingCalendarMatcher.oneOnOneSpeakerNames(attendees: self.oneOnOne, speakers: [mic, remote], mode: .onlineCall)
        XCTAssertEqual(names, [mic.id: "Orhan", remote.id: "Ayşe"])
    }

    func testOneOnOneKeepsNamesTheUserAlreadyGave() {
        let mic = self.speaker("Microphone Speaker 1", .microphone)
        let remote = self.speaker("Ayse from Sales", .applicationAudio)
        let names = MeetingCalendarMatcher.oneOnOneSpeakerNames(attendees: self.oneOnOne, speakers: [mic, remote], mode: .onlineCall)
        XCTAssertEqual(names, [mic.id: "Orhan"])
    }

    func testAnythingBeyondAClearOneOnOneGetsNoAutomaticNames() {
        let mic = self.speaker("Microphone Speaker 1", .microphone)
        let remote = self.speaker("Speaker 1", .applicationAudio)
        let third = MeetingCalendarAttendee(name: "Can", isCurrentUser: false)
        XCTAssertTrue(MeetingCalendarMatcher.oneOnOneSpeakerNames(
            attendees: self.oneOnOne + [third], speakers: [mic, remote], mode: .onlineCall
        ).isEmpty)
        XCTAssertTrue(MeetingCalendarMatcher.oneOnOneSpeakerNames(
            attendees: self.oneOnOne, speakers: [mic, remote, self.speaker("Speaker 2", .applicationAudio)], mode: .onlineCall
        ).isEmpty)
        XCTAssertTrue(MeetingCalendarMatcher.oneOnOneSpeakerNames(
            attendees: self.oneOnOne, speakers: [mic, remote], mode: .inRoom
        ).isEmpty)
        let strangers = self.oneOnOne.map { MeetingCalendarAttendee(name: $0.name, isCurrentUser: false) }
        XCTAssertTrue(MeetingCalendarMatcher.oneOnOneSpeakerNames(
            attendees: strangers, speakers: [mic, remote], mode: .onlineCall
        ).isEmpty)
    }

    func testDefaultSpeakerNamesAreRecognized() {
        for name in ["Speaker 3", "Microphone Speaker 1", "Room Speaker 2", "Microphone / Unknown", "Meeting audio", "Meeting Audio"] {
            XCTAssertTrue(MeetingCalendarMatcher.isDefaultSpeakerName(name), name)
        }
        for name in ["Ayşe", "Speaker", "Speaker 1 (Sales)"] {
            XCTAssertFalse(MeetingCalendarMatcher.isDefaultSpeakerName(name), name)
        }
    }

    private var utc: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC") ?? .gmt
        return calendar
    }

    private var standup: MeetingCalendarEvent {
        let start = self.utc.date(from: DateComponents(year: 2026, month: 3, day: 7, hour: 9, minute: 5)) ?? Date()
        return MeetingCalendarEvent(
            id: "1",
            title: "Standup",
            start: start,
            end: start.addingTimeInterval(900),
            calendarTitle: "Work",
            accountName: "iCloud"
        )
    }

    private func render(_ template: String) -> String {
        MeetingCalendarTitleTemplate.render(template, event: self.standup, calendar: self.utc, locale: Locale(identifier: "en_US"))
    }

    func testTemplateFillsDateAndEventPlaceholders() {
        XCTAssertEqual(self.render("{YYYY}-{MM}-{DD}-{HH}-{mm} - {CALENDAR_EVENT_NAME}"), "2026-03-07-09-05 - Standup")
        XCTAssertEqual(self.render("{YY}{MM}{DD} {EVENT_NAME} ({CALENDAR_NAME}, {CALENDAR_ACCOUNT_NAME})"), "260307 Standup (Work, iCloud)")
        XCTAssertEqual(self.render("{WEEKDAY} {DATE_FULL}"), "Saturday 2026-03-07 09:05")
        XCTAssertEqual(self.render("{DATE_SHORT} {EVENT_NAME}"), "2026-03-07 Standup")
    }

    func testTemplateKeepsUnknownPlaceholdersAndStrayBraces() {
        XCTAssertEqual(self.render("{EVENT_NAME} {TYPO} {"), "Standup {TYPO} {")
        XCTAssertEqual(self.render("}{EVENT_NAME}"), "}Standup")
    }

    func testEmptyTemplateFallsBackToTheEventTitle() {
        XCTAssertEqual(self.render("   "), "Standup")
        XCTAssertEqual(self.render(MeetingCalendarTitleTemplate.defaultTemplate), "Standup")
    }

    func testSearchIntervalPadsBothEnds() {
        let interval = MeetingCalendarMatcher.searchInterval(startedAt: self.at(0), endedAt: self.at(30), slack: 900)
        XCTAssertEqual(interval.start, self.at(-15))
        XCTAssertEqual(interval.end, self.at(45))
    }
}
