import FlightCore
import SwiftUI

/// The building, everything around it and the way the drone goes, all to the same scale. Points are moved here, and added on the line between two.
struct CloseUpScene: View {
    let model: CloseUpModel
    let camera: SiteCamera
    let shape: SiteShape
    /// How far out to show when it opens.
    let out: Double
    @State private var drag: Drag?
    @State private var hovered: Target?
    /// The scale when a pinch began.
    @State private var pinched: Double?
    @State private var size = CGSize.zero
    @FocusState private var isFocused: Bool
    @Environment(\.self) private var environment

    /// What the pointer is on.
    private enum Target: Equatable {
        /// The arrow over the chosen point, and the point.
        case height, chosen
        case point(Int)
        /// Between a point and the next. The height is above the survey's own zero.
        case line(Int, Point, Double)
        case wall(Int)
    }

    private struct Drag {
        let target: Target?
        let turn, dip: Double
        let middle: Spot
        let shift: SIMD2<Double>
        let isPan: Bool
        var isMoving = false
    }

    var body: some View {
        GeometryReader { space in
            let eye = camera.eye(in: space.size), ink = Ink(environment)
            ZStack {
                SiteSurface(shape: shape, photo: model.photo, look: SiteLook(photo: camera.photo, edges: camera.edges, shift: model.shift), eye: eye, ink: ink)
                Canvas { context, size in if !camera.isLining { draw(eye, ink, size, in: context) } }
                // By itself, so the rest isn't drawn again while it moves.
                if model.chosen == nil, !camera.isLining { DroneLayer(model: model, eye: eye, isOnPhoto: isOnPhoto) }
            }
            .contentShape(.rect)
            .gesture(DragGesture(minimumDistance: 0).onChanged { dragged($0, eye) }.onEnded { _ in dropped(in: space.size) })
            .simultaneousGesture(MagnifyGesture().onChanged { value in
                let from = pinched ?? camera.scale ?? 8
                pinched = from
                camera.zoom(to: from * value.magnification)
            }.onEnded { _ in pinched = nil })
            .onContinuousHover { phase in
                guard drag == nil, case .active(let point) = phase else { return hovered = nil }
                hovered = target(at: point, eye)
            }
            .pointerStyle(pointer)
            .onChange(of: space.size, initial: true) { _, size in camera.fit(out, in: size) }
            .onChange(of: model.chosen) { if drag == nil { reveal(in: space.size) } }
        }
        .onGeometryChange(for: CGSize.self, of: \.size) { size = $0 }
        .focusable()
        .focusEffectDisabled()
        .focused($isFocused)
        // So keys work before anything is clicked, and go on working when the panel beside it changes.
        .onAppear { isFocused = true }
        .onChange(of: camera.isLining) { isFocused = true }
        // On the view that has the focus. Anything inside it never hears a key.
        .onKeyPress(phases: [.down, .repeat]) { press in
            let isUsed = pressed(press)
            if isUsed, model.chosen != nil { reveal(in: size) }
            return isUsed ? .handled : .ignored
        }
        .onDeleteCommand { model.remove() }
        .clipped()
        .accessibilityElement(children: .contain)
        .accessibilityLabel(camera.isLining ? "The photo under the outlines of what stands there. Arrow keys move it." : "The building, what stands around it and the points the drone flies through")
        .accessibilityChildren { if !camera.isLining { spoken } }
    }

    @ViewBuilder private var spoken: some View {
        if let route = model.route {
            ForEach(Array(route.spots.enumerated()), id: \.offset) { index, spot in
                Button("Point \(index + 1), \(metres(spot.aboveGround)) up") { model.choose(index) }.accessibilityAddTraits(index == model.chosen ? .isSelected : [])
            }
            ForEach(route.building.walls.indices, id: \.self) { wall in
                Toggle("\(Self.side(of: route.building.walls[wall])) wall, \(metres(route.building.walls[wall].length))",
                       isOn: Binding(get: { !route.leftOut.contains(wall) }, set: { _ in model.toggle(wall: wall) }))
            }
        }
    }

