import AppKit
import EventKit
import Foundation
import SwiftUI

extension Notification.Name {
    /// Posted by `SlotsViewModel` when state that affects the popover's size changes.
    /// `AppDelegate` listens and refits the panel — needed because our hosting controller
    /// isn't the panel's `contentViewController` (the panel's `contentView` is an
    /// `NSVisualEffectView` for the glass backdrop), so `sizingOptions` doesn't reliably
    /// auto-resize the window.
    static let qsContentSizeMayHaveChanged = Notification.Name("QuickSlots.contentSizeMayHaveChanged")
}

enum AppScreen {
    case welcome
    case access
    case onboardingCalendars
    case main
    case settings
}

enum OptMode: String, CaseIterable, Identifiable {
    case out  // default: everything included, tap to exclude
    case `in` // default: everything excluded, tap to include
    var id: String { rawValue }
    var label: String {
        switch self {
        case .out: return "Opt-out"
        case .in: return "Opt-in"
        }
    }
    var blurb: String {
        switch self {
        case .out: return "All available times included. Tap to exclude."
        case .in: return "All available times excluded. Tap to include."
        }
    }
}

@MainActor
final class SlotsViewModel: ObservableObject {
    /// True only during init — used to suppress @Published didSet side effects while loading
    /// persisted values (otherwise loading a stored optMode would wipe the saved session, etc.)
    private var initializing = true

    @Published var duration: Int = 25 {
        didSet { if !initializing { recompute() } }
    }
    @Published var dayCount: Int = 3 {
        didSet {
            guard !initializing else { return }
            defaults.set(dayCount, forKey: kDayCount)
            recompute()
        }
    }
    @Published var screen: AppScreen = .welcome {
        didSet {
            guard !initializing else { return }
            postResizeRequest()
        }
    }
    @Published var hasAccess: Bool = false
    @Published var days: [DaySlots] = []
    @Published var toggled: Set<String> = []
    @Published var expandedEvents: Set<String> = []
    @Published var lastCopied: Date? = nil
    @Published var enabledCalendarIDs: Set<String> = []
    @Published var allCalendars: [CalendarInfo] = []
    /// Bumped on every successful recompute. SwiftUI uses this via `.id()` on the main view
    /// to force a clean re-render when days populate from empty — works around cases where
    /// @Published changes from an init-time Task don't propagate to the view in time.
    @Published var dataVersion: Int = 0
    @Published var fantasticalURL25: String = ""
    @Published var fantasticalURL40: String = ""
    @Published var fantasticalURL55: String = ""
    @Published var optMode: OptMode = .out {
        didSet {
            guard !initializing else { return }
            defaults.set(optMode.rawValue, forKey: kOptMode)
            // Switching mode flips meaning of `toggled` — clear it so user sees fresh defaults
            toggled.removeAll()
            expandedEvents.removeAll()
            clearSession()
        }
    }
    @Published var recipientTZID: String? {
        didSet {
            guard !initializing else { return }
            if let id = recipientTZID {
                defaults.set(id, forKey: kRecipientTZ)
            } else {
                defaults.removeObject(forKey: kRecipientTZ)
            }
        }
    }
    @Published var favoriteTZIDs: [String] = [] {
        didSet {
            guard !initializing else { return }
            defaults.set(favoriteTZIDs, forKey: kFavoriteTZIDs)
        }
    }
    /// Session-only opt-in to append the Fantastical booking URL. Defaults to off so the
    /// pasted message is just the times; user ticks the checkbox before Copy when they
    /// also want to expose the booking link.
    @Published var includeFantasticalLink: Bool = false
    @Published var density: Double = 0.90 {
        didSet {
            guard !initializing else { return }
            defaults.set(density, forKey: kDensity)
            postResizeRequest()
        }
    }
    /// How many slot cells fit per row. Window width is derived from this so the grid
    /// stays aligned and the user picks intent ("show me 4 columns") instead of dialing
    /// pixel widths. Range 3–6.
    @Published var columns: Int = 4 {
        didSet {
            guard !initializing else { return }
            defaults.set(columns, forKey: kColumns)
            postResizeRequest()
        }
    }

