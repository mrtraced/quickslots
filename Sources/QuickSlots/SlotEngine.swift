import Foundation

enum SlotEngine {
    /// Snap unit (in minutes) for slot start alignment, based on internal duration.
    /// 25/40-min internal (30/45 display) → snap 15. 55-min internal (60 display) → snap 30.
    static func snapMinutes(forInternal internalDuration: Int) -> Int {
        switch internalDuration {
        case 25, 40: return 15
        case 55: return 30
        default: return 5
        }
    }

    /// Display duration (= slot spacing) for an internal duration.
    static func displayDuration(forInternal internalDuration: Int) -> Int {
        switch internalDuration {
        case 25: return 30
        case 40: return 45
        case 55: return 60
        default: return internalDuration
        }
    }

    /// First grid point at or after `date`, where the grid is `anchor + n * step`.
    /// Used to keep every slot in a day on the same phase regardless of when the
    /// preceding meeting happened to end.
    static func gridAlignedStart(onOrAfter date: Date, anchor: Date, step: TimeInterval) -> Date {
        guard step > 0 else { return date }
        let delta = (date.timeIntervalSince(anchor)).rounded()
        if delta <= 0 { return anchor }
        let steps = (delta / step).rounded(.up)
        return anchor.addingTimeInterval(steps * step)
    }

    static func generateSlots(
        durationMinutes: Int,
        days: Int = 5,
        windowStartHour: Int = 9,
        windowEndHour: Int = 17,
        includeWeekends: Bool = false,
        alignToGrid: Bool = true,
        eventsProvider: (Date, Date) -> [BusyEvent],
        calendar: Calendar = .current,
        now: Date = Date()
    ) -> [DaySlots] {
        let businessDays = nextBusinessDays(
            count: days, from: now, calendar: calendar, includeWeekends: includeWeekends
        )
        let internalDur = TimeInterval(durationMinutes * 60)
        let spacingDur = TimeInterval(displayDuration(forInternal: durationMinutes) * 60)
        let snap = snapMinutes(forInternal: durationMinutes)
        var result: [DaySlots] = []

        for date in businessDays {
            guard
                let dayStart = calendar.date(bySettingHour: windowStartHour, minute: 0, second: 0, of: date),
                let dayEnd = calendar.date(bySettingHour: windowEndHour, minute: 0, second: 0, of: date)
            else { continue }

            let effStart = max(dayStart, now)
            let dayEvents = eventsProvider(dayStart, dayEnd)

            // Clip events to window for display
            let eventBlocks: [TimeBlock] = dayEvents.compactMap { ev in
                let s = max(ev.start, dayStart)
                let e = min(ev.end, dayEnd)
                guard s < e else { return nil }
                return TimeBlock(start: s, end: e, kind: .event(title: ev.title))
            }

            if effStart >= dayEnd {
                let sortedEvents = eventBlocks.sorted { $0.start < $1.start }
                result.append(DaySlots(date: date, blocks: sortedEvents, freeRanges: []))
                continue
            }

            // Free intervals from raw busy
            let busyIntervals = dayEvents
                .map { (max($0.start, dayStart), min($0.end, dayEnd)) }
                .filter { $0.0 < $0.1 }
            let merged = mergeIntervals(busyIntervals)
            let free = invertIntervals(merged, within: (effStart, dayEnd))

            let qualifyingRanges = free
                .filter { $0.1.timeIntervalSince($0.0) >= internalDur }
                .map { FreeRange(start: $0.0, end: $0.1) }

            // Slots inside each qualifying free range.
            //
            // Aligned (default): every slot sits on a grid anchored at the window start,
            // so the whole day reads 9:00 / 10:00 / 11:00 no matter where meetings fall.
            // The cost is the fragment before the first grid point — an event ending at
            // 9:30 leaves 9:30–10:00 unoffered.
            //
            // Unaligned: each range starts as early as the snap grid allows, which packs
            // in more options but lets phase drift per range, so a single day can mix
            // :00 and :30 starts.
            var freeSlotBlocks: [TimeBlock] = []
            for range in qualifyingRanges {
                var cursor = alignToGrid
                    ? Self.gridAlignedStart(onOrAfter: range.start, anchor: dayStart, step: spacingDur)
                    : roundUp(range.start, toMinutes: snap, calendar: calendar)
                while cursor.addingTimeInterval(internalDur) <= range.end {
                    let end = cursor.addingTimeInterval(internalDur)
                    freeSlotBlocks.append(TimeBlock(start: cursor, end: end, kind: .free))
                    let next = cursor.addingTimeInterval(spacingDur)
                    cursor = alignToGrid ? next : roundUp(next, toMinutes: snap, calendar: calendar)
                }
            }

            let allBlocks = (freeSlotBlocks + eventBlocks).sorted { $0.start < $1.start }
            result.append(DaySlots(date: date, blocks: allBlocks, freeRanges: qualifyingRanges))
        }
        return result
    }