    private var isOnPhoto: Bool { model.photo != nil && camera.photo > 0.25 }

    private var pointer: PointerStyle {
        if camera.isLining { return drag == nil ? .grabIdle : .grabActive }
        return switch drag?.target ?? hovered {
        case .height: .frameResize(position: .top)
        case .chosen, .point: drag == nil ? .grabIdle : .grabActive
        case .line: drag == nil ? .link : .grabActive
        case .wall where drag == nil: .link
        case .wall, nil: drag == nil ? .default : .grabActive
        }
    }

    // MARK: The pointer

    private func dragged(_ value: DragGesture.Value, _ eye: Eye) {
        if drag == nil {
            isFocused = true
            let target = target(at: value.startLocation, eye)
            drag = Drag(target: target, turn: camera.turn, dip: camera.dip, middle: camera.middle, shift: model.shift,
                        isPan: camera.angle == .above || NSEvent.modifierFlags.contains(.shift))
            hovered = nil
            switch target {
            case .point(let point): model.choose(point)
            case .line(let point, let place, let height): model.add(after: point, at: place, height: height)
            case .height, .chosen, .wall, nil: break
            }
        }
        guard let drag, drag.isMoving || hypot(value.translation.width, value.translation.height) > 3 else { return }
        self.drag?.isMoving = true
        let way = eye.slide(value.translation)
        if camera.isLining { return model.movePhoto(to: drag.shift + SIMD2(way.x, way.y)) }
        switch drag.target {
        case .height:
            if model.take(), let start = model.held?.start { model.raise(to: start.height + eye.rise(value.translation)) }
        case .chosen, .point, .line:
            if model.take(), let start = model.held?.start { model.move(to: start.point + way) }
        case .wall, nil:
            if drag.isPan { camera.pan(to: drag.middle - Spot(x: way.x, y: way.y, z: 0)) } else {
                camera.turn(to: drag.turn + value.translation.width * 0.4, dip: drag.dip + value.translation.height * 0.3)
            }
        }
    }

    private func dropped(in size: CGSize) {
        guard let drag else { return }
        self.drag = nil
        if camera.isLining { return model.editor.commit() }
        switch drag.target {
        case .height, .chosen, .point, .line:
            model.letGo()
            reveal(in: size)
        case .wall, nil:
            guard !drag.isMoving else { return }
            // With a point chosen, a click beside it only means the pilot is done with it.
            if model.chosen != nil { model.choose(nil) } else if case .wall(let wall) = drag.target { model.toggle(wall: wall) }
        }
    }

    private func reveal(in size: CGSize) {
        if let chosen = model.chosen, let place = place(chosen) { camera.reveal(place, in: size) }
    }

    // MARK: The keyboard

    private func pressed(_ press: KeyPress) -> Bool {
        let far = press.modifiers.contains(.option) ? 0.1 : 0.5
        let way: (right: Double, up: Double)? = switch press.key {
        case .leftArrow: (-1, 0)
        case .rightArrow: (1, 0)
        case .upArrow: (0, 1)
        case .downArrow: (0, -1)
        default: nil
        }
        if let way {
            let turn = camera.turn * .pi / 180, over = Point(cos(turn) * way.right + sin(turn) * way.up, cos(turn) * way.up - sin(turn) * way.right)
            if camera.isLining {
                model.movePhoto(to: model.shift + SIMD2(over.x, over.y) * 0.1)
                model.editor.commit()
            } else if model.chosen == nil {
                guard camera.angle == .turned else { return false }
                camera.turn(to: camera.turn + way.right * 6, dip: camera.dip + way.up * 4)
            } else if press.modifiers.contains(.shift), way.up != 0 { model.nudge(Point(0, 0), up: way.up * far) } else { model.nudge(over * far, up: 0) }
            return true
        }
        guard !camera.isLining else { return false }
        switch press.key {
        case "]": model.chooseNext(1)
        case "[": model.chooseNext(-1)
        case .escape where model.chosen != nil: model.choose(nil)
        default: return false
        }
        return true
    }

