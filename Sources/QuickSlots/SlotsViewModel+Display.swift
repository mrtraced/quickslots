import Foundation

/// What the day's "all" button will do next. Taking free time and overriding busy time
/// are very different commitments, so they're separate clicks rather than one sweep.
enum IncludeAllStage {
    /// Some genuinely open slot isn't included yet — take those, leave events alone.
    case freeOnly
    /// Open time is fully taken; the next click breaks busy events into offerable slots.
    case overrideBusy
    /// Nothing left to include.
    case done
}

/// Block layout (event nesting / expansion), inclusion rules, and day-level actions.
@MainActor
extension SlotsViewModel {

    // MARK: Event containment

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
        // Sub-slots ride the same day grid as free slots, so overriding a meeting doesn't
        // reintroduce the phase drift that grid alignment exists to remove.
        let anchor = alignSlotsToGrid
            ? cal.date(bySettingHour: windowStartHour, minute: 0, second: 0, of: event.start)
            : nil
        var cursor = anchor.map {
            SlotEngine.gridAlignedStart(onOrAfter: event.start, anchor: $0, step: spacingDur)
        } ?? SlotEngine.roundUp(event.start, toMinutes: snap, calendar: cal)
        while cursor.addingTimeInterval(internalDur) <= event.end {
            let end = cursor.addingTimeInterval(internalDur)
            slots.append(TimeBlock(
                start: cursor, end: end,
                kind: .subSlot(parentEventID: event.id, parentTitle: title)
            ))
            let next = cursor.addingTimeInterval(spacingDur)
            cursor = anchor == nil
                ? SlotEngine.roundUp(next, toMinutes: snap, calendar: cal)
                : next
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

    // MARK: Inclusion rules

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
        // Judge the recipient's day by the same window the user picked for themselves —
        // someone working 7–3 shouldn't have 7am slots flagged as antisocial for a
        // recipient in the same shift.
        if sH < windowStartHour { return true }
        if eH > windowEndHour { return true }
        if eH == windowEndHour && eM > 0 { return true }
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
        withUndo {
            switch block.kind {
            case .free, .subSlot:
                if toggled.contains(block.id) { toggled.remove(block.id) } else { toggled.insert(block.id) }
            case .event:
                expandedEvents.insert(block.id)
            }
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
        guard let pid = block.parentEventID else { return }
        withUndo { cascadeCollapse(eventID: pid) }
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

    // MARK: Day-level mass actions

    /// Which step "all" is on for this day. Drives both the action and the button label,
    /// so the second stage is visible rather than a hidden double-click.
    func includeAllStage(for day: DaySlots) -> IncludeAllStage {
        // Only chips actually on screen count — a nested event hidden inside a collapsed
        // parent isn't something the user can see, so it shouldn't keep the stage alive.
        let hasCollapsedEvent = displayBlocks(for: day).contains { $0.isEvent }
        if hasCollapsedEvent && armedOverrideDays.contains(day.id) { return .overrideBusy }
        let anyFreeExcluded = day.blocks.contains { $0.isFree && !isIncluded($0) }
        if anyFreeExcluded || hasCollapsedEvent { return .freeOnly }
        return .done
    }

    /// First click takes the open time and arms the button. A second click is what
    /// reaches into busy events, expanding them into sub-slots and offering those too —
    /// overriding a meeting is a deliberate act, not something a single "all" should do
    /// on your behalf.
    ///
    /// In opt-out mode the first click often changes no slots (they're included by
    /// default); the label flipping to "all+" is the feedback, and it's what keeps the
    /// override behind two clicks in both modes.
    func includeAll(in day: DaySlots) {
        switch includeAllStage(for: day) {
        case .freeOnly:
            withUndo {
                for block in day.blocks where block.isFree {
                    setIncluded(block, true)
                }
            }
            armedOverrideDays.insert(day.id)
        case .overrideBusy:
            withUndo {
                for block in displayBlocks(for: day) where block.isEvent {
                    expandedEvents.insert(block.id)
                }
                // Re-read: expanding just materialized the sub-slots we now include.
                for block in displayBlocks(for: day) where block.isAvailable {
                    setIncluded(block, true)
                }
            }
            armedOverrideDays.remove(day.id)
        case .done:
            break
        }
    }

    func excludeAll(in day: DaySlots) {
        withUndo {
            for block in day.blocks where block.isEvent {
                expandedEvents.remove(block.id)
            }
            for block in day.blocks where block.isFree {
                setIncluded(block, false)
            }
        }
        // Clearing the day puts "all" back to its safe first click.
        armedOverrideDays.remove(day.id)
    }

    func revertDay(_ day: DaySlots) {
        withUndo {
            for block in day.blocks {
                toggled.remove(block.id)
                if block.isEvent { expandedEvents.remove(block.id) }
            }
        }
        armedOverrideDays.remove(day.id)
    }

    /// True when at least one available slot on the day is currently included.
    func hasAnyIncluded(in day: DaySlots) -> Bool {
        displayBlocks(for: day).contains { $0.isAvailable && isIncluded($0) }
    }

    // MARK: Apply one day's pattern to the rest

    /// Minutes-from-midnight span of a block in the *local* calendar. Comparing days by
    /// wall clock rather than absolute time is what makes "same times, other days" mean
    /// what a person expects across a DST boundary.
    private func localMinuteSpan(_ block: TimeBlock) -> (start: Int, end: Int) {
        let cal = Calendar.current
        let s = cal.component(.hour, from: block.start) * 60 + cal.component(.minute, from: block.start)
        let rawEnd = cal.component(.hour, from: block.end) * 60 + cal.component(.minute, from: block.end)
        // A slot ending exactly at midnight reads as 0; treat it as end-of-day so the
        // span stays non-empty.
        let e = rawEnd <= s ? 24 * 60 : rawEnd
        return (s, e)
    }

    /// The wall-clock spans currently included on `day`, merged into contiguous ranges.
    private func includedMinuteRanges(for day: DaySlots) -> [(start: Int, end: Int)] {
        let spans = openSlots(for: day)
            .map { localMinuteSpan($0) }
            .sorted { $0.start < $1.start }
        var merged: [(start: Int, end: Int)] = []
        for span in spans {
            if let last = merged.last, span.start <= last.end {
                merged[merged.count - 1] = (last.start, max(last.end, span.end))
            } else {
                merged.append(span)
            }
        }
        return merged
    }

    /// Makes every other visible day match `source`'s time-of-day selection: available
    /// slots whose wall-clock span falls inside one of the source day's included ranges
    /// get included, everything else available gets excluded. Busy time is never
    /// touched — a target day with a meeting at 10am simply has no 10am slot to include,
    /// so the pattern lands around it. Result is identical in opt-in and opt-out mode.
    func applyDayPatternToOtherDays(from source: DaySlots) {
        let ranges = includedMinuteRanges(for: source)
        withUndo {
            for day in days where day.id != source.id {
                for block in displayBlocks(for: day) where block.isAvailable {
                    let span = localMinuteSpan(block)
                    // Require full containment: a half-covered slot would let the recipient
                    // book time the user didn't actually offer on the source day.
                    let covered = ranges.contains { span.start >= $0.start && span.end <= $0.end }
                    setIncluded(block, covered)
                }
            }
        }
    }

    /// True when applying `day`'s pattern would do anything — i.e. there's a selection to
    /// copy and at least one other day to copy it onto.
    func canApplyDayPattern(from day: DaySlots) -> Bool {
        days.count > 1 && hasAnyIncluded(in: day)
    }
}
