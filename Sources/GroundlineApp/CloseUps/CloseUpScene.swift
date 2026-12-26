import FlightCore
import SwiftUI

/// The building, everything around it and the way the drone goes, from outside. Drag to look around, and click a wall to leave it out.
struct CloseUpScene: View {
    let model: CloseUpModel
    let mesh: SiteMesh
    /// Seen from where the pilot stands.
    @State private var turn: Double
    @State private var dip = 30.0
    @State private var held: (turn: Double, dip: Double)?
    @State private var hovered: Int?
    @FocusState private var isFocused: Bool
    @Environment(\.self) private var environment

    init(model: CloseUpModel, mesh: SiteMesh) {
        (self.model, self.mesh) = (model, mesh)
        let away = model.editor.plan.flatMap { plan in model.orbit.map { LocalFrame(origin: plan.takeOff).point($0.centre) } } ?? Point(0, 1)
        _turn = State(initialValue: atan2(away.x, away.y) * 180 / .pi + 18)
    }

    var body: some View {
        GeometryReader { space in
            let eye = Eye(around: mesh.middle, wide: mesh.wide, half: mesh.half, turn: turn, dip: dip, in: space.size)
            ZStack {
                Canvas { context, size in
                    let ink = Ink(environment)
                    context.withCGContext { draw(eye, ink, size, on: $0) }
                }
                // By itself, so the rest isn't drawn again while it moves.
                DroneLayer(model: model, eye: eye)
            }
            .contentShape(.rect)
            .gesture(DragGesture(minimumDistance: 4).onChanged { value in
                let start = held ?? (turn, dip)
                held = start
                hovered = nil
                turn = start.turn + value.translation.width * 0.45
                dip = min(max(start.dip + value.translation.height * 0.3, 4), 86)
            }.onEnded { _ in held = nil })
            .onTapGesture { point in
                isFocused = true
                if let node = node(at: point, eye) { model.seek(node.along) } else if let wall = wall(at: point, eye) { model.toggle(wall: wall) }
            }
            .onContinuousHover { phase in
                guard held == nil, case .active(let point) = phase else { return hovered = nil }
                hovered = node(at: point, eye) == nil ? wall(at: point, eye) : nil
            }
            .pointerStyle(held != nil ? .grabActive : hovered != nil ? .link : .grabIdle)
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
        .accessibilityElement(children: .contain)
        .accessibilityLabel("The building and what stands around it")
        .accessibilityChildren {
            if let route = model.route {
                ForEach(route.building.walls.indices, id: \.self) { wall in
                    Toggle("\(Self.side(of: route.building.walls[wall])) wall, \(metres(route.building.walls[wall].length))",
                           isOn: Binding(get: { !route.leftOut.contains(wall) }, set: { _ in model.toggle(wall: wall) }))
                }
            }
        }
    }

    // MARK: Where things are

    private func up(_ height: Double) -> Double { height + model.lift }

    private func place(_ spot: CloseUpPass.Spot) -> Spot { Spot(x: spot.point.x, y: spot.point.y, z: up(spot.height)) }

    private func corners(_ wall: Building.Wall) -> [Spot] {
        [(wall.a, wall.foot), (wall.b, wall.foot), (wall.b, wall.eave), (wall.a, wall.eave)].map { Spot(x: $0.0.x, y: $0.0.y, z: up($0.1)) }
    }

    /// Whether the outside of a wall is what is seen of it. They go anticlockwise round the building.
    private func faces(_ wall: Building.Wall, _ eye: Eye) -> Bool {
        let way = wall.b - wall.a
        return (eye.place.x - wall.a.x) * way.y - (eye.place.y - wall.a.y) * way.x > 0
    }

    private func wall(at point: CGPoint, _ eye: Eye) -> Int? {
        guard let walls = model.route?.building.walls else { return nil }
        return walls.indices.filter { faces(walls[$0], eye) && eye.path(corners(walls[$0]), isClosed: true).contains(point) }
            .min { eye.depth(corners(walls[$0])[0]) < eye.depth(corners(walls[$1])[0]) }
    }

    private func node(at point: CGPoint, _ eye: Eye) -> CloseUpModel.Node? {
        let near = model.nodes.compactMap { node in eye.flat(place(node.spot)).map { (node, hypot($0.x - point.x, $0.y - point.y)) } }.min { $0.1 < $1.1 }
        return near.flatMap { $0.1 < 7 ? $0.0 : nil }
    }

    /// "South", for a wall that faces south.
    private static func side(of wall: Building.Wall) -> String {
        let way = wall.b - wall.a, bearing = (atan2(way.y, -way.x) * 180 / .pi + 360).truncatingRemainder(dividingBy: 360)
        return ["North", "North-east", "East", "South-east", "South", "South-west", "West", "North-west"][Int((bearing / 45).rounded()) % 8]
    }

    // MARK: Drawing

    private func draw(_ eye: Eye, _ ink: Ink, _ size: CGSize, on context: CGContext) {
        let nodes = model.nodes
        var items = rings(ink)
        for (last, node) in zip(nodes, nodes.dropFirst()) {
            let a = place(last.spot), b = place(node.spot), isOn = last.pass == node.pass && last.spot.takesPhoto && node.spot.takesPhoto
            // In short pieces, so each is hidden by what is really in front of it.
            let count = max(1, Int(((node.along - last.along) / 1.2).rounded(.up)))
            for piece in 0..<count {
                items.append(.line(a + (b - a) * (Double(piece) / Double(count)), a + (b - a) * (Double(piece + 1) / Double(count)), isOn ? ink.accent : ink.faint, width: 1, isDashed: !isOn))
            }
        }
        for node in nodes where node.spot.takesPhoto || node.spot.isSet {
            items.append(node.spot.isSet ? .dot(place(node.spot), 3.6, ink.paper, edge: ink.accent) : .dot(place(node.spot), 2.3, ink.accent, edge: nil))
        }
        mesh.draw(eye, items, ink, in: size, on: context)

        guard let route = model.route else { return }
        for (index, wall) in route.building.walls.enumerated() where faces(wall, eye) && (index == hovered || route.leftOut.contains(index)) {
            context.beginPath()
            context.addLines(between: corners(wall).compactMap(eye.flat))
            context.closePath()
            context.setStrokeColor(index == hovered ? ink.text : ink.shade(0.5))
            context.setLineWidth(index == hovered ? 2 : 1.5)
            context.setLineDash(phase: 0, lengths: index == hovered ? [] : [4, 3])
            context.setFillColor(ink.paper.copy(alpha: route.leftOut.contains(index) ? 0.6 : 0)!)
            context.drawPath(using: .fillStroke)
            context.setLineDash(phase: 0, lengths: [])
        }
    }

    /// The rings that are close enough to be in view, faint, because they are flown as well.
    private func rings(_ ink: Ink) -> [SiteMesh.Item] {
        guard let mission = model.editor.mission, let plan = model.editor.plan, let orbit = model.orbit, let home = model.editor.ground?.ground(at: plan.takeOff) else { return [] }
        let middle = mesh.frame.point(orbit.centre), colour = ink.shade(0.16)
        return mission.flights.flatMap { flight in
            zip(flight.waypoints, flight.waypoints.dropFirst()).flatMap { a, b -> [SiteMesh.Item] in
                let from = mesh.frame.point(a.place) - middle, to = mesh.frame.point(b.place) - middle
                guard a.pass != nil, a.pass == b.pass, !a.isClose, from.length < mesh.wide * 1.25 else { return [] }
                // Round rather than straight, the way DJI Fly flies it.
                let start = atan2(from.y, from.x), turn = remainder(atan2(to.y, to.x) - start, 2 * .pi), count = 4
                let spots = (0...count).map { step in
                    let t = Double(step) / Double(count), out = from.length + (to.length - from.length) * t, angle = start + turn * t
                    return Spot(x: middle.x + out * cos(angle), y: middle.y + out * sin(angle), z: a.height + (b.height - a.height) * t + home)
                }
                return zip(spots, spots.dropFirst()).map { .line($0, $1, colour, width: 1, isDashed: false) }
            }
        }
    }
}

/// The drone at the playhead, and what its camera takes in.
private struct DroneLayer: View {
    let model: CloseUpModel
    let eye: Eye