    // MARK: Where things are

    private func up(_ height: Double) -> Double { height + model.lift }
    private func spot(_ point: Point, _ height: Double) -> Spot { Spot(x: point.x, y: point.y, z: up(height)) }
    private func place(_ index: Int) -> Spot? { model.place(of: index).map { spot($0.point, $0.height) } }

    private func corners(_ wall: Building.Wall) -> [Spot] { [(wall.a, wall.foot), (wall.b, wall.foot), (wall.b, wall.eave), (wall.a, wall.eave)].map { spot($0.0, $0.1) } }

    /// Whether the outside of a wall is what is seen of it. They go anticlockwise round the building.
    private func faces(_ wall: Building.Wall, _ eye: Eye) -> Bool {
        let way = wall.b - wall.a
        return camera.dip < 80 && (eye.place.x - wall.a.x) * way.y - (eye.place.y - wall.a.y) * way.x > 0
    }

    private func target(at point: CGPoint, _ eye: Eye) -> Target? {
        guard !camera.isLining, let route = model.route else { return nil }
        func away(_ p: CGPoint) -> Double { hypot(p.x - point.x, p.y - point.y) }
        if let chosen = model.chosen, let at = place(chosen).flatMap(eye.flat) {
            if hasArrow, abs(point.x - at.x) < 11, (at.y - 61..<at.y - 14).contains(point.y) { return .height }
            if away(at) < 15 { return .chosen }
        }
        let spots = route.spots
        let near = spots.indices.compactMap { index in
            let place = spot(spots[index].point, spots[index].height)
            // One behind the house is only meant when nothing in front of it is.
            return eye.flat(place).map { (index, away($0)) }.flatMap { $0.1 < 10 ? ($0.0, $0.1 + (shape.hides(place, from: eye) ? 3 : 0)) : nil }
        }.min { $0.1 < $1.1 }
        if let near, near.1 < 10 { return .point(near.0) }
        var line: (away: Double, target: Target)?
        for (index, way) in route.ways(every: 0.5).enumerated() {
            let flat = way.map { eye.flat(spot($0.point, $0.height)) }
            for i in way.indices.dropLast() {
                guard let a = flat[i], let b = flat[i + 1] else { continue }
                let along = CGPoint(x: b.x - a.x, y: b.y - a.y), square = along.x * along.x + along.y * along.y
                let t = square > 0 ? min(max(((point.x - a.x) * along.x + (point.y - a.y) * along.y) / square, 0), 1) : 0
                let far = away(CGPoint(x: a.x + along.x * t, y: a.y + along.y * t))
                if far < line?.away ?? 7 {
                    line = (far, .line(index, way[i].point + (way[i + 1].point - way[i].point) * t, way[i].height + (way[i + 1].height - way[i].height) * t))
                }
            }
        }
        if let line { return line.target }
        guard model.chosen == nil else { return nil }
        let walls = route.building.walls
        return walls.indices.filter { faces(walls[$0], eye) && eye.path(corners(walls[$0]), isClosed: true).contains(point) }
            .min { eye.depth(corners(walls[$0])[0]) < eye.depth(corners(walls[$1])[0]) }.map(Target.wall)
    }

    /// From above, up and down are towards the pilot and away.
    private var hasArrow: Bool { camera.dip < 75 }

    /// "South", for a wall that faces south.
    private static func side(of wall: Building.Wall) -> String {
        let way = wall.b - wall.a, bearing = (atan2(way.y, -way.x) * 180 / .pi + 360).truncatingRemainder(dividingBy: 360)
        return ["North", "North-east", "East", "South-east", "South", "South-west", "West", "North-west"][Int((bearing / 45).rounded()) % 8]
    }

