import FlightCore
import SwiftUI

/// The flight from the side: the hill, the ceiling above it and the route between them.
/// Dragging a stop, or a survey's whole line, sets its height above the ground.
struct ProfileView: View {
    let editor: PlanEditor
    @State private var drag: Drag?
    @State private var isOverHandle = false

    private enum Grip: Equatable {
        case stop(Int)
        case survey
    }

    private struct Drag {
        let grip: Grip
        let from: Double
        /// Fixed when the drag starts, because the scale moves as the route does.
        let metresPerPoint: Double
        var moved = false
    }

    var body: some View {
        GeometryReader { space in
            if let path = editor.path, let plan = editor.plan {
                let scale = Scale(path, ceiling: plan.limits.ceiling, size: space.size)
                Canvas { context, _ in draw(path, ceiling: plan.limits.ceiling, scale, in: &context) }
                    .contentShape(.rect)
                    .gesture(dragging(path, scale))
                    .onContinuousHover { hover($0, path, scale) }
                    .pointerStyle(isOverHandle || drag != nil ? .rowResize : .default)
                    .accessibilityLabel("Height along the flight")
            }
        }
    }

    // MARK: Pointer

    private func dragging(_ path: FlightPath, _ scale: Scale) -> some Gesture {
        DragGesture(minimumDistance: 0)
            .onChanged { value in
                if drag == nil, let grip = grip(at: value.startLocation, path, scale), let from = height(of: grip) {
                    drag = Drag(grip: grip, from: from, metresPerPoint: scale.metresPerPoint)
                    if case .stop(let index) = grip { editor.selection = index }
                }
                guard let current = drag, current.moved || value.translation.height != 0 else { return }
                drag?.moved = true
                let height = current.from - value.translation.height * current.metresPerPoint
                switch current.grip {
                case .stop(let index): editor.setStopHeight(index, height)
                case .survey: editor.setSurveyHeight(height)
                }
            }
            .onEnded { _ in
                if drag?.moved == true { editor.commit() }
                drag = nil
            }
    }

    private func hover(_ phase: HoverPhase, _ path: FlightPath, _ scale: Scale) {
        switch phase {
        case .active(let point):
            isOverHandle = grip(at: point, path, scale) != nil
            if !editor.isPlaying, drag == nil { editor.cursor = scale.along(point.x) }
        case .ended:
            isOverHandle = false
            if !editor.isPlaying { editor.cursor = nil }
        }
    }

    private func grip(at point: CGPoint, _ path: FlightPath, _ scale: Scale) -> Grip? {
        switch editor.plan?.route {
        case .points:
            let near = path.marks.compactMap { mark -> (index: Int, distance: Double)? in
                guard case .stop(let index) = mark.kind else { return nil }
                return (index, hypot(scale.x(mark.along) - point.x, scale.y(mark.height) - point.y))
            }.min { $0.distance < $1.distance }
            return near.flatMap { $0.distance < 13 ? .stop($0.index) : nil }
        case .survey:
            let line = scale.y(path.sample(at: scale.along(point.x)).height)
            return abs(line - point.y) < 10 ? .survey : nil
        case .orbit, .tower, .facade, nil:
            return nil
        }
    }

    private func height(of grip: Grip) -> Double? {
        switch grip {
        case .stop(let index): return editor.stopHeight(index)
        case .survey:
            guard case .survey(let survey) = editor.plan?.route else { return nil }
            return survey.height
        }
    }

    // MARK: Drawing

    private struct Scale {
        private static let inset = 12.0
        let size: CGSize
        let length: Double
        let low: Double
        let metresPerPoint: Double

        init(_ path: FlightPath, ceiling: Double, size: CGSize) {
            var low = Double.infinity, high = -Double.infinity
            for sample in path.samples {
                low = min(low, sample.ground, sample.height)
                high = max(high, sample.ground + ceiling, sample.height)
            }
            self.size = size
            self.low = low - 18
            length = max(path.length, 1)
            metresPerPoint = (high + 6 - self.low) / max(size.height - 8, 1)
        }

        func x(_ along: Double) -> Double { Self.inset + (size.width - 2 * Self.inset) * along / length }
        func y(_ height: Double) -> Double { size.height - (height - low) / metresPerPoint }
        func along(_ x: Double) -> Double {
            min(max((x - Self.inset) / max(size.width - 2 * Self.inset, 1), 0), 1) * length
        }
    }

