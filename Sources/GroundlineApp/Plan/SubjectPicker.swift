import SwiftUI

/// What to capture, as a row of pictures.
struct SubjectPicker: View {
    enum Size {
        case toolbar
        case start
    }

    let size: Size
    /// Nil when nothing has been picked yet.
    var selection: PlanEditor.Mode?
    let pick: (PlanEditor.Mode) -> Void
    @State private var hovered: PlanEditor.Mode?

    var body: some View {
        HStack(spacing: 2) {
            ForEach(PlanEditor.Mode.allCases, id: \.self) { mode in
                Button { pick(mode) } label: {
                    VStack(spacing: size == .start ? 4 : 1) {
                        SubjectIcon(mode: mode).stroke(style: StrokeStyle(lineWidth: size == .start ? 1.5 : 1.25, lineCap: .round, lineJoin: .round))
                            .frame(width: size == .start ? 34 : 20, height: size == .start ? 34 : 20)
                        Text(mode.rawValue).font(.system(size: size == .start ? 13 : 10))
                    }
                    .foregroundStyle(size == .start || mode == selection ? .primary : .secondary)
                    .frame(width: size == .start ? 68 : 50, height: size == .start ? 70 : 38)
                    .background(.primary.opacity(mode == selection ? 0.12 : mode == hovered ? 0.06 : 0), in: .rect(cornerRadius: size == .start ? 10 : 7))
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .onHover { hovered = $0 ? mode : hovered == mode ? nil : hovered }
                .accessibilityLabel(mode.rawValue)
                .accessibilityAddTraits(mode == selection ? .isSelected : [])
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Subject")
    }
}

/// Line drawings on a grid of 24.
struct SubjectIcon: Shape {
    let mode: PlanEditor.Mode

    private var lines: [[Double]] {
        switch mode {
        case .map: [[3, 15, 9, 6, 21, 6, 15, 15, 3, 15], [7, 15, 13, 6], [11, 15, 17, 6]]
        case .model: [[4, 20, 4, 9, 9, 6, 9, 20], [9, 11, 15, 11, 15, 20], [15, 20, 15, 4, 20, 7, 20, 20], [3, 20, 21, 20], [12, 14, 12, 14.01], [12, 17, 12, 17.01]]
        case .road: [[8, 4, 4, 20], [16, 4, 20, 20], [12, 5, 12, 7], [12, 11, 12, 13], [12, 17, 12, 20]]
        case .orbit: [[4, 11, 12, 4, 20, 11], [6, 10, 6, 20, 18, 20, 18, 10], [10, 20, 10, 14, 14, 14, 14, 20]]
        case .tower: [[12, 3, 12, 6], [8, 21, 12, 6, 16, 21], [9.6, 15, 14.4, 15], [10.8, 10.5, 13.2, 10.5], [9.6, 15, 15.2, 18], [14.4, 15, 8.8, 18]]
        case .facade: [[3, 6, 21, 6, 21, 18, 3, 18, 3, 6], [3, 10, 21, 10], [3, 14, 21, 14], [9, 6, 9, 10], [15, 6, 15, 10], [6, 10, 6, 14],
                       [12, 10, 12, 14], [18, 10, 18, 14], [9, 14, 9, 18], [15, 14, 15, 18]]
        case .points: [[6.5, 16.5, 10, 9.5], [12.5, 8.5, 16.5, 13.5]]
        case .paths: [[9, 10, 15, 10, 15, 15, 9, 15, 9, 10], [6, 20, 4, 15, 4, 8.5, 8.5, 4.5, 16, 4.5, 20, 8.5, 20, 15, 17, 19.5, 11, 20]]
        }
    }

    func path(in rect: CGRect) -> Path {
        let scale = min(rect.width, rect.height) / 24
        return Path { path in
            for line in lines {
                path.addLines(stride(from: 0, to: line.count, by: 2).map { CGPoint(x: line[$0], y: line[$0 + 1]) })
            }
            guard mode == .points else { return }
            for (x, y) in [(5.0, 18.0), (11, 7.5), (18, 15)] { path.addEllipse(in: CGRect(x: x - 1.5, y: y - 1.5, width: 3, height: 3)) }
        }
        .applying(CGAffineTransform(translationX: rect.minX, y: rect.minY).scaledBy(x: scale, y: scale))
    }
}