    // MARK: Drawing

    /// Blue that shows on grass and on roofs alike, or the Mac's own colour where there is no photo.
    private var blue: Color { isOnPhoto ? Color(red: 0.12, green: 0.44, blue: 0.92) : .accentColor }
    private var plain: Color { isOnPhoto ? .white : .primary }

    private func draw(_ eye: Eye, _ ink: Ink, _ size: CGSize, in context: GraphicsContext) {
        guard let route = model.route else { return }
        context.stroke(rings(eye), with: .color(plain.opacity(isOnPhoto ? 0.45 : 0.16)), lineWidth: 1)
        walls(route, eye, ink, in: context)
        var wires = Path()
        for wire in model.site?.wireTops ?? [] where wire.places[0].length < shape.wide * 1.5 { wires.addPath(eye.path(zip(wire.places, wire.heights).map(spot))) }
        context.stroke(wires, with: .color(.black.opacity(0.35)), style: StrokeStyle(lineWidth: 4, lineCap: .round))
        context.stroke(wires, with: .color(.yellow), style: StrokeStyle(lineWidth: 2, lineCap: .round))

        let spots = route.spots, tight = Set(route.tight.flatMap { near in near.from.flatMap { from in near.to == from + 1 ? from : nil }.map { [$0] } ?? [] })
        var seen = Path(), hidden = Path(), past = Path(), close = Path(), index = 0
        /// Legs from one pass to the next, which take no photos.
        var between: Set<Int> = []
        for pass in route.passes {
            index += pass.spots.count
            between.insert(index - 1)
        }
        for (leg, way) in route.ways(every: 1).enumerated() {
            let isPast = between.contains(leg) || route.leftOut.contains(spots[leg].wall) && route.leftOut.contains(spots[leg + 1].wall)
            for (a, b) in zip(way, way.dropFirst()) {
                let from = spot(a.point, a.height), to = spot(b.point, b.height)
                guard let start = eye.flat(from), let end = eye.flat(to) else { continue }
                func add(_ path: inout Path) {
                    path.move(to: start)
                    path.addLine(to: end)
                }
                if tight.contains(leg) { add(&close) } else if isPast { add(&past) } else if shape.hides((from + to) * 0.5, from: eye) { add(&hidden) } else { add(&seen) }
            }
        }
        func line(_ path: Path, _ colour: Color, _ width: Double, _ dash: [CGFloat] = []) {
            context.stroke(path, with: .color(colour), style: StrokeStyle(lineWidth: width, lineCap: dash.isEmpty ? .round : .butt, lineJoin: .round, dash: dash))
        }
        line(hidden, blue.opacity(0.35), 1.75)
        line(past, plain.opacity(isOnPhoto ? 0.8 : 0.35), 1.25, [3, 3])
        if isOnPhoto { line(seen, .white, 4) }
        line(seen, blue, 1.75)
        if isOnPhoto { line(close, .white, 6) }
        line(close, .orange, 3.5)

        if let chosen = model.chosen { surroundings(of: chosen, route, eye, size, in: context) }
        for (index, spot) in spots.enumerated() where index != model.chosen {
            let place = self.spot(spot.point, spot.height)
            guard let at = eye.flat(place) else { continue }
            var context = context
            if shape.hides(place, from: eye) { context.opacity = 0.4 }
            let isUnder = hovered == .point(index)
            // Nothing is taken past a wall that is left out, and the dashes say so.
            if !spot.takesPhoto, !spot.isChanged, !isUnder { continue }
            guard !spot.takesPhoto else {
                let dot = Path(ellipseIn: CGRect(x: at.x, y: at.y, width: 0, height: 0).insetBy(dx: isUnder ? -5 : -3.2, dy: isUnder ? -5 : -3.2))
                if isOnPhoto { context.stroke(dot, with: .color(.white), lineWidth: 2.5) }
                context.fill(dot, with: .color(blue))
                continue
            }
            // On the way, with no photo taken.
            let far = isUnder ? 7.0 : 5.5
            let diamond = Path { $0.addLines([CGPoint(x: at.x, y: at.y - far), CGPoint(x: at.x + far, y: at.y), CGPoint(x: at.x, y: at.y + far), CGPoint(x: at.x - far, y: at.y)]); $0.closeSubpath() }
            if isOnPhoto { context.stroke(diamond, with: .color(.white), lineWidth: 5) }
            context.fill(diamond, with: .color(Color(cgColor: ink.paper)))
            context.stroke(diamond, with: .color(blue), lineWidth: 2)
        }
        if case .line(_, let point, let height) = hovered, let at = eye.flat(spot(point, height)) {
            disc(at, 8, ink, in: context)
            context.stroke(Path { $0.move(to: CGPoint(x: at.x - 3.5, y: at.y)); $0.addLine(to: CGPoint(x: at.x + 3.5, y: at.y)); $0.move(to: CGPoint(x: at.x, y: at.y - 3.5)); $0.addLine(to: CGPoint(x: at.x, y: at.y + 3.5)) },
                           with: .color(blue), lineWidth: 2)
        }
        if let chosen = model.chosen { handle(of: chosen, eye, ink, size, in: context) }
    }

