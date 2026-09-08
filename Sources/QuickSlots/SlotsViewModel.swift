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
    case shortcuts
}

/// A restorable point in the user's selection. Only the two sets that clicking can
/// change — everything else (duration, day count, window) regenerates `days` and
/// therefore invalidates block ids, which is why those clear the undo stack instead of
/// pushing onto it.
struct SelectionSnapshot: Equatable {
    let toggled: Set<String>
    let expandedEvents: Set<String>
}

/// Shape of the copied message. Expanded gives each day its own block (the original
/// format); compact puts each day on one line, which stops a ten-day spread from filling
/// a whole screen.
enum CopyLayout: String, CaseIterable, Identifiable {
    case expanded
    case compact
    var id: String { rawValue }
    var label: String {
        switch self {
        case .expanded: return "Expanded"
        case .compact: return "Compact"
        }
    }
}

/// Length of the date label in copied output. Independent of layout, so a compact
/// spread can still carry full dates and vice versa.
enum CopyDateStyle: String, CaseIterable, Identifiable {
    case long
    case medium
    case short
    var id: String { rawValue }

    /// Shown in the picker — the format itself is the clearest possible label.
    var sample: String {
        switch self {
        case .long: return "Wednesday, September 9"
        case .medium: return "Wed, Sep 9"
        case .short: return "Wed 9/9"
        }
    }
    var dateFormat: String {
        switch self {
        case .long: return "EEEE, MMMM d"
        case .medium: return "EEE, MMM d"
        case .short: return "EEE M/d"
        }
    }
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

/// Core state, persistence wiring, and derived layout metrics.
///
/// Behavior lives in feature-scoped extensions in sibling files:
/// `+Calendar` (EventKit access, recompute), `+Display` (block layout, inclusion
/// rules, day actions), `+Copy` (clipboard formatting), `+Session` (15-min session
/// restore). Members those extensions touch are internal rather than `private`,
/// since Swift's `private` doesn't cross file boundaries.
@MainActor
final class SlotsViewModel: ObservableObject {
    /// True only during init — used to suppress @Published didSet side effects while loading
    /// persisted values (otherwise loading a stored optMode would wipe the saved session, etc.)
    var initializing = true

    /// Guards against overlapping `bootstrap()` calls. Lives here rather than in the
    /// `+Calendar` extension because Swift extensions can't add stored properties.
    var bootstrapInFlight = false

    /// Undo/redo history for selection changes, oldest first. Published so the ⌘Z and
    /// ⇧⌘Z buttons can disable themselves when their stack is empty. See
    /// `SlotsViewModel+Undo`.
    @Published var undoStack: [SelectionSnapshot] = []
    @Published var redoStack: [SelectionSnapshot] = []
    let maxUndoDepth = 50

