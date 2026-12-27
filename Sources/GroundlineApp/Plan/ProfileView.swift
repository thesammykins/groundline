import FlightCore
import SwiftUI

/// The flight from the side: the hill, the ceiling above it and the route between them.
/// Dragging a stop, a survey's whole line, or a path or one of its points sets its height above the ground.
struct ProfileView: View {
    let editor: PlanEditor
    @State private var drag: Drag?
    @State private var hovered: Grip?

    private enum Grip: Equatable {
        case stop(Int)
        case survey
        /// A point of the selected path, and all of a path.
        case spot(Int)
        case path(Int)
    }

    private struct Drag {
        let grip: Grip
        let from: Double
        /// Fixed when the drag starts, because the scale moves as the route does.
        let metresPerPoint: Double
        /// How high the view of a path went then, so it doesn't shrink under the pointer.
        let high: Double?
        var moved = false
    }

    private var isPaths: Bool { editor.mode == .paths }

    var body: some View {
        GeometryReader { space in
            if let path = editor.path, let plan = editor.plan {
                let scale = Scale(path, ceiling: plan.limits.ceiling, isClose: isPaths, high: drag?.high, size: space.size)
                Canvas { context, _ in draw(path, ceiling: plan.limits.ceiling, scale, in: &context) }
                    .contentShape(.rect)
                    .gesture(dragging(path, scale))
                    .onContinuousHover { hover($0, path, scale) }
                    .pointerStyle(hovered != nil || drag != nil ? .rowResize : .default)
                    .accessibilityLabel("Height along the flight")
            }
        }
    }

    // MARK: Pointer

    private func dragging(_ path: FlightPath, _ scale: Scale) -> some Gesture {
        DragGesture(minimumDistance: 0)
            .onChanged { value in
                if drag == nil, let grip = grip(at: value.startLocation, path, scale), let from = height(of: grip) {
                    drag = Drag(grip: grip, from: from, metresPerPoint: scale.metresPerPoint, high: isPaths ? scale.high : nil)
                    switch grip {
                    case .stop(let index): editor.selection = index
                    case .spot(let index): if let path = editor.selection { editor.choosePath(path, spot: index) }
                    case .path(let index): editor.choosePath(index, spot: part(at: value.startLocation, path, scale)?.spot)
                    case .survey: break
                    }
                }
                guard let current = drag, current.moved || abs(value.translation.height) > 2 else { return }
                drag?.moved = true
                let height = current.from - value.translation.height * current.metresPerPoint
                switch current.grip {
                case .stop(let index): editor.setStopHeight(index, height)
                case .survey: editor.setSurveyHeight(height)
                case .spot(let index): editor.setUp(height, of: index)
                case .path: editor.setUp(height)
                }
            }
            .onEnded { value in
                if drag?.moved == true { editor.commit() } else if drag == nil, let part = part(at: value.startLocation, path, scale) { editor.choosePath(part.path, spot: part.spot) }
                drag = nil
            }
    }

    private func hover(_ phase: HoverPhase, _ path: FlightPath, _ scale: Scale) {
        switch phase {
        case .active(let point):
            hovered = grip(at: point, path, scale)
            guard !editor.isPlaying, drag == nil else { return }
            // Over a point, the camera's picture stays the one from the selected point.
            if case .spot = hovered { editor.cursor = nil } else { editor.cursor = scale.along(point.x) }
        case .ended:
            hovered = nil
            if !editor.isPlaying { editor.cursor = nil }
        }
    }