    private func disc(_ at: CGPoint, _ radius: Double, _ ink: Ink, in context: GraphicsContext) {
        let circle = Path(ellipseIn: CGRect(x: at.x - radius, y: at.y - radius, width: radius * 2, height: radius * 2))
        context.fill(circle, with: .color(Color(cgColor: ink.paper)))
        context.stroke(circle, with: .color(blue), lineWidth: 2.5)
    }

    /// How far the chosen point has to stay from things, the nearest of them and the ground under it.
    private func surroundings(of chosen: Int, _ route: CloseUpRoute, _ eye: Eye, _ size: CGSize, in context: GraphicsContext) {
        guard let place = model.place(of: chosen), let clearance = model.clearance, let site = model.site, let at = eye.flat(spot(place.point, place.height)) else { return }
        let near = site.neighbour(of: place.point, height: place.height, within: 12, keeping: clearance), reach = near?.limit ?? clearance.metres
        let ring = Path { path in
            path.addLines((0..<64).compactMap { eye.flat(spot(place.point + Point(0, reach).rotated(by: Double($0) / 64 * 360), place.height)) })
            path.closeSubpath()
        }
        context.fill(ring, with: .color(isOnPhoto ? .white.opacity(0.22) : blue.opacity(0.1)))
        context.stroke(ring, with: .color(isOnPhoto ? .white : blue), lineWidth: 1)
        if camera.dip < 80, let under = site.height(at: place.point), let foot = eye.flat(spot(place.point, under)) {
            context.stroke(Path { $0.addLines([at, foot]) }, with: .color(plain), style: StrokeStyle(lineWidth: 1, dash: [2, 3]))
            let flat = 4 * sin(camera.dip * .pi / 180)
            context.stroke(Path(ellipseIn: CGRect(x: foot.x - 4, y: foot.y - flat, width: 8, height: flat * 2)), with: .color(plain), lineWidth: 1)
        }
        guard let near, let end = eye.flat(spot(near.point, near.level)) else { return }
        let isClose = near.away < near.limit + 0.3
        context.stroke(Path { $0.addLines([at, end]) }, with: .color(isClose ? .orange : plain), lineWidth: isClose ? 2 : 1)
        guard drag?.isMoving != true else { return }
        // Beside the line, clear of the handle, and on the other side when that is out of the view.
        let way = CGPoint(x: end.x - at.x, y: end.y - at.y), long = max(hypot(way.x, way.y), 1)
        var out = CGPoint(x: way.x / long * max(long / 2, 48), y: way.y / long * max(long / 2, 36))
        if !CGRect(origin: .zero, size: size).insetBy(dx: 32, dy: 14).contains(CGPoint(x: at.x + out.x, y: at.y + out.y)) { out = CGPoint(x: -out.x, y: -out.y) }
        tag(tenths(near.away), at: CGPoint(x: at.x + out.x, y: at.y + out.y), size, in: context)
    }

