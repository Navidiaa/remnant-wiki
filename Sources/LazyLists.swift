import SwiftUI

struct MoreRowsButton: View {
    let count: Int
    @Binding var limit: Int
    var pageSize = 30
    var loadsOnScroll = true

    var body: some View {
        if limit < count {
            Button("显示更多（余 \(count - limit) 条）", action: loadPage)
                .frame(minHeight: 44)
                .onScrollVisibilityChange(threshold: 0.1) { visible in
                    if loadsOnScroll && visible { loadPage() }
                }
        }
    }

    private func loadPage() {
        limit += min(pageSize, max(0, count - limit))
    }
}

struct CatalogOptionPicker<Options: RandomAccessCollection>: View where Options.Element: Identifiable {
    let title: String
    let options: Options
    let label: (Options.Element) -> String
    var labelColor: ((Options.Element) -> Color)? = nil
    let select: (Options.Element) -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List(options) { option in
                Button {
                    select(option)
                    dismiss()
                } label: {
                    let text = Text(label(option))
                    (labelColor.map { text.foregroundColor($0(option)) } ?? text)
                        .frame(maxWidth: .infinity, minHeight: 48, alignment: .leading)
                        .contentShape(Rectangle())
                }
            }
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭", systemImage: "xmark") { dismiss() }
                }
            }
        }
    }
}
