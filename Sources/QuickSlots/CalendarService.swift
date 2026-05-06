import EventKit
import Foundation

final class CalendarService {
    private(set) var store = EKEventStore()
    private var changeObserver: NSObjectProtocol?
    private var changeHandler: (() -> Void)?

    func observeChanges(_ handler: @escaping () -> Void) {
        changeHandler = handler
        installObserver()
    }

    private func installObserver() {
        if let obs = changeObserver {
            NotificationCenter.default.removeObserver(obs)
            changeObserver = nil
        }
        guard let handler = changeHandler else { return }
        changeObserver = NotificationCenter.default.addObserver(
            forName: .EKEventStoreChanged,
            object: store,
            queue: .main
        ) { _ in handler() }
    }

    /// Fully re-instantiates the EKEventStore. Use when `reset()` isn't enough to pick up
    /// freshly-granted access or stale post-launch state.
    func recreateStore() {
        store = EKEventStore()
        installObserver()
    }

    func authorizationStatus() -> EKAuthorizationStatus {
        EKEventStore.authorizationStatus(for: .event)
    }

    func requestAccess() async -> Bool {
        do {
            let result: Bool
            if #available(macOS 14.0, *) {
                result = try await store.requestFullAccessToEvents()
            } else {
                result = try await store.requestAccess(to: .event)
            }
            // After grant, fully recreate the store. `.reset()` clears in-memory commit
            // state but doesn't always make a pre-grant store see freshly-allowed data.
            if result { recreateStore() }
            return result
        } catch {
            return false
        }
    }

    func resetStore() {
        store.reset()
    }

    func allCalendars() -> [CalendarInfo] {
        store.calendars(for: .event).map { c in
            CalendarInfo(
                id: c.calendarIdentifier,
                title: c.title,
                sourceTitle: c.source?.title ?? "Other",
                color: c.cgColor
            )
        }
    }

    func busyEvents(from: Date, to: Date, calendarIDs: Set<String>?) -> [BusyEvent] {
        let calendars: [EKCalendar]?
        if let ids = calendarIDs {
            calendars = store.calendars(for: .event).filter { ids.contains($0.calendarIdentifier) }
            if calendars?.isEmpty == true { return [] }
        } else {
            calendars = nil
        }
        let predicate = store.predicateForEvents(withStart: from, end: to, calendars: calendars)
        return store.events(matching: predicate).compactMap { e in
            guard e.status != .canceled else { return nil }
            guard e.availability != .free else { return nil }
            let title = (e.title?.trimmingCharacters(in: .whitespacesAndNewlines))
                .flatMap { $0.isEmpty ? nil : $0 } ?? "Busy"
            return BusyEvent(title: title, start: e.startDate, end: e.endDate)
        }
    }
}
