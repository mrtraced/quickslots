import AppKit
import SwiftUI

struct ContentView: View {
    @StateObject private var vm = SlotsViewModel()

    var body: some View {
        ZStack {
            switch vm.screen {
            case .welcome:
                WelcomeView(vm: vm)
                    .transition(.opacity.combined(with: .scale(scale: 0.97)))
            case .access:
                accessPrompt
                    .transition(.opacity.combined(with: .scale(scale: 0.97)))
            case .onboardingCalendars:
                CalendarPickerView(vm: vm, isOnboarding: true)
                    .transition(.opacity)
            case .settings:
                CalendarPickerView(vm: vm, isOnboarding: false)
                    .transition(.opacity)
            case .main:
                mainView
                    // Force a clean re-render when days populate. Without this, the first
                    // post-access-grant recompute updates @Published days but the popover
                    // subtree doesn't always re-evaluate — the user sees "Loading…" until
                    // they round-trip through Settings, which toggles `screen` and rebuilds
                    // the subtree. Bumping `dataVersion` here matches that effect.
                    .id(vm.dataVersion)
                    .transition(.opacity)
            }
        }
        // Short enough that gear → settings doesn't feel laggy, long enough to read as
        // a transition rather than a snap.
        .animation(.easeInOut(duration: 0.10), value: vm.screen)
        .frame(width: vm.windowWidth)
        // The panel's native contentView is an NSVisualEffectView (set up in
        // QuickSlotsApp), which paints the live blur ("liquid glass") behind everything.
        // We just need a thin border on top here for definition. Clear background lets
        // the visual effect show through.
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(Color.white.opacity(0.10), lineWidth: 0.5)
        )
        .task { await vm.bootstrap() }
    }

    private var mainView: some View {
        VStack(spacing: 0) {
            mainHeader
            Divider()
            blocksList
            Divider()
            footer
        }
    }

    private var mainHeader: some View {
        VStack(spacing: 8) {
            HStack {
                Text("QuickSlots")
                    .font(.system(size: 12, weight: .semibold, design: .monospaced))
                    .foregroundStyle(.secondary)
                Spacer()
                Button(action: vm.refresh) {
                    Image(systemName: "arrow.clockwise")
                        .font(.system(size: 11))
                }
                .buttonStyle(.plain)
                .focusable(false)
                .keyboardShortcut("r", modifiers: [.command])
                .help("Refresh & reset toggles (⌘R)")
                Button(action: vm.openSettings) {
                    Image(systemName: "gearshape")
                        .font(.system(size: 12))
                }
                .buttonStyle(.plain)
                .focusable(false)
                .keyboardShortcut(",", modifiers: [.command])
                .help("Calendar settings (⌘,)")
            }
            SegmentedTabs(
                options: [25, 40, 55],
                labelFor: { "\(SlotsViewModel.displayDuration(for: $0))" },
                selection: $vm.duration,
                hotkey: { i in
                    if i == 0 { return KeyEquivalent("1") }
                    if i == 1 { return KeyEquivalent("2") }
                    return KeyEquivalent("3")
                }
            )
            SegmentedTabs(
                options: Array(3...10),
                labelFor: { "\($0)" },
                selection: $vm.dayCount,
                hotkey: { _ in nil }
            )
            HStack {
                Text("days  ·  \(vm.dateRangeLabel)")
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundStyle(.tertiary)
                Spacer()
            }
        }
        .padding(.horizontal, 12)
        .padding(.top, 10)
        .padding(.bottom, 8)
    }

    private var accessPrompt: some View {
        VStack(spacing: 10) {
            Image(systemName: "calendar.badge.exclamationmark")
                .font(.system(size: 22))
                .foregroundStyle(.secondary)
            Text("Calendar access required")
                .font(.system(size: 12, weight: .medium))
            Text("Grant full access in System Settings → Privacy → Calendars.")
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
            HStack {
                Button("Request") { Task { await vm.requestAccess() } }
                Button("Open Settings") {
                    if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Calendars") {
                        NSWorkspace.shared.open(url)
                    }
                }
            }
        }
        .padding(16)
    }

    @ViewBuilder
    private var blocksList: some View {
        if vm.days.isEmpty || allDaysEmpty {
            VStack(spacing: 8) {
                ProgressView()
                    .controlSize(.small)
                Text("Loading calendars…")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                Button("Reload") {
                    vm.ensurePopulated()
                    Task { await vm.bootstrap() }
                }
                .buttonStyle(.borderless)
                .font(.system(size: 11))
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 24)
        } else {
            ViewThatFits(in: .vertical) {
                blocksContent
                ScrollView(.vertical, showsIndicators: true) {
                    blocksContent
                }
            }
            .frame(maxHeight: maxBlocksHeight)
        }
    }

    private var allDaysEmpty: Bool {
        !vm.days.isEmpty && vm.days.allSatisfy { vm.displayBlocks(for: $0).isEmpty }
    }

    private var blocksContent: some View {
        VStack(alignment: .leading, spacing: 12) {
            ForEach(vm.days) { day in
                DayRow(day: day, vm: vm)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var maxBlocksHeight: CGFloat {
        let screen = NSScreen.main?.visibleFrame.height ?? 800
        // Cap natural content height so the popover requests at most ~80% of the screen
        // (minus header+footer chrome). ViewThatFits gives us natural content height —
        // the panel grows to match — and only when content would exceed this cap does
        // ScrollView take over. The user can still drag the panel taller than this.
        return max(300, screen * 0.80 - 160)
    }

    private var footer: some View {
        HStack(spacing: 6) {
            Text(vm.localTZAbbrev)
                .font(.system(size: 10, design: .monospaced))
                .foregroundStyle(.tertiary)
            Image(systemName: "arrow.right")
                .font(.system(size: 8))
                .foregroundStyle(.tertiary)
            RecipientTZMenu(vm: vm)
            Spacer()
            if let copied = vm.lastCopied, Date().timeIntervalSince(copied) < 2.5 {
                Text("copied")
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
                    .transition(.opacity)
            }
            if !vm.fantasticalURLForCurrentDuration.isEmpty {
                Toggle(isOn: $vm.includeFantasticalLink) {
                    Text("link")
                        .font(.system(size: 10, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                }
                .toggleStyle(.checkbox)
                .controlSize(.small)
                .fixedSize()
                .help("Append the Fantastical booking link below the times")
            }
            Button("Copy") { vm.copyToClipboard() }
                .keyboardShortcut("c", modifiers: [.command])
            Button("Quit") { NSApp.terminate(nil) }
                .buttonStyle(.borderless)
                .foregroundStyle(.secondary)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
    }
}

struct RecipientTZMenu: View {
    @ObservedObject var vm: SlotsViewModel

    var body: some View {
        Menu {
            if vm.recipientTZID != nil {
                Button {
                    vm.recipientTZID = nil
                } label: {
                    Label("Same as me", systemImage: "arrow.uturn.backward")
                }
                Divider()
            }
            if !vm.favoriteTZIDs.isEmpty {
                Section("Favorites") {
                    ForEach(vm.favoriteTZIDs, id: \.self) { id in
                        Button(SlotsViewModel.tzShortName(forID: id)) {
                            vm.recipientTZID = id
                        }
                    }
                }
            }
            Section("Common") {
                Menu("US") {
                    tzButton("America/Los_Angeles")
                    tzButton("America/Denver")
                    tzButton("America/Chicago")
                    tzButton("America/New_York")
                }
                Menu("Europe") {
                    tzButton("Europe/London")
                    tzButton("Europe/Berlin")
                    tzButton("Europe/Paris")
                    tzButton("Europe/Madrid")
                }
                Menu("Asia · Pacific") {
                    tzButton("Asia/Tokyo")
                    tzButton("Asia/Singapore")
                    tzButton("Asia/Kolkata")
                    tzButton("Australia/Sydney")
                }
                Menu("UTC") {
                    tzButton("UTC")
                }
            }
        } label: {
            HStack(spacing: 3) {
                Text(vm.recipientTZAbbrev)
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundStyle(vm.recipientIsDifferentFromLocal ? .primary : .tertiary)
                Image(systemName: "chevron.down")
                    .font(.system(size: 7))
                    .foregroundStyle(.tertiary)
            }
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
        .help("Recipient timezone")
    }

    private func tzButton(_ id: String) -> some View {
        Button(SlotsViewModel.tzShortName(forID: id)) {
            vm.recipientTZID = id
        }
    }
}

struct SegmentedTabs<T: Hashable>: View {
    let options: [T]
    let labelFor: (T) -> String
    @Binding var selection: T
    let hotkey: (Int) -> KeyEquivalent?

    var body: some View {
        HStack(spacing: 0) {
            ForEach(Array(options.enumerated()), id: \.offset) { idx, opt in
                Button(action: { selection = opt }) {
                    Text(labelFor(opt))
                        .font(.system(size: 11, weight: .medium, design: .monospaced))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 5)
                        .background(
                            RoundedRectangle(cornerRadius: 5)
                                .fill(selection == opt ? Color.accentColor.opacity(0.85) : Color.clear)
                        )
                        .foregroundStyle(selection == opt ? Color.white : Color.primary)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .if(hotkey(idx) != nil) { v in
                    v.keyboardShortcut(hotkey(idx)!, modifiers: [])
                }
            }
        }
        .padding(2)
        .background(
            RoundedRectangle(cornerRadius: 7)
                .fill(Color.secondary.opacity(0.12))
        )
    }
}

struct DayRow: View {
    let day: DaySlots
    @ObservedObject var vm: SlotsViewModel

    private static let dayFmt: DateFormatter = {
        let f = DateFormatter(); f.dateFormat = "EEE MMM d"; return f
    }()

    var body: some View {
        let blocks = vm.displayBlocks(for: day)
        let firstSubs = vm.firstSubSlotIDs(for: day)
        let nestedIDs = vm.nestedEventIDs(for: day)
        VStack(alignment: .leading, spacing: 6) {
            Text(Self.dayFmt.string(from: day.date).uppercased())
                .font(.system(size: 10, weight: .semibold, design: .monospaced))
                .foregroundStyle(.secondary)
                .contentShape(Rectangle())
                .contextMenu {
                    Button {
                        vm.includeAll(in: day)
                    } label: {
                        Label("Include all", systemImage: "checkmark.circle")
                    }
                    Button {
                        vm.excludeAll(in: day)
                    } label: {
                        Label("Exclude all", systemImage: "xmark.circle")
                    }
                    Divider()
                    Button {
                        vm.revertDay(day)
                    } label: {
                        Label("Revert to original", systemImage: "arrow.uturn.backward")
                    }
                }

            if blocks.isEmpty {
                Text("no blocks")
                    .font(.system(size: 11))
                    .foregroundStyle(.tertiary)
            } else {
                // Inter-chip spacing must equal the gap absorbed inside multi-cell chips
                // so single-cell rows above/below a multi-cell event keep the grid aligned.
                FlowLayout(spacing: BlockChip.baseCellSpacing * CGFloat(vm.density)) {
                    ForEach(blocks) { block in
                        BlockChip(
                            block: block,
                            vm: vm,
                            slotDuration: vm.duration,
                            isFirstSubOfParent: firstSubs.contains(block.id),
                            isNestedEvent: nestedIDs.contains(block.id)
                        )
                    }
                }
            }
        }
    }
}

struct BlockChip: View {
    let block: TimeBlock
    @ObservedObject var vm: SlotsViewModel
    let slotDuration: Int
    let isFirstSubOfParent: Bool
    /// True when this is a regular event chip that's only visible because a containing
    /// event was expanded. Renders with the same fill as a regular event but with an
    /// orange border so the user can tell it was uncovered, not original.
    let isNestedEvent: Bool

    static let baseCellWidth: CGFloat = 78
    static let baseCellSpacing: CGFloat = 5
    static let baseChipHeight: CGFloat = 30

    private var density: CGFloat { CGFloat(vm.density) }

    /// Cell count: 1 for free/sub-slots (which are themselves a single grid step), or
    /// the rounded number of display-duration steps the block spans for events. A 60-min
    /// event in a 30-min display grid → 2 cells. Capped at `vm.columns` so an event chip
    /// never exceeds a single row's width — without this cap, a long meeting (e.g., 8h
    /// in a 30-min grid = 16 cells ≈ 1300pt) reports a width larger than the panel and
    /// AppKit's auto-layout solver recursively thrashes resolving the conflict, blowing
    /// the stack.
    private var cells: Int {
        switch block.kind {
        case .free, .subSlot: return 1
        case .event:
            let stepMins = Double(SlotEngine.displayDuration(forInternal: slotDuration))
            guard stepMins > 0 else { return 1 }
            let blockMins = block.duration / 60.0
            let raw = max(1, Int((blockMins / stepMins).rounded()))
            return min(raw, max(1, vm.columns))
        }
    }

    private var width: CGFloat {
        let cellW = Self.baseCellWidth * density
        let gap = Self.baseCellSpacing * density
        return cellW * CGFloat(cells) + gap * CGFloat(max(0, cells - 1))
    }
    private var chipHeight: CGFloat { Self.baseChipHeight * density }
    private var timeFontSize: CGFloat { 11 * density }
    private var titleFontSize: CGFloat { 9 * density }

    private static let timeFmt: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "h:mma"
        f.amSymbol = "a"
        f.pmSymbol = "p"
        return f
    }()

    var body: some View {
        let included = vm.isIncluded(block)
        let strike = strikethrough(included: included)
        let outsideRecipient = vm.isOutsideRecipientHours(block)
        ZStack(alignment: .topTrailing) {
            Button(action: { vm.handleTap(block) }) {
                VStack(spacing: 0) {
                    Text(Self.timeFmt.string(from: block.start).lowercased())
                        .font(.system(size: timeFontSize, weight: .medium, design: .monospaced))
                        .strikethrough(strike, color: .secondary)
                        .frame(maxWidth: .infinity)
                    Text(block.title ?? " ")
                        .font(.system(size: titleFontSize))
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .strikethrough(strike, color: .secondary)
                        .frame(maxWidth: .infinity)
                        .foregroundStyle(secondaryColor)
                }
                // Padding goes INSIDE the fixed frame so the chip's external size is
                // exactly `width × chipHeight`. Putting it outside the frame inflated each
                // chip by 8pt × density on the horizontal axis, which (a) drifted the
                // grid out of alignment whenever a multi-cell event sat in a row and
                // (b) made columns=4 only fit 3 chips.
                .padding(.horizontal, 4 * density)
                .padding(.vertical, 3 * density)
                .frame(width: width, height: chipHeight)
                .background {
                    ZStack {
                        RoundedRectangle(cornerRadius: 5)
                            .fill(.regularMaterial)
                            .opacity(0.6)
                        RoundedRectangle(cornerRadius: 5)
                            .fill(backgroundColor(included: included))
                        if outsideRecipient {
                            HatchPattern()
                                .clipShape(RoundedRectangle(cornerRadius: 5))
                                .opacity(0.55)
                        }
                    }
                }
                .overlay(
                    RoundedRectangle(cornerRadius: 5)
                        .stroke(strokeColor(included: included), lineWidth: strokeWidth)
                )
                .foregroundStyle(foregroundColor(included: included))
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if block.isSubSlot && isFirstSubOfParent {
                Button(action: { vm.handleLongPress(block) }) {
                    Image(systemName: "arrow.uturn.backward")
                        .font(.system(size: 7 * density, weight: .bold))
                        .foregroundStyle(Color.orange)
                        .frame(width: 14 * density, height: 14 * density)
                        .background(
                            Circle().fill(.regularMaterial)
                        )
                        .overlay(
                            Circle().stroke(Color.orange.opacity(0.5), lineWidth: 0.5)
                        )
                }
                .buttonStyle(.plain)
                .padding(2 * density)
                .help("Restore event (collapses all sub-slots)")
            }
        }
        .if(block.isSubSlot) { v in
            v.onLongPressGesture(minimumDuration: 0.45) { vm.handleLongPress(block) }
                .contextMenu {
                    Button {
                        vm.handleLongPress(block)
                    } label: {
                        Label("Restore as event", systemImage: "arrow.uturn.backward")
                    }
                }
        }
        .help(helpText(included: included))
    }

    private var secondaryColor: Color {
        if block.isSubSlot { return Color.orange.opacity(0.85) }
        return .secondary
    }

    private func backgroundColor(included: Bool) -> Color {
        if block.isSubSlot {
            return included ? Color.orange.opacity(0.20) : Color.secondary.opacity(0.10)
        }
        if block.isFree {
            return included ? Color.accentColor.opacity(0.20) : Color.secondary.opacity(0.10)
        }
        return Color.secondary.opacity(0.08)
    }

    private func strokeColor(included: Bool) -> Color {
        if block.isSubSlot {
            return included ? Color.orange.opacity(0.55) : Color.orange.opacity(0.30)
        }
        if isNestedEvent {
            return Color.orange.opacity(0.55)
        }
        return .clear
    }

    private var strokeWidth: CGFloat {
        // Thicker on nested events for visibility — they share the regular event fill.
        isNestedEvent ? 1.0 : 0.5
    }

    private func foregroundColor(included: Bool) -> Color {
        if block.isAvailable && !included { return .secondary }
        return .primary
    }

    private func strikethrough(included: Bool) -> Bool {
        block.isAvailable && !included
    }

    private func helpText(included: Bool) -> String {
        var pieces: [String] = []
        if vm.isOutsideRecipientHours(block) {
            let t = vm.recipientTimeString(block.start)
            pieces.append("This is \(t) for them — outside their 9–5.")
        }
        switch block.kind {
        case .free:
            pieces.append(included ? "Click to exclude this opening." : "Click to include this opening.")
        case .event(let t):
            pieces.append("“\(t)” — busy. Click to expand into available slots.")
        case .subSlot(_, let t):
            pieces.append(included
                ? "Available (overridden from “\(t)”). Click to exclude. Long-press to restore."
                : "Excluded (was “\(t)”). Click to include. Long-press to restore.")
        }
        return pieces.joined(separator: " ")
    }
}

struct CalendarPickerView: View {
    @ObservedObject var vm: SlotsViewModel
    let isOnboarding: Bool
    /// Settings sections that are infrequently edited collapse by default to keep the
    /// scroll height manageable on smaller displays. State is per-session.
    @State private var calendarsExpanded = false
    @State private var fantasticalExpanded = false

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                if !isOnboarding {
                    Button(action: vm.closeSettings) {
                        Image(systemName: "chevron.left")
                            .font(.system(size: 12, weight: .semibold))
                    }
                    .buttonStyle(.borderless)
                }
                Text(isOnboarding ? "Choose calendars" : "Settings")
                    .font(.system(size: 12, weight: .semibold, design: .monospaced))
                    .foregroundStyle(.secondary)
                Spacer()
            }
            .padding(.horizontal, 12)
            .padding(.top, 10)
            .padding(.bottom, 8)

            if isOnboarding {
                Text("QuickSlots checks these for busy time. Change anytime in settings.")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 12)
                    .padding(.bottom, 8)
                    .multilineTextAlignment(.leading)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }

            Divider()

            // Sections that may exceed the 80%-screen height cap go inside a scrollable
            // wrapper. ViewThatFits picks the natural (non-scrolling) layout when content
            // fits; otherwise the ScrollView takes over so the Save button below stays
            // reachable.
            ViewThatFits(in: .vertical) {
                sectionsContent
                ScrollView(.vertical, showsIndicators: true) { sectionsContent }
            }
            .frame(maxHeight: maxSectionsHeight)
            .onChange(of: calendarsExpanded) { _, _ in
                NotificationCenter.default.post(name: .qsContentSizeMayHaveChanged, object: nil)
            }
            .onChange(of: fantasticalExpanded) { _, _ in
                NotificationCenter.default.post(name: .qsContentSizeMayHaveChanged, object: nil)
            }

            Divider()

            HStack {
                Spacer()
                Button(isOnboarding ? "Done" : "Save") {
                    if isOnboarding { vm.finishOnboarding() } else { vm.closeSettings() }
                }
                .keyboardShortcut(.return, modifiers: [])
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
        }
    }

    private var calendarList: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(vm.groupedCalendars, id: \.source) { group in
                VStack(alignment: .leading, spacing: 4) {
                    Text(group.source.uppercased())
                        .font(.system(size: 10, weight: .semibold, design: .monospaced))
                        .foregroundStyle(.tertiary)
                    ForEach(group.items) { cal in
                        CalendarRow(
                            cal: cal,
                            enabled: vm.enabledCalendarIDs.contains(cal.id),
                            onToggle: { vm.setCalendarEnabled(cal, enabled: $0) }
                        )
                    }
                }
            }
        }
    }

    /// All settings sections in display order. Wrapped by the body in a ViewThatFits +
    /// ScrollView so it can grow naturally up to ~80% of screen, then scroll.
    @ViewBuilder
    private var sectionsContent: some View {
        VStack(alignment: .leading, spacing: 14) {
            if !isOnboarding {
                VStack(alignment: .leading, spacing: 6) {
                    Text("DEFAULT BEHAVIOR")
                        .font(.system(size: 10, weight: .semibold, design: .monospaced))
                        .foregroundStyle(.tertiary)
                    Picker("", selection: $vm.optMode) {
                        ForEach(OptMode.allCases) { mode in
                            Text(mode.label).tag(mode)
                        }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    Text(vm.optMode.blurb)
                        .font(.system(size: 10))
                        .foregroundStyle(.secondary)
                }
                Divider()
            }

            if isOnboarding {
                calendarList
            } else {
                DisclosureGroup(isExpanded: $calendarsExpanded) {
                    calendarList.padding(.top, 6)
                } label: {
                    Text("CALENDARS · \(vm.enabledCalendarIDs.count) selected")
                        .font(.system(size: 10, weight: .semibold, design: .monospaced))
                        .foregroundStyle(.tertiary)
                }
            }

            if !isOnboarding {
                Divider()
                VStack(alignment: .leading, spacing: 6) {
                    Text("FAVORITE RECIPIENT TIMEZONES")
                        .font(.system(size: 10, weight: .semibold, design: .monospaced))
                        .foregroundStyle(.tertiary)
                    Text("Shown at the top of the recipient TZ menu.")
                        .font(.system(size: 10))
                        .foregroundStyle(.secondary)
                    FavoriteTZList(vm: vm)
                }

                Divider()
                DisclosureGroup(isExpanded: $fantasticalExpanded) {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("Optional. Appended to copy as a fallback booking link.")
                            .font(.system(size: 10))
                            .foregroundStyle(.secondary)
                        FantasticalRow(label: "25-min", text: $vm.fantasticalURL25)
                        FantasticalRow(label: "40-min", text: $vm.fantasticalURL40)
                        FantasticalRow(label: "55-min", text: $vm.fantasticalURL55)
                    }
                    .padding(.top, 6)
                } label: {
                    Text("FANTASTICAL OPENINGS")
                        .font(.system(size: 10, weight: .semibold, design: .monospaced))
                        .foregroundStyle(.tertiary)
                }

                Divider()
                VStack(alignment: .leading, spacing: 6) {
                    Text("COLUMNS PER ROW")
                        .font(.system(size: 10, weight: .semibold, design: .monospaced))
                        .foregroundStyle(.tertiary)
                    Picker("", selection: $vm.columns) {
                        ForEach(3...6, id: \.self) { Text("\($0)").tag($0) }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    Text("Window width follows. 4 fits most days; 5–6 if you keep many events open.")
                        .font(.system(size: 10))
                        .foregroundStyle(.secondary)
                }

                Divider()
                VStack(alignment: .leading, spacing: 6) {
                    Text("CELL SIZE")
                        .font(.system(size: 10, weight: .semibold, design: .monospaced))
                        .foregroundStyle(.tertiary)
                    Picker("", selection: $vm.density) {
                        Text("Small").tag(0.75)
                        Text("Default").tag(0.90)
                        Text("Large").tag(1.10)
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                }

                Divider()
                VStack(alignment: .leading, spacing: 6) {
                    Text("RESET")
                        .font(.system(size: 10, weight: .semibold, design: .monospaced))
                        .foregroundStyle(.tertiary)
                    ResetAppButton(vm: vm)
                    Text("Clears all calendars, preferences, and saved sessions.")
                        .font(.system(size: 10))
                        .foregroundStyle(.secondary)
                }
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// Cap so the sections region requests at most ~80% of screen height (matching the
    /// blocks list cap on the main view). Beyond that, the inner ScrollView takes over.
    private var maxSectionsHeight: CGFloat {
        let screen = NSScreen.main?.visibleFrame.height ?? 800
        return max(280, screen * 0.80 - 100)
    }
}

struct FavoriteTZList: View {
    @ObservedObject var vm: SlotsViewModel

    private static let allKnownTZs: [String] = TimeZone.knownTimeZoneIdentifiers.sorted()

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            ForEach(vm.favoriteTZIDs, id: \.self) { id in
                HStack(spacing: 6) {
                    Text(SlotsViewModel.tzShortName(forID: id))
                        .font(.system(size: 11))
                        .foregroundStyle(.primary)
                    Spacer()
                    Button {
                        vm.removeFavoriteTZ(id)
                    } label: {
                        Image(systemName: "minus.circle")
                            .foregroundStyle(.secondary)
                            .font(.system(size: 11))
                    }
                    .buttonStyle(.plain)
                    .help("Remove favorite")
                }
            }
            Menu {
                ForEach(Self.allKnownTZs, id: \.self) { id in
                    if !vm.favoriteTZIDs.contains(id) {
                        Button(id.replacingOccurrences(of: "_", with: " ")) {
                            vm.addFavoriteTZ(id)
                        }
                    }
                }
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "plus.circle")
                    Text("Add favorite")
                }
                .font(.system(size: 11))
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
        }
    }
}

struct FantasticalRow: View {
    let label: String
    @Binding var text: String

    var body: some View {
        HStack(spacing: 8) {
            Text(label)
                .font(.system(size: 11, design: .monospaced))
                .foregroundStyle(.secondary)
                .frame(width: 50, alignment: .leading)
            TextField("https://fantastical.app/…", text: $text)
                .textFieldStyle(.roundedBorder)
                .font(.system(size: 11))
        }
    }
}

struct CalendarRow: View {
    let cal: CalendarInfo
    let enabled: Bool
    let onToggle: (Bool) -> Void

    var body: some View {
        Button(action: { onToggle(!enabled) }) {
            HStack(spacing: 8) {
                Image(systemName: enabled ? "checkmark.square.fill" : "square")
                    .foregroundStyle(enabled ? Color.accentColor : Color.secondary)
                    .font(.system(size: 13))
                Circle()
                    .fill(colorFromCG)
                    .frame(width: 8, height: 8)
                Text(cal.title)
                    .font(.system(size: 12))
                    .foregroundStyle(.primary)
                Spacer()
            }
            .contentShape(Rectangle())
            .padding(.vertical, 2)
        }
        .buttonStyle(.plain)
    }

    private var colorFromCG: Color {
        if let c = cal.color { return Color(cgColor: c) }
        return Color.secondary
    }
}

extension View {
    @ViewBuilder
    func `if`<Content: View>(_ condition: Bool, transform: (Self) -> Content) -> some View {
        if condition { transform(self) } else { self }
    }
}


/// First-launch (and post-reset) introduction. Explains what the app does in three
/// short bullets, then routes the user into either the OS calendar-access prompt or
/// straight to the calendar picker if access is already granted.
struct WelcomeView: View {
    @ObservedObject var vm: SlotsViewModel

    var body: some View {
        VStack(spacing: 14) {
            Image(systemName: "calendar.badge.clock")
                .font(.system(size: 30))
                .foregroundStyle(.tint)
                .padding(.top, 4)
            Text("QuickSlots")
                .font(.system(size: 15, weight: .semibold, design: .monospaced))
            Text("Quickly share when you're free.")
                .font(.system(size: 11))
                .foregroundStyle(.secondary)

            VStack(alignment: .leading, spacing: 9) {
                explainRow(
                    icon: "calendar",
                    text: "Reads your calendars to find open time on the next few business days."
                )
                explainRow(
                    icon: "checkmark.circle",
                    text: "Click slots to choose which times to offer; long-press an event to break it into slots."
                )
                explainRow(
                    icon: "doc.on.clipboard",
                    text: "Copy a formatted message to paste in chat, email, or DMs."
                )
            }
            .padding(.vertical, 4)

            Button {
                Task { await vm.continueFromWelcome() }
            } label: {
                Text("Get Started")
                    .frame(maxWidth: .infinity)
            }
            .keyboardShortcut(.return, modifiers: [])
            .controlSize(.large)
            .buttonStyle(.borderedProminent)
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 18)
    }

    private func explainRow(icon: String, text: String) -> some View {
        HStack(alignment: .top, spacing: 9) {
            Image(systemName: icon)
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .frame(width: 14, alignment: .center)
                .padding(.top, 1)
            Text(text)
                .font(.system(size: 11))
                .foregroundStyle(.primary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// Two-click reset: first click arms the button (label changes, color reddens, 3s timer
/// disarms automatically), second click while armed actually wipes state.
struct ResetAppButton: View {
    @ObservedObject var vm: SlotsViewModel
    @State private var armed = false
    @State private var disarmTask: Task<Void, Never>?

    var body: some View {
        Button(action: handleTap) {
            Text(armed ? "Click again to confirm" : "Reset App")
                .font(.system(size: 11, weight: armed ? .semibold : .regular))
                .foregroundStyle(armed ? Color.red : Color.primary)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 5)
                .background(
                    RoundedRectangle(cornerRadius: 5)
                        .fill(armed ? Color.red.opacity(0.12) : Color.secondary.opacity(0.10))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 5)
                        .strokeBorder(armed ? Color.red.opacity(0.5) : Color.clear, lineWidth: 0.5)
                )
        }
        .buttonStyle(.plain)
        .focusable(false)
    }

    private func handleTap() {
        if armed {
            disarmTask?.cancel()
            armed = false
            vm.resetAll()
        } else {
            armed = true
            disarmTask?.cancel()
            disarmTask = Task {
                try? await Task.sleep(nanoseconds: 3_000_000_000)
                if !Task.isCancelled {
                    await MainActor.run { armed = false }
                }
            }
        }
    }
}

struct HatchPattern: View {
    var stripeSpacing: CGFloat = 4
    var lineWidth: CGFloat = 0.8
    var color: Color = .secondary

    var body: some View {
        Canvas { ctx, size in
            let diag = size.width + size.height
            var x: CGFloat = -size.height
            while x < diag {
                var path = Path()
                path.move(to: CGPoint(x: x, y: 0))
                path.addLine(to: CGPoint(x: x + size.height, y: size.height))
                ctx.stroke(path, with: .color(color), lineWidth: lineWidth)
                x += stripeSpacing
            }
        }
    }
}
