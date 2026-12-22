import SwiftUI

/// A custom segmented control — bordered container, accent-filled selection.
/// Avoids the stock macOS segmented picker.
struct ThemedSegmented<T: Hashable>: View {
    @Binding var selection: T
    let options: [(value: T, label: String, systemImage: String, tint: Color)]

    var body: some View {
        HStack(spacing: 4) {
            ForEach(options, id: \.value) { option in
                let isSelected = option.value == selection
                Button {
                    selection = option.value
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: option.systemImage).font(.system(size: 10))
                        Text(option.label)
                            .font(.system(size: 12, weight: .medium, design: .monospaced))
                    }
                    .foregroundStyle(isSelected ? Theme.background : Theme.textSecondary)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 7)
                    .background(
                        RoundedRectangle(cornerRadius: Theme.radius - 1)
                            .fill(isSelected ? option.tint : Color.clear)
                    )
                }
                .buttonStyle(.plain)
            }
        }
        .padding(3)
        .themedPanel(Theme.background)
    }
}
