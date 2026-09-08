import SwiftUI

/// A single slot cell. Free slots and sub-slots occupy one grid step; event chips span
/// as many steps as their duration covers.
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

    /// Tooltip. Chip titles are truncated hard (a one-cell chip fits a few characters), so
    /// the untruncated meeting name gets its own first line — that's what someone is
    /// hovering to find. Explanation follows underneath.
    private func helpText(included: Bool) -> String {
        var lines: [String] = []

        if let title = block.title {
            lines.append(title)
        }

        let span = "\(Self.timeFmt.string(from: block.start).lowercased())–"
            + "\(Self.timeFmt.string(from: block.end).lowercased())"
        var detail: [String] = [span]

        switch block.kind {
        case .free:
            detail.append(included ? "Open — click to exclude." : "Excluded — click to include.")
        case .event:
            detail.append("Busy — click to expand into available slots.")
        case .subSlot:
            detail.append(included
                ? "Offered over this event. Click to exclude, long-press to restore."
                : "Excluded. Click to include, long-press to restore.")
        }
        lines.append(detail.joined(separator: "  ·  "))

        if vm.isOutsideRecipientHours(block) {
            let t = vm.recipientTimeString(block.start)
            lines.append("This is \(t) for them — outside their \(vm.windowSummary) window.")
        }
        return lines.joined(separator: "\n")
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
