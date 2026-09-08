import Foundation

/// ⌘Z / ⇧⌘Z over selection changes.
///
/// Scope is deliberately narrow: this covers what clicking does — including/excluding
/// slots, expanding and collapsing events, and the day-level mass actions. Anything that
/// regenerates `days` (duration, day count, availability window, a calendar edit) mints
/// new block ids, so a snapshot taken beforehand would restore ids that no longer match
/// anything on screen. Those paths call `clearUndo()` instead.
@MainActor
extension SlotsViewModel {

    var canUndo: Bool { !undoStack.isEmpty }
    var canRedo: Bool { !redoStack.isEmpty }

    private var currentSnapshot: SelectionSnapshot {
        SelectionSnapshot(toggled: toggled, expandedEvents: expandedEvents)
    }

    /// Runs `body`, recording the prior selection so it can be restored. A no-op `body`
    /// records nothing — that's what keeps a click on an already-expanded event, or an
    /// "all" on a day that's already fully included, from burning an undo step.
    func withUndo(_ body: () -> Void) {
        let before = currentSnapshot
        body()
        guard before != currentSnapshot else { return }
        undoStack.append(before)
        if undoStack.count > maxUndoDepth { undoStack.removeFirst() }
        // Acting after an undo abandons the branch that was ahead of us — the standard
        // linear-history behavior, and the reason redo is only reachable straight after
        // an undo.
        redoStack.removeAll()
    }

    func undo() {
        guard let previous = undoStack.popLast() else { return }
        redoStack.append(currentSnapshot)
        apply(previous)
    }

    func redo() {
        guard let next = redoStack.popLast() else { return }
        undoStack.append(currentSnapshot)
        apply(next)
    }

    func clearUndo() {
        undoStack.removeAll()
        redoStack.removeAll()
    }

    private func apply(_ snapshot: SelectionSnapshot) {
        toggled = snapshot.toggled
        expandedEvents = snapshot.expandedEvents
        // Expanding/collapsing changes how many chips render, so the panel needs a refit.
        postResizeRequest()
    }
}
