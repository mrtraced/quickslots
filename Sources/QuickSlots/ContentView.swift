import AppKit
import SwiftUI

/// Root router. Swaps between screens; each one lives in its own file (`MainView`,
/// `CalendarPickerView`, `WelcomeView`, …).
///
/// The view model is owned by `AppDelegate` rather than created here, so the menu-bar
/// right-click menu can read and drive the same state directly.
struct ContentView: View {
    @ObservedObject var vm: SlotsViewModel

    var body: some View {
        ZStack {
            switch vm.screen {
            case .welcome:
                WelcomeView(vm: vm)
                    .transition(.opacity.combined(with: .scale(scale: 0.97)))
            case .access:
                AccessPromptView(vm: vm)
                    .transition(.opacity.combined(with: .scale(scale: 0.97)))
            case .onboardingCalendars:
                CalendarPickerView(vm: vm, isOnboarding: true)
                    .transition(.opacity)
            case .settings:
                CalendarPickerView(vm: vm, isOnboarding: false)
                    .transition(.opacity)
            case .shortcuts:
                ShortcutsView(vm: vm)
                    .transition(.opacity)
            case .main:
                MainView(vm: vm)
                    // Force a clean re-render when days populate. Without this, the first
                    // post-access-grant recompute updates @Published days but the popover
                    // subtree doesn't always re-evaluate — the user sees "Loading…" until
                    // they round-trip through Settings, which toggles `screen` and rebuilds
                    // the subtree. Bumping `dataVersion` here matches that effect.
                    .id(vm.dataVersion)
                    .transition(.opacity)
            }
        }
        // Short enough that gear → settings doesn't feel laggy, long enough to read as
        // a transition rather than a snap.
        .animation(.easeInOut(duration: 0.10), value: vm.screen)
        .frame(width: vm.windowWidth)
        // The panel's native contentView is an NSVisualEffectView (set up in
        // QuickSlotsApp), which paints the live blur ("liquid glass") behind everything.
        // We just need a thin border on top here for definition. Clear background lets
        // the visual effect show through.
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(Color.white.opacity(0.10), lineWidth: 0.5)
        )
        .task { await vm.bootstrap() }
    }
}
