import SwiftUI

struct WikiDropdownSelection {
    let finish: (@escaping () -> Void) -> Void

    func callAsFunction(_ action: @escaping () -> Void) {
        finish(action)
    }
}

struct WikiDropdown<LabelContent: View, Rows: View>: View {

    let title: String
    @ViewBuilder let label: () -> LabelContent
    @ViewBuilder let rows: (WikiDropdownSelection) -> Rows
    @State private var isOpen = false
    @State private var pendingAction: (() -> Void)?

    var body: some View {
        Button { isOpen = true } label: { label() }
            .buttonStyle(.plain)
            .popover(isPresented: $isOpen) {
                VStack(alignment: .leading, spacing: 8) {
                    Text(title)
                        .font(CodexType.title)
                        .accessibilityAddTraits(.isHeader)
                    ViewThatFits(in: .vertical) {
                        optionRows.fixedSize(horizontal: false, vertical: true)
                        ScrollView { optionRows }
                    }
                }
                .padding(12)
                .frame(idealWidth: 320, maxWidth: 360, maxHeight: 420)
                .presentationBackground(Palette.paper)
                .presentationCompactAdaptation(.popover)
                .onDisappear {
                    let action = pendingAction
                    pendingAction = nil
                    action?()
                }
            }
    }

    private var optionRows: some View {
        VStack(alignment: .leading, spacing: 5) {
            rows(WikiDropdownSelection { action in
                pendingAction = action
                isOpen = false
            })
        }
    }
}

struct WikiDropdownLabel: View {
    let value: String
    var icon: String?
    var title: String?

    var body: some View {
        HStack(spacing: 8) {
            if let icon { Image(systemName: icon).foregroundStyle(Palette.blue) }
            if let title {
                Text(title).foregroundStyle(Palette.secondaryInk)
                Spacer(minLength: 6)
            }
            Text(value)
                .fontWeight(.semibold)
                .lineLimit(2)
            Image(systemName: "chevron.down")
                .font(CodexType.label)
                .foregroundStyle(Palette.blue)
                .accessibilityHidden(true)
        }
        .font(CodexType.body)
        .padding(.horizontal, 8)
        .frame(minHeight: 44)
        .wikiSidebarCard()
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }
}

struct WikiDropdownRow: View {
    let title: String
    var icon: String?
    var selected = false
    var destructive = false
    let action: () -> Void
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                if let icon { Image(systemName: icon).foregroundStyle(Palette.secondaryInk) }
                Text(title)
                    .foregroundStyle(destructive ? Palette.red : Palette.ink)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 4)
                if selected {
                    Image(systemName: "checkmark")
                        .font(CodexType.label)
                        .foregroundStyle(Palette.blue)
                        .accessibilityHidden(true)
                }
            }
            .font(CodexType.body)
            .padding(.horizontal, 5)
            .wikiSidebarRow(selected: selected)
        }
        .buttonStyle(.plain)
        .opacity(isEnabled ? 1 : 0.5)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

struct WikiChoiceDropdown<Value: Hashable>: View {
    let title: String
    @Binding var selection: Value
    let options: [Value]
    var icon: String?
    var showsTitle = false
    let name: (Value) -> String

    var body: some View {
        WikiDropdown(title: title) {
            WikiDropdownLabel(value: name(selection), icon: icon, title: showsTitle ? title : nil)
        } rows: { select in
            ForEach(options, id: \.self) { option in
                WikiDropdownRow(title: name(option), selected: selection == option) {
                    select { selection = option }
                }
            }
        }
        .accessibilityLabel(title)
        .accessibilityValue(name(selection))
    }
}
