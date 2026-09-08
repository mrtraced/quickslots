import AppKit
import Foundation

/// Clipboard output: contiguous slots collapse into ranges, rendered as plain text and RTF.
@MainActor
extension SlotsViewModel {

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

    private var dayLabelFmt: DateFormatter {
        let f = DateFormatter()
        f.dateFormat = copyDateStyle.dateFormat
        return f
    }

    private var headerText: String {
        "I have availability for a \(displayDuration)-minute call on any of the following:"
    }

    /// True when the day's openings cover the whole availability window, which reads
    /// better as "wide open" than as a range spanning the exact window bounds.
    private func isWideOpen(_ ranges: [FreeRange], on date: Date) -> Bool {
        guard ranges.count == 1 else { return false }
        let cal = Calendar.current
        guard let s = cal.date(bySettingHour: windowStartHour, minute: 0, second: 0, of: date),
              let e = cal.date(bySettingHour: windowEndHour, minute: 0, second: 0, of: date)
        else { return false }
        return abs(ranges[0].start.timeIntervalSince(s)) < 60
            && abs(ranges[0].end.timeIntervalSince(e)) < 60
    }

    /// Compact joins with "then" rather than "or" — on one line it reads as a sequence
    /// through the day instead of a list of alternatives.
    private func joinWithThen(_ parts: [String]) -> String {
        switch parts.count {
        case 0: return ""
        case 1: return parts[0]
        case 2: return "\(parts[0]), then \(parts[1])"
        default:
            let head = parts.dropLast().joined(separator: ", ")
            return "\(head), then \(parts.last!)"
        }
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
        switch copyLayout {
        case .expanded: return formatPlainExpanded()
        case .compact: return formatPlainCompact()
        }
    }

    /// One line per day: `Wed 9/9:<tab>12pm–4pm`. The tab (rather than a space) lines the
    /// times up in a column wherever tab stops are honored.
    private func formatPlainCompact() -> String {
        let localTZ = TimeZone.current
        let recipientTZ: TimeZone? = {
            guard let id = recipientTZID, let tz = TimeZone(identifier: id),
                  tz.identifier != localTZ.identifier else { return nil }
            return tz
        }()
        let recipientAbbr = recipientTZ?.abbreviation() ?? recipientTZ?.identifier ?? ""
        let fmt = dayLabelFmt

        var lines: [String] = [headerText]
        var any = false
        for day in days {
            let ranges = collapseToRanges(openSlots(for: day))
            guard !ranges.isEmpty else { continue }
            any = true
            let times: String
            if isWideOpen(ranges, on: day.date) {
                times = "wide open"
            } else {
                times = joinWithThen(ranges.map { formatRangeInTZ($0, tz: localTZ) })
            }
            var line = "\(fmt.string(from: day.date)):\t\(times)"
            if let rtz = recipientTZ, times != "wide open" {
                let their = joinWithThen(ranges.map { formatRangeInTZ($0, tz: rtz) })
                line += " \(localTZAbbrev) / \(their) \(recipientAbbr)"
            }
            lines.append(line)
        }
        if !any { lines.append("(no openings found)") }
        if any && recipientTZ == nil {
            lines.append("")
            lines.append("(Note: all times are \(localTZAbbrev))")
        }
        if includeFantasticalLink {
            let url = fantasticalURLForCurrentDuration
            if !url.isEmpty {
                lines.append("")
                lines.append("Or grab a time directly: \(url)")
            }
        }
        return lines.joined(separator: "\n")
    }

    private func formatPlainExpanded() -> String {
        var lines: [String] = [headerText, ""]
        var any = false
        let localTZ = TimeZone.current
        let recipientTZ: TimeZone? = {
            guard let id = recipientTZID, let tz = TimeZone(identifier: id),
                  tz.identifier != localTZ.identifier else { return nil }
            return tz
        }()
        let recipientAbbr = recipientTZ?.abbreviation() ?? recipientTZ?.identifier ?? ""
        // Labelling each row is only worth the noise when there are two zones to tell
        // apart; with one, a single trailing note says the same thing once.
        let labelEachRow = recipientTZ != nil
        for day in days {
            let slots = openSlots(for: day)
            let ranges = collapseToRanges(slots)
            guard !ranges.isEmpty else { continue }
            if any { lines.append("") }  // blank line between days
            any = true
            let label = dayLabelFmt.string(from: day.date)
            lines.append("\(label):")
            if labelEachRow {
                lines.append("\(localTZAbbrev): \(formatRangesInTZ(ranges, tz: localTZ))")
                if let rtz = recipientTZ {
                    lines.append("\(recipientAbbr): \(formatRangesInTZ(ranges, tz: rtz))")
                }
            } else {
                lines.append(formatRangesInTZ(ranges, tz: localTZ))
            }
        }
        if !any { lines.append("(no openings found)") }
        if any && !labelEachRow {
            lines.append("")
            lines.append("(Note: all times are \(localTZAbbrev))")
        }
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
        switch copyLayout {
        case .expanded: return formatRichExpanded()
        case .compact: return formatRichCompact()
        }
    }