    private func grip(at point: CGPoint, _ path: FlightPath, _ scale: Scale) -> Grip? {
        /// The mark closest to the pointer, of the ones that can be dragged.
        func nearest(_ index: (FlightPath.Mark.Kind) -> Int?) -> (index: Int, distance: Double)? {
            path.marks.compactMap { mark in index(mark.kind).map { ($0, hypot(scale.x(mark.along) - point.x, scale.y(mark.height) - point.y)) } }.min { $0.1 < $1.1 }
        }
        let here = path.sample(at: scale.along(point.x)), isOnLine = abs(scale.y(here.height) - point.y) < 10
        switch editor.plan?.route {
        case .points:
            return nearest { if case .stop(let index) = $0 { index } else { nil } }.flatMap { $0.distance < 13 ? .stop($0.index) : nil }
        case .survey: return isOnLine ? .survey : nil
        case .paths:
            if let spot = nearest({ if case .spot(let index, of: editor.selection) = $0 { index } else { nil } }), spot.distance < 11 { return .spot(spot.index) }
            return isOnLine ? here.pass.map(Grip.path) : nil
        case .orbit, .tower, .facade, nil: return nil
        }
    }

    /// The path that is flown there, and the closest of its points.
    private func part(at point: CGPoint, _ path: FlightPath, _ scale: Scale) -> (path: Int, spot: Int?)? {
        let here = path.sample(at: scale.along(point.x))
        guard case .paths(let route) = editor.plan?.route, let pass = here.pass, route.paths.indices.contains(pass) else { return nil }
        return (pass, here.spots.map { ($0.after + ($0.share > 0.5 ? 1 : 0)) % route.paths[pass].spots.count })
    }

    private func height(of grip: Grip) -> Double? {
        switch (grip, editor.plan?.route) {
        case (.stop(let index), _): editor.stopHeight(index)
        case (.survey, .survey(let survey)): survey.height
        case (.spot(let index), _): editor.selectedPath?.up(of: index)
        case (.path(let index), .paths(let route)): route.paths[index].up
        default: nil
        }
    }

    // MARK: Drawing

    private struct Scale {
        private static let inset = 12.0
        let size: CGSize
        let length: Double
        let low, high: Double
        let metresPerPoint: Double

        /// Close to buildings the ceiling is too far up to show, and a metre matters more.
        init(_ path: FlightPath, ceiling: Double, isClose: Bool, high held: Double?, size: CGSize) {
            var low = Double.infinity, high = held ?? -Double.infinity
            for sample in path.samples {
                low = min(low, sample.ground, sample.height)
                high = max(high, sample.height, isClose ? max(sample.ground + 16, sample.top ?? -.infinity) : sample.ground + ceiling)
            }
            self.size = size
            self.high = high
            self.low = low - (isClose ? 4 : 18)
            length = max(path.length, 1)
            metresPerPoint = (high + (isClose ? 3 : 6) - self.low) / max(size.height - 8, 1)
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
        /// Up from the ground.
        func bars(_ top: (FlightPath.Sample) -> Double?) -> Path {
            Path { bars in
                for (a, b) in zip(path.samples, path.samples.dropFirst()) {
                    guard let top = [top(a), top(b)].compactMap(\.self).max() else { continue }
                    let left = scale.x(a.along), y = scale.y(top)
                    bars.addRect(CGRect(x: left, y: y, width: max(scale.x(b.along) - left, 1), height: scale.y(min(a.ground, b.ground)) - y))
                }
            }
        }

        if isPaths, let first = path.samples.first(where: { $0.pass == editor.selection }), let last = path.samples.last(where: { $0.pass == editor.selection }) {
            context.fill(Path(CGRect(x: scale.x(first.along), y: 0, width: scale.x(last.along) - scale.x(first.along), height: scale.size.height)), with: .color(.primary.opacity(0.06)))
        }
        var hill = trace(\.ground)
        hill.addLine(to: CGPoint(x: scale.x(path.length), y: scale.size.height))
        hill.addLine(to: CGPoint(x: scale.x(0), y: scale.size.height))
        hill.closeSubpath()
        context.fill(hill, with: .color(.primary.opacity(0.13)))
        context.stroke(trace { $0.ground + ceiling }, with: .color(.secondary), lineWidth: 1)

        // What a survey saw under the flight, and in yellow what is on the map.
        context.fill(bars { $0.top == $0.marked ? nil : $0.top }, with: .color(.primary.opacity(0.22)))
        context.fill(bars(\.marked), with: .color(.yellow.opacity(0.7)))

        var inside = Path(), cross = Path(), outside = Path(), trips = Path()
        for (a, b) in zip(path.samples, path.samples.dropFirst()) where b.along <= path.length * editor.drawn {
            let line = Path { $0.move(to: CGPoint(x: scale.x(a.along), y: scale.y(a.height))); $0.addLine(to: CGPoint(x: scale.x(b.along), y: scale.y(b.height))) }
            if a.isWrong || b.isWrong { outside.addPath(line) } else if b.isOnCross { cross.addPath(line) } else if isPaths, b.pass == nil { trips.addPath(line) } else { inside.addPath(line) }
        }
        let style = StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round)
        // Between paths, and to and from take-off.
        context.stroke(trips, with: .color(.accentColor.opacity(0.6)), lineWidth: 1.25)
        context.stroke(inside, with: .color(.accentColor), style: style)
        context.stroke(cross, with: .color(.orange), style: style)
        context.stroke(outside, with: .color(.red), style: style)

