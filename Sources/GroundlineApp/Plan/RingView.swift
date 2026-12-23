import FlightCore
import SwiftUI

/// An orbit from the side: the subject on its hill and the rings around it. Pulling a ring
/// along its arc tilts the camera, pulling it in or out changes its distance, and pulling the
/// top of the subject sets its height.
struct RingView: View {
    let editor: PlanEditor
    @State private var drag: Drag?
    @State private var hovered: Grip?
    /// The side of the subject the selected ring's camera is drawn on: -1 is west, 1 is east.
    @State private var side = 1.0
    @FocusState private var isFocused: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    fileprivate enum Grip: Equatable {
        case top
        case ring(Int, side: Double)
    }

    private struct Drag {
        enum Way { case tilt, distance }
        let grip: Grip
        /// Held while dragging, because the view fits itself to the rings.
        let fit: RingCanvas.Fit
        /// Decided by which way the first few points of the drag go.
        var way: Way?
        var moved = false
    }

    var body: some View {
        GeometryReader { space in
            if let scene = RingScene(editor) {
                let fit = drag?.fit ?? scene.fit(in: space.size)
                RingCanvas(fit: fit, scene: scene, side: side, isSettingHeight: drag?.grip == .top)
                    .animation(reduceMotion ? nil : .easeOut(duration: 0.3), value: fit)
                    .contentShape(.rect)
                    .gesture(dragging(scene, fit, space.size))
                    .onContinuousHover { phase in
                        if case .active(let point) = phase { hovered = scene.grip(at: point, fit, space.size) } else { hovered = nil }
                    }
                    .pointerStyle(pointer)
            }
        }
        .focusable()
        .focusEffectDisabled()
        .focused($isFocused)
        .onMoveCommand(perform: nudge)
        .onDeleteCommand { editor.removeSelection() }
        .accessibilityElement()
        .accessibilityLabel("Rings from the side")
    }

    private var pointer: PointerStyle {
        switch drag?.grip ?? hovered {
        case .top: .rowResize
        case .ring: drag == nil ? .grabIdle : .grabActive
        case nil: .default
        }
    }

    private func dragging(_ scene: RingScene, _ fit: RingCanvas.Fit, _ size: CGSize) -> some Gesture {
        DragGesture(minimumDistance: 0)
            .onChanged { value in
                if drag == nil {
                    guard let grip = scene.grip(at: value.startLocation, fit, size) else { return }
                    drag = Drag(grip: grip, fit: fit)
                    isFocused = true
                    if case .ring(let index, let side) = grip { (editor.selection, self.side) = (index, side) }
                }
                guard let current = drag, value.translation != .zero else { return }
                let height = current.fit.height(value.location.y, size) - scene.base
                switch current.grip {
                case .top:
                    drag?.moved = true
                    editor.changeOrbit { $0.height = min(max(height.rounded(), 2), 40) }
                case .ring(let index, let side):
                    let out = current.fit.offset(value.location.x, size) * side, up = height - scene.orbit.aim
                    guard let way = current.way ?? self.way(value.translation, side: side, tilt: scene.rings[index].tilt) else { return }
                    drag?.way = way
                    drag?.moved = true
                    switch way {
                    case .tilt: editor.setTilt(-atan2(up, max(out, 0.1)) * 180 / .pi, ofRing: index)
                    case .distance: editor.setDistance(hypot(out, up), ofRing: index)
                    }
                }
            }
            .onEnded { _ in
                if drag?.moved == true { editor.commit() }
                drag = nil
            }
    }

    /// Along the arc or across it, once the drag has gone far enough to tell.
    private func way(_ moved: CGSize, side: Double, tilt: Double) -> Drag.Way? {
        guard hypot(moved.width, moved.height) >= 5 else { return nil }
        let out = moved.width * side, up = -moved.height, angle = -tilt * .pi / 180
        return abs(out * cos(angle) + up * sin(angle)) > abs(up * cos(angle) - out * sin(angle)) ? .distance : .tilt
    }

    private func nudge(_ direction: MoveCommandDirection) {
        guard let index = editor.selection, editor.rings.indices.contains(index) else { return }
        let ring = editor.rings[index]
        switch direction {
        case .up: editor.setTilt(ring.tilt - 1, ofRing: index)
        case .down: editor.setTilt(ring.tilt + 1, ofRing: index)
        case .right: editor.setDistance(ring.distance + 1, ofRing: index)
        case .left: editor.setDistance(ring.distance - 1, ofRing: index)
        @unknown default: return
        }
        editor.commit()
    }
}

