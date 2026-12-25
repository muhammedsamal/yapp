import AppKit
import EventKit
import Foundation
import SwiftUI

enum CalendarLookahead: String, CaseIterable, Identifiable {
    case twoHours = "2 Hours"
    case today = "Today"
    case next24Hours = "24 Hours"
    case next3Days = "3 Days"
    case next7Days = "7 Days"

    var id: String { rawValue }

    func endDate(from now: Date) -> Date {
        let cal = Calendar.current
        switch self {
        case .twoHours:
            return now.addingTimeInterval(2 * 3600)
        case .today:
            return cal.date(bySettingHour: 23, minute: 59, second: 59, of: now) ?? now.addingTimeInterval(24 * 3600)
        case .next24Hours:
            return now.addingTimeInterval(24 * 3600)
        case .next3Days:
            return now.addingTimeInterval(3 * 24 * 3600)
        case .next7Days:
            return now.addingTimeInterval(7 * 24 * 3600)
        }
    }
}

struct CalendarSourceInfo: Identifiable, Equatable {
    let id: String
    let title: String
    let sourceTitle: String
    let colorRGB: (Double, Double, Double)

    var color: Color {
        Color(red: colorRGB.0, green: colorRGB.1, blue: colorRGB.2)
    }

    static func == (lhs: CalendarSourceInfo, rhs: CalendarSourceInfo) -> Bool {
        lhs.id == rhs.id && lhs.title == rhs.title && lhs.sourceTitle == rhs.sourceTitle
    }
}

struct UpcomingCalendarEvent: Identifiable, Equatable {
    let id: String
    let eventIdentifier: String
    let title: String
    let calendarTitle: String
    let colorRGB: (Double, Double, Double)
    let startDate: Date
    let endDate: Date
    let isAllDay: Bool
    let location: String?
    let meetingURL: URL?

    var color: Color {
        Color(red: colorRGB.0, green: colorRGB.1, blue: colorRGB.2)
    }

    static func == (lhs: UpcomingCalendarEvent, rhs: UpcomingCalendarEvent) -> Bool {
        lhs.id == rhs.id && lhs.title == rhs.title && lhs.calendarTitle == rhs.calendarTitle
            && lhs.isAllDay == rhs.isAllDay && lhs.startDate == rhs.startDate
            && lhs.endDate == rhs.endDate && lhs.meetingURL == rhs.meetingURL
    }

    func isOngoing(at now: Date) -> Bool {
        !isAllDay && startDate <= now && endDate > now
    }

    func isStartingSoon(at now: Date) -> Bool {
        guard !isAllDay else { return false }
        let delta = startDate.timeIntervalSince(now)
        return delta >= 0 && delta <= 15 * 60
    }

    func statusText(at now: Date) -> String {
        if isAllDay {
            let cal = Calendar.current
            if cal.isDateInToday(startDate) { return "All day · Today" }
            if cal.isDateInTomorrow(startDate) { return "All day · Tomorrow" }
            return "All day · \(Self.dayFormatter.string(from: startDate))"
        }

        if isOngoing(at: now) {
            let remMins = max(1, Int(ceil(endDate.timeIntervalSince(now) / 60.0)))
            if remMins < 60 {
                return "Now · \(remMins)m left"
            }
            let h = remMins / 60
            let m = remMins % 60
            return m == 0 ? "Now · \(h)h left" : "Now · \(h)h \(m)m left"
        }

        let mins = max(1, Int(ceil(startDate.timeIntervalSince(now) / 60.0)))
        let timeStr = Self.timeFormatter.string(from: startDate)
        if mins < 60 {
            return "In \(mins)m · \(timeStr)"
        }

        let cal = Calendar.current
        if cal.isDateInToday(startDate) {
            let h = mins / 60
            let m = mins % 60
            if h < 4 {
                return m == 0 ? "In \(h)h · \(timeStr)" : "In \(h)h \(m)m · \(timeStr)"
            }
            return "Today · \(timeStr)"
        }
        if cal.isDateInTomorrow(startDate) {
            return "Tomorrow · \(timeStr)"
        }
        return "\(Self.dayFormatter.string(from: startDate)) · \(timeStr)"
    }

    var meetingServiceLabel: String {
        guard let host = meetingURL?.host?.lowercased() else { return "Join" }
        if host.contains("meet.google") { return "Join Meet" }
        if host.contains("zoom") { return "Join Zoom" }
        if host.contains("teams.") { return "Join Teams" }
        if host.contains("webex") { return "Join Webex" }
        if host.contains("facetime") { return "FaceTime" }
        return "Join"
    }

    private static let timeFormatter: DateFormatter = {
        let df = DateFormatter()
        df.dateFormat = "HH:mm"
        return df
    }()

    private static let dayFormatter: DateFormatter = {
        let df = DateFormatter()
        df.dateFormat = "EEE"
        return df
    }()
}