    /// Visual cell metrics. These mirror the values in `BlockChip` so width calculations
    /// in this file produce the exact width the FlowLayout will pack into.
    static let cellWidthBase: CGFloat = 78
    static let cellSpacingBase: CGFloat = 5
    static let blocksContentHorizontalPadding: CGFloat = 24  // 12pt each side

    /// Derived from `columns` and `density`. SwiftUI re-reads this on every published
    /// change to either, so the panel naturally resnaps to the new width.
    var windowWidth: Double {
        let cw = Self.cellWidthBase * CGFloat(density)
        let sp = Self.cellSpacingBase * CGFloat(density)
        let inner = CGFloat(columns) * cw + CGFloat(max(0, columns - 1)) * sp
        return Double(inner + Self.blocksContentHorizontalPadding)
    }

    private let calendar = CalendarService()
    private let defaults = UserDefaults.standard
    private let kEnabledCalIDs = "enabledCalendarIDs"
    private let kOnboarded = "hasCompletedOnboarding"
    private let kDayCount = "dayCount"
    private let kSessionTimestamp = "sessionTimestamp"
    private let kSessionToggled = "sessionToggled"
    private let kSessionExpanded = "sessionExpanded"
    private let kFanURL25 = "fantasticalURL25"
    private let kFanURL40 = "fantasticalURL40"
    private let kFanURL55 = "fantasticalURL55"
    private let kOptMode = "optMode"
    private let kRecipientTZ = "recipientTZID"
    private let kFavoriteTZIDs = "favoriteTZIDs"
    private let kDensity = "density"
    private let kColumns = "columns"
    private let sessionTTL: TimeInterval = 15 * 60

    static let defaultFavoriteTZs: [String] = [
        "America/Los_Angeles",
        "America/Denver",
        "America/Chicago",
        "America/New_York",
        "Europe/London",
        "Europe/Berlin",
    ]

    init() {
        let stored = defaults.integer(forKey: kDayCount)
        if stored >= 3 && stored <= 10 { dayCount = stored }
        fantasticalURL25 = defaults.string(forKey: kFanURL25) ?? ""
        fantasticalURL40 = defaults.string(forKey: kFanURL40) ?? ""
        fantasticalURL55 = defaults.string(forKey: kFanURL55) ?? ""
        if let raw = defaults.string(forKey: kOptMode), let mode = OptMode(rawValue: raw) {
            optMode = mode
        }
        recipientTZID = defaults.string(forKey: kRecipientTZ)
        if let stored = defaults.array(forKey: kFavoriteTZIDs) as? [String], !stored.isEmpty {
            favoriteTZIDs = stored
        } else {
            favoriteTZIDs = Self.defaultFavoriteTZs
        }
        let storedDensity = defaults.double(forKey: kDensity)
        if storedDensity >= 0.7 && storedDensity <= 1.2 {
            // Snap stored continuous values to nearest discrete bucket so the segmented
            // picker always has a matching selection.
            let buckets = [0.75, 0.90, 1.10]
            density = buckets.min(by: { abs($0 - storedDensity) < abs($1 - storedDensity) }) ?? 0.90
        }
        let storedCols = defaults.integer(forKey: kColumns)
        if storedCols >= 3 && storedCols <= 6 { columns = storedCols }

        // Eager auth peek so we don't flash the .access prompt every launch when access
        // is already granted. EKAuthorizationStatus is cheap and synchronous; if it's
        // already `fullAccess` and onboarding is done, start on the main screen and let
        // bootstrap fill data in. Otherwise the .task in ContentView still drives the
        // proper request flow.
        let prelaunchStatus = calendar.authorizationStatus()
        let prelaunchGranted: Bool
        if #available(macOS 14.0, *) {
            prelaunchGranted = (prelaunchStatus == .fullAccess)
        } else {
            prelaunchGranted = (prelaunchStatus == .authorized)
        }
        if prelaunchGranted && defaults.bool(forKey: kOnboarded) {
            screen = .main
            hasAccess = true
        }
        // else: stay on .welcome (the default). User clicks "Get Started" to proceed.

