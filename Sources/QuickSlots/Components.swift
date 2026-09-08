import SwiftUI

/// Compact pill-style segmented control. Used for duration, day count, and opt mode.
///
/// `fillWidth` controls whether segments stretch to fill the available width (the
/// full-row pickers) or hug their labels (the inline opt-mode picker in the header).
struct SegmentedTabs<T: Hashable>: View {
    let options: [T]
    let labelFor: (T) -> String
    @Binding var selection: T
    let hotkey: (Int) -> KeyEquivalent?
    var fillWidth: Bool = true
    var fontSize: CGFloat = 11

    var body: some View {
        HStack(spacing: 0) {
            ForEach(Array(options.enumerated()), id: \.offset) { idx, opt in
                Button(action: { selection = opt }) {
                    Text(labelFor(opt))
                        .font(.system(size: fontSize, weight: .medium, design: .monospaced))
                        .lineLimit(1)
                        .frame(maxWidth: fillWidth ? .infinity : nil)
                        .padding(.horizontal, fillWidth ? 0 : 6)
                        .padding(.vertical, 5)
                        .background(
                            RoundedRectangle(cornerRadius: 5)
                                .fill(selection == opt ? Color.accentColor.opacity(0.85) : Color.clear)
                        )
                        .foregroundStyle(selection == opt ? Color.white : Color.primary)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .focusable(false)
                .if(hotkey(idx) != nil) { v in
                    v.keyboardShortcut(hotkey(idx)!, modifiers: [])
                }
            }
        }
        .padding(2)
        .background(
            RoundedRectangle(cornerRadius: 7)
                .fill(Color.secondary.opacity(0.12))
        )
        .if(!fillWidth) { $0.fixedSize() }
    }
}

/// Footer control for picking whose 9–5 the times should also be rendered in.
struct RecipientTZMenu: View {
    @ObservedObject var vm: SlotsViewModel

    var body: some View {
        Menu {
            if vm.recipientTZID != nil {
                Button {
                    vm.recipientTZID = nil
                } label: {
                    Label("Same as me", systemImage: "arrow.uturn.backward")
                }
                Divider()
            }
            if !vm.favoriteTZIDs.isEmpty {
                Section("Favorites") {
                    ForEach(vm.favoriteTZIDs, id: \.self) { id in
                        Button(SlotsViewModel.tzShortName(forID: id)) {
                            vm.recipientTZID = id
                        }
                    }
                }
            }
            Section("Common") {
                Menu("US") {
                    tzButton("America/Los_Angeles")
                    tzButton("America/Denver")
                    tzButton("America/Chicago")
                    tzButton("America/New_York")
                }
                Menu("Europe") {
                    tzButton("Europe/London")
                    tzButton("Europe/Berlin")
                    tzButton("Europe/Paris")
                    tzButton("Europe/Madrid")
                }
                Menu("Asia · Pacific") {
                    tzButton("Asia/Tokyo")
                    tzButton("Asia/Singapore")
                    tzButton("Asia/Kolkata")
                    tzButton("Australia/Sydney")
                }
                Menu("UTC") {
                    tzButton("UTC")
                }
            }
        } label: {
            HStack(spacing: 3) {
                Text(vm.recipientTZAbbrev)
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundStyle(vm.recipientIsDifferentFromLocal ? .primary : .tertiary)
                Image(systemName: "chevron.down")
                    .font(.system(size: 7))
                    .foregroundStyle(.tertiary)
            }
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
        .help("Recipient timezone")
    }

    private func tzButton(_ id: String) -> some View {
        Button(SlotsViewModel.tzShortName(forID: id)) {
            vm.recipientTZID = id
        }
    }
}

extension View {
    @ViewBuilder
    func `if`<Content: View>(_ condition: Bool, transform: (Self) -> Content) -> some View {
        if condition { transform(self) } else { self }
    }
}
