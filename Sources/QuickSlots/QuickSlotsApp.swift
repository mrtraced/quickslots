import AppKit
import SwiftUI

@main
struct QuickSlotsApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var appDelegate

    var body: some Scene {
        // App needs at least one Scene. Settings doesn't show until user invokes it
        // (we never do, since we drive everything through the menu bar status item).
        Settings {
            EmptyView()
        }
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    /// The single view model, owned here so the menu-bar menu can drive it directly and
    /// reflect live state (what's copyable, whether undo is available) in its items.
    /// `ContentView` observes this same instance.
    private let viewModel = SlotsViewModel()
    private var statusItem: NSStatusItem!
    private var panel: QuickSlotsPanel!
    private var hostingController: NSHostingController<ContentView>!
    private var globalClickMonitor: Any?
    private var sizeObservation: NSKeyValueObservation?
    private var applyingPanelSize = false

    func applicationDidFinishLaunching(_ notification: Notification) {
        setupStatusItem()
        setupPanel()
        // The view-model posts this whenever a setting that affects size changes
        // (day count, density, columns, screen). We refit on a runloop tick later so
        // SwiftUI has finished its render pass.
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleContentSizeMayHaveChanged),
            name: .qsContentSizeMayHaveChanged,
            object: nil
        )
    }

    @objc private func handleContentSizeMayHaveChanged() {
        guard panel?.isVisible == true else { return }
        // Two-pass refit: first runs after the immediate SwiftUI re-render; second
        // catches any deferred layout (e.g. ScrollView contents that recompute after
        // their parent settles). Without the second pass, going from 10 → 3 days kept
        // the panel at the old taller size because fittingSize was read before the
        // shorter content had finalized.
        DispatchQueue.main.async { [weak self] in self?.applyPreferredSizeToPanel() }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [weak self] in
            self?.applyPreferredSizeToPanel()
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        if let monitor = globalClickMonitor {
            NSEvent.removeMonitor(monitor)
        }
    }

    private func setupStatusItem() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        guard let button = statusItem.button else { return }
        // Prefer the bundled vector menu-bar icon (Assets.xcassets/MenuBarIcon).
        // SF Symbol is a fallback for when the asset catalog isn't available
        // (e.g. running unbundled during dev), and "QS" is a final fallback so
        // the status item is at least clickable.
        if let image = NSImage(named: "MenuBarIcon") {
            image.isTemplate = true
            // Status-bar icons render best when sized to ~18pt; the source SVG
            // viewBox is 20×20, so we set an explicit point size to keep optical
            // alignment consistent regardless of the asset's natural dimensions.
            image.size = NSSize(width: 18, height: 18)
            button.image = image
        } else if let image = NSImage(systemSymbolName: "calendar.badge.clock",
                                      accessibilityDescription: "QuickSlots") {
            image.isTemplate = true
            button.image = image
        } else {
            button.title = "QS"
        }
        // Right-click needs its own event: by default NSStatusItem buttons only send on
        // left mouse up, so a secondary click would just toggle the panel.
        button.sendAction(on: [.leftMouseUp, .rightMouseUp])
        button.action = #selector(statusItemClicked(_:))
        button.target = self
    }

    @objc private func statusItemClicked(_ sender: Any?) {
        let isRightClick = NSApp.currentEvent?.type == .rightMouseUp
            || NSApp.currentEvent?.modifierFlags.contains(.control) == true
        if isRightClick {
            showContextMenu()
        } else {
            togglePanel(sender)
        }
    }

    /// Secondary-click menu on the menu-bar icon. Assigning `statusItem.menu` and then
    /// clicking the button is the supported way to pop a menu at the status item; it's
    /// cleared immediately after so left-click keeps toggling the panel instead of
    /// opening this menu.
    private func showContextMenu() {
        let menu = NSMenu()
        // We set `isEnabled` from view-model state below, so opt out of AppKit's
        // responder-chain auto-enabling, which would override it.
        menu.autoenablesItems = false

        // Masks are explicit because NSMenuItem defaults to ⌘ alone, which would render
        // Redo as ⌘Z and collide with Undo.
        let items: [(String, Selector?, String, NSEvent.ModifierFlags, Bool)] = [
            (panel.isVisible ? "Hide QuickSlots" : "Open QuickSlots",
             #selector(menuTogglePanel), "", [], true),
            ("", nil, "", [], true),  // separator
            ("Copy Times", #selector(menuCopyTimes), "c", .command, viewModel.hasAccess),
            ("", nil, "", [], true),
            ("Undo", #selector(menuUndo), "z", .command, viewModel.canUndo),
            ("Redo", #selector(menuRedo), "z", [.command, .shift], viewModel.canRedo),
            ("", nil, "", [], true),
            ("Settings…", #selector(menuOpenSettings), ",", .command, true),
            ("Keyboard Shortcuts", #selector(menuOpenShortcuts), "", [], true),
            ("Refresh", #selector(menuRefresh), "r", .command, viewModel.hasAccess),
            ("", nil, "", [], true),
            ("About QuickSlots", #selector(menuAbout), "", [], true),
            ("Quit QuickSlots", #selector(menuQuit), "q", .command, true),
        ]
        for (title, selector, key, mask, enabled) in items {
            guard let selector, !title.isEmpty else { menu.addItem(.separator()); continue }
            let item = NSMenuItem(title: title, action: selector, keyEquivalent: key)
            item.keyEquivalentModifierMask = mask
            item.target = self
            item.isEnabled = enabled
            menu.addItem(item)
        }

        statusItem.menu = menu
        statusItem.button?.performClick(nil)
        statusItem.menu = nil
    }

    @objc private func menuTogglePanel() { togglePanel(nil) }

    /// Items that change which screen is showing need the panel up first, or the user
    /// picks "Settings…" and nothing appears.
    private func showingPanel(_ body: () -> Void) {
        if !panel.isVisible { showPanel() }
        body()
    }

    @objc private func menuUndo() { showingPanel { viewModel.undo() } }
    @objc private func menuRedo() { showingPanel { viewModel.redo() } }
    @objc private func menuOpenSettings() { showingPanel { viewModel.openSettings() } }
    @objc private func menuOpenShortcuts() { showingPanel { viewModel.openShortcuts() } }
    @objc private func menuRefresh() { showingPanel { viewModel.refresh() } }

    /// Copies without opening the panel — the whole point of having it in this menu.
    /// If the popover has never been shown, `ContentView`'s `.task` hasn't run, so
    /// `days` is empty and a copy would silently produce "(no openings found)";
    /// bootstrap first in that case.
    @objc private func menuCopyTimes() {
        Task { @MainActor in
            if viewModel.days.isEmpty { await viewModel.bootstrap() }
            viewModel.copyToClipboard()
            hidePanel()
        }
    }

    @objc private func menuAbout() {
        hidePanel()
        // LSUIElement apps aren't active by default; without this the About window opens
        // behind whatever the user was looking at.
        NSApp.activate(ignoringOtherApps: true)
        NSApp.orderFrontStandardAboutPanel(nil)
    }

    @objc private func menuQuit() { NSApp.terminate(nil) }

    private func setupPanel() {
        hostingController = NSHostingController(rootView: ContentView(vm: viewModel))
        // Mirror SwiftUI's intrinsic size into the host's preferredContentSize so we
        // can observe it and resize the panel whenever content height changes (day count,
        // event expansion, screen toggle, etc.). Without this the panel keeps whatever
        // height it was last set to.
        hostingController.sizingOptions = [.preferredContentSize]
        sizeObservation = hostingController.observe(
            \.preferredContentSize, options: [.new]
        ) { [weak self] _, _ in
            // Defer to the next runloop tick. Setting frame synchronously inside this
            // callback can land inside an in-progress SwiftUI display-list render, which
            // triggers NSView setFrame → autoresizing constraint update → re-entrant
            // NSISEngine solver → stack overflow.
            DispatchQueue.main.async { self?.applyPreferredSizeToPanel() }
        }

        panel = QuickSlotsPanel(
            contentRect: NSRect(x: 0, y: 0, width: 340, height: 200),
            styleMask: [.nonactivatingPanel, .fullSizeContentView, .borderless],
            backing: .buffered,
            defer: false
        )

        // Liquid glass: an NSVisualEffectView is the panel's native contentView, with
        // the SwiftUI hosting view layered on top. Bridging NSVisualEffectView through
        // SwiftUI's `.background(NSViewRepresentable)` caused AppKit's auto-layout solver
        // to recurse forever (sample(1) caught the app spinning in
        // `NSViewRepresentable._layoutOptions`); installing it natively avoids the
        // SwiftUI ↔ AppKit sizing handshake entirely.
        let backdrop = NSVisualEffectView()
        backdrop.material = .popover
        backdrop.blendingMode = .behindWindow
        backdrop.state = .active
        backdrop.isEmphasized = false
        backdrop.wantsLayer = true
        backdrop.layer?.cornerRadius = 12
        backdrop.layer?.masksToBounds = true

        let hostView = hostingController.view
        hostView.translatesAutoresizingMaskIntoConstraints = false
        backdrop.addSubview(hostView)
        // Pin top+leading only. Height/width come from the SwiftUI host's intrinsic
        // size — which is what `sizingOptions = .preferredContentSize` mirrors. Pinning
        // all four edges forces hostView to take backdrop's size regardless of SwiftUI's
        // `.frame(width:)`, so preferredContentSize never changes and the columns picker
        // appears to do nothing. Since the panel auto-resizes to host's preferred size,
        // host == backdrop visually anyway.
        NSLayoutConstraint.activate([
            hostView.topAnchor.constraint(equalTo: backdrop.topAnchor),
            hostView.leadingAnchor.constraint(equalTo: backdrop.leadingAnchor),
        ])
        panel.contentView = backdrop

        panel.isReleasedWhenClosed = false
        panel.level = .statusBar
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.isMovableByWindowBackground = false
        panel.isMovable = false
        panel.hasShadow = true
        panel.backgroundColor = .clear
        panel.titlebarAppearsTransparent = true
        panel.titleVisibility = .hidden
        panel.standardWindowButton(.closeButton)?.isHidden = true
        panel.standardWindowButton(.miniaturizeButton)?.isHidden = true
        panel.standardWindowButton(.zoomButton)?.isHidden = true
        // Auto-resize bounds. Panel isn't user-resizable (no .resizable in styleMask),
        // but minSize still gates programmatic shrinks via setFrame.
        panel.minSize = NSSize(width: 200, height: 200)
    }

    @objc private func togglePanel(_ sender: Any?) {
        if panel.isVisible {
            hidePanel()
        } else {
            showPanel()
        }
    }

    private func showPanel() {
        applyPreferredSizeToPanel()
        positionPanel()
        panel.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        installGlobalClickMonitor()
    }

    /// Resize the panel to match the SwiftUI content's intrinsic height, capped at 80%
    /// of the visible screen, and keep the top edge anchored to where it was (so the
    /// panel stays glued to the menu bar instead of drifting away when content shrinks).
    /// Called both on show and from the preferredContentSize KVO observer so the panel
    /// tracks every content-driven height change.
    private func applyPreferredSizeToPanel() {
        // Reentrancy guard: setFrame can synchronously trigger another preferredContentSize
        // update via the SwiftUI/AppKit layout chain, which would queue another callback
        // and snowball.
        guard !applyingPanelSize else { return }
        // Invalidate any cached intrinsic size, then flush layout so fittingSize reflects
        // the *current* SwiftUI tree, not whatever it was before the recent state change.
        let view = hostingController.view
        view.invalidateIntrinsicContentSize()
        view.layoutSubtreeIfNeeded()
        let fitting = view.fittingSize
        // Use fittingSize alone — `max(fittingSize, preferredContentSize)` lets a stale
        // preferredContentSize trump a fresh, smaller fittingSize, blocking shrinks.
        let preferredW = fitting.width
        let preferredH = fitting.height
        guard preferredW > 0, preferredH > 0 else { return }
        let screenH = NSScreen.main?.visibleFrame.height ?? 800
        let maxH = screenH * 0.80
        let newH = max(min(preferredH, maxH), 200)
        let newW = max(preferredW, 200)
        var frame = panel.frame
        let oldH = frame.height
        if abs(oldH - newH) < 0.5 && abs(frame.width - newW) < 0.5 { return }
        applyingPanelSize = true
        defer { applyingPanelSize = false }
        // NSWindow origins are bottom-left. To keep the top edge fixed as the panel
        // shrinks/grows, shift origin.y by the height delta.
        frame.origin.y += (oldH - newH)
        frame.size = NSSize(width: newW, height: newH)
        panel.setFrame(frame, display: true, animate: true)
    }

    func hidePanel() {
        panel.orderOut(nil)
        if let monitor = globalClickMonitor {
            NSEvent.removeMonitor(monitor)
            globalClickMonitor = nil
        }
    }

    private func positionPanel() {
        guard let button = statusItem.button,
              let buttonWindow = button.window else { return }
        let buttonRect = button.convert(button.bounds, to: nil)
        let screenRect = buttonWindow.convertToScreen(buttonRect)

        var panelFrame = panel.frame
        panelFrame.origin.x = screenRect.midX - panelFrame.width / 2
        panelFrame.origin.y = screenRect.minY - panelFrame.height - 4

        if let screen = NSScreen.main {
            let vf = screen.visibleFrame
            if panelFrame.maxX > vf.maxX - 4 { panelFrame.origin.x = vf.maxX - panelFrame.width - 4 }
            if panelFrame.minX < vf.minX + 4 { panelFrame.origin.x = vf.minX + 4 }
            if panelFrame.minY < vf.minY + 4 { panelFrame.origin.y = vf.minY + 4 }
        }
        panel.setFrame(panelFrame, display: true)
    }

    /// Dismiss the panel when the user clicks anywhere outside it.
    private func installGlobalClickMonitor() {
        if globalClickMonitor != nil { return }
        globalClickMonitor = NSEvent.addGlobalMonitorForEvents(
            matching: [.leftMouseDown, .rightMouseDown]
        ) { [weak self] _ in
            self?.hidePanel()
        }
    }
}

/// Custom NSPanel that can become key (so SwiftUI controls receive input) without
/// stealing focus aggressively.
final class QuickSlotsPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
    /// Snappier resize than the AppKit default (~0.2s) so the popover feels live without
    /// dragging through the change.
    override func animationResizeTime(_ newFrame: NSRect) -> TimeInterval { 0.06 }
}