enum CalendarAuthState: Equatable {
    case notDetermined
    case authorized
    case denied
}

/// Native macOS EventKit calendar manager with smart lookahead filtering (never shows distant/next-year events).
@MainActor
final class CalendarManager: ObservableObject {
    private static let enabledKey = "mycast.calendar.enabled"
    private static let lookaheadKey = "mycast.calendar.lookahead"
    private static let includeAllDayKey = "mycast.calendar.includeAllDay"
    private static let excludedCalsKey = "mycast.calendar.excludedIDs"

    @Published var enabled: Bool = UserDefaults.standard.object(forKey: enabledKey) == nil
        ? true
        : UserDefaults.standard.bool(forKey: enabledKey)
    @Published var lookahead: CalendarLookahead = CalendarLookahead(
        rawValue: UserDefaults.standard.string(forKey: lookaheadKey) ?? ""
    ) ?? .next24Hours
    @Published var includeAllDay: Bool = UserDefaults.standard.bool(forKey: includeAllDayKey)
    @Published var excludedCalendarIDs: Set<String> = Set(
        UserDefaults.standard.stringArray(forKey: excludedCalsKey) ?? []
    )
    @Published var authState: CalendarAuthState = .notDetermined
    @Published var availableCalendars: [CalendarSourceInfo] = []
    @Published var upcomingEvents: [UpcomingCalendarEvent] = []
    @Published var nextEvent: UpcomingCalendarEvent? = nil
    @Published var now: Date = Date()

    private let store = EKEventStore()
    private var storeObserver: Any?
    private var tickTimer: Timer?

    init() {
        refreshAuthState()
        storeObserver = NotificationCenter.default.addObserver(
            forName: .EKEventStoreChanged,
            object: store,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.refresh()
            }
        }

