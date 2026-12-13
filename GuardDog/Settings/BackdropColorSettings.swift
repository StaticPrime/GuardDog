import SwiftUI

/// Settings' choice of background colour: one for every section, or rotating colours, where each section has its own.
struct BackdropColorSettings: View {
    private var choice: BackdropChoice { .shared }
    private var chosen: BackdropColor { choice.color }
    private var rotating: Bool { choice.rotating }

    var body: some View {
        Section("Background color") {
            HStack(spacing: 6) {
                ForEach(BackdropColor.allCases) { swatch($0) }
            }
            .frame(maxWidth: .infinity)
            .disabled(rotating)
            .opacity(rotating ? 0.35 : 1)
            Toggle(isOn: Binding(get: { rotating }, set: { choice.rotate($0) })) {
                Text("Rotating colors")
                Text("Each section has its own color.")
            }
        }
    }

    private func swatch(_ color: BackdropColor) -> some View {
        let selected = color == chosen && !rotating
        return Button { choice.choose(color) } label: {
            Circle()
                .fill(Theme.hex(color.pair.top))
                .frame(width: 22, height: 22)
                .overlay(Circle().strokeBorder(.primary.opacity(0.2)))
                .overlay {
                    if selected {
                        Image(systemName: "checkmark").font(.system(size: 11, weight: .bold)).foregroundStyle(.white)
                    }
                }
                .padding(3)
                .overlay { if selected { Circle().strokeBorder(.primary.opacity(0.7), lineWidth: 2) } }
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .help(color.name)
        .accessibilityLabel(color.name)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}
