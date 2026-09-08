import AppKit
import SwiftUI

/// The primary screen: duration/day-count pickers, the slot grid, and the copy footer.
struct MainView: View {
    @ObservedObject var vm: SlotsViewModel

    /// Measured chrome. `maxBlocksHeight` subtracts these rather than a constant —
    /// see the comment there for why a guess isn't good enough.
    @State private var headerHeight: CGFloat = 0
    @State private var footerHeight: CGFloat = 0

    var body: some View {
        VStack(spacing: 0) {
            header
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { h in
                    headerHeight = h
                    NotificationCenter.default.post(name: .qsContentSizeMayHaveChanged, object: nil)
                }
            Divider()
            blocksList
            Divider()
            footer
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { h in
                    footerHeight = h
                    NotificationCenter.default.post(name: .qsContentSizeMayHaveChanged, object: nil)
                }
        }
    }

    // MARK: Header

    private var header: some View {
        VStack(spacing: 8) {
            HStack {
                Text("QuickSlots")
                    .font(.system(size: 12, weight: .semibold, design: .monospaced))
                    .foregroundStyle(.secondary)
                Spacer()
                // Gives ⌘Z a visible home. `.disabled` also suppresses the shortcut, so
                // an empty history can't fire a no-op undo.
                Button(action: vm.undo) {
                    Image(systemName: "arrow.uturn.backward")
                        .font(.system(size: 11))
                }
                .buttonStyle(.plain)
                .focusable(false)
                .disabled(!vm.canUndo)
                .keyboardShortcut("z", modifiers: [.command])
                .help(vm.canUndo ? "Undo last selection change (⌘Z)" : "Nothing to undo")
                Button(action: vm.redo) {
                    Image(systemName: "arrow.uturn.forward")
                        .font(.system(size: 11))
                }
                .buttonStyle(.plain)
                .focusable(false)
                .disabled(!vm.canRedo)
                .keyboardShortcut("z", modifiers: [.command, .shift])
                .help(vm.canRedo ? "Redo (⇧⌘Z)" : "Nothing to redo")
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
            HStack(spacing: 6) {
                Text("days  ·  \(vm.dateRangeLabel)")
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundStyle(.tertiary)
                    .lineLimit(1)
                Spacer(minLength: 4)
                // Opt mode lives here rather than in Settings: it changes what a click
                // means on every chip below, so it needs to be visible while clicking.
                SegmentedTabs(
                    options: OptMode.allCases,
                    labelFor: { $0.label },
                    selection: $vm.optMode,
                    hotkey: { _ in nil },
                    fillWidth: false,
                    fontSize: 9
                )
                // At 3 columns / small cells the row runs out of width; let the date
                // range truncate rather than squeezing the control.
                .layoutPriority(1)
                .help(vm.optMode.blurb)
            }
        }
        .padding(.horizontal, 12)
        .padding(.top, 10)
        .padding(.bottom, 8)
    }

    // MARK: Blocks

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
            // The panel reserves `scrollbarAllowance` in its width. The scrolling branch
            // spends it on the scroll bar; the non-scrolling branch has to inset by the
            // same amount, or the grid would re-wrap (and the day headers visibly shift)
            // the moment content grows enough to start scrolling.
            ViewThatFits(in: .vertical) {
                blocksContent(trailingInset: SlotsViewModel.scrollbarAllowance)
                ScrollView(.vertical, showsIndicators: true) {
                    blocksContent(trailingInset: 0)
                }
            }
            .frame(maxHeight: maxBlocksHeight)
        }
    }

    private var allDaysEmpty: Bool {
        !vm.days.isEmpty && vm.days.allSatisfy { vm.displayBlocks(for: $0).isEmpty }
    }

    private func blocksContent(trailingInset: CGFloat) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            ForEach(vm.days) { day in
                DayRow(day: day, vm: vm)
            }
        }
        .padding(.horizontal, 12)
        .padding(.trailing, trailingInset)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// Cap on the blocks region so header + blocks + footer lands at exactly the panel's
    /// own 80%-of-screen clamp. ViewThatFits gives us natural content height — the panel
    /// grows to match — and only past this cap does ScrollView take over.
    ///
    /// The reserve has to be *measured*: a constant that underestimates the real chrome
    /// makes the VStack ask for more than the panel will ever grant, and AppKit resolves
    /// that by cropping the footer off the bottom rather than shrinking the list.
    private var maxBlocksHeight: CGFloat {
        let screen = NSScreen.main?.visibleFrame.height ?? 800
        let chrome = headerHeight + footerHeight + 2  // + the two Dividers
        // Before the first layout pass both heights are 0; fall back to a roomy estimate
        // so the initial render errs toward a short panel rather than a clipped one.
        let reserve = chrome > 1 ? chrome : 200
        return max(200, screen * 0.80 - reserve)
    }

    // MARK: Footer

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