    private func handle(of chosen: Int, _ eye: Eye, _ ink: Ink, _ size: CGSize, in context: GraphicsContext) {
        guard let place = model.place(of: chosen), let at = eye.flat(spot(place.point, place.height)) else { return }
        func line(_ points: [CGPoint], _ width: Double, _ colour: Color? = nil) {
            context.stroke(Path { $0.addLines(points) }, with: .color(colour ?? blue), style: StrokeStyle(lineWidth: width, lineCap: .round, lineJoin: .round))
        }
        if hasArrow {
            let top = at.y - 52
            for (colour, width) in [(Color(cgColor: ink.paper), 6.0), (blue, 2.5)] {
                line([CGPoint(x: at.x, y: at.y - 14), CGPoint(x: at.x, y: top + 1)], width, colour)
                line([CGPoint(x: at.x - 5.5, y: top + 7), CGPoint(x: at.x, y: top), CGPoint(x: at.x + 5.5, y: top + 7)], width, colour)
            }
        }
        disc(at, 11, ink, in: context)
        for (x, y) in [(1.0, 0.0), (-1, 0), (0, 1), (0, -1)] {
            line([at, CGPoint(x: at.x + x * 6, y: at.y + y * 6)], 1.25)
            line([CGPoint(x: at.x + x * 4.6 - y * 1.7, y: at.y + y * 4.6 - x * 1.7), CGPoint(x: at.x + x * 6.4, y: at.y + y * 6.4), CGPoint(x: at.x + x * 4.6 + y * 1.7, y: at.y + y * 4.6 + x * 1.7)], 1.25)
        }
        guard let drag, drag.isMoving, let held = model.held, let route = model.route, let ground = model.site?.ground(at: held.point) else { return }
        let spots = route.spots
        guard spots.indices.contains(chosen) else { return }
        let text = drag.target == .height ? "\(tenths(held.height - ground)) up" : Self.shift(held.point - spots[chosen].planned.point)
        tag(text, at: CGPoint(x: at.x, y: at.y + (at.y + 44 > size.height ? -30 : 30)), size, in: context)
    }

    /// "1.2 m east, 0.4 m north".
    static func shift(_ way: Point) -> String {
        let parts = [(way.x, "east", "west"), (way.y, "north", "south")].filter { abs($0.0) >= 0.05 }.map { "\(tenths(abs($0.0))) \($0.0 > 0 ? $0.1 : $0.2)" }
        return parts.isEmpty ? "Not moved" : parts.joined(separator: ", ")
    }

    private func tag(_ text: String, at place: CGPoint, _ size: CGSize, in context: GraphicsContext) {
        let text = context.resolve(Text(text).font(.system(size: 12)).monospacedDigit()), wide = text.measure(in: size)
        let middle = CGPoint(x: min(max(place.x, wide.width / 2 + 12), size.width - wide.width / 2 - 12), y: min(max(place.y, 14), size.height - 14))
        context.fill(Path(roundedRect: CGRect(x: middle.x - wide.width / 2 - 6, y: middle.y - 10, width: wide.width + 12, height: 20), cornerRadius: 6), with: .color(Color(nsColor: .windowBackgroundColor)))
        context.draw(text, at: middle)
    }

    /// The one the pointer is on, and those left out.
    private func walls(_ route: CloseUpRoute, _ eye: Eye, _ ink: Ink, in context: GraphicsContext) {
        for (index, wall) in route.building.walls.enumerated() where faces(wall, eye) && (hovered == .wall(index) || route.leftOut.contains(index)) {
            let shape = eye.path(corners(wall), isClosed: true), isUnder = hovered == .wall(index)
            if route.leftOut.contains(index) { context.fill(shape, with: .color(Color(cgColor: ink.paper).opacity(0.6))) }
            context.stroke(shape, with: .color(isUnder ? plain : plain.opacity(0.6)), style: StrokeStyle(lineWidth: isUnder ? 2 : 1.5, dash: isUnder ? [] : [4, 3]))
        }
    }

