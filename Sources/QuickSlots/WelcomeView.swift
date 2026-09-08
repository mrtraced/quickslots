import AppKit
import SwiftUI

/// First-launch (and post-reset) introduction. Explains what the app does in three
/// short bullets, then routes the user into either the OS calendar-access prompt or
/// straight to the calendar picker if access is already granted.
struct WelcomeView: View {
    @ObservedObject var vm: SlotsViewModel

    var body: some View {
        VStack(spacing: 14) {
            Image(systemName: "calendar.badge.clock")
                .font(.system(size: 30))
                .foregroundStyle(.tint)
                .padding(.top, 4)
            Text("QuickSlots")
                .font(.system(size: 15, weight: .semibold, design: .monospaced))
            Text("Quickly share when you're free.")
                .font(.system(size: 11))
                .foregroundStyle(.secondary)

            VStack(alignment: .leading, spacing: 9) {
                explainRow(
                    icon: "calendar",
                    text: "Reads your calendars to find open time on the next few business days."
                )
                explainRow(
                    icon: "checkmark.circle",
                    text: "Click slots to choose which times to offer; long-press an event to break it into slots."
                )
                explainRow(
                    icon: "doc.on.clipboard",
                    text: "Copy a formatted message to paste in chat, email, or DMs."
                )
            }
            .padding(.vertical, 4)

            Button {
                Task { await vm.continueFromWelcome() }
            } label: {
                Text("Get Started")
                    .frame(maxWidth: .infinity)
            }
            .keyboardShortcut(.return, modifiers: [])
            .controlSize(.large)
            .buttonStyle(.borderedProminent)
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 18)
    }

    private func explainRow(icon: String, text: String) -> some View {
        HStack(alignment: .top, spacing: 9) {
            Image(systemName: icon)
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .frame(width: 14, alignment: .center)
                .padding(.top, 1)
            Text(text)
                .font(.system(size: 11))
                .foregroundStyle(.primary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// Shown when calendar access was denied (or revoked) — offers a re-request and a
/// shortcut into the right System Settings pane.
struct AccessPromptView: View {
    @ObservedObject var vm: SlotsViewModel

    var body: some View {
        VStack(spacing: 10) {
            Image(systemName: "calendar.badge.exclamationmark")
                .font(.system(size: 22))
                .foregroundStyle(.secondary)
            Text("Calendar access required")
                .font(.system(size: 12, weight: .medium))
            Text("Grant full access in System Settings → Privacy → Calendars.")
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
            HStack {
                Button("Request") { Task { await vm.requestAccess() } }
                Button("Open Settings") {
                    if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Calendars") {
                        NSWorkspace.shared.open(url)
                    }
                }
            }
        }
        .padding(16)
    }
}

/// Keyboard reference, reachable from the menu-bar right-click menu. Kept as a screen
/// rather than a tooltip pile so the shortcuts are discoverable at all.
struct ShortcutsView: View {
    @ObservedObject var vm: SlotsViewModel

    private static let shortcuts: [(keys: String, what: String)] = [
        ("1 / 2 / 3", "Switch to 30 / 45 / 60-minute slots"),
        ("⌘Z", "Undo the last selection change (repeatable)"),
        ("⇧⌘Z", "Redo"),
        ("⌘R", "Refresh calendars and reset every toggle"),
        ("⌘C", "Copy the formatted times and close"),
        ("⌘,", "Open settings"),
        ("↩", "Save and close settings"),
        ("Click", "Include or exclude a slot"),
        ("Click event", "Expand a busy block into offerable slots"),
        ("Long-press", "Collapse sub-slots back into the event"),
        ("Right-click day", "Include all, exclude all, copy to other days"),
    ]

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Button(action: vm.closeShortcuts) {
                    Image(systemName: "chevron.left")
                        .font(.system(size: 12, weight: .semibold))
                }
                .buttonStyle(.borderless)
                Text("Keyboard")
                    .font(.system(size: 12, weight: .semibold, design: .monospaced))
                    .foregroundStyle(.secondary)
                Spacer()
            }
            .padding(.horizontal, 12)
            .padding(.top, 10)
            .padding(.bottom, 8)

            Divider()

            VStack(alignment: .leading, spacing: 7) {
                ForEach(Self.shortcuts, id: \.keys) { row in
                    HStack(alignment: .top, spacing: 8) {
                        Text(row.keys)
                            .font(.system(size: 10, weight: .medium, design: .monospaced))
                            .foregroundStyle(.primary)
                            .frame(width: 78, alignment: .leading)
                        Text(row.what)
                            .font(.system(size: 10))
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)

            Divider()

            HStack {
                Spacer()
                Button("Done") { vm.closeShortcuts() }
                    .keyboardShortcut(.return, modifiers: [])
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
        }
    }
}