    var body: some View {
        Canvas { context, _ in
            guard let drone = CloseUpDrone(model) else { return }
            let place = Spot(x: drone.point.x, y: drone.point.y, z: drone.height + model.lift)
            let corners = Eye.frame(at: place, bearing: drone.bearing, tilt: drone.tilt, across: drone.across, along: drone.along, far: 3.5)
            context.stroke(eye.path(corners, isClosed: true), with: .color(.primary), lineWidth: 1.25)
            for corner in corners { context.stroke(eye.path([place, corner]), with: .color(.primary), lineWidth: 1.25) }
            guard let point = eye.flat(place) else { return }
            let circle = Path(ellipseIn: CGRect(x: point.x - 4.5, y: point.y - 4.5, width: 9, height: 9))
            context.fill(circle, with: .color(Color(nsColor: .windowBackgroundColor)))
            context.stroke(circle, with: .color(.primary), lineWidth: 2)
        }
        .allowsHitTesting(false)
    }
}

/// The drone at the playhead, between two spots while Play is on.
struct CloseUpDrone {
    let node: CloseUpModel.Node
    let point: Point
    /// Above the survey's own zero.
    let height: Double
    let bearing, tilt: Double
    /// Tangents of half of what the camera sees.
    let across, along: Double

    @MainActor init?(_ model: CloseUpModel) {
        let nodes = model.nodes
        guard let route = model.route, let next = nodes.firstIndex(where: { $0.along >= model.at }) ?? nodes.indices.last else { return nil }
        let b = nodes[next], a = nodes[max(next - 1, 0)], t = b.along > a.along ? (model.at - a.along) / (b.along - a.along) : 1
        node = t < 0.5 ? a : b
        point = a.spot.point + (b.spot.point - a.spot.point) * t
        height = a.spot.height + (b.spot.height - a.spot.height) * t
        bearing = a.spot.bearing + ((b.spot.bearing - a.spot.bearing + 540).truncatingRemainder(dividingBy: 360) - 180) * t
        tilt = a.spot.tilt + (b.spot.tilt - a.spot.tilt) * t
        (across, along) = (route.across, route.along)
    }
}