    /// Compact, styled: bold date, then a real tab stop so the times form a column even
    /// in rich-text targets (Mail, Notes) where a literal tab would otherwise be ragged.
    private func formatRichCompact() -> NSAttributedString {
        let body = NSMutableAttributedString()
        let base = NSFont.systemFont(ofSize: 13)
        let bold = NSFont.boldSystemFont(ofSize: 13)

        let para = NSMutableParagraphStyle()
        para.paragraphSpacing = 0
        para.paragraphSpacingBefore = 0
        para.lineSpacing = 0
        // A single explicit tab stop keeps every day's times left-aligned at the same x,
        // wide enough for the longest date style.
        para.tabStops = [NSTextTab(textAlignment: .left, location: 190, options: [:])]
        para.defaultTabInterval = 190

        let baseAttrs: [NSAttributedString.Key: Any] = [.font: base, .paragraphStyle: para]
        let boldAttrs: [NSAttributedString.Key: Any] = [.font: bold, .paragraphStyle: para]
        let mutedAttrs: [NSAttributedString.Key: Any] = [
            .font: base, .paragraphStyle: para, .foregroundColor: NSColor.secondaryLabelColor
        ]

        body.append(NSAttributedString(string: "I have availability for a ", attributes: baseAttrs))
        body.append(NSAttributedString(string: "\(displayDuration)-minute call", attributes: boldAttrs))
        body.append(NSAttributedString(string: " on any of the following:\n", attributes: baseAttrs))

        let localTZ = TimeZone.current
        let recipientTZ: TimeZone? = {
            guard let id = recipientTZID, let tz = TimeZone(identifier: id),
                  tz.identifier != localTZ.identifier else { return nil }
            return tz
        }()
        let recipientAbbr = recipientTZ?.abbreviation() ?? recipientTZ?.identifier ?? ""
        let fmt = dayLabelFmt

        var any = false
        for day in days {
            let ranges = collapseToRanges(openSlots(for: day))
            guard !ranges.isEmpty else { continue }
            any = true
            let wideOpen = isWideOpen(ranges, on: day.date)
            let times = wideOpen
                ? "wide open"
                : joinWithThen(ranges.map { formatRangeInTZ($0, tz: localTZ) })
            body.append(NSAttributedString(string: "\(fmt.string(from: day.date)):\t", attributes: boldAttrs))
            body.append(NSAttributedString(string: times, attributes: baseAttrs))
            if let rtz = recipientTZ, !wideOpen {
                let their = joinWithThen(ranges.map { formatRangeInTZ($0, tz: rtz) })
                body.append(NSAttributedString(
                    string: " \(localTZAbbrev) / \(their) \(recipientAbbr)", attributes: mutedAttrs
                ))
            }
            body.append(NSAttributedString(string: "\n", attributes: baseAttrs))
        }
        if !any {
            body.append(NSAttributedString(string: "(no openings found)", attributes: mutedAttrs))
        }
        if any && recipientTZ == nil {
            body.append(NSAttributedString(
                string: "\n(Note: all times are \(localTZAbbrev))\n", attributes: mutedAttrs
            ))
        }
        if includeFantasticalLink {
            let url = fantasticalURLForCurrentDuration
            if !url.isEmpty {
                body.append(NSAttributedString(string: "\nOr grab a time directly: ", attributes: baseAttrs))
                body.append(NSAttributedString(string: url, attributes: [
                    .font: base, .paragraphStyle: para,
                    .link: URL(string: url) as Any, .foregroundColor: NSColor.linkColor
                ]))
            }
        }
        return body
    }

    private func formatRichExpanded() -> NSAttributedString {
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

        // See `formatPlain` — per-row zone labels only earn their place with two zones.
        let labelEachRow = recipientTZ != nil
        var any = false
        for day in days {
            let slots = openSlots(for: day)
            let ranges = collapseToRanges(slots)
            guard !ranges.isEmpty else { continue }
            if any {
                body.append(NSAttributedString(string: "\n", attributes: baseAttrs))
            }
            any = true
            let label = dayLabelFmt.string(from: day.date)
            body.append(NSAttributedString(string: "\(label):\n", attributes: boldAttrs))
            if labelEachRow {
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
            } else {
                body.append(NSAttributedString(
                    string: "\(formatRangesInTZ(ranges, tz: localTZ))\n", attributes: baseAttrs
                ))
            }
        }
        if !any {
            body.append(NSAttributedString(string: "(no openings found)", attributes: mutedAttrs))
        }
        if any && !labelEachRow {
            body.append(NSAttributedString(
                string: "\n(Note: all times are \(localTZAbbrev))\n", attributes: mutedAttrs
            ))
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
