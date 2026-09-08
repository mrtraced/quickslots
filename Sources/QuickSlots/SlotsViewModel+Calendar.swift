import EventKit
import Foundation

/// EventKit access flow, calendar selection, and the recompute pipeline.
@MainActor
extension SlotsViewModel {

    // MARK: Access flow

    func bootstrap() async {
        // Idempotent: skip if a bootstrap is already in progress
        if bootstrapInFlight { return }
        bootstrapInFlight = true
        defer { bootstrapInFlight = false }

        // On the welcome screen, wait for the user to click Continue. Don't auto-prompt
        // for calendar access — it's part of the guided flow.
        if screen == .welcome { return }

        await routeByAuthorization()
    }

    /// Called when the user clicks "Get Started" on the welcome screen. Routes them to
    /// either the OS access prompt (first launch / not granted) or straight to the
    /// calendar picker (already granted, e.g. after a reset).
    func continueFromWelcome() async {
        await routeByAuthorization()
    }

    /// Shared branch: granted → load and populate, undetermined → prompt, denied → the
    /// access-help screen.
    private func routeByAuthorization() async {
        let status = calendar.authorizationStatus()
        let granted: Bool
        if #available(macOS 14.0, *) {
            granted = (status == .fullAccess)
        } else {
            granted = (status == .authorized)
        }
        if granted {
            await runGrantedFlow()
        } else if status == .notDetermined {
            await requestAccess()
        } else {
            screen = .access
        }
    }

    func requestAccess() async {
        hasAccess = await calendar.requestAccess()
        if hasAccess {
            await runGrantedFlow()
        } else {
            screen = .access
        }
    }

    /// Standard "we have access" flow: load calendars + selection, set screen, retry-recompute
    /// to handle EventKit timing.
    private func runGrantedFlow() async {
        await onAccessGranted()
        await retryUntilPopulated()
    }

    private func onAccessGranted() async {
        hasAccess = true
        allCalendars = calendar.allCalendars()
        if let stored = defaults.array(forKey: kEnabledCalIDs) as? [String], !stored.isEmpty {
            enabledCalendarIDs = Set(stored)
        } else {
            enabledCalendarIDs = Set(allCalendars.map(\.id))
        }
        // Auto-recompute when calendar data changes externally
        calendar.observeChanges { [weak self] in
            self?.recompute()
        }
        if defaults.bool(forKey: kOnboarded) {
            screen = .main
            restoreSessionIfFresh()
            recompute()
        } else {
            screen = .onboardingCalendars
        }
    }

    // MARK: Store population

    /// Up to 3 retry attempts after short delays. EventKit can return an empty calendar
    /// list *or* an empty events query immediately after access grant, even though the
    /// data is there a beat later. Without these retries, `days` stays empty until the
    /// user does something that triggers another recompute (the "open settings, close
    /// settings" workaround). Each attempt resets (not recreates) the store to avoid
    /// main-thread spikes.
    private func retryUntilPopulated() async {
        guard hasAccess else { return }
        for delayMs in [300, 500, 800] {
            if !allCalendars.isEmpty && !daysAreEffectivelyEmpty { return }
            try? await Task.sleep(nanoseconds: UInt64(delayMs) * 1_000_000)
            refreshFromStore(recreate: false)
            recompute()
        }
    }

    /// True if days haven't loaded yet, or every day's slot list is empty (which usually
    /// means EventKit hadn't warmed up when the first query ran).
    private var daysAreEffectivelyEmpty: Bool {
        days.isEmpty || days.allSatisfy { $0.blocks.isEmpty }
    }

    /// Quick refresh used on view appear: recreate store if calendars are empty, then recompute.
    func ensurePopulated() {
        guard hasAccess else { return }
        if allCalendars.isEmpty || days.isEmpty {
            refreshFromStore(recreate: true)
        }
        recompute()
    }

    /// Common store-refresh logic. If `recreate`, fully re-instantiates the EKEventStore;
    /// otherwise just `reset()`s it. Refetches calendar list and re-seeds enabled set if needed.
    private func refreshFromStore(recreate: Bool) {
        if recreate {
            calendar.recreateStore()
        } else {
            calendar.resetStore()
        }
        let fresh = calendar.allCalendars()
        if !fresh.isEmpty {
            allCalendars = fresh
            let availableIDs = Set(fresh.map(\.id))
            if enabledCalendarIDs.isEmpty || enabledCalendarIDs.intersection(availableIDs).isEmpty {
                enabledCalendarIDs = availableIDs
            }
        }
    }

    // MARK: Screens & selection

    func finishOnboarding() {
        defaults.set(true, forKey: kOnboarded)
        persistCalendarSelection()
        screen = .main
        recompute()
    }

    func openSettings() { screen = .settings }
    func closeSettings() {
        persistCalendarSelection()
        persistFantasticalURLs()
        screen = .main
        recompute()
    }

    func openShortcuts() { screen = .shortcuts }
    func closeShortcuts() { screen = .main }

    func setCalendarEnabled(_ info: CalendarInfo, enabled: Bool) {
        if enabled { enabledCalendarIDs.insert(info.id) }
        else { enabledCalendarIDs.remove(info.id) }
    }

    private func persistCalendarSelection() {
        defaults.set(Array(enabledCalendarIDs), forKey: kEnabledCalIDs)
    }

    private func persistFantasticalURLs() {
        defaults.set(fantasticalURL25.trimmingCharacters(in: .whitespaces), forKey: kFanURL25)
        defaults.set(fantasticalURL40.trimmingCharacters(in: .whitespaces), forKey: kFanURL40)
        defaults.set(fantasticalURL55.trimmingCharacters(in: .whitespaces), forKey: kFanURL55)
    }

    var groupedCalendars: [(source: String, items: [CalendarInfo])] {
        let groups = Dictionary(grouping: allCalendars, by: { $0.sourceTitle })
        return groups
            .map { (source: $0.key, items: $0.value.sorted { $0.title < $1.title }) }
            .sorted { $0.source < $1.source }
    }

    // MARK: Recompute

    func refresh() {
        toggled.removeAll()
        expandedEvents.removeAll()
        clearSession()
        recompute()  // also clears the undo history — ids are about to be regenerated
    }

    func recompute() {
        guard hasAccess else { days = []; dataVersion &+= 1; return }
        // Always refresh calendars (cheap) so we adapt to external changes
        let current = calendar.allCalendars()
        if !current.map(\.id).elementsEqual(allCalendars.map(\.id)) {
            allCalendars = current
        }
        // If our enabled set has zero overlap with current calendars, reset to "all"
        let availableIDs = Set(current.map(\.id))
        if !availableIDs.isEmpty && enabledCalendarIDs.intersection(availableIDs).isEmpty {
            enabledCalendarIDs = availableIDs
        }
        days = SlotEngine.generateSlots(
            durationMinutes: duration,
            days: dayCount,
            windowStartHour: windowStartHour,
            windowEndHour: windowEndHour,
            includeWeekends: includeWeekends,
            alignToGrid: alignSlotsToGrid,
            eventsProvider: { [weak self] from, to in
                guard let self else { return [] }
                return self.calendar.busyEvents(from: from, to: to, calendarIDs: self.enabledCalendarIDs)
            }
        )
        dataVersion &+= 1
        // Block ids are derived from slot start/end, so any regeneration (duration, day
        // count, window hours, an external calendar edit) can strand the snapshots.
        clearUndo()
        // A half-completed "all" shouldn't stay armed across a regenerated grid.
        armedOverrideDays.removeAll()
        postResizeRequest()
    }
}