/// What the side view shows, cut west to east through the middle of the subject.
private struct RingScene {
    let orbit: Orbit
    let rings: [RingShape]
    let selection: Int?
    let limits: Limits
    /// Highest a ring may be, above the ground at the centre.
    let highest: Double
    /// Ground at the centre, in the same datum as `ground`.
    let base: Double
    private let grid: ElevationGrid
    private let frame: LocalFrame

    @MainActor init?(_ editor: PlanEditor) {
        guard let plan = editor.plan, case .orbit(let orbit) = plan.route, let grid = editor.ground,
              let base = grid.ground(at: orbit.centre) else { return nil }
        self.orbit = orbit
        self.grid = grid
        self.base = base
        rings = plan.rings
        selection = editor.selection
        limits = plan.limits
        highest = editor.heights.upperBound
        frame = LocalFrame(origin: orbit.centre)
    }

    /// Ground this far east of the centre.
    func ground(_ east: Double) -> Double { grid.ground(at: frame.coordinate(Point(east, 0))) ?? base }

    /// Shows every ring and the ground under it.
    func fit(in size: CGSize) -> RingCanvas.Fit {
        let half = max((rings.map(\.radius).max() ?? 0) * 1.12, 30)
        let scale = max(min(size.width / 2 / half, size.height / ((rings.map(\.height).max() ?? 0) + 34)), 0.01)
        return RingCanvas.Fit(scale: scale, low: min(ground(-half), ground(half), base) - 18 / scale)
    }

    /// Ring numbers with the selected one last, so it is drawn over any other in the same place.
    var order: [Int] { rings.indices.filter { $0 != selection } + rings.indices.filter { $0 == selection } }

    func grip(at point: CGPoint, _ fit: RingCanvas.Fit, _ size: CGSize) -> RingView.Grip? {
        var grips = [(RingView.Grip.top, fit.point(0, base + orbit.height, size))]
        for index in order.reversed() {
            let ring = rings[index]
            for side in [-1.0, 1] { grips.append((.ring(index, side: side), fit.point(side * ring.radius, base + ring.height, size))) }
        }
        let near = grips.map { ($0.0, hypot($0.1.x - point.x, $0.1.y - point.y)) }.min { $0.1 < $1.1 }
        return near.flatMap { $0.1 < 13 ? $0.0 : nil }
    }
}

private struct RingCanvas: View, Animatable {
    struct Fit: Equatable {
        /// Points for each metre.
        var scale: Double
        /// The height at the bottom edge.
        var low: Double

        func point(_ east: Double, _ height: Double, _ size: CGSize) -> CGPoint {
            CGPoint(x: size.width / 2 + east * scale, y: size.height - (height - low) * scale)
        }
        func offset(_ x: Double, _ size: CGSize) -> Double { (x - size.width / 2) / scale }
        func height(_ y: Double, _ size: CGSize) -> Double { (size.height - y) / scale + low }
    }

    var fit: Fit
    let scene: RingScene
    let side: Double
    let isSettingHeight: Bool

    nonisolated var animatableData: AnimatablePair<Double, Double> {
        get { AnimatablePair(fit.scale, fit.low) }
        set { fit = Fit(scale: newValue.first, low: newValue.second) }
    }

    var body: some View {
        Canvas { context, size in draw(size, in: &context) }
    }