        initializing = false
        // Bootstrap runs from view's .task — don't fire here too (caused contention/hangs)
    }

    // MARK: TZ helpers

    var localTZAbbrev: String {
        TimeZone.current.abbreviation() ?? TimeZone.current.identifier
    }

    var recipientTZAbbrev: String {
        guard let id = recipientTZID, let tz = TimeZone(identifier: id) else { return localTZAbbrev }
        return tz.abbreviation() ?? id
    }

    var recipientIsDifferentFromLocal: Bool {
        guard let id = recipientTZID, let tz = TimeZone(identifier: id) else { return false }
        return tz.identifier != TimeZone.current.identifier
    }

    static func tzShortName(forID id: String) -> String {
        guard let tz = TimeZone(identifier: id) else { return id }
        let abbr = tz.abbreviation() ?? id
        let city = id.components(separatedBy: "/").last?.replacingOccurrences(of: "_", with: " ") ?? id
        return "\(abbr) · \(city)"
    }

    func addFavoriteTZ(_ id: String) {
        guard !favoriteTZIDs.contains(id) else { return }
        favoriteTZIDs.append(id)
    }

    func removeFavoriteTZ(_ id: String) {
        favoriteTZIDs.removeAll { $0 == id }
    }

    private var bootstrapInFlight = false

    func bootstrap() async {
        // Idempotent: skip if a bootstrap is already in progress
        if bootstrapInFlight { return }
        bootstrapInFlight = true
        defer { bootstrapInFlight = false }

        // On the welcome screen, wait for the user to click Continue. Don't auto-prompt
        // for calendar access — it's part of the guided flow.
        if screen == .welcome { return }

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

    /// Called when the user clicks "Get Started" on the welcome screen. Routes them to
    /// either the OS access prompt (first launch / not granted) or straight to the
    /// calendar picker (already granted, e.g. after a reset).
    func continueFromWelcome() async {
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

    /// Standard "we have access" flow: load calendars + selection, set screen, retry-recompute
    /// to handle EventKit timing.
    private func runGrantedFlow() async {
        await onAccessGranted()
        await retryUntilPopulated()
    }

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

    func requestAccess() async {
        hasAccess = await calendar.requestAccess()
        if hasAccess {
            await runGrantedFlow()
        } else {
            screen = .access
        }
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

    func refresh() {
        toggled.removeAll()
        expandedEvents.removeAll()
        clearSession()
        recompute()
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
            eventsProvider: { [weak self] from, to in
                guard let self else { return [] }
                return self.calendar.busyEvents(from: from, to: to, calendarIDs: self.enabledCalendarIDs)
            }
        )
        dataVersion &+= 1
        postResizeRequest()
    }

    /// Tells AppDelegate to refit the panel after SwiftUI re-renders. Called from any
    /// @Published change that affects the popover's intrinsic size.
    private func postResizeRequest() {
        NotificationCenter.default.post(name: .qsContentSizeMayHaveChanged, object: nil)
    }

    // MARK: Reset

    /// Wipes all persisted state and restores defaults. Settings → Reset App calls this
    /// after a two-click confirmation.
    func resetAll() {
        let domain = Bundle.main.bundleIdentifier ?? "io.github.mrtraced.quickslots"
        defaults.removePersistentDomain(forName: domain)
        defaults.synchronize()

        // Suspend the @Published didSets so we don't write the just-cleared keys back.
        initializing = true
        defer { initializing = false }

        toggled.removeAll()
        expandedEvents.removeAll()
        duration = 25
        dayCount = 3
        columns = 4
        density = 0.90
        optMode = .out
        fantasticalURL25 = ""
        fantasticalURL40 = ""
        fantasticalURL55 = ""
        favoriteTZIDs = Self.defaultFavoriteTZs
        recipientTZID = nil
        includeFantasticalLink = false
        enabledCalendarIDs = Set(allCalendars.map(\.id))
        screen = .welcome
        recompute()
    }

    // MARK: Display duration mapping (delegates to SlotEngine)

    static func displayDuration(for internalDuration: Int) -> Int {
        SlotEngine.displayDuration(forInternal: internalDuration)
    }
    var displayDuration: Int { Self.displayDuration(for: duration) }

    var dateRangeLabel: String {
        guard let first = days.first?.date, let last = days.last?.date else { return "" }
        let f = DateFormatter()
        f.dateFormat = "MMM d"
        return "\(f.string(from: first)) – \(f.string(from: last))"
    }

    // MARK: Day-level mass actions

    func includeAll(in day: DaySlots) {
        for block in day.blocks where block.isEvent {
            expandedEvents.insert(block.id)
        }
        let display = displayBlocks(for: day)
        for block in display where block.isAvailable {
            setIncluded(block, true)
        }
    }

    func excludeAll(in day: DaySlots) {
        for block in day.blocks where block.isEvent {
            expandedEvents.remove(block.id)
        }
        for block in day.blocks where block.isFree {
            setIncluded(block, false)
        }
    }

    func revertDay(_ day: DaySlots) {
        for block in day.blocks {
            toggled.remove(block.id)
            if block.isEvent { expandedEvents.remove(block.id) }
        }
    }

    // MARK: Display

    /// Maps each event's id → its smallest containing event's id, for events fully nested
    /// inside another (start ≥ outer.start, end ≤ outer.end, strictly shorter). A nested
    /// event is hidden until its container is expanded — without this, a "9a–3p Block"
    /// next to a "1–2p Standup" inside it shows two overlapping chips that the user can't
    /// reason about.
    private func containmentMap(for blocks: [TimeBlock]) -> [String: String] {
        var map: [String: String] = [:]
        let events = blocks.filter { $0.isEvent }
        for event in events {
            var bestParent: TimeBlock? = nil
            for candidate in events where candidate.id != event.id {
                guard candidate.start <= event.start,
                      candidate.end >= event.end,
                      candidate.duration > event.duration else { continue }
                if bestParent == nil || candidate.duration < bestParent!.duration {
                    bestParent = candidate
                }
            }
            if let p = bestParent { map[event.id] = p.id }
        }
        return map
    }

    func displayBlocks(for day: DaySlots) -> [TimeBlock] {
        let parentMap = containmentMap(for: day.blocks)
        var out: [TimeBlock] = []
        for block in day.blocks {
            if case .event(let title) = block.kind {
                // Nested events are owned by their parent's expansion path: when the
                // parent is expanded, `expandedContents` is responsible for inserting
                // them (or recursively expanding them); when the parent is collapsed,
                // they shouldn't render. Either way, skip them here — without this
                // skip, a child event got appended twice (SwiftUI complained with
                // "ID … occurs multiple times within the collection").
                if parentMap[block.id] != nil { continue }
                if expandedEvents.contains(block.id) {
                    out.append(contentsOf: expandedContents(
                        for: block, title: title,
                        allBlocks: day.blocks, parentMap: parentMap
                    ))
                } else {
                    out.append(block)
                }
            } else {
                out.append(block)
            }
        }
        return out.sorted { $0.start < $1.start }
    }

    /// Sub-slots for an expanded event, with sub-slots that fall inside a child event's
    /// time range removed and the children spliced in instead. Children that are also
    /// expanded recurse, so a 9a–3p block expanded with a 1–2p standup expanded inside it
    /// produces sub-slots ▸ standup-sub-slots ▸ sub-slots in start-time order.
    private func expandedContents(
        for event: TimeBlock,
        title: String,
        allBlocks: [TimeBlock],
        parentMap: [String: String]
    ) -> [TimeBlock] {
        let children = allBlocks.filter { $0.isEvent && parentMap[$0.id] == event.id }
        let childRanges = children.map { ($0.start, $0.end) }

        var result: [TimeBlock] = []
        for slot in subSlots(for: event, title: title) {
            let overlapsChild = childRanges.contains { range in
                slot.start < range.1 && slot.end > range.0
            }
            if !overlapsChild { result.append(slot) }
        }
        for child in children {
            guard let childTitle = child.title else { result.append(child); continue }
            if expandedEvents.contains(child.id) {
                result.append(contentsOf: expandedContents(
                    for: child, title: childTitle,
                    allBlocks: allBlocks, parentMap: parentMap
                ))
            } else {
                result.append(child)
            }
        }
        return result
    }

    /// Event ids that are currently visible *because* their container is expanded — i.e.
    /// they should render with the nested-event styling (orange border on the regular
    /// event background).
    func nestedEventIDs(for day: DaySlots) -> Set<String> {
        let parentMap = containmentMap(for: day.blocks)
        var ids: Set<String> = []
        for (childID, parentID) in parentMap {
            if expandedEvents.contains(parentID) { ids.insert(childID) }
        }
        return ids
    }

    func firstSubSlotIDs(for day: DaySlots) -> Set<String> {
        var seen = Set<String>()
        var firsts = Set<String>()
        for block in displayBlocks(for: day) {
            if let pid = block.parentEventID, !seen.contains(pid) {
                firsts.insert(block.id)
                seen.insert(pid)
            }
        }
        return firsts
    }

    private func subSlots(for event: TimeBlock, title: String) -> [TimeBlock] {
        let internalDur = TimeInterval(duration * 60)
        let spacingDur = TimeInterval(displayDuration * 60)
        let snap = SlotEngine.snapMinutes(forInternal: duration)
        var slots: [TimeBlock] = []
        let cal = Calendar.current
        var cursor = SlotEngine.roundUp(event.start, toMinutes: snap, calendar: cal)
        while cursor.addingTimeInterval(internalDur) <= event.end {
            let end = cursor.addingTimeInterval(internalDur)
            slots.append(TimeBlock(
                start: cursor, end: end,
                kind: .subSlot(parentEventID: event.id, parentTitle: title)
            ))
            cursor = SlotEngine.roundUp(cursor.addingTimeInterval(spacingDur), toMinutes: snap, calendar: cal)
        }
        if slots.isEmpty {
            slots.append(TimeBlock(
                start: event.start, end: event.end,
                kind: .subSlot(parentEventID: event.id, parentTitle: title)
            ))
        }
        return slots
    }

    /// All currently-included available slots for a given day (free + included sub-slots, minus excluded free).
    func openSlots(for day: DaySlots) -> [TimeBlock] {
        displayBlocks(for: day).filter { $0.isAvailable && isIncluded($0) }
    }

    private var defaultIncludedForAvailable: Bool {
        optMode == .out
    }

    func isOutsideRecipientHours(_ block: TimeBlock) -> Bool {
        guard let id = recipientTZID, let tz = TimeZone(identifier: id) else { return false }
        if tz.identifier == TimeZone.current.identifier { return false }
        var cal = Calendar.current
        cal.timeZone = tz
        let sH = cal.component(.hour, from: block.start)
        let eH = cal.component(.hour, from: block.end)
        let eM = cal.component(.minute, from: block.end)
        if sH < 9 { return true }
        if eH > 17 { return true }
        if eH == 17 && eM > 0 { return true }
        return false
    }

    func recipientTimeString(_ date: Date) -> String {
        guard let id = recipientTZID, let tz = TimeZone(identifier: id) else { return "" }
        let f = DateFormatter()
        f.dateFormat = "h:mma"
        f.amSymbol = "a"; f.pmSymbol = "p"
        f.timeZone = tz
        return f.string(from: date).lowercased()
    }

    private func defaultIncluded(_ block: TimeBlock) -> Bool {
        guard block.isAvailable else { return false }
        if isOutsideRecipientHours(block) { return false }
        return defaultIncludedForAvailable
    }

    func isIncluded(_ block: TimeBlock) -> Bool {
        switch block.kind {
        case .free, .subSlot:
            let def = defaultIncluded(block)
            let flipped = toggled.contains(block.id)
            return def != flipped
        case .event:
            return false
        }
    }

    func handleTap(_ block: TimeBlock) {
        switch block.kind {
        case .free, .subSlot:
            if toggled.contains(block.id) { toggled.remove(block.id) } else { toggled.insert(block.id) }
        case .event:
            expandedEvents.insert(block.id)
        }
    }

    private func setIncluded(_ block: TimeBlock, _ included: Bool) {
        guard block.isAvailable else { return }
        let def = defaultIncluded(block)
        let needsFlip = (def != included)
        if needsFlip {
            toggled.insert(block.id)
        } else {
            toggled.remove(block.id)
        }
    }

    func handleLongPress(_ block: TimeBlock) {
        if let pid = block.parentEventID {
            cascadeCollapse(eventID: pid)
        }
    }

    /// Collapses an event and every event nested inside it (transitively), and clears
    /// any sub-slot toggles that were tied to those events. Without the cascade, a user
    /// who expanded "9a–3p Block" → expanded "1–2p Standup" inside, then long-pressed
    /// the outer block, would see the inner expansion stick around in stored state and
    /// flicker back if they later re-expanded the outer block.
    private func cascadeCollapse(eventID: String) {
        guard let day = days.first(where: { d in
            d.blocks.contains(where: { $0.id == eventID && $0.isEvent })
        }) else {
            expandedEvents.remove(eventID)
            toggled = toggled.filter { !$0.hasSuffix("-s:\(eventID)") }
            return
        }
        let parentMap = containmentMap(for: day.blocks)
        var ids: [String] = [eventID]
        var head = 0
        while head < ids.count {
            let cur = ids[head]; head += 1
            ids.append(contentsOf: parentMap.compactMap { $0.value == cur ? $0.key : nil })
        }
        for id in ids {
            expandedEvents.remove(id)
            // Sub-slot ids end with "-s:<eventID>" (see TimeBlock.kindKey).
            toggled = toggled.filter { !$0.hasSuffix("-s:\(id)") }
        }
    }

    // MARK: Session persistence

    private func saveSession() {
        defaults.set(Date().timeIntervalSince1970, forKey: kSessionTimestamp)
        defaults.set(Array(toggled), forKey: kSessionToggled)
        defaults.set(Array(expandedEvents), forKey: kSessionExpanded)
    }

    private func clearSession() {
        defaults.removeObject(forKey: kSessionTimestamp)
        defaults.removeObject(forKey: kSessionToggled)
        defaults.removeObject(forKey: kSessionExpanded)
    }

    private func restoreSessionIfFresh() {
        let ts = defaults.double(forKey: kSessionTimestamp)
        guard ts > 0 else { return }
        let age = Date().timeIntervalSince1970 - ts
        if age > sessionTTL {
            clearSession()
            return
        }
        if let t = defaults.array(forKey: kSessionToggled) as? [String] {
            toggled = Set(t)
        }
        if let e = defaults.array(forKey: kSessionExpanded) as? [String] {
            expandedEvents = Set(e)
        }
    }

    // MARK: Copy

    func copyToClipboard() {
        let plain = formatPlain()
        let rich = formatRich()
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(plain, forType: .string)
        if let rtf = try? rich.data(
            from: NSRange(location: 0, length: rich.length),
            documentAttributes: [.documentType: NSAttributedString.DocumentType.rtf]
        ) {
            pb.setData(rtf, forType: .rtf)
        }
        lastCopied = Date()
        saveSession()
        // Close the popover by deactivating the app
        NSApp.deactivate()
    }

    private static let dayLabelFmt: DateFormatter = {
        let f = DateFormatter(); f.dateFormat = "EEEE, MMMM d"; return f
    }()

    private var headerText: String {
        "I have availability for a \(displayDuration)-minute call on any of the following:"
    }

    /// Group contiguous slots (sequential snap-grid positions) into ranges.
    /// e.g. 10:00, 10:30, 11:00, 11:30 → 10:00–12:00 (with 30-min display duration).
    private func collapseToRanges(_ slots: [TimeBlock]) -> [FreeRange] {
        guard !slots.isEmpty else { return [] }
        let sorted = slots.sorted { $0.start < $1.start }
        let displayDur = TimeInterval(displayDuration * 60)
        let tolerance: TimeInterval = 60 // 1-minute tolerance for "contiguous"
        var ranges: [FreeRange] = []
        var currStart = sorted[0].start
        var currEnd = sorted[0].start.addingTimeInterval(displayDur)
        for slot in sorted.dropFirst() {
            if abs(slot.start.timeIntervalSince(currEnd)) <= tolerance {
                currEnd = slot.start.addingTimeInterval(displayDur)
            } else {
                ranges.append(FreeRange(start: currStart, end: currEnd))
                currStart = slot.start
                currEnd = slot.start.addingTimeInterval(displayDur)
            }
        }
        ranges.append(FreeRange(start: currStart, end: currEnd))
        return ranges
    }

    private func formatRangeInTZ(_ r: FreeRange, tz: TimeZone) -> String {
        var cal = Calendar.current
        cal.timeZone = tz
        let sH = cal.component(.hour, from: r.start)
        let sM = cal.component(.minute, from: r.start)
        let eH = cal.component(.hour, from: r.end)
        let eM = cal.component(.minute, from: r.end)
        let samePeriod = (sH < 12) == (eH < 12)
        let s = formatHM(hour: sH, minute: sM, includePeriod: !samePeriod)
        let e = formatHM(hour: eH, minute: eM, includePeriod: true)
        return "\(s)\u{2013}\(e)"
    }

    private func formatRangesInTZ(_ ranges: [FreeRange], tz: TimeZone) -> String {
        let parts = ranges.map { formatRangeInTZ($0, tz: tz) }
        switch parts.count {
        case 0: return ""
        case 1: return parts[0]
        case 2: return "\(parts[0]) or \(parts[1])"
        default:
            let head = parts.dropLast().joined(separator: ", ")
            return "\(head), or \(parts.last!)"
        }
    }

    var fantasticalURLForCurrentDuration: String {
        let raw: String
        switch duration {
        case 25: raw = fantasticalURL25
        case 40: raw = fantasticalURL40
        default: raw = fantasticalURL55
        }
        return raw.trimmingCharacters(in: .whitespaces)
    }

    private func formatPlain() -> String {
        var lines: [String] = [headerText, ""]
        var any = false
        let localTZ = TimeZone.current
        let recipientTZ: TimeZone? = {
            guard let id = recipientTZID, let tz = TimeZone(identifier: id),
                  tz.identifier != localTZ.identifier else { return nil }
            return tz
        }()
        let recipientAbbr = recipientTZ?.abbreviation() ?? recipientTZ?.identifier ?? ""
        for day in days {
            let slots = openSlots(for: day)
            let ranges = collapseToRanges(slots)
            guard !ranges.isEmpty else { continue }
            if any { lines.append("") }  // blank line between days
            any = true
            let label = Self.dayLabelFmt.string(from: day.date)
            lines.append("\(label):")
            lines.append("\(localTZAbbrev): \(formatRangesInTZ(ranges, tz: localTZ))")
            if let rtz = recipientTZ {
                lines.append("\(recipientAbbr): \(formatRangesInTZ(ranges, tz: rtz))")
            }
        }
        if !any { lines.append("(no openings found)") }
        if includeFantasticalLink {
            let url = fantasticalURLForCurrentDuration
            if !url.isEmpty {
                lines.append("")
                lines.append("Or grab a time directly: \(url)")
            }
        }
        return lines.joined(separator: "\n")
    }

    private func formatRich() -> NSAttributedString {
        let body = NSMutableAttributedString()
        let base = NSFont.systemFont(ofSize: 13)
        let bold = NSFont.boldSystemFont(ofSize: 13)

        let para = NSMutableParagraphStyle()
        para.paragraphSpacing = 0
        para.paragraphSpacingBefore = 0
        para.lineSpacing = 0

        let baseAttrs: [NSAttributedString.Key: Any] = [.font: base, .paragraphStyle: para]
        let boldAttrs: [NSAttributedString.Key: Any] = [.font: bold, .paragraphStyle: para]
        let mutedAttrs: [NSAttributedString.Key: Any] = [
            .font: base, .paragraphStyle: para, .foregroundColor: NSColor.secondaryLabelColor
        ]

        body.append(NSAttributedString(string: "I have availability for a ", attributes: baseAttrs))
        body.append(NSAttributedString(string: "\(displayDuration)-minute call", attributes: boldAttrs))
        body.append(NSAttributedString(string: " on any of the following:\n\n", attributes: baseAttrs))

        let localTZ = TimeZone.current
        let recipientTZ: TimeZone? = {
            guard let id = recipientTZID, let tz = TimeZone(identifier: id),
                  tz.identifier != localTZ.identifier else { return nil }
            return tz
        }()
        let recipientAbbr = recipientTZ?.abbreviation() ?? recipientTZ?.identifier ?? ""

        var any = false
        for day in days {
            let slots = openSlots(for: day)
            let ranges = collapseToRanges(slots)
            guard !ranges.isEmpty else { continue }
            if any {
                body.append(NSAttributedString(string: "\n", attributes: baseAttrs))
            }
            any = true
            let label = Self.dayLabelFmt.string(from: day.date)
            body.append(NSAttributedString(string: "\(label):\n", attributes: boldAttrs))
            body.append(NSAttributedString(string: "\(localTZAbbrev): ", attributes: mutedAttrs))
            body.append(NSAttributedString(
                string: "\(formatRangesInTZ(ranges, tz: localTZ))\n", attributes: baseAttrs
            ))
            if let rtz = recipientTZ {
                body.append(NSAttributedString(string: "\(recipientAbbr): ", attributes: mutedAttrs))
                body.append(NSAttributedString(
                    string: "\(formatRangesInTZ(ranges, tz: rtz))\n", attributes: baseAttrs
                ))
            }
        }
        if !any {
            body.append(NSAttributedString(string: "(no openings found)", attributes: mutedAttrs))
        }
        if includeFantasticalLink {
            let url = fantasticalURLForCurrentDuration
            if !url.isEmpty {
                body.append(NSAttributedString(string: "\nOr grab a time directly: ", attributes: baseAttrs))
                let linkAttrs: [NSAttributedString.Key: Any] = [
                    .font: base,
                    .paragraphStyle: para,
                    .link: URL(string: url) as Any,
                    .foregroundColor: NSColor.linkColor
                ]
                body.append(NSAttributedString(string: url, attributes: linkAttrs))
            }
        }
        return body
    }

    private func formatHM(hour: Int, minute: Int, includePeriod: Bool) -> String {
        let h12 = ((hour + 11) % 12) + 1
        let period = hour >= 12 ? "pm" : "am"
        let mm = minute == 0 ? "" : String(format: ":%02d", minute)
        return "\(h12)\(mm)\(includePeriod ? period : "")"
    }
}
