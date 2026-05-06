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
    private var statusItem: NSStatusItem!
    private var panel: QuickSlotsPanel!
    private var hostingController: NSHostingController<ContentView>!
    private var globalClickMonitor: Any?

    func applicationDidFinishLaunching(_ notification: Notification) {
        setupStatusItem()
        setupPanel()
    }

    func applicationWillTerminate(_ notification: Notification) {
        if let monitor = globalClickMonitor {
            NSEvent.removeMonitor(monitor)
        }
    }

    private func setupStatusItem() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        guard let button = statusItem.button else { return }
        if let image = NSImage(systemSymbolName: "calendar.badge.clock",
                               accessibilityDescription: "QuickSlots") {
            image.isTemplate = true
            button.image = image
        } else {
            // Fallback so the icon is at least clickable even if SF Symbol is missing
            button.title = "QS"
        }
        button.action = #selector(togglePanel(_:))
        button.target = self
    }

    private func setupPanel() {
        hostingController = NSHostingController(rootView: ContentView())

        panel = QuickSlotsPanel(
            contentRect: NSRect(x: 0, y: 0, width: 340, height: 200),
            styleMask: [.nonactivatingPanel, .fullSizeContentView, .borderless, .resizable],
            backing: .buffered,
            defer: false
        )
        panel.contentViewController = hostingController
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
        // Floor on user-initiated resize.
        panel.minSize = NSSize(width: 280, height: 240)
    }

    @objc private func togglePanel(_ sender: Any?) {
        if panel.isVisible {
            hidePanel()
        } else {
            showPanel()
        }
    }

    private func showPanel() {
        sizePanelToContent()
        positionPanel()
        panel.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        installGlobalClickMonitor()
    }

    /// Snaps the panel to SwiftUI's natural content height, capped at 80% of the visible
    /// screen. The user can still drag the bottom edge to grow it further during a session
    /// (the next show resnaps to natural size — intentional, so a stale drag from a
    /// previous open doesn't stick around).
    private func sizePanelToContent() {
        let view = hostingController.view
        let proposedWidth = panel.frame.width
        let screenH = NSScreen.main?.visibleFrame.height ?? 800
        let maxH = screenH * 0.80
        // fittingSize returns SwiftUI's intrinsic size given the current width; reset
        // the width constraint first so it's actually consulted.
        view.setFrameSize(NSSize(width: proposedWidth, height: 1))
        let fitting = view.fittingSize
        let h = min(max(fitting.height, 240), maxH)
        var frame = panel.frame
        frame.size = NSSize(width: proposedWidth, height: h)
        panel.setFrame(frame, display: false)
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
}