        if editor.cursor == nil { name(path, ceiling, scale, in: &context) }

        if isPaths { drawSpots(path, scale, in: &context) }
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

    /// The number of each path where it starts, and the points of the selected one.
    private func drawSpots(_ path: FlightPath, _ scale: Scale, in context: inout GraphicsContext) {
        for pass in Set(path.samples.compactMap(\.pass)) {
            guard let first = path.samples.first(where: { $0.pass == pass }) else { continue }
            context.draw(Text("\(pass + 1)").font(.system(size: 11)).foregroundStyle(pass == editor.selection ? .primary : .secondary), at: CGPoint(x: scale.x(first.along) + 4, y: 9), anchor: .leading)
        }
        for mark in path.marks {
            guard case .spot(let index, of: editor.selection) = mark.kind else { continue }
            let centre = CGPoint(x: scale.x(mark.along), y: scale.y(mark.height)), isSelected = index == editor.spot
            dot(at: centre, radius: isSelected ? 6.5 : hovered == .spot(index) ? 5.5 : 4, filled: isSelected, in: &context)
            guard isSelected, let drag, drag.moved, let height = height(of: drag.grip) else { continue }
            context.draw(Text("\(half(height)) up").font(.system(size: 12)).monospacedDigit(), at: CGPoint(x: min(max(centre.x, 34), scale.size.width - 34), y: max(centre.y - 17, 8)))
        }
    }

    /// Names the ceiling over a low part of the hill, and the hill where it is highest.
    private func name(_ path: FlightPath, _ ceiling: Double, _ scale: Scale, in context: inout GraphicsContext) {
        let middle = path.samples.filter { (path.length * 0.05...path.length * 0.95).contains($0.along) }
        guard let low = middle.prefix(middle.count / 2).min(by: { $0.ground < $1.ground }), let high = middle.max(by: { $0.ground < $1.ground }) else { return }
        let words = context.resolve(Text("\(metres(ceiling)) limit").font(.system(size: 11)).foregroundStyle(.secondary))
        let half = words.measure(in: scale.size).width / 2 + 4, x = max(scale.x(low.along), half + 8)
        let line = path.samples.filter { abs(scale.x($0.along) - x) < half }.map { scale.y($0.ground + ceiling) }.min() ?? 0
        if !isPaths || line > 9 { context.draw(words, at: CGPoint(x: x, y: max(line - 9, 6))) }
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
/// To the nearest half metre, the way things are placed by hand.
func half(_ value: Double) -> String { "\(((value * 2).rounded() / 2).formatted()) m" }
func tenths(_ value: Double) -> String { "\(value.formatted(.number.precision(.fractionLength(1)))) m" }

/// "67 min", or "2 h 4 min" from 100 minutes up.
func duration(_ minutes: Double) -> String {
    let minutes = Int(minutes.rounded(.up))
    return minutes < 100 ? "\(minutes) min" : "\(minutes / 60) h \(minutes % 60) min"
}
