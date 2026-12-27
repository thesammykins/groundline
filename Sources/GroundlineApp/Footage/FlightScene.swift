import AppKit
import FlightCore
import SwiftUI

/// The flight from outside it: the ground, the subject, the way the drone went and where each image was taken. Drag to look around.
struct FlightScene: View {
    let model: FootageModel
    @State private var turn = 205.0
    @State private var dip = 26.0
    @State private var held: (turn: Double, dip: Double)?
    @State private var world: World?
    @FocusState private var isFocused: Bool

    var body: some View {
        GeometryReader { space in
            Canvas { context, size in
                if let world { world.draw(model, Eye(world, turn: turn, dip: dip, in: size), in: context) }
            }
            .contentShape(.rect)
            .gesture(DragGesture(minimumDistance: 4).onChanged { value in
                let start = held ?? (turn, dip)
                held = start
                turn = start.turn + value.translation.width * 0.45
                dip = min(max(start.dip + value.translation.height * 0.3, 4), 86)
            }.onEnded { _ in held = nil })
            .onTapGesture { point in
                guard let world else { return }
                let eye = Eye(world, turn: turn, dip: dip, in: space.size)
                let near = model.shots.compactMap { shot in eye.flat(world.place(shot)).map { (shot, hypot($0.x - point.x, $0.y - point.y)) } }.min { $0.1 < $1.1 }
                if let near, near.1 < 16 { model.seek(near.0.seconds) }
            }
            .pointerStyle(held == nil ? .grabIdle : .grabActive)
        }
        .focusable()
        .focusEffectDisabled()
        .focused($isFocused)
        .onMoveCommand { direction in
            switch direction {
            case .left: turn -= 6
            case .right: turn += 6
            case .up: dip = min(dip + 4, 86)
            case .down: dip = max(dip - 4, 4)
            @unknown default: break
            }
        }
        .clipped()
        // Again once the footage has said how the plan was flown.
        .task(id: model.footage == nil) {
            // A wall from the drone's side of it.
            if world == nil, case .facade(let facade) = model.plan.route { turn = facade.facing + 30 }
            world = World(model)
        }
        .accessibilityElement()
        .accessibilityLabel(model.footage == nil ? "The flight" : "\(count(model.shots.count, model.noun)) along the flight")
    }
}

private extension Eye {
    /// Far enough back to have all of it in view, whichever way it is turned.
    @MainActor init(_ world: World, turn: Double, dip: Double, in size: CGSize) {
        self.init(around: world.middle, wide: world.wide, half: world.half, turn: turn, dip: dip, in: size)
    }
}

/// Everything that stays put, worked out once.
@MainActor private struct World {
    let middle: Spot
    /// How far out from the middle the drone goes, and how far up and down from it anything does.
    let wide, half: Double
    private let course: Course
    private let ground: ElevationGrid
    private let nodes: [Spot]
    /// Pieces of ground, and how dark each is.
    private let land: [(corners: [Spot], shade: Double)]
    /// Walls and tops, seen from outside.
    private let faces: [(corners: [Spot], shade: Double)]
    /// The outline of an area, or the middle of a road.
    private let outline: [Spot]
    private let subject: Spot?