    /// The rings that are close enough to be in view, faint, because they are flown as well.
    private func rings(_ eye: Eye) -> Path {
        guard let mission = model.editor.mission, let plan = model.editor.plan, let orbit = model.orbit, let home = model.editor.ground?.ground(at: plan.takeOff) else { return Path() }
        let middle = shape.frame.point(orbit.centre)
        return Path { path in
            for flight in mission.flights {
                for (a, b) in zip(flight.waypoints, flight.waypoints.dropFirst()) {
                    let from = shape.frame.point(a.place) - middle, to = shape.frame.point(b.place) - middle
                    guard a.pass != nil, a.pass == b.pass, !a.isClose, from.length < shape.wide * 1.25 else { continue }
                    // Round rather than straight, the way DJI Fly flies it.
                    let start = atan2(from.y, from.x), turn = remainder(atan2(to.y, to.x) - start, 2 * .pi), count = 4
                    path.addLines((0...count).compactMap { step in
                        let t = Double(step) / Double(count), out = from.length + (to.length - from.length) * t, angle = start + turn * t
                        return eye.flat(Spot(x: middle.x + out * cos(angle), y: middle.y + out * sin(angle), z: a.height + (b.height - a.height) * t + home))
                    })
                }
            }
        }
    }
}

/// The drone at the playhead, and what its camera takes in.
private struct DroneLayer: View {
    let model: CloseUpModel
    let eye: Eye
    let isOnPhoto: Bool

    var body: some View {
        Canvas { context, _ in
            guard let drone = CloseUpDrone(model) else { return }
            let place = Spot(x: drone.point.x, y: drone.point.y, z: drone.height + model.lift), colour = isOnPhoto ? Color.white : .primary
            let corners = Eye.frame(at: place, bearing: drone.bearing, tilt: drone.tilt, across: drone.across, along: drone.along, far: 3.5)
            context.stroke(eye.path(corners, isClosed: true), with: .color(colour), lineWidth: 1.25)
            for corner in corners { context.stroke(eye.path([place, corner]), with: .color(colour), lineWidth: 1.25) }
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

private extension Point {
    /// Clockwise, in degrees.
    func rotated(by degrees: Double) -> Point {
        let turn = degrees * .pi / 180
        return Point(x * cos(turn) + y * sin(turn), y * cos(turn) - x * sin(turn))
    }
}

/// The ground and the circle the pilot drew, until something says what stands there. Drag to look around.
struct BareScene: View {
    let mesh: SiteMesh
    @State private var turn: Double
    @State private var dip = 30.0
    @State private var held: (turn: Double, dip: Double)?
    @Environment(\.self) private var environment

    init(mesh: SiteMesh, turn: Double) {
        self.mesh = mesh
        _turn = State(initialValue: turn)
    }

    var body: some View {
        Canvas { context, size in
            let eye = Eye(around: mesh.middle, wide: mesh.wide, half: mesh.half, turn: turn, dip: dip, in: size), ink = Ink(environment)
            context.withCGContext { mesh.draw(eye, [], ink, in: size, on: $0) }
        }
        .contentShape(.rect)
        .gesture(DragGesture(minimumDistance: 4).onChanged { value in
            let start = held ?? (turn, dip)
            held = start
            turn = start.turn + value.translation.width * 0.45
            dip = min(max(start.dip + value.translation.height * 0.3, 4), 86)
        }.onEnded { _ in held = nil })
        .pointerStyle(held == nil ? .grabIdle : .grabActive)
        .clipped()
        .accessibilityElement()
        .accessibilityLabel("The ground around the building")
    }
}
