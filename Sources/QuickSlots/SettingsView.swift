import AppKit
import SwiftUI

/// Doubles as the onboarding calendar picker (`isOnboarding: true`, calendars only) and
/// the full settings pane.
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
                AvailabilityWindowSection(vm: vm)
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
                CopyFormatSection(vm: vm)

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

/// Start/end hour of the day QuickSlots will offer, plus whether weekends count as
/// candidate days. Was hardcoded to 9–17, weekdays only.
struct AvailabilityWindowSection: View {
    @ObservedObject var vm: SlotsViewModel

    /// Start can be any hour that leaves room for at least one hour of window; end is the
    /// mirror. The view model also clamps on assignment, so a stale pick can't invert.
    private var startHours: [Int] { Array(0...22) }
    private var endHours: [Int] { Array(1...23) }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("AVAILABILITY WINDOW")
                .font(.system(size: 10, weight: .semibold, design: .monospaced))
                .foregroundStyle(.tertiary)
            HStack(spacing: 6) {
                Picker("", selection: $vm.windowStartHour) {
                    ForEach(startHours, id: \.self) { h in
                        Text(SlotsViewModel.hourLabel(h)).tag(h)
                    }
                }
                .labelsHidden()
                .frame(width: 72)
                Text("to")
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
                Picker("", selection: $vm.windowEndHour) {
                    ForEach(endHours, id: \.self) { h in
                        Text(SlotsViewModel.hourLabel(h)).tag(h)
                    }
                }
                .labelsHidden()
                .frame(width: 72)
                Spacer(minLength: 0)
            }
            Toggle(isOn: $vm.includeWeekends) {
                Text("Include weekends")
                    .font(.system(size: 11))
            }
            .toggleStyle(.checkbox)
            .controlSize(.small)
            Toggle(isOn: $vm.alignSlotsToGrid) {
                Text("Align slots to the hour")
                    .font(.system(size: 11))
            }
            .toggleStyle(.checkbox)
            .controlSize(.small)
            .help("On: every slot sits on the same grid, so a day reads 9:00 / 10:00 / 11:00. "
                  + "Off: slots start as soon as each gap allows, fitting more in but mixing "
                  + ":00 and :30 starts within a day.")
            Text("Slots are only offered inside this window, and it's also what marks a time as outside the recipient's day.")
                .font(.system(size: 10))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// Shape of the pasted message. Layout and date length are independent, so a long
/// spread can be compact with full dates, or expanded with short ones.
struct CopyFormatSection: View {
    @ObservedObject var vm: SlotsViewModel

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("COPY FORMAT")
                .font(.system(size: 10, weight: .semibold, design: .monospaced))
                .foregroundStyle(.tertiary)
            Picker("", selection: $vm.copyLayout) {
                ForEach(CopyLayout.allCases) { Text($0.label).tag($0) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            Picker("", selection: $vm.copyDateStyle) {
                ForEach(CopyDateStyle.allCases) { Text($0.sample).tag($0) }
            }
            .labelsHidden()
            Text(vm.copyLayout == .compact
                 ? "One line per day, tab-aligned. A day that's free all window says “wide open”."
                 : "Each day gets its own block, with times on the line beneath.")
                .font(.system(size: 10))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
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