    init(_ model: FootageModel) {
        let course = model.course, ground = model.ground
        func height(_ x: Double, _ y: Double) -> Double { ground.ground(at: course.frame.coordinate(Point(x, y))) ?? course.home }
        func onGround(_ point: Point) -> Spot { Spot(x: point.x, y: point.y, z: height(point.x, point.y)) }
        nodes = course.nodes.map { Spot(x: $0.point.x, y: $0.point.y, z: $0.up + course.home) }
        let xs = nodes.map(\.x), ys = nodes.map(\.y), centre = Point(((xs.min() ?? 0) + (xs.max() ?? 0)) / 2, ((ys.min() ?? 0) + (ys.max() ?? 0)) / 2)
        let floor = height(centre.x, centre.y), top = nodes.map(\.z).max() ?? floor
        half = max(top - floor, 4) / 2
        middle = Spot(x: centre.x, y: centre.y, z: floor + half)
        let wide = max(nodes.map { hypot($0.x - centre.x, $0.y - centre.y) }.max() ?? 0, 10)
        self.wide = wide

        // Lit from the north-west, and gone by the edge.
        let cells = 44, edge = wide * 1.35, step = edge * 2 / Double(cells)
        let heights = (0...cells).map { row in (0...cells).map { column in height(centre.x - edge + Double(column) * step, centre.y - edge + Double(row) * step) } }
        land = (0..<cells * cells).compactMap { index in
            let row = index / cells, column = index % cells, x = centre.x - edge + Double(column) * step, y = centre.y - edge + Double(row) * step
            let out = hypot(x + step / 2 - centre.x, y + step / 2 - centre.y) / edge
            guard out < 1 else { return nil }
            let h = (heights[row][column], heights[row][column + 1], heights[row + 1][column + 1], heights[row + 1][column])
            let east = (h.1 + h.2 - h.0 - h.3) / 2 / step, north = (h.2 + h.3 - h.0 - h.1) / 2 / step
            let light = (0.8 + 0.42 * (east - north)) / (1 + east * east + north * north).squareRoot(), fade = min(1, (1 - out) / 0.45)
            let corners = [Spot(x: x, y: y, z: h.0), Spot(x: x + step, y: y, z: h.1), Spot(x: x + step, y: y + step, z: h.2), Spot(x: x, y: y + step, z: h.3)]
            return (corners, min(max(0.2 - light * 0.16, 0.03), 0.2) * fade * fade * (3 - 2 * fade))
        }

        func round(_ centre: Point, _ radius: Double, _ height: Double) -> [(corners: [Spot], shade: Double)] {
            let foot = onGround(centre).z, sides = 40
            let ring = (0..<sides).map { Point(centre.x + radius * sin(Double($0) / Double(sides) * 2 * .pi), centre.y + radius * cos(Double($0) / Double(sides) * 2 * .pi)) }
            let low = min(ring.map { onGround($0).z }.min() ?? foot, foot)
            let walls = ring.indices.map { index in
                let a = ring[index], b = ring[(index + 1) % sides], light = cos(Double(index) / Double(sides) * 2 * .pi + .pi / 4)
                return (corners: [Spot(x: b.x, y: b.y, z: low), Spot(x: a.x, y: a.y, z: low), Spot(x: a.x, y: a.y, z: foot + height), Spot(x: b.x, y: b.y, z: foot + height)], shade: 0.3 - light * 0.08)
            }
            return walls + [(ring.reversed().map { Spot(x: $0.x, y: $0.y, z: foot + height) }, 0.16)]
        }
        switch model.plan.route {
        case .orbit(let orbit):
            let centre = course.frame.point(orbit.centre)
            (faces, outline, subject) = (round(centre, orbit.size, orbit.height), [], onGround(centre))
        case .tower(let tower):
            let centre = course.frame.point(tower.centre)
            (faces, outline, subject) = (round(centre, tower.size, tower.height), [], onGround(centre))
        case .facade(let facade):
            let a = onGround(course.frame.point(facade.left)), b = onGround(course.frame.point(facade.right)), up = Spot(x: 0, y: 0, z: facade.height), foot = (a + b) * 0.5
            let wall = [a, b, Spot(x: b.x, y: b.y, z: foot.z) + up, Spot(x: a.x, y: a.y, z: foot.z) + up]
            // One for each side of it.
            (faces, outline, subject) = ([(wall, 0.28), (wall.reversed(), 0.34)], [], foot)
        case .survey(let survey):
            let corners = survey.area.map(course.frame.point), isRoad = survey.purpose == .road
            let sides = zip(corners, isRoad ? Array(corners.dropFirst()) : Array(corners.dropFirst()) + corners.prefix(1))
            outline = sides.flatMap { a, b in (0...20).map { onGround(Point(a.x + (b.x - a.x) * Double($0) / 20, a.y + (b.y - a.y) * Double($0) / 20)) } }
            (faces, subject) = ([], nil)
        case .points: (faces, outline, subject) = ([], [], nil)
        case .paths(let route):
            // Paths often go round the same ones. A wall by itself has only two corners.
            let buildings = route.paths.flatMap(\.buildings).filter { $0.corners.count > 2 }.reduce(into: [Footprint]()) { if !$0.contains($1) { $0.append($1) } }
            faces = buildings.flatMap { building -> [(corners: [Spot], shade: Double)] in
                let around = building.corners.map(course.frame.point), count = around.count
                // The corner furthest west never points inwards, so with that one second the roof is known to face up.
                let first = (around.indices.min { around[$0].x < around[$1].x } ?? 0) + count - 1
                let foot = (0..<count).map { onGround(around[(first + $0) % count]) }, roof = (foot.map(\.z).max() ?? 0) + building.height
                let top = foot.map { Spot(x: $0.x, y: $0.y, z: roof) }
                return foot.indices.map { index in
                    let next = (index + 1) % count
                    return (corners: [foot[index], foot[next], top[next], top[index]], shade: 0.28)
                } + [(corners: top, shade: 0.16)]
            }
            let corners = buildings.flatMap(\.corners).map(course.frame.point)
            outline = []
            subject = corners.isEmpty ? nil : onGround(corners.reduce(Point(0, 0), +) * (1 / Double(corners.count)))
        }
        (self.course, self.ground) = (course, ground)
    }

    func place(_ shot: Footage.Shot) -> Spot { Spot(x: shot.point.x, y: shot.point.y, z: shot.up + course.home) }