        if enabled {
            if authState == .authorized {
                refresh()
            } else if authState == .notDetermined {
                requestAccess()
            }
        }
    }

    deinit {
        if let obs = storeObserver {
            NotificationCenter.default.removeObserver(obs)
        }
        tickTimer?.invalidate()
    }

    func setEnabled(_ val: Bool) {
        enabled = val
        UserDefaults.standard.set(val, forKey: Self.enabledKey)
        if val {
            if authState == .authorized {
                refresh()
            } else {
                requestAccess()
            }
        } else {
            nextEvent = nil
            upcomingEvents = []
        }
    }

    func setLookahead(_ window: CalendarLookahead) {
        lookahead = window
        UserDefaults.standard.set(window.rawValue, forKey: Self.lookaheadKey)
        refresh()
    }

    func setIncludeAllDay(_ val: Bool) {
        includeAllDay = val
        UserDefaults.standard.set(val, forKey: Self.includeAllDayKey)
        refresh()
    }

    func toggleCalendarIncluded(_ id: String) {
        if excludedCalendarIDs.contains(id) {
            excludedCalendarIDs.remove(id)
        } else {
            excludedCalendarIDs.insert(id)
        }
        UserDefaults.standard.set(Array(excludedCalendarIDs), forKey: Self.excludedCalsKey)
        refresh()
    }

    func startLiveTick() {
        now = Date()
        refresh()
        tickTimer?.invalidate()
        tickTimer = Timer.scheduledTimer(withTimeInterval: 30.0, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.now = Date()
                self.refresh()
            }
        }
    }

    func stopLiveTick() {
        tickTimer?.invalidate()
        tickTimer = nil
    }

    func requestAccess() {
        store.requestFullAccessToEvents { [weak self] granted, _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.refreshAuthState()
                if granted || self.authState == .authorized {
                    self.refresh()
                }
            }
        }
    }

    func openSystemCalendarSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Calendars") {
            NSWorkspace.shared.open(url)
        }
    }

    func openEvent(_ event: UpcomingCalendarEvent, preferMeetingLink: Bool = false) {
        if preferMeetingLink, let meeting = event.meetingURL {
            NSWorkspace.shared.open(meeting)
            return
        }
        let ts = Int(event.startDate.timeIntervalSinceReferenceDate)
        if let url = URL(string: "calshow:\(ts)") {
            NSWorkspace.shared.open(url)
        } else {
            NSWorkspace.shared.open(URL(fileURLWithPath: "/System/Applications/Calendar.app"))
        }
    }

    func refreshAuthState() {
        let status = EKEventStore.authorizationStatus(for: .event)
        switch status {
        case .fullAccess, .authorized:
            authState = .authorized
        case .notDetermined:
            authState = .notDetermined
        default:
            authState = .denied
        }
    }

    func refresh() {
        refreshAuthState()
        guard enabled, authState == .authorized else {
            nextEvent = nil
            upcomingEvents = []
            return
        }

        let currentNow = Date()
        now = currentNow

        let allCals = store.calendars(for: .event)
        let sortedCals = allCals
            .map { cal in
                let rgb = Self.rgbComponents(of: cal.color)
                return CalendarSourceInfo(
                    id: cal.calendarIdentifier,
                    title: cal.title,
                    sourceTitle: cal.source?.title ?? "Local",
                    colorRGB: rgb
                )
            }
            .sorted { $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending }
        if availableCalendars != sortedCals {
            availableCalendars = sortedCals
        }

        let activeCals = allCals.filter { !excludedCalendarIDs.contains($0.calendarIdentifier) }
        guard !activeCals.isEmpty else {
            nextEvent = nil
            upcomingEvents = []
            return
        }

        let startWindow = currentNow.addingTimeInterval(-12 * 3600) // catch ongoing events started earlier today
        let endWindow = lookahead.endDate(from: currentNow)
        let predicate = store.predicateForEvents(withStart: startWindow, end: endWindow, calendars: activeCals)
        let rawEvents = store.events(matching: predicate)

        let filtered: [UpcomingCalendarEvent] = rawEvents.compactMap { ev in
            guard let start = ev.startDate, let end = ev.endDate else { return nil }
            // Skip already-finished events
            guard end > currentNow else { return nil }
            // Strictly enforce lookahead upper bound (never show distant/next-year events)
            guard start <= endWindow else { return nil }
            // Skip all-day holiday/birthday banners unless user enabled them
            if ev.isAllDay && !includeAllDay { return nil }
            // Skip declined invites
            if let attendees = ev.attendees,
               attendees.contains(where: { $0.isCurrentUser && $0.participantStatus == .declined }) {
                return nil
            }
            // Skip cancelled events
            if ev.status == .canceled { return nil }

            let title = (ev.title ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !title.isEmpty else { return nil }

            let rgb = Self.rgbComponents(of: ev.calendar?.color)
            let meetingURL = Self.extractMeetingURL(from: ev)
            let loc = ev.location?.trimmingCharacters(in: .whitespacesAndNewlines)

            return UpcomingCalendarEvent(
                id: "\(ev.eventIdentifier ?? title)_\(Int(start.timeIntervalSince1970))",
                eventIdentifier: ev.eventIdentifier ?? "",
                title: title,
                calendarTitle: ev.calendar?.title ?? "Calendar",
                colorRGB: rgb,
                startDate: start,
                endDate: end,
                isAllDay: ev.isAllDay,
                location: (loc?.isEmpty == false) ? loc : nil,
                meetingURL: meetingURL
            )
        }
        .sorted { a, b in
            // Timed events sort ahead of all-day events; otherwise earliest startDate first.
            if a.isAllDay != b.isAllDay { return !a.isAllDay }
            if a.startDate != b.startDate { return a.startDate < b.startDate }
            return a.endDate < b.endDate
        }

        if upcomingEvents != filtered {
            upcomingEvents = filtered
        }
        // Prioritize: (1) an upcoming event starting within 15 min, (2) currently ongoing event, (3) earliest next event
        let resolvedNext: UpcomingCalendarEvent?
        if let soon = filtered.first(where: { !$0.isOngoing(at: currentNow) && $0.isStartingSoon(at: currentNow) }) {
            resolvedNext = soon
        } else if let ongoing = filtered.first(where: { $0.isOngoing(at: currentNow) }) {
            resolvedNext = ongoing
        } else {
            resolvedNext = filtered.first
        }
        if nextEvent != resolvedNext {
            nextEvent = resolvedNext
        }
    }

    private static func rgbComponents(of nsColor: NSColor?) -> (Double, Double, Double) {
        guard let srgb = nsColor?.usingColorSpace(.sRGB) else {
            return (0.28, 0.62, 0.98)
        }
        return (Double(srgb.redComponent), Double(srgb.greenComponent), Double(srgb.blueComponent))
    }

    private static let meetingHosts = [
        "meet.google.com",
        "zoom.us",
        "teams.microsoft.com",
        "teams.live.com",
        "webex.com",
        "whereby.com",
        "meet.jit.si",
        "facetime.apple.com",
        "around.co",
        "cal.com/video",
        "app.huddle"
    ]

    private static func extractMeetingURL(from event: EKEvent) -> URL? {
        if let url = event.url, isMeetingURL(url) {
            return url
        }
        let haystack = [event.location, event.notes].compactMap { $0 }.joined(separator: "\n")
        guard !haystack.isEmpty,
              let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue) else {
            return nil
        }
        let range = NSRange(haystack.startIndex..., in: haystack)
        for match in detector.matches(in: haystack, options: [], range: range) {
            if let url = match.url, isMeetingURL(url) {
                return url
            }
        }
        return nil
    }

    private static func isMeetingURL(_ url: URL) -> Bool {
        guard let scheme = url.scheme?.lowercased(), scheme == "https" || scheme == "http" else {
            return false
        }
        let full = url.absoluteString.lowercased()
        return meetingHosts.contains(where: { full.contains($0) })
    }
}