    /// The next `count` candidate days starting today. Weekends are skipped unless
    /// `includeWeekends`, in which case this is simply the next `count` calendar days.
    static func nextBusinessDays(
        count: Int,
        from: Date,
        calendar: Calendar,
        includeWeekends: Bool = false
    ) -> [Date] {
        var days: [Date] = []
        var cursor = calendar.startOfDay(for: from)
        while days.count < count {
            let weekday = calendar.component(.weekday, from: cursor)
            if includeWeekends || (weekday != 1 && weekday != 7) {
                days.append(cursor)
            }
            guard let next = calendar.date(byAdding: .day, value: 1, to: cursor) else { break }
            cursor = next
        }
        return days
    }

    static func mergeIntervals(_ intervals: [(Date, Date)]) -> [(Date, Date)] {
        let sorted = intervals.sorted { $0.0 < $1.0 }
        var out: [(Date, Date)] = []
        for iv in sorted {
            if let last = out.last, iv.0 <= last.1 {
                out[out.count - 1] = (last.0, max(last.1, iv.1))
            } else {
                out.append(iv)
            }
        }
        return out
    }

    static func mergeRanges(_ ranges: [FreeRange]) -> [FreeRange] {
        let merged = mergeIntervals(ranges.map { ($0.start, $0.end) })
        return merged.map { FreeRange(start: $0.0, end: $0.1) }
    }

    static func invertIntervals(_ busy: [(Date, Date)], within window: (Date, Date)) -> [(Date, Date)] {
        var free: [(Date, Date)] = []
        var cursor = window.0
        for (bs, be) in busy {
            if bs > cursor {
                free.append((cursor, min(bs, window.1)))
            }
            cursor = max(cursor, be)
            if cursor >= window.1 { break }
        }
        if cursor < window.1 {
            free.append((cursor, window.1))
        }
        return free.filter { $0.0 < $0.1 }
    }

    static func subtract(_ base: [FreeRange], minus exclusions: [FreeRange]) -> [FreeRange] {
        let sortedExc = exclusions.sorted { $0.start < $1.start }
        var result: [FreeRange] = []
        for b in base {
            var pieces: [FreeRange] = [b]
            for e in sortedExc {
                var next: [FreeRange] = []
                for p in pieces {
                    if e.end <= p.start || e.start >= p.end {
                        next.append(p)
                    } else {
                        if e.start > p.start {
                            next.append(FreeRange(start: p.start, end: e.start))
                        }
                        if e.end < p.end {
                            next.append(FreeRange(start: e.end, end: p.end))
                        }
                    }
                }
                pieces = next
            }
            result.append(contentsOf: pieces)
        }
        return result.filter { $0.start < $0.end }
    }

    static func roundUp(_ date: Date, toMinutes m: Int, calendar: Calendar) -> Date {
        let secs = calendar.component(.second, from: date)
        let mins = calendar.component(.minute, from: date)
        if secs == 0 && mins % m == 0 { return date }
        var comps = calendar.dateComponents([.year, .month, .day, .hour, .minute], from: date)
        let cur = comps.minute ?? 0
        comps.minute = ((cur / m) + 1) * m
        comps.second = 0
        return calendar.date(from: comps) ?? date
    }
}