    func draw(_ model: FootageModel, _ eye: Eye, in context: GraphicsContext) {
        let paper = Color(nsColor: .windowBackgroundColor)
        func shade(_ amount: Double) -> Color { paper.mix(with: .primary, by: amount) }
        for piece in land.map({ ($0, eye.depth($0.corners[0])) }).sorted(by: { $0.1 > $1.1 }).map(\.0) {
            let path = eye.path(piece.corners, isClosed: true), colour = GraphicsContext.Shading.color(shade(piece.shade))
            context.fill(path, with: colour)
            // Closes the hairline between pieces.
            context.stroke(path, with: colour, lineWidth: 0.7)
        }
        context.stroke(eye.path(outline), with: .color(.secondary), lineWidth: 1)

        let split = subject.map(eye.depth) ?? .infinity
        drawFlight(model, eye, paper, in: context) { $0 >= split }
        for face in faces {
            let corners = face.corners, outward = (corners[1] - corners[0]) × (corners[2] - corners[0])
            // Walls go anticlockwise from outside, so the ones turned away are behind the rest.
            guard outward • (eye.place - corners[0]) > 0 else { continue }
            let path = eye.path(corners, isClosed: true)
            context.fill(path, with: .color(shade(face.shade)))
            context.stroke(path, with: .color(shade(face.shade)), lineWidth: 0.7)
        }
        drawFlight(model, eye, paper, in: context) { $0 < split }
        if model.footage?.isEmpty == false { drawDrone(model, eye, paper, in: context) }
    }

    /// The rings, rows or lines, and a dot for each image, for the part of the flight at some depths.
    private func drawFlight(_ model: FootageModel, _ eye: Eye, _ paper: Color, in context: GraphicsContext, where isDrawn: (Double) -> Bool) {
        let gaps = model.footage?.gaps ?? [], isEmpty = model.footage?.isEmpty != false
        let blue = isEmpty ? Color.secondary : .accentColor
        var run: [Spot] = [], isMissing = false
        func finish() {
            if run.count > 1 {
                context.stroke(eye.path(run), with: .color(isMissing ? .orange : blue), style: StrokeStyle(lineWidth: isMissing ? 1.75 : 1, dash: isMissing ? [4, 4] : []))
            }
            run = run.suffix(1)
        }
        for index in nodes.indices {
            let node = course.nodes[index]
            guard node.leg != nil, isDrawn(eye.depth(nodes[index])) else {
                finish()
                // Where the next leg starts.
                run = [nodes[index]]
                continue
            }
            // Photos that are missing have dots of their own, so only an unbroken way without any is dashed.
            let isGap = !isEmpty && gaps.contains { $0.places.isEmpty && $0.along.contains(node.along) }
            if isGap != isMissing {
                finish()
                isMissing = isGap
            }
            run.append(nodes[index])
        }
        finish()
        func dot(_ spot: Spot, _ radius: Double, _ fill: Color, _ edge: Color?) {
            guard isDrawn(eye.depth(spot)), let point = eye.flat(spot) else { return }
            let circle = Path(ellipseIn: CGRect(x: point.x - radius, y: point.y - radius, width: radius * 2, height: radius * 2))
            context.fill(circle, with: .color(fill))
            if let edge { context.stroke(circle, with: .color(edge), lineWidth: 1.75) }
        }
        let size = model.shots.count > 600 ? 1.6 : 2.3
        for shot in model.shots { dot(place(shot), size, blue, nil) }
        if !isEmpty {
            for along in gaps.flatMap(\.places) {
                let node = course.node(at: along)
                dot(Spot(x: node.point.x, y: node.point.y, z: node.up + course.home), 3.2, paper, .orange)
            }
        }
    }

    /// The drone at the playhead, with the way its camera faces.
    private func drawDrone(_ model: FootageModel, _ eye: Eye, _ paper: Color, in context: GraphicsContext) {
        let node = model.node, isMissing = model.isMissing, colour = isMissing ? Color.orange : .primary
        let place = if !isMissing, let shot = model.shot, model.footage?.isVideo == true || model.isPlaying == false { self.place(shot) } else { Spot(x: node.point.x, y: node.point.y, z: node.up + course.home) }
        let corners = Eye.frame(at: place, bearing: node.bearing, tilt: node.tilt, across: 0.7, along: 0.43, far: hypot(wide, half) * 0.16)
        let style = StrokeStyle(lineWidth: 1.25, dash: isMissing ? [3, 3] : [])
        context.stroke(eye.path(corners, isClosed: true), with: .color(colour), style: style)
        for corner in corners { context.stroke(eye.path([place, corner]), with: .color(colour), style: style) }
        guard let point = eye.flat(place) else { return }
        let circle = Path(ellipseIn: CGRect(x: point.x - 4.5, y: point.y - 4.5, width: 9, height: 9))
        context.fill(circle, with: .color(paper))
        context.stroke(circle, with: .color(colour), lineWidth: 2)
    }
}