/// One day: a header with mass-select controls, then the wrapped chip grid.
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
            dayHeader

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

    /// Date label plus the day's mass actions. These were context-menu-only before, which
    /// made the most common operations (take the whole day, clear the whole day) invisible.
    private var dayHeader: some View {
        HStack(spacing: 6) {
            Text(Self.dayFmt.string(from: day.date).uppercased())
                .font(.system(size: 10, weight: .semibold, design: .monospaced))
                .foregroundStyle(.secondary)
            Spacer(minLength: 4)
            includeAllButton
            Text("·")
                .font(.system(size: 9))
                .foregroundStyle(.quaternary)
            miniButton("none", help: "Exclude every slot today") {
                vm.excludeAll(in: day)
            }
            Button {
                vm.applyDayPatternToOtherDays(from: day)
            } label: {
                Image(systemName: "arrow.turn.down.right")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(vm.canApplyDayPattern(from: day) ? Color.accentColor : Color.secondary)
            }
            .buttonStyle(.plain)
            .focusable(false)
            .disabled(!vm.canApplyDayPattern(from: day))
            .help("Match every other day to today's selected times (skipping their busy time)")
        }
        .contentShape(Rectangle())
        .contextMenu {
            Button {
                vm.includeAll(in: day)
            } label: {
                Label(
                    vm.includeAllStage(for: day) == .overrideBusy
                        ? "Include all (overriding busy time)"
                        : "Include all open time",
                    systemImage: "checkmark.circle"
                )
            }
            .disabled(vm.includeAllStage(for: day) == .done)
            Button {
                vm.excludeAll(in: day)
            } label: {
                Label("Exclude all", systemImage: "xmark.circle")
            }
            Divider()
            Button {
                vm.applyDayPatternToOtherDays(from: day)
            } label: {
                Label("Apply these times to other days", systemImage: "arrow.turn.down.right")
            }
            .disabled(!vm.canApplyDayPattern(from: day))
            Divider()
            Button {
                vm.revertDay(day)
            } label: {
                Label("Revert to original", systemImage: "arrow.uturn.backward")
            }
        }
    }

    /// "all" takes open time; once that's exhausted it becomes "all+", which is the click
    /// that overrides busy events. Labelling the second stage keeps it from being a
    /// hidden double-click, and tints it since it's the more consequential action.
    private var includeAllButton: some View {
        let stage = vm.includeAllStage(for: day)
        return Button {
            vm.includeAll(in: day)
        } label: {
            Text(stage == .overrideBusy ? "all+" : "all")
                .font(.system(size: 9, weight: .medium, design: .monospaced))
                // `.done` has to look different from `.freeOnly` — rendering both as plain
                // grey "all" made a finished day look like it had reset itself.
                .foregroundStyle({
                    switch stage {
                    case .overrideBusy: return AnyShapeStyle(Color.orange)
                    case .freeOnly: return AnyShapeStyle(HierarchicalShapeStyle.secondary)
                    case .done: return AnyShapeStyle(HierarchicalShapeStyle.quaternary)
                    }
                }())
        }
        .buttonStyle(.plain)
        .focusable(false)
        .disabled(stage == .done)
        .help({
            switch stage {
            case .freeOnly: return "Include every open slot today"
            case .overrideBusy: return "Open time is taken — also break busy events into offerable slots"
            case .done: return "Everything today is already included"
            }
        }())
    }

    private func miniButton(_ title: String, help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 9, weight: .medium, design: .monospaced))
                .foregroundStyle(.secondary)
        }
        .buttonStyle(.plain)
        .focusable(false)
        .help(help)
    }
}