    private func draw(_ size: CGSize, in context: inout GraphicsContext) {
        let orbit = scene.orbit, base = scene.base, aim = base + orbit.aim
        func at(_ east: Double, _ height: Double) -> CGPoint { fit.point(east, height, size) }
        /// A line this far above the ground, right across the view.
        func over(_ height: Double) -> Path {
            Path { line in
                line.addLines(stride(from: 0, through: size.width + 3, by: 3).map { x in
                    let east = fit.offset(x, size)
                    return at(east, scene.ground(east) + height)
                })
            }
        }
        func closed(_ line: Path, at y: Double) -> Path {
            var area = line
            area.addLine(to: CGPoint(x: size.width + 3, y: y))
            area.addLine(to: CGPoint(x: 0, y: y))
            area.closeSubpath()
            return area
        }
        func dot(_ centre: CGPoint, _ radius: Double, _ fill: Color, _ edge: Color) {
            let circle = Path(ellipseIn: CGRect(x: centre.x - radius, y: centre.y - radius, width: radius * 2, height: radius * 2))
            context.fill(circle, with: .color(fill))
            context.stroke(circle, with: .color(edge), lineWidth: 1.5)
        }
        let paper = Color(nsColor: .windowBackgroundColor)
        let ground = over(0)

        // What the selected ring's camera sees, down to the ground.
        if let index = scene.selection, scene.rings.indices.contains(index) {
            let ring = scene.rings[index], eye = CGPoint(x: side * ring.radius, y: base + ring.height)
            let middle = atan2(aim - eye.y, -eye.x), half = atan(ring.coversAlong / 2 / ring.distance), far = 3 * size.width / fit.scale
            var wedge = Path()
            wedge.addLines([at(eye.x, eye.y)] + [middle - half, middle + half].map { at(eye.x + cos($0) * far, eye.y + sin($0) * far) })
            wedge.closeSubpath()
            context.drawLayer { layer in
                layer.clip(to: closed(ground, at: -size.height))
                layer.fill(wedge, with: .color(.accentColor.opacity(0.14)))
            }
            context.stroke(Path { $0.addLines([at(eye.x, eye.y), at(0, aim)]) }, with: .color(.accentColor), lineWidth: 1)
        }

        context.fill(closed(ground, at: size.height), with: .color(.primary.opacity(0.13)))
        for height in [scene.limits.ceiling, scene.limits.clearance] {
            context.stroke(over(height), with: .color(.secondary), lineWidth: 1)
            let east = fit.offset(20, size), label = at(east, scene.ground(east) + height)
            context.draw(Text(metres(height)).font(.system(size: 11)).foregroundStyle(.secondary), at: CGPoint(x: 10, y: label.y - 10), anchor: .leading)
        }

        // The rings that share a distance sit on this arc.
        if let ring = zip(orbit.rings, scene.rings).first(where: { $0.0.spread == 1 })?.1 {
            let arc = Path { $0.addArc(center: at(0, aim), radius: ring.distance * fit.scale, startAngle: .degrees(180), endAngle: .zero, clockwise: false) }
            context.stroke(arc, with: .color(.secondary), style: StrokeStyle(lineWidth: 1, dash: [2, 4]))
        }

        let walls = stride(from: orbit.size, through: -orbit.size, by: -orbit.size / 10)
        let subject = Path { $0.addLines([-orbit.size, orbit.size].map { at($0, base + orbit.height) } + walls.map { at($0, scene.ground($0)) }) }
        context.fill(subject, with: .color(paper))
        context.fill(subject, with: .color(.primary.opacity(0.28)))

        for index in scene.order {
            let ring = scene.rings[index]
            let isSelected = index == scene.selection, ink = ring.height > scene.highest ? Color.red : .accentColor
            let ends = [-1.0, 1].map { at($0 * ring.radius, base + ring.height) }
            context.stroke(Path { $0.addLines(ends) }, with: .color(ink.opacity(isSelected ? 1 : 0.55)), lineWidth: isSelected ? 2 : 1)
            for end in ends {
                dot(end, 9, isSelected ? ink : paper, ink)
                context.draw(Text("\(index + 1)").font(.system(size: 11)).foregroundStyle(isSelected ? Color.white : .primary), at: end)
            }
            if isSelected {
                let end = ends[side > 0 ? 1 : 0], height = Text(metres(ring.height)).font(.system(size: 11)).monospacedDigit()
                if (50...(size.width - 50)).contains(end.x) {
                    context.draw(height, at: CGPoint(x: end.x + side * 14, y: end.y), anchor: side > 0 ? .leading : .trailing)
                } else {
                    context.draw(height, at: CGPoint(x: end.x, y: end.y - 18))
                }
            }
        }
        let top = at(0, base + orbit.height)
        dot(top, 4.5, paper, .primary)
        if isSettingHeight {
            context.draw(Text(metres(orbit.height)).font(.system(size: 11)).monospacedDigit(), at: CGPoint(x: top.x + 12, y: top.y - 10), anchor: .leading)
        }
    }
}
