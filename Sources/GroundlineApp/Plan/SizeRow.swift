import SwiftUI

/// One ring, path or thing to avoid in a list, with up to two lengths. The selected one's can be typed.
struct SizeRow: View {
    struct Length {
        let name: String
        let value: Double
        let set: (Double) -> Void
    }

    let name: String
    let isSelected: Bool
    let first, second: Length?
    let pick: () -> Void
    @State private var isHovered = false

    fileprivate static let width = 48.0

    var body: some View {
        Group {
            if isSelected { row } else { Button(action: pick) { row }.buttonStyle(.plain) }
        }
        .onHover { isHovered = $0 }
        .accessibilityElement(children: .contain)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    private var row: some View {
        HStack(spacing: 4) {
            Text(name).lineLimit(1).truncationMode(.tail).frame(maxWidth: .infinity, alignment: .leading)
            column(first)
            column(second)
        }
        .monospacedDigit()
        .padding(.horizontal, 8)
        .frame(height: 26)
        .background(.primary.opacity(isSelected ? 0.1 : isHovered ? 0.05 : 0), in: .rect(cornerRadius: 6))
        .contentShape(.rect)
    }

    @ViewBuilder private func column(_ length: Length?) -> some View {
        Group {
            if let length, isSelected { LengthField(name: length.name, value: length.value, digits: 0...1, set: length.set) } else {
                Text(length.map { "\($0.value.formatted(.number.precision(.fractionLength(0...1)))) m" } ?? "")
            }
        }
        .frame(width: Self.width, alignment: .trailing)
    }
}

/// What the lengths in the rows below it are.
struct SizeHeader: View {
    let name, first, second: String

    var body: some View {
        HStack(spacing: 4) {
            Text(name).frame(maxWidth: .infinity, alignment: .leading)
            Text(first).frame(width: SizeRow.width, alignment: .trailing)
            Text(second).frame(width: SizeRow.width, alignment: .trailing)
        }
        .foregroundStyle(.secondary)
        .padding(.horizontal, 8)
        .accessibilityHidden(true)
    }
}

/// Metres that can be typed.
struct LengthField: View {
    let name: String
    let value: Double
    var digits = 1...1
    let set: (Double) -> Void
    @State private var typed = 0.0
    @FocusState private var isFocused: Bool

    /// What it shows, so nothing is ever "-0.0".
    private var shown: Double { abs(value) < 0.05 ? 0 : (value * 10).rounded() / 10 }

    var body: some View {
        TextField(name, value: $typed, format: .number.precision(.fractionLength(digits)))
            .multilineTextAlignment(.trailing)
            .monospacedDigit()
            .focused($isFocused)
            .labelsHidden()
            .onSubmit(send)
            .onChange(of: isFocused) { if !isFocused { send() } }
            .onChange(of: shown, initial: true) { typed = shown }
    }

    private func send() {
        if abs(typed - shown) > 0.04 { set(typed) }
        // It can end up somewhere else, when something is in the way.
        typed = shown
    }
}