    private func draw(_ path: FlightPath, ceiling: Double, _ scale: Scale, in context: inout GraphicsContext) {
        func trace(_ height: (FlightPath.Sample) -> Double) -> Path {
            Path { line in line.addLines(path.samples.map { CGPoint(x: scale.x($0.along), y: scale.y(height($0))) }) }
        }

        var hill = trace(\.ground)
        hill.addLine(to: CGPoint(x: scale.x(path.length), y: scale.size.height))
        hill.addLine(to: CGPoint(x: scale.x(0), y: scale.size.height))
        hill.closeSubpath()
        context.fill(hill, with: .color(.primary.opacity(0.13)))
        context.stroke(trace { $0.ground + ceiling }, with: .color(.secondary), lineWidth: 1)

        // Power lines, up from the ground.
        var lines = Path()
        for (a, b) in zip(path.samples, path.samples.dropFirst()) {
            guard let top = [a.wire, b.wire].compactMap(\.self).max() else { continue }
            let left = scale.x(a.along), y = scale.y(top)
            lines.addRect(CGRect(x: left, y: y, width: max(scale.x(b.along) - left, 1), height: scale.y(min(a.ground, b.ground)) - y))
        }
        context.fill(lines, with: .color(.yellow.opacity(0.7)))

        var inside = Path(), cross = Path(), outside = Path()
        for (a, b) in zip(path.samples, path.samples.dropFirst()) where b.along <= path.length * editor.drawn {
            let from = CGPoint(x: scale.x(a.along), y: scale.y(a.height)), to = CGPoint(x: scale.x(b.along), y: scale.y(b.height))
            if a.isWrong || b.isWrong {
                outside.move(to: from)
                outside.addLine(to: to)
            } else if b.isOnCross {
                cross.move(to: from)
                cross.addLine(to: to)
            } else {
                inside.move(to: from)
                inside.addLine(to: to)
            }
        }
        let style = StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round)
        context.stroke(inside, with: .color(.accentColor), style: style)
        context.stroke(cross, with: .color(.orange), style: style)
        context.stroke(outside, with: .color(.red), style: style)

        if editor.cursor == nil { name(path, ceiling, scale, in: &context) }

        if case .points = editor.plan?.route {
            for mark in path.marks where mark.kind == .added {
                dot(at: CGPoint(x: scale.x(mark.along), y: scale.y(mark.height)), radius: 2.5, filled: false, in: &context)
            }
            for mark in path.marks {
                guard case .stop(let index) = mark.kind else { continue }
                let centre = CGPoint(x: scale.x(mark.along), y: scale.y(mark.height)), isSelected = index == editor.selection
                if isSelected {
                    let foot = CGPoint(x: centre.x, y: scale.y(mark.ground))
                    context.stroke(Path { $0.move(to: centre); $0.addLine(to: foot) }, with: .color(.accentColor), lineWidth: 1)
                    let isNearEnd = centre.x > scale.size.width - 60
                    context.draw(Text(metres(mark.height - mark.ground)).font(.system(size: 11)).monospacedDigit(),
                                 at: CGPoint(x: centre.x + (isNearEnd ? -12 : 12), y: (centre.y + foot.y) / 2 + 4),
                                 anchor: isNearEnd ? .trailing : .leading)
                }
                dot(at: centre, radius: 8.5, filled: isSelected, in: &context)
                context.draw(Text("\(index + 1)").font(.system(size: 10)).foregroundStyle(isSelected ? Color.white : .primary), at: centre)
            }
        }
        if let cursor = editor.cursor {
            let here = path.sample(at: cursor)
            dot(at: CGPoint(x: scale.x(here.along), y: scale.y(here.height)), radius: 4.5, filled: true, here.isOnCross ? .orange : .accentColor, in: &context)
        }
    }

    /// Names the ceiling over a low part of the hill, and the hill where it is highest.
    private func name(_ path: FlightPath, _ ceiling: Double, _ scale: Scale, in context: inout GraphicsContext) {
        let middle = path.samples.filter { (path.length * 0.05...path.length * 0.95).contains($0.along) }
        guard let low = middle.prefix(middle.count / 2).min(by: { $0.ground < $1.ground }), let high = middle.max(by: { $0.ground < $1.ground }) else { return }
        let words = context.resolve(Text("\(metres(ceiling)) limit").font(.system(size: 11)).foregroundStyle(.secondary))
        let half = words.measure(in: scale.size).width / 2 + 4, x = max(scale.x(low.along), half + 8)
        let line = path.samples.filter { abs(scale.x($0.along) - x) < half }.map { scale.y($0.ground + ceiling) }.min() ?? 0
        context.draw(words, at: CGPoint(x: x, y: max(line - 9, 6)))
        context.draw(Text("Ground").font(.system(size: 11)).foregroundStyle(.secondary),
                     at: CGPoint(x: min(max(scale.x(high.along), 30), scale.size.width - 30), y: min(scale.y(high.ground) + 12, scale.size.height - 8)))
    }

    private func dot(at centre: CGPoint, radius: Double, filled: Bool, _ colour: Color = .accentColor, in context: inout GraphicsContext) {
        let circle = Path(ellipseIn: CGRect(x: centre.x - radius, y: centre.y - radius, width: radius * 2, height: radius * 2))
        context.fill(circle, with: .color(filled ? colour : Color(nsColor: .windowBackgroundColor)))
        context.stroke(circle, with: .color(colour), lineWidth: 1.5)
    }
}

/// Whole metres, the way every height in the app is written.
func metres(_ value: Double) -> String { "\(Int(value.rounded())) m" }
func tenths(_ value: Double) -> String { "\(value.formatted(.number.precision(.fractionLength(1)))) m" }

/// "67 min", or "2 h 4 min" from 100 minutes up.
func duration(_ minutes: Double) -> String {
    let minutes = Int(minutes.rounded(.up))
    return minutes < 100 ? "\(minutes) min" : "\(minutes / 60) h \(minutes % 60) min"
}
