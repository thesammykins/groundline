import FlightCore
import MapKit
import SwiftUI

/// A subject from the side, on its hill, with the rings around it or the rows past it. Pulling
/// one along its arc tilts the camera and pulling it in or out changes the distance. The
/// subject's own top, and the lowest height for a tower or facade, can be pulled too.
struct SideView: View {
    let editor: PlanEditor
    @State private var drag: Drag?
    @State private var hovered: Grip?
    /// The side of the subject the selected ring's camera is drawn on: -1 is left, 1 is right.
    @State private var side = 1.0
    @FocusState private var isFocused: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    fileprivate enum Grip: Equatable {
        case top
        case lowest
        case pass(Int, side: Double)
    }

    private struct Drag {
        enum Way { case tilt, distance }
        let grip: Grip
        /// Held while dragging, because the view fits itself to the passes.
        let fit: SideCanvas.Fit
        /// What was taken hold of, as it was then: tilting moves it.
        let scene: SideScene
        /// Decided by which way the first few points of the drag go.
        var way: Way?
        var moved = false
    }

    var body: some View {
        GeometryReader { space in
            if let scene = SideScene(editor) {
                let fit = drag?.fit ?? scene.fit(in: space.size)
                SideCanvas(fit: fit, scene: scene, side: scene.isWall ? 1 : side, isSettingTop: drag?.grip == .top)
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
        .accessibilityLabel("Side view")
    }

    private var pointer: PointerStyle {
        switch drag?.grip ?? hovered {
        case .top, .lowest: .rowResize
        case .pass: drag == nil ? .grabIdle : .grabActive
        case nil: .default
        }
    }

    private func dragging(_ scene: SideScene, _ fit: SideCanvas.Fit, _ size: CGSize) -> some Gesture {
        DragGesture(minimumDistance: 0)
            .onChanged { value in
                if drag == nil {
                    guard let grip = scene.grip(at: value.startLocation, fit, size) else { return }
                    drag = Drag(grip: grip, fit: fit, scene: scene)
                    isFocused = true
                    if case .pass(let index, let side) = grip {
                        editor.selectPass(index)
                        self.side = side
                    }
                }
                guard let current = drag, value.translation != .zero else { return }
                let out = current.fit.out(value.location.x, size), height = current.fit.height(value.location.y, size) - scene.base
                switch current.grip {
                case .top:
                    drag?.moved = true
                    setTop(height, out, lowest: current.scene.lowest)
                case .lowest:
                    drag?.moved = true
                    editor.setLowest(height)
                case .pass(let index, let side):
                    let pass = current.scene.passes[index], canTilt = editor.canTilt(index)
                    guard let way = current.way ?? (canTilt ? way(value.translation, side: side, tilt: pass.tilt) : .distance) else { return }
                    drag?.way = way
                    drag?.moved = true
                    let reach = out * side - (pass.out - pass.reach)
                    // Taken hold of where it flies, which a slope can lift from where it was set.
                    let up = height - pass.aim - (current.scene.flown(pass, side) - pass.height)
                    switch way {
                    case .tilt: editor.setTilt(-atan2(up, max(reach, 0.1)) * 180 / .pi, ofPass: index)
                    case .distance where scene.isOrbit: editor.setDistance(hypot(reach, up), ofRing: index)
                    // The outside of the subject, which is not what a tower's top ring looks at.
                    case .distance: editor.setReach(out * side - scene.half)
                    }
                }
            }
            .onEnded { _ in
                if drag?.moved == true { editor.commit() }
                drag = nil
            }
    }

    /// The top of an orbit's subject or a wall only goes up and down. A tower is taken by its
    /// corner, so it gets wider too.
    private func setTop(_ height: Double, _ out: Double, lowest: Double?) {
        editor.setTop(height)
        editor.change(Tower.self) { $0.size = min(max((out * 2).rounded() / 2, 0.5), 20) }
        // Never above the top, but back where it was if the top comes up again.
        if let lowest { editor.setLowest(lowest) }
    }

    /// Along the arc or across it, once the drag has gone far enough to tell.
    private func way(_ moved: CGSize, side: Double, tilt: Double) -> Drag.Way? {
        guard hypot(moved.width, moved.height) >= 5 else { return nil }
        let out = moved.width * side, up = -moved.height, angle = -tilt * .pi / 180
        return abs(out * cos(angle) + up * sin(angle)) > abs(up * cos(angle) - out * sin(angle)) ? .distance : .tilt
    }

    /// Orbit's rings each have their own tilt. A tower's or facade's share one, so there up and
    /// down picks another.
    private func nudge(_ direction: MoveCommandDirection) {
        guard let index = editor.selection, editor.passes.indices.contains(index) else { return }
        let pass = editor.passes[index], isOrbit = editor.plan?.route.subject is Orbit
        switch direction {
        case .up where isOrbit: editor.setTilt(pass.tilt - 1, ofPass: index)
        case .down where isOrbit: editor.setTilt(pass.tilt + 1, ofPass: index)
        case .up, .down:
            editor.selectPass(min(max(index + (direction == .up ? 1 : -1), 0), editor.passes.count - 1))
            return
        case .right where isOrbit: editor.setDistance(pass.distance + 1, ofRing: index)
        case .left where isOrbit: editor.setDistance(pass.distance - 1, ofRing: index)
        case .left, .right: editor.setReach(editor.passes[0].reach + (direction == .right ? 1 : -1))
        @unknown default: return
        }
        editor.commit()
    }
}

/// What the side view shows: a cut west to east through the middle of a subject with rings, or
/// straight out from the middle of a wall.
private struct SideScene {
    let subject: any Subject
    let passes: [PassShape]
    let selection: Int?
    /// The rings or rows on the flight being shown.
    let shown: Set<Int>
    /// The rings or rows that go somewhere the drone can't.
    let closed: Set<Int>
    /// Where each way round the building close up goes through this cut, when the flight being shown is those: metres out, and heights in the same datum as `ground`.
    let closeUps: [[(out: Double, height: Double)]]
    /// Where the drone is under the pointer or in Play: metres out, and height in the same datum as `ground`.
    let drone: (out: Double, height: Double)?
    /// Power lines that go through this cut: metres out to each side of one, and the heights of the ground and of its top.
    let wires: [(from: Double, to: Double, ground: Double, top: Double)]
    let limits: Limits
    /// Heights a pass may fly at, above the ground under it.
    let heights: ClosedRange<Double>
    /// From the middle of the subject to its outside. A wall's outside is the wall.
    let half: Double
    /// The lowest height set for a tower's rings or a facade's rows.
    let lowest: Double?
    /// Ground at the middle, in the same datum as `ground`.
    let base: Double
    private let grid: ElevationGrid

    var isOrbit: Bool { subject is Orbit }
    var isWall: Bool { subject is Facade }

    @MainActor init?(_ editor: PlanEditor) {
        guard let plan = editor.plan, let subject = plan.route.subject, let grid = editor.ground else { return nil }
        self.subject = subject
        self.grid = grid
        (half, lowest) = switch plan.route {
        case .orbit(let orbit): (orbit.size, nil)
        case .tower(let tower): (tower.size, tower.lowest)
        case .facade(let facade): (0, facade.lowest)
        case .survey, .points: (0, nil)
        }
        guard let base = grid.ground(at: Self.place(0, by: subject)) else { return nil }
        self.base = base
        passes = plan.passes
        limits = plan.limits
        shown = Set(editor.path?.samples.compactMap(\.pass) ?? [])
        let rings = passes.count, close = shown.filter { $0 >= rings }.sorted(), middle = LocalFrame(origin: Self.place(0, by: subject))
        closeUps = close.map { pass in
            let line = editor.path!.samples.filter { $0.pass == pass }.compactMap { here in
                (try? Coordinate(latitude: here.place.coordinate.latitude, longitude: here.place.coordinate.longitude)).map { (point: middle.point($0), height: here.height) }
            }
            return zip(line, line.dropFirst()).compactMap { a, b in
                guard (a.point.y < 0) != (b.point.y < 0) else { return nil }
                let t = a.point.y / (a.point.y - b.point.y)
                return (a.point.x + (b.point.x - a.point.x) * t, a.height + (b.height - a.height) * t)
            }
        }
        selection = close.isEmpty ? editor.selection : nil
        closed = Set(editor.paths.flatMap(\.samples).filter(\.isInZone).compactMap(\.pass))
        drone = editor.cursor.flatMap { cursor in editor.path?.sample(at: cursor) }.flatMap { here in
            guard let place = try? Coordinate(latitude: here.place.coordinate.latitude, longitude: here.place.coordinate.longitude) else { return nil }
            if let facade = subject as? Facade { return (facade.position(of: place).out, here.height) }
            return (LocalFrame(origin: Self.place(0, by: subject)).point(place).x, here.height)
        }
        heights = plan.limits.passHeights(over: grid.source)
        wires = editor.wires.filter { !$0.isGone }.flatMap { wire in
            // How far each corner is from the cut, and how far out along it.
            let line = wire.line.path.map { place -> (off: Double, out: Double) in
                if let facade = subject as? Facade { let here = facade.position(of: place); return (here.along - facade.length / 2, here.out) }
                let here = middle.point(place)
                return (here.y, here.x)
            }
            return zip(line, line.dropFirst()).compactMap { a, b -> (from: Double, to: Double, ground: Double, top: Double)? in
                guard (a.off < 0) != (b.off < 0) else { return nil }
                let out = a.out + (b.out - a.out) * a.off / (a.off - b.off), ground = grid.ground(at: Self.place(out, by: subject))
                // Wider when it goes through at an angle.
                let half = wire.line.reach * min(hypot(b.off - a.off, b.out - a.out) / abs(b.off - a.off), 4)
                return ground.map { (out - half, out + half, $0, $0 + wire.height) }
            }
        }
    }

    private static func place(_ out: Double, by subject: any Subject) -> Coordinate {
        switch subject {
        case let facade as Facade: return facade.place(along: facade.length / 2, out: out)
        case let tower as Tower: return LocalFrame(origin: tower.centre).coordinate(Point(out, 0))
        default: return LocalFrame(origin: (subject as! Orbit).centre).coordinate(Point(out, 0))
        }
    }

    /// Ground this far out from the middle.
    func ground(_ out: Double) -> Double { grid.ground(at: Self.place(out, by: subject)) ?? base }

    /// Where a pass flies on one side, above the ground at the middle, after bending for a slope.
    func flown(_ pass: PassShape, _ side: Double) -> Double {
        guard pass.height <= heights.upperBound else { return pass.height }
        let rise = ground(side * pass.out) - base
        return min(max(pass.height, heights.lowerBound + rise), heights.upperBound + rise)
    }

    /// Facade rows that look different ways, the selected one's first.
    var looks: [Facade.Look?] {
        let selected = selection.flatMap { passes.indices.contains($0) ? passes[$0].kind.look : nil }
        return [selected] + Facade.Look.allCases.filter { look in look != selected && passes.contains { $0.kind == .row(look) } }
    }

    /// How far to one side a pass is drawn, in points, because rows that look different ways fly in the same places.
    func shift(_ pass: PassShape) -> Double { Double(looks.firstIndex(of: pass.kind.look) ?? 0) * 22 }

    /// Shows every pass and the ground under it.
    func fit(in size: CGSize) -> SideCanvas.Fit {
        let widest = passes.map(\.out).max() ?? 0, orbitWidth = max(widest * 1.12, 30)
        let highest = max(passes.flatMap { pass in sides(pass).map { flown(pass, $0) } }.max() ?? 0, subject.height)
        let left = isWall ? 0 : isOrbit ? -orbitWidth : -widest, right = isOrbit ? orbitWidth : widest
        let low = min(ground(left), ground(right), base), drop = base - low
        let scale: Double, middle: Double, room: Double
        if isOrbit {
            (scale, middle, room) = (min(size.width / 2 / orbitWidth, size.height / (highest + 34)), 0, 18)
        } else if isWall {
            // The rows are on the right, and some of what is behind the wall is on the left.
            let labels = 22 * Double(looks.count)
            scale = min((size.width - 52 - labels) / (widest + 7), (size.height - 58) / (highest + drop))
            (middle, room) = ((widest - 7) / 2 + (labels / 2 - 14) / max(scale, 0.01), 20)
        } else {
            (scale, middle, room) = (min((size.width - 132) / 2 / widest, (size.height - 58) / (highest + drop)), 0, 20)
        }
        let kept = max(scale, 0.01)
        return SideCanvas.Fit(scale: kept, low: low - room / kept, middle: middle)
    }

    /// Pass numbers with the selected one last, so it is drawn over any other in the same place.
    var order: [Int] { passes.indices.filter { $0 != selection } + passes.indices.filter { $0 == selection } }

    func sides(_ pass: PassShape) -> [Double] { isWall ? [1] : [-1, 1] }

    func end(of pass: PassShape, _ side: Double, _ fit: SideCanvas.Fit, _ size: CGSize) -> CGPoint {
        let point = fit.point(side * pass.out, base + flown(pass, side), size)
        return CGPoint(x: point.x + shift(pass), y: point.y)
    }

    /// Where the top is taken hold of: a tower by its corner.
    var top: (out: Double, height: Double) { (isOrbit ? 0 : half, base + subject.height) }

    func grip(at point: CGPoint, _ fit: SideCanvas.Fit, _ size: CGSize) -> SideView.Grip? {
        var grips = [(SideView.Grip.top, fit.point(top.out, top.height, size))]
        if let lowest { grips.append((.lowest, CGPoint(x: SideCanvas.lowestX, y: fit.point(0, base + lowest, size).y))) }
        for index in order.reversed() {
            for side in sides(passes[index]) { grips.append((.pass(index, side: side), end(of: passes[index], side, fit, size))) }
        }
        let near = grips.map { ($0.0, hypot($0.1.x - point.x, $0.1.y - point.y)) }.min { $0.1 < $1.1 }
        return near.flatMap { $0.1 < 13 ? $0.0 : nil }
    }
}

private struct SideCanvas: View, Animatable {
    struct Fit: Equatable {
        /// Points for each metre.
        var scale: Double
        /// The height at the bottom edge.
        var low: Double
        /// Metres out from the subject half way across.
        var middle: Double

        func point(_ out: Double, _ height: Double, _ size: CGSize) -> CGPoint {
            CGPoint(x: size.width / 2 + (out - middle) * scale, y: size.height - (height - low) * scale)
        }
        func out(_ x: Double, _ size: CGSize) -> Double { (x - size.width / 2) / scale + middle }
        func height(_ y: Double, _ size: CGSize) -> Double { (size.height - y) / scale + low }
    }

    /// Where the lowest height is taken hold of, in points from the left.
    nonisolated static let lowestX = 14.0

    var fit: Fit
    let scene: SideScene
    let side: Double
    let isSettingTop: Bool

    nonisolated var animatableData: AnimatablePair<AnimatablePair<Double, Double>, Double> {
        get { AnimatablePair(AnimatablePair(fit.scale, fit.low), fit.middle) }
        set { fit = Fit(scale: newValue.first.first, low: newValue.first.second, middle: newValue.second) }
    }

    var body: some View {
        Canvas { context, size in draw(size, in: &context) }
    }

    private func draw(_ size: CGSize, in context: inout GraphicsContext) {
        let base = scene.base, height = scene.subject.height
        func at(_ out: Double, _ height: Double) -> CGPoint { fit.point(out, height, size) }
        /// A line this far above the ground, right across the view.
        func over(_ height: Double) -> Path {
            Path { line in
                line.addLines(stride(from: 0, through: size.width + 3, by: 3).map { x in
                    let out = fit.out(x, size)
                    return at(out, scene.ground(out) + height)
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
        let paper = Color(nsColor: .windowBackgroundColor)
        let ground = over(0)

        // What the selected pass's camera sees, down to the ground.
        if let index = scene.selection, scene.passes.indices.contains(index) {
            let pass = scene.passes[index], eye = CGPoint(x: side * pass.out, y: base + scene.flown(pass, side))
            let target = CGPoint(x: side * (pass.out - pass.reach), y: base + pass.aim)
            let middle = atan2(target.y - eye.y, target.x - eye.x), half = pass.halfView * .pi / 180, far = 3 * size.width / fit.scale
            var wedge = Path()
            wedge.addLines([at(eye.x, eye.y)] + [middle - half, middle + half].map { at(eye.x + cos($0) * far, eye.y + sin($0) * far) })
            wedge.closeSubpath()
            context.drawLayer { layer in
                layer.clip(to: closed(ground, at: -size.height))
                // Nothing behind a wall shows unless the photo reaches over its top.
                if scene.isWall, eye.y + tan(half + pass.tilt * .pi / 180) * eye.x < base + height {
                    layer.clip(to: Path(CGRect(origin: CGPoint(x: at(0, 0).x, y: 0), size: size)))
                }
                layer.fill(wedge, with: .color(.accentColor.opacity(0.14)))
            }
            context.stroke(Path { $0.addLines([at(eye.x, eye.y), at(target.x, target.y)]) }, with: .color(.accentColor), lineWidth: 1)
        }

        context.fill(closed(ground, at: size.height), with: .color(.primary.opacity(0.13)))
        for height in [scene.limits.ceiling, scene.limits.clearance] {
            context.stroke(over(height), with: .color(.secondary), lineWidth: 1)
            let out = fit.out(20, size), line = at(out, scene.ground(out) + height)
            context.label(metres(height), .secondary, at: CGPoint(x: 10, y: line.y - 10))
        }

        // The rings that share a distance sit on this arc.
        if let orbit = scene.subject as? Orbit, let ring = zip(orbit.rings, scene.passes).first(where: { $0.0.spread == 1 })?.1 {
            let arc = Path { $0.addArc(center: at(0, base + orbit.aim), radius: ring.distance * fit.scale, startAngle: .degrees(180), endAngle: .zero, clockwise: false) }
            context.stroke(arc, with: .color(.secondary), style: StrokeStyle(lineWidth: 1, dash: [2, 4]))
        }

        for wire in scene.wires {
            let top = at(wire.from, wire.top), foot = at(wire.to, wire.ground)
            context.fill(Path(CGRect(x: top.x, y: top.y, width: max(foot.x - top.x, 2), height: foot.y - top.y)), with: .color(.yellow.opacity(0.7)))
        }

        // A wall stands for whatever is behind it, so it goes to the edge of the view.
        let walls = scene.isWall ? (fit.out(-3, size), 0) : (-scene.half, scene.half)
        let foot = (0...20).map { walls.1 + (walls.0 - walls.1) * Double($0) / 20 }
        let subject = Path { $0.addLines([walls.0, walls.1].map { at($0, base + height) } + foot.map { at($0, scene.ground($0)) }) }
        context.fill(subject, with: .color(paper))
        context.fill(subject, with: .color(.primary.opacity(0.28)))

        if let lowest = scene.lowest {
            let y = at(0, base + lowest).y
            context.stroke(Path { $0.addLines([CGPoint(x: 0, y: y), CGPoint(x: size.width, y: y)]) }, with: .color(.secondary),
                           style: StrokeStyle(lineWidth: 1, dash: [2, 4]))
            context.dot(CGPoint(x: Self.lowestX, y: y), 4.5, paper, .primary)
            context.label(metres(lowest), at: CGPoint(x: Self.lowestX + 10, y: y - 10))
        }

        drawPasses(size, paper, in: context)
        for ends in scene.closeUps {
            context.stroke(Path { $0.addLines(ends.map { at($0.out, $0.height) }) }, with: .color(.accentColor.opacity(0.55)), lineWidth: 1)
            for end in ends { context.dot(at(end.out, end.height), 4, .accentColor, .accentColor) }
        }
        if let drone = scene.drone { context.dot(at(drone.out, drone.height), 5.5, .accentColor, .white) }

        let top = at(scene.top.out, scene.top.height)
        context.dot(top, 4.5, paper, .primary)
        if scene.isOrbit {
            if isSettingTop { context.label(metres(height), at: CGPoint(x: top.x + 12, y: top.y - 10)) }
        } else if scene.isWall {
            context.label(metres(height), at: CGPoint(x: top.x - 10, y: top.y - 12), .trailing)
        } else {
            context.label(isSettingTop ? "\(metres(height)) tall, \(metres(scene.half * 2)) wide" : metres(height),
                  at: CGPoint(x: at(0, 0).x, y: top.y - 14), .center)
        }
    }

    private func drawPasses(_ size: CGSize, _ paper: Color, in context: GraphicsContext) {
        let chosen = scene.selection.flatMap { scene.passes.indices.contains($0) ? scene.passes[$0].kind.look : nil }
        // Passes too close together to number are dots, apart from the first and the selected one.
        let gaps = zip(scene.passes, scene.passes.dropFirst()).filter { $0.kind == $1.kind }.map { $1.height - $0.height }
        let isTight = !scene.isOrbit && (gaps.max() ?? .infinity) * fit.scale < 20
        for index in scene.order {
            let pass = scene.passes[index], isSelected = index == scene.selection
            let isOther = pass.kind.look != chosen || !scene.shown.isEmpty && !scene.shown.contains(index)
            let ink = pass.height > scene.heights.upperBound || scene.closed.contains(index) ? Color.red : isOther ? .secondary : .accentColor
            let ends = scene.sides(pass).map { scene.end(of: pass, $0, fit, size) }
            if ends.count > 1 {
                context.stroke(Path { $0.addLines(ends) }, with: .color(ink.opacity(isSelected ? 1 : 0.55)), lineWidth: isSelected ? 2 : 1)
            }
            let isNumbered = !isTight || isSelected || index == 0 || pass.kind != scene.passes[index - 1].kind
            for end in ends {
                guard isNumbered else { context.dot(end, 3, ink, ink); continue }
                context.dot(end, 9, isSelected ? ink : paper, ink)
                context.label("\(index + 1)", isSelected ? .white : .primary, at: end, .center)
            }
            guard isSelected, let end = side > 0 ? ends.last : ends.first else { continue }
            let height = metres(scene.flown(pass, side))
            if !scene.isOrbit {
                context.label(height, at: CGPoint(x: end.x - side * 14, y: end.y - 10), side > 0 ? .trailing : .leading)
            } else if (50...(size.width - 50)).contains(end.x) {
                context.label(height, at: CGPoint(x: end.x + side * 14, y: end.y), side > 0 ? .leading : .trailing)
            } else {
                context.label(height, at: CGPoint(x: end.x, y: end.y - 18), .center)
            }
        }
    }
}

private extension GraphicsContext {
    func dot(_ centre: CGPoint, _ radius: Double, _ fill: Color, _ edge: Color) {
        let circle = Path(ellipseIn: CGRect(x: centre.x - radius, y: centre.y - radius, width: radius * 2, height: radius * 2))
        self.fill(circle, with: .color(fill))
        stroke(circle, with: .color(edge), lineWidth: 1.5)
    }

    func label(_ text: String, _ colour: Color = .primary, at point: CGPoint, _ anchor: UnitPoint = .leading) {
        draw(Text(text).font(.system(size: 11)).monospacedDigit().foregroundStyle(colour), at: point, anchor: anchor)
    }
}
