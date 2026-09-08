import Foundation

/// Short-lived session restore. Toggles and expansions survive a popover dismiss for
/// `sessionTTL` so reopening mid-compose doesn't lose the selection, but a stale
/// session from hours ago doesn't silently apply to a fresh set of days.
@MainActor
extension SlotsViewModel {

    func saveSession() {
        defaults.set(Date().timeIntervalSince1970, forKey: kSessionTimestamp)
        defaults.set(Array(toggled), forKey: kSessionToggled)
        defaults.set(Array(expandedEvents), forKey: kSessionExpanded)
    }

    func clearSession() {
        defaults.removeObject(forKey: kSessionTimestamp)
        defaults.removeObject(forKey: kSessionToggled)
        defaults.removeObject(forKey: kSessionExpanded)
    }

    func restoreSessionIfFresh() {
        let ts = defaults.double(forKey: kSessionTimestamp)
        guard ts > 0 else { return }
        let age = Date().timeIntervalSince1970 - ts
        if age > sessionTTL {
            clearSession()
            return
        }
        if let t = defaults.array(forKey: kSessionToggled) as? [String] {
            toggled = Set(t)
        }
        if let e = defaults.array(forKey: kSessionExpanded) as? [String] {
            expandedEvents = Set(e)
        }
    }
}
