import FlightCore
import MapKit
import SwiftUI

/// A subject from the side, on its hill, with the rings around it or the rows past it. The end of an
/// orbit's ring pulls it in or out and its middle pulls it up or down. Pulling one of a tower's rings or a facade's rows along
/// its arc tilts the camera, and in or out changes the distance. The subject's own top, the lowest height for a tower or facade,
/// and what the pilot put on the map can be pulled too.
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
        /// The middle of an orbit's ring.
        case bar(Int)
        /// The top of something to avoid, and the rest of it.
        case tip(Avoided)
        case block(Avoided)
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
                SideCanvas(fit: fit, scene: scene, side: scene.isWall ? 1 : side, isSettingTop: drag?.grip == .top, hovered: drag?.grip ?? hovered, saying: saying)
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
        .onDeleteCommand { if editor.wire == nil, editor.thing == nil { editor.removeSelection() } else { editor.removeAvoided() } }
        .accessibilityElement()
        .accessibilityLabel("Side view")
    }

    private var pointer: PointerStyle {
        switch drag?.grip ?? hovered {
        case .top, .lowest, .bar, .tip: .rowResize
        case .pass where editor.mode == .orbit: .columnResize
        case .block, .pass: drag == nil ? .grabIdle : .grabActive
        case nil: .default
        }
    }

    /// What a drag has come to, beside what is being dragged.
    private var saying: String? {
        guard let drag, drag.moved else { return nil }
        return switch drag.grip {
        case .pass(let index, _) where editor.mode == .orbit: editor.much(ofRing: index)
        case .bar(let index): editor.place(ofRing: index).map { "\(half($0.up)) up" + ($0.up <= editor.ringHeights.lowerBound + 0.01 ? ", the lowest" : "") }
        case .tip: (editor.selectedThing?.height ?? editor.selectedWire?.height).map { "\(half($0)) tall" }
        default: nil
        }
    }

    private func dragging(_ scene: SideScene, _ fit: SideCanvas.Fit, _ size: CGSize) -> some Gesture {
        DragGesture(minimumDistance: 0)
            .onChanged { value in
                if drag == nil {
                    guard let grip = scene.grip(at: value.startLocation, fit, size) else { return }
                    drag = Drag(grip: grip, fit: fit, scene: scene)
                    isFocused = true
                    switch grip {
                    case .pass(let index, let side):
                        editor.selectPass(index)
                        self.side = side
                    case .bar(let index): editor.selectPass(index)
                    case .tip(let one), .block(let one):
                        editor.choose(one)
                        if let thing = editor.selectedThing { editor.take(at: thing.middle) }
                    case .top, .lowest: break
                    }
                }
                guard let current = drag, value.translation != .zero else { return }
                let over = value.translation.width / fit.scale, up = -value.translation.height / fit.scale
                // A click with a small slip is still a click.
                guard current.moved || hypot(value.translation.width, value.translation.height) > 2 else { return }
                let out = current.fit.out(value.location.x, size), height = current.fit.height(value.location.y, size) - scene.base
                switch current.grip {
                case .top:
                    drag?.moved = true
                    setTop(height, out, lowest: current.scene.lowest)
                case .lowest:
                    drag?.moved = true
                    editor.setLowest(height)
                case .pass(let index, let side) where scene.isOrbit:
                    drag?.moved = true
                    editor.setRing(index, out: current.scene.passes[index].out + over * side)
                case .bar(let index):
                    drag?.moved = true
                    editor.setRing(index, up: min(max(current.scene.passes[index].height, scene.heights.lowerBound), scene.heights.upperBound) + up)
                case .tip(let one):
                    guard let tall = current.scene.blocks.first(where: { $0.id == one })?.tall else { return }
                    drag?.moved = true
                    switch one {
                    case .thing(let id): editor.changeThing(id) { $0.height = ((tall + up) * 2).rounded() / 2 }
                    case .wire(let id): editor.change { $0.setHeight(min(max(((tall + up) * 2).rounded() / 2, FlightPlan.wireHeights.lowerBound), FlightPlan.wireHeights.upperBound), of: id) }
                    }
                case .block(let one):
                    guard case .thing(let id) = one, let middle = current.scene.blocks.first(where: { $0.id == one })?.place else { return }
                    drag?.moved = true
                    _ = editor.move(.thing(id), to: LocalFrame(origin: middle).coordinate(scene.right * over))
                case .pass(let index, let side):
                    let pass = current.scene.passes[index], canTilt = editor.canTilt(index)
                    guard let way = current.way ?? (canTilt ? way(value.translation, side: side, tilt: pass.tilt) : .distance) else { return }
                    drag?.way = way
                    drag?.moved = true
                    let reach = out * side - (pass.out - pass.reach)
                    // Taken hold of where it flies, which a slope can lift from where it was set.
                    let up = height - pass.aim - (current.scene.flown(pass, side) - pass.height)
                    switch way {
                    case .tilt: editor.setTilt(-atan2(up, max(reach, 0.1)) * 180 / .pi)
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

    /// Orbit's rings each go where they are put. A tower's or facade's share one tilt, so there up and
    /// down picks another.
    private func nudge(_ direction: MoveCommandDirection) {
        let isOrbit = editor.plan?.route.subject is Orbit
        if let thing = editor.selectedThing {
            switch direction {
            case .up, .down: editor.changeThing(thing.id) { $0.height += direction == .up ? 1 : -1 }
            default:
                let turn = editor.facing * .pi / 180, way = isOrbit ? Point(sin(turn), cos(turn)) : Point(1, 0)
                editor.take(at: thing.middle)
                _ = editor.move(.thing(thing.id), to: LocalFrame(origin: thing.middle).coordinate(way * (direction == .right ? 1 : -1)))
            }
            return editor.commit()
        }
        guard editor.wire == nil, let index = editor.selection, editor.passes.indices.contains(index) else { return }
        switch direction {
        case .up where isOrbit: editor.setRing(index, up: (editor.place(ofRing: index)?.up ?? 0) + 1)
        case .down where isOrbit: editor.setRing(index, up: (editor.place(ofRing: index)?.up ?? 0) - 1)
        case .up, .down:
            editor.selectPass(min(max(index + (direction == .up ? 1 : -1), 0), editor.passes.count - 1))
            return
        case .right where isOrbit: editor.setRing(index, out: editor.passes[index].out + 1)
        case .left where isOrbit: editor.setRing(index, out: editor.passes[index].out - 1)
        case .left, .right: editor.setReach(editor.passes[0].reach + (direction == .right ? 1 : -1))
        @unknown default: return
        }
        editor.commit()
    }
}

/// What the side view shows: a cut through the middle of a subject with rings, or straight out from the middle of a wall.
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
    /// Something to avoid: metres out to each side of it, and the heights of the ground and of its top.
    struct Block {
        let id: Avoided
        let from, to: Double
        let ground, top: Double
        /// Above the ground.
        let tall: Double
        /// Whether the cut goes through it. Otherwise it is beside that.
        let isCut: Bool
        /// The middle of a tree or a building.
        var place: Coordinate?
    }
    let blocks: [Block]
    /// Which of them are round.
    let trees: Set<Thing.ID>
    /// The selected one.
    let avoided: Avoided?
    /// The way the cut goes, to the right, and which bearing that is.
    let right: Point
    let facing: Double
    /// An orbit's rings as they are flown: metres to the right, and heights in the same datum as `ground`. And how high each is at both ends and half way between.
    let rings: [[(out: Double, height: Double)]]
    let ends: [(left: Double, right: Double, middle: Double)?]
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
        facing = subject is Orbit ? editor.facing : 90
        let right = Point(sin(facing * .pi / 180), cos(facing * .pi / 180))
        self.right = right
        (half, lowest) = switch plan.route {
        case .orbit(let orbit): (orbit.size, nil)
        case .tower(let tower): (tower.size, tower.lowest)
        case .facade(let facade): (0, facade.lowest)
        case .survey, .points, .paths: (0, nil)
        }
        guard let base = grid.ground(at: Self.place(0, by: subject, right)) else { return nil }
        self.base = base
        passes = plan.passes
        limits = plan.limits
        shown = Set(editor.path?.samples.compactMap(\.pass) ?? [])
        let count = passes.count, close = shown.filter { $0 >= count }.sorted(), middle = LocalFrame(origin: Self.place(0, by: subject, right))
        /// How far to the right a place is, and how far behind the cut.
        func across(_ p: Point) -> (out: Double, off: Double) { (p.x * right.x + p.y * right.y, p.y * right.x - p.x * right.y) }
        func point(_ place: MKMapPoint) -> Point? {
            (try? Coordinate(latitude: place.coordinate.latitude, longitude: place.coordinate.longitude)).map(middle.point)
        }
        closeUps = close.map { pass in
            let line = editor.path!.samples.filter { $0.pass == pass }.compactMap { here in point(here.place).map { (at: across($0), height: here.height) } }
            return zip(line, line.dropFirst()).compactMap { a, b in
                guard (a.at.off < 0) != (b.at.off < 0) else { return nil }
                let t = a.at.off / (a.at.off - b.at.off)
                return (a.at.out + (b.at.out - a.at.out) * t, a.height + (b.height - a.height) * t)
            }
        }
        var rings = [[(out: Double, height: Double)]](repeating: [], count: subject is Orbit ? passes.count : 0), ends = [(left: Double, right: Double, middle: Double)?](repeating: nil, count: rings.count)
        for index in rings.indices {
            let samples = editor.paths.flatMap(\.samples).filter { $0.pass == index }
            var line: [(at: (out: Double, off: Double), height: Double)] = []
            for here in samples { if let p = point(here.place) { line.append((across(p), here.height)) } }
            guard let left = line.min(by: { $0.at.out < $1.at.out }), let far = line.max(by: { $0.at.out < $1.at.out }), let near = line.min(by: { $0.at.off < $1.at.off }) else { continue }
            rings[index] = line.map { ($0.at.out, $0.height) }
            ends[index] = (left.height, far.height, near.height)
        }
        (self.rings, self.ends) = (rings, ends)
        selection = close.isEmpty && editor.wire == nil && editor.thing == nil ? editor.selection : nil
        avoided = editor.avoided
        closed = Set(editor.paths.flatMap(\.samples).filter(\.isInZone).compactMap(\.pass))
        drone = editor.cursor.flatMap { cursor in editor.path?.sample(at: cursor) }.flatMap { here in
            guard let place = try? Coordinate(latitude: here.place.coordinate.latitude, longitude: here.place.coordinate.longitude) else { return nil }
            if let facade = subject as? Facade { return (facade.position(of: place).out, here.height) }
            return (across(middle.point(place)).out, here.height)
        }
        heights = plan.limits.passHeights(over: grid.source)
        trees = Set(plan.things.filter { $0.kind == .tree }.map(\.id))
        func ground(_ out: Double) -> Double? { grid.ground(at: Self.place(out, by: subject, right)) }
        let things = plan.things.compactMap { thing -> Block? in
            let edge = thing.outline.map { place -> (out: Double, off: Double) in
                if let facade = subject as? Facade { let here = facade.position(of: place); return (here.out, here.along - facade.length / 2) }
                return across(middle.point(place))
            }
            guard let foot = grid.ground(at: thing.middle), let from = edge.map(\.out).min(), let to = edge.map(\.out).max() else { return nil }
            return Block(id: .thing(thing.id), from: from, to: to, ground: foot, top: foot + thing.height, tall: thing.height,
                         isCut: edge.contains { $0.off >= 0 } && edge.contains { $0.off <= 0 }, place: thing.middle)
        }
        blocks = things + editor.wires.filter { !$0.isGone }.flatMap { wire in
            // How far each corner is from the cut, and how far out along it.
            let line = wire.line.path.map { place -> (off: Double, out: Double) in
                if let facade = subject as? Facade { let here = facade.position(of: place); return (here.along - facade.length / 2, here.out) }
                let here = across(middle.point(place))
                return (here.off, here.out)
            }
            return zip(line, line.dropFirst()).compactMap { a, b -> Block? in
                guard (a.off < 0) != (b.off < 0) else { return nil }
                let out = a.out + (b.out - a.out) * a.off / (a.off - b.off)
                // Wider when it goes through at an angle.
                let half = wire.line.reach * min(hypot(b.off - a.off, b.out - a.out) / abs(b.off - a.off), 4)
                return ground(out).map { Block(id: .wire(wire.id), from: out - half, to: out + half, ground: $0, top: $0 + wire.height, tall: wire.height, isCut: true) }
            }
        }
    }

    private static func place(_ out: Double, by subject: any Subject, _ right: Point) -> Coordinate {
        switch subject {
        case let facade as Facade: return facade.place(along: facade.length / 2, out: out)
        case let tower as Tower: return LocalFrame(origin: tower.centre).coordinate(Point(out, 0))
        default: return LocalFrame(origin: (subject as! Orbit).centre).coordinate(right * out)
        }
    }

    /// Ground this far out from the middle.
    func ground(_ out: Double) -> Double { grid.ground(at: Self.place(out, by: subject, right)) ?? base }

    /// Where a pass flies on one side, above the ground at the middle, after bending for a slope.
    func flown(_ pass: PassShape, _ side: Double) -> Double {
        guard pass.height <= heights.upperBound else { return pass.height }
        // An orbit's rings go over things as well, once that has been worked out.
        if isOrbit, let index = passes.firstIndex(where: { $0.out == pass.out && $0.height == pass.height }), let end = ends[index] { return (side < 0 ? end.left : end.right) - base }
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
        let tops = rings.joined().map { $0.height - base } + blocks.filter { isOrbit && $0.isCut }.map { $0.top - base }
        let highest = max(passes.flatMap { pass in sides(pass).map { flown(pass, $0) } }.max() ?? 0, subject.height, tops.max() ?? 0)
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

    /// Where the selected ring of an orbit is pulled in and out. Clear of its middle, however small it is.
    func grip(_ index: Int, _ side: Double, _ fit: SideCanvas.Fit, _ size: CGSize) -> CGPoint {
        let end = end(of: passes[index], side, fit, size), middle = fit.point(0, base, size).x
        return CGPoint(x: side < 0 ? min(end.x, middle - 38) : max(end.x, middle + 38), y: end.y)
    }

    /// Where it is pulled up and down: its middle, or beside that when the top of the subject is there too.
    func bar(_ index: Int, _ fit: SideCanvas.Fit, _ size: CGSize) -> CGPoint {
        let middle = fit.point(0, ends[index]?.middle ?? base + min(max(passes[index].height, heights.lowerBound), heights.upperBound), size)
        return abs(middle.y - fit.point(top.out, top.height, size).y) < 24 ? CGPoint(x: middle.x - 22, y: middle.y) : middle
    }

    func tip(_ block: Block, _ fit: SideCanvas.Fit, _ size: CGSize) -> CGPoint { fit.point((block.from + block.to) / 2, block.top, size) }

    /// Where the top is taken hold of: a tower by its corner.
    var top: (out: Double, height: Double) { (isOrbit ? 0 : half, base + subject.height) }

    func grip(at point: CGPoint, _ fit: SideCanvas.Fit, _ size: CGSize) -> SideView.Grip? {
        var grips = [(SideView.Grip.top, fit.point(top.out, top.height, size))]
        if let lowest { grips.append((.lowest, CGPoint(x: SideCanvas.lowestX, y: fit.point(0, base + lowest, size).y))) }
        for index in order.reversed() {
            let isGripped = isOrbit && index == selection
            for side in sides(passes[index]) { grips.append((.pass(index, side: side), isGripped ? grip(index, side, fit, size) : end(of: passes[index], side, fit, size))) }
            if isGripped { grips.append((.bar(index), bar(index, fit, size))) }
        }
        if let block = blocks.first(where: { $0.id == avoided }) { grips.append((.tip(block.id), tip(block, fit, size))) }
        let near = grips.map { ($0.0, hypot($0.1.x - point.x, $0.1.y - point.y)) }.min { $0.1 < $1.1 }
        if let near, near.1 < 13 { return near.0 }
        // Anywhere along a ring, and anywhere on something to avoid.
        if isOrbit {
            let here = passes.indices.map { index -> (Int, Double) in
                let left = end(of: passes[index], -1, fit, size), right = end(of: passes[index], 1, fit, size)
                return (index, (left.x...max(right.x, left.x)).contains(point.x) ? abs(bar(index, fit, size).y - point.y) : 99)
            }.min { $0.1 < $1.1 }
            if let here, here.1 < 7 { return .bar(here.0) }
        }
        return blocks.filter(\.isCut).first { block in
            let top = fit.point(block.from, block.top, size), foot = fit.point(block.to, block.ground, size)
            return (top.x - 4...foot.x + 4).contains(point.x) && (top.y - 4...foot.y).contains(point.y)
        }.map { .block($0.id) }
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
    let hovered: SideView.Grip?
    /// What a drag has come to.
    let saying: String?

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
            // An orbit has rings to pull where this would go.
            if !scene.isOrbit { context.stroke(Path { $0.addLines([at(eye.x, eye.y), at(target.x, target.y)]) }, with: .color(.accentColor), lineWidth: 1) }
        }

        context.fill(closed(ground, at: size.height), with: .color(.primary.opacity(0.13)))
        for height in [scene.limits.ceiling, scene.limits.clearance] {
            context.stroke(over(height), with: .color(.secondary), lineWidth: 1)
            let out = fit.out(20, size), line = at(out, scene.ground(out) + height)
            context.label(metres(height), .secondary, at: CGPoint(x: 10, y: line.y - 10))
        }

        if scene.isOrbit {
            let names = ["North", "North-east", "East", "South-east", "South", "South-west", "West", "North-west"]
            func name(_ bearing: Double) -> String { names[(Int((bearing / 45).rounded()) % 8 + 8) % 8] }
            context.label(name(scene.facing + 180), .secondary, at: CGPoint(x: 10, y: size.height - 11))
            context.label(name(scene.facing), .secondary, at: CGPoint(x: size.width - 10, y: size.height - 11), .trailing)
        }

        for block in scene.blocks {
            let top = at(block.from, block.top), foot = at(block.to, block.ground), box = CGRect(x: top.x, y: top.y, width: max(foot.x - top.x, 2), height: max(foot.y - top.y, 1))
            var isTree = false
            if case .thing(let id) = block.id { isTree = scene.trees.contains(id) }
            let round = isTree ? min(box.width, box.height) / 2 : 0, isUnder = block.id == scene.avoided || hovered == .block(block.id) || hovered == .tip(block.id)
            let shape = Path(roundedRect: box, cornerRadii: RectangleCornerRadii(topLeading: round, topTrailing: round))
            context.fill(shape, with: .color(.yellow.opacity(block.isCut ? 0.6 : 0.2)))
            if isUnder { context.stroke(shape, with: .color(.yellow), lineWidth: 2) }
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

        if let block = scene.blocks.first(where: { $0.id == scene.avoided }) {
            let tip = scene.tip(block, fit, size)
            context.grip(tip, isUpright: true, isUnder: hovered == .tip(block.id), .yellow, .black)
            if case .tip = hovered, let saying { context.tag(saying, at: CGPoint(x: tip.x, y: tip.y - 28), size) }
        }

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
            if scene.isOrbit {
                draw(index, ends, ink, isSelected, size, paper, in: context)
                continue
            }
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
            context.label(metres(scene.flown(pass, side)), at: CGPoint(x: end.x - side * 14, y: end.y - 10), side > 0 ? .trailing : .leading)
        }
    }

    /// One of an orbit's rings, edge on, as high as it is flown all the way round.
    private func draw(_ index: Int, _ ends: [CGPoint], _ ink: Color, _ isSelected: Bool, _ size: CGSize, _ paper: Color, in context: GraphicsContext) {
        let line = scene.rings[index].map { fit.point($0.out, $0.height, size) }, isUnder = switch hovered { case .pass(index, _), .bar(index): true; default: false }
        context.stroke(Path { $0.addLines(line.isEmpty ? ends : line + line.prefix(1)) }, with: .color(ink.opacity(isSelected || isUnder ? 1 : 0.55)),
                       style: StrokeStyle(lineWidth: isSelected || isUnder ? 2.25 : 1.25, lineJoin: .round))
        // Numbers sit over the left end, where the camera's view doesn't cover them.
        let above = isSelected ? 19.0 : 13
        context.label("\(index + 1)", isSelected || isUnder ? .primary : .secondary, at: CGPoint(x: min(max(ends[0].x, 10), size.width - 10), y: ends[0].y - above), .center)
        guard isSelected else { return ends.forEach { context.dot($0, isUnder ? 5 : 3.5, paper, ink) } }
        let grips = [-1.0, 1].map { scene.grip(index, $0, fit, size) }, bar = scene.bar(index, fit, size)
        for (end, grip) in zip(ends, grips) where abs(end.x - grip.x) > 1 { context.stroke(Path { $0.addLines([end, grip]) }, with: .color(ink), style: StrokeStyle(lineWidth: 1, dash: [2, 3])) }
        for (side, grip) in zip([-1.0, 1], grips) { context.grip(grip, isUpright: false, isUnder: hovered == .pass(index, side: side), ink, .white) }
        context.grip(bar, isUpright: true, isUnder: hovered == .bar(index), ink, .white)
        guard let saying else { return }
        if case .bar = hovered { context.tag(saying, at: CGPoint(x: bar.x, y: bar.y - 28), size) } else if case .pass(_, let side) = hovered {
            context.tag(saying, at: CGPoint(x: grips[side < 0 ? 0 : 1].x, y: grips[side < 0 ? 0 : 1].y - 26), size)
        }
    }
}

private extension GraphicsContext {
    func dot(_ centre: CGPoint, _ radius: Double, _ fill: Color, _ edge: Color) {
        let circle = Path(ellipseIn: CGRect(x: centre.x - radius, y: centre.y - radius, width: radius * 2, height: radius * 2))
        self.fill(circle, with: .color(fill))
        stroke(circle, with: .color(edge), lineWidth: 1.5)
    }

    /// A handle with arrows for the way it goes.
    func grip(_ centre: CGPoint, isUpright: Bool, isUnder: Bool, _ fill: Color, _ arrow: Color) {
        let wide = isUpright ? 9.0 : 14, tall = isUpright ? 14.0 : 9
        let box = Path(roundedRect: CGRect(x: centre.x - wide, y: centre.y - tall, width: wide * 2, height: tall * 2), cornerRadius: 9)
        self.fill(box, with: .color(isUnder ? .primary : fill))
        stroke(box, with: .color(Color(nsColor: .windowBackgroundColor)), lineWidth: 1.75)
        let arrows = Path { path in
            for side in [-1.0, 1] {
                path.addLines([(5.0, -3.2), (8.6, 0), (5, 3.2)].map { along, across in
                    isUpright ? CGPoint(x: centre.x + across, y: centre.y + side * along) : CGPoint(x: centre.x + side * along, y: centre.y + across)
                })
            }
        }
        stroke(arrows, with: .color(isUnder ? Color(nsColor: .windowBackgroundColor) : arrow), style: StrokeStyle(lineWidth: 1.6, lineCap: .round, lineJoin: .round))
    }

    /// Words on paper, kept inside the view.
    func tag(_ text: String, at place: CGPoint, _ size: CGSize) {
        let text = resolve(Text(text).font(.system(size: 12)).monospacedDigit()), wide = text.measure(in: size)
        let middle = CGPoint(x: min(max(place.x, wide.width / 2 + 12), size.width - wide.width / 2 - 12), y: min(max(place.y, 14), size.height - 14))
        self.fill(Path(roundedRect: CGRect(x: middle.x - wide.width / 2 - 6, y: middle.y - 10, width: wide.width + 12, height: 20), cornerRadius: 6), with: .color(Color(nsColor: .windowBackgroundColor)))
        draw(text, at: middle)
    }

    func label(_ text: String, _ colour: Color = .primary, at point: CGPoint, _ anchor: UnitPoint = .leading) {
        draw(Text(text).font(.system(size: 11)).monospacedDigit().foregroundStyle(colour), at: point, anchor: anchor)
    }
}