    /// Day ids (see `DaySlots.id`) whose "all" button has been clicked once and is now
    /// offering to override busy time. Tracked explicitly rather than inferred from the
    /// selection: in opt-out mode every free slot starts included, so there's no state
    /// difference between "untouched" and "took all the open time" to read off.
    @Published var armedOverrideDays: Set<TimeInterval> = []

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
            // Snapshots taken under the old mode would restore toggles whose meaning has
            // since inverted, so the history can't survive the switch.
            clearUndo()
            armedOverrideDays.removeAll()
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
    /// Defaults chosen so a fresh install produces byte-identical output to before these
    /// settings existed.
    @Published var copyLayout: CopyLayout = .expanded {
        didSet {
            guard !initializing else { return }
            defaults.set(copyLayout.rawValue, forKey: kCopyLayout)
        }
    }
    @Published var copyDateStyle: CopyDateStyle = .long {
        didSet {
            guard !initializing else { return }
            defaults.set(copyDateStyle.rawValue, forKey: kCopyDateStyle)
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

    // MARK: Availability window

    /// First hour of the day QuickSlots will offer, 0–23. Slots never start before this.
    @Published var windowStartHour: Int = 9 {
        didSet {
            guard !initializing else { return }
            // Keep the window non-empty; nudge the end hour along if the user crosses it.
            if windowEndHour <= windowStartHour {
                windowEndHour = min(23, windowStartHour + 1)
            }
            defaults.set(windowStartHour, forKey: kWindowStart)
            recompute()
        }
    }
    /// Last hour of the day, 1–23. A slot must *end* by this hour.
    @Published var windowEndHour: Int = 17 {
        didSet {
            guard !initializing else { return }
            if windowEndHour <= windowStartHour {
                windowStartHour = max(0, windowEndHour - 1)
            }
            defaults.set(windowEndHour, forKey: kWindowEnd)
            recompute()
        }
    }
    /// When false (default) Saturday and Sunday are skipped entirely when picking the
    /// next `dayCount` days.
    @Published var includeWeekends: Bool = false {
        didSet {
            guard !initializing else { return }
            defaults.set(includeWeekends, forKey: kIncludeWeekends)
            recompute()
        }
    }
    /// Pin every slot to a grid anchored at `windowStartHour`, so a day reads
    /// 9:00 / 10:00 / 11:00 regardless of when meetings end. Off packs slots in tighter
    /// but lets each free range set its own phase — the cause of days that mix :00 and
    /// :30 starts.
    @Published var alignSlotsToGrid: Bool = true {
        didSet {
            guard !initializing else { return }
            defaults.set(alignSlotsToGrid, forKey: kAlignSlots)
            recompute()
        }
    }

    /// Visual cell metrics. These mirror the values in `BlockChip` so width calculations
    /// in this file produce the exact width the FlowLayout will pack into.
    static let cellWidthBase: CGFloat = 78
    static let cellSpacingBase: CGFloat = 5
    static let blocksContentHorizontalPadding: CGFloat = 24  // 12pt each side

    /// Width the vertical scroll bar steals from the blocks list once the content
    /// overflows and `ViewThatFits` switches to the scrolling branch.
    ///
    /// Zero under overlay scroll bars (they float above content and take no layout
    /// width). Under the "Always" setting they're inline, and without this allowance the
    /// grid loses a whole column the moment the list starts scrolling — the user asked
    /// for N columns, so N columns has to survive the scroll bar appearing.
    static var scrollbarAllowance: CGFloat {
        guard NSScroller.preferredScrollerStyle == .legacy else { return 0 }
        return NSScroller.scrollerWidth(for: .regular, scrollerStyle: .legacy)
    }

    /// Derived from `columns` and `density`. SwiftUI re-reads this on every published
    /// change to either, so the panel naturally resnaps to the new width.
    var windowWidth: Double {
        let cw = Self.cellWidthBase * CGFloat(density)
        let sp = Self.cellSpacingBase * CGFloat(density)
        let inner = CGFloat(columns) * cw + CGFloat(max(0, columns - 1)) * sp
        return Double(inner + Self.blocksContentHorizontalPadding + Self.scrollbarAllowance)
    }

    let calendar = CalendarService()
    let defaults = UserDefaults.standard
    let kEnabledCalIDs = "enabledCalendarIDs"
    let kOnboarded = "hasCompletedOnboarding"
    let kDayCount = "dayCount"
    let kSessionTimestamp = "sessionTimestamp"
    let kSessionToggled = "sessionToggled"
    let kSessionExpanded = "sessionExpanded"
    let kFanURL25 = "fantasticalURL25"
    let kFanURL40 = "fantasticalURL40"
    let kFanURL55 = "fantasticalURL55"
    let kOptMode = "optMode"
    let kRecipientTZ = "recipientTZID"
    let kFavoriteTZIDs = "favoriteTZIDs"
    let kDensity = "density"
    let kColumns = "columns"
    let kWindowStart = "windowStartHour"
    let kWindowEnd = "windowEndHour"
    let kIncludeWeekends = "includeWeekends"
    let kAlignSlots = "alignSlotsToGrid"
    let kCopyLayout = "copyLayout"
    let kCopyDateStyle = "copyDateStyle"
    let sessionTTL: TimeInterval = 15 * 60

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
        // Window hours are only restored as a pair — a half-written pair (start past end)
        // would produce zero slots on every day with no obvious cause.
        let storedStart = defaults.object(forKey: kWindowStart) as? Int
        let storedEnd = defaults.object(forKey: kWindowEnd) as? Int
        if let s = storedStart, let e = storedEnd, (0...22).contains(s), (1...23).contains(e), s < e {
            windowStartHour = s
            windowEndHour = e
        }
        includeWeekends = defaults.bool(forKey: kIncludeWeekends)
        // Defaults to true, so absence of the key must not read as false.
        if defaults.object(forKey: kAlignSlots) != nil {
            alignSlotsToGrid = defaults.bool(forKey: kAlignSlots)
        }
        if let raw = defaults.string(forKey: kCopyLayout), let v = CopyLayout(rawValue: raw) {
            copyLayout = v
        }
        if let raw = defaults.string(forKey: kCopyDateStyle), let v = CopyDateStyle(rawValue: raw) {
            copyDateStyle = v
        }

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

        // With the scroll-bar setting on "Automatic" (the macOS default), connecting or
        // disconnecting a mouse flips between overlay and inline scroll bars — which
        // changes `scrollbarAllowance` and therefore the panel width. `windowWidth` isn't
        // @Published, so nudge SwiftUI to re-read it and refit the panel.
        NotificationCenter.default.addObserver(
            forName: NSScroller.preferredScrollerStyleDidChangeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            guard let self else { return }
            self.objectWillChange.send()
            self.postResizeRequest()
        }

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

    /// Tells AppDelegate to refit the panel after SwiftUI re-renders. Called from any
    /// @Published change that affects the popover's intrinsic size.
    func postResizeRequest() {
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
        windowStartHour = 9
        windowEndHour = 17
        includeWeekends = false
        alignSlotsToGrid = true
        copyLayout = .expanded
        copyDateStyle = .long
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

    /// Human-readable summary of the availability window, e.g. "9a–5p · weekdays".
    var windowSummary: String {
        let s = Self.hourLabel(windowStartHour)
        let e = Self.hourLabel(windowEndHour)
        return "\(s)–\(e) · \(includeWeekends ? "all days" : "weekdays")"
    }

    static func hourLabel(_ hour: Int) -> String {
        let h12 = ((hour + 11) % 12) + 1
        return "\(h12)\(hour >= 12 ? "p" : "a")"
    }
}
