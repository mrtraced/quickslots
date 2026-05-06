import CoreGraphics
import Foundation

enum BlockKind: Hashable {
    case free
    case event(title: String)
    case subSlot(parentEventID: String, parentTitle: String)
}

struct TimeBlock: Identifiable, Hashable {
    let start: Date
    let end: Date
    let kind: BlockKind

    var id: String {
        "\(Int(start.timeIntervalSince1970))-\(Int(end.timeIntervalSince1970))-\(kindKey)"
    }

    var title: String? {
        switch kind {
        case .free: return nil
        case .event(let t): return t
        case .subSlot(_, let t): return t
        }
    }

    var isFree: Bool { if case .free = kind { return true } else { return false } }
    var isEvent: Bool { if case .event = kind { return true } else { return false } }
    var isSubSlot: Bool { if case .subSlot = kind { return true } else { return false } }
    var isAvailable: Bool { isFree || isSubSlot }

    var parentEventID: String? {
        if case .subSlot(let pid, _) = kind { return pid } else { return nil }
    }

    var duration: TimeInterval { end.timeIntervalSince(start) }

    private var kindKey: String {
        switch kind {
        case .free: return "f"
        case .event(let t): return "e:\(t)"
        case .subSlot(let pid, _): return "s:\(pid)"
        }
    }
}

struct FreeRange: Hashable {
    let start: Date
    let end: Date
    var duration: TimeInterval { end.timeIntervalSince(start) }
}

struct DaySlots: Identifiable {
    let date: Date
    let blocks: [TimeBlock]
    let freeRanges: [FreeRange]
    var id: TimeInterval { date.timeIntervalSince1970 }
}

struct BusyEvent {
    let title: String
    let start: Date
    let end: Date
}

struct CalendarInfo: Identifiable {
    let id: String
    let title: String
    let sourceTitle: String
    let color: CGColor?
}
