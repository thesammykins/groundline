import Foundation

/// What the pilot changed about one point of the close-ups, or one they added. The points either side stay where they are.
public struct PointEdit: Sendable, Codable, Equatable {
    /// The planned points a new one came between, and how high above the ground it was added.
    struct Added: Sendable, Codable, Equatable {
        let after, before: Coordinate
        let aboveGround: Double
    }

    let pass: CloseUpPass.Kind
    /// Where the plan had the point, or where the pilot added it.
    let planned: Coordinate
    /// How far from the walls the close-ups were then. At another distance every point is somewhere else, and this goes with the nearest.
    let distance: Double
    /// Whether it is the end of a circle, which is where the circle started as well.
    var isClosing = false
    var added: Added?
    /// Nil for anything that is still as planned.
    var place: Coordinate?
    var aboveGround: Double?
    var takesPhoto: Bool?
    var isRemoved = false

    /// Keeps a damaged or hand-written file from being planned.
    var isValid: Bool {
        CloseUps.distances.contains(distance) && [aboveGround, added?.aboveGround].allSatisfy { $0.map((0...120).contains) ?? true }
    }
}

// MARK: Saving

extension CloseUps: Codable {
    private enum CodingKeys: CodingKey { case distance, higher, edits, photoShift, leftOut, heights }

    public init(from decoder: any Decoder) throws {
        /// How plans from before points could be moved kept a height set by hand.
        struct Height: Codable {
            let pass: CloseUpPass.Kind
            let place: Coordinate
            let metres: Double
        }
        let values = try decoder.container(keyedBy: CodingKeys.self), distance = try values.decode(Double.self, forKey: .distance)
        let heights = try values.decodeIfPresent([Height].self, forKey: .heights) ?? []
        self.init(distance: distance, higher: try values.decode(Double.self, forKey: .higher),
                  edits: try values.decodeIfPresent([PointEdit].self, forKey: .edits)
                      ?? heights.map { PointEdit(pass: $0.pass, planned: $0.place, distance: distance, aboveGround: $0.metres) },
                  leftOut: try values.decode([Coordinate].self, forKey: .leftOut))
        photoShift = try values.decodeIfPresent(SIMD2<Double>.self, forKey: .photoShift)
    }

    public func encode(to encoder: any Encoder) throws {
        var values = encoder.container(keyedBy: CodingKeys.self)
        try values.encode(distance, forKey: .distance)
        try values.encode(higher, forKey: .higher)
        if !edits.isEmpty { try values.encode(edits, forKey: .edits) }
        try values.encodeIfPresent(photoShift, forKey: .photoShift)
        try values.encode(leftOut, forKey: .leftOut)
    }
}

// MARK: Changing them

/// Spots are counted along all the passes.
extension CloseUps {
    /// Moves a spot. The height is above the survey's own zero.
    public mutating func move(_ spot: Int, to point: Point, height: Double, in route: CloseUpRoute, over site: SiteModel) {
        guard let ground = site.ground(at: point) else { return }
        change(spot, in: route) { edit in
            // One that only goes up still follows How Close.
            if edit.place != nil || point.distance(to: route.spots[spot].point) > 0.01 { edit.place = route.frame.coordinate(point) }
            edit.aboveGround = min(max(height - ground, Self.overGround), 120)
        }
    }

    public mutating func setPhoto(_ takesPhoto: Bool, at spot: Int, in route: CloseUpRoute) {
        change(spot, in: route) { $0.takesPhoto = takesPhoto }
    }

    /// Puts a spot back where the plan had it, or where it was added.
    public mutating func putBack(_ spot: Int, in route: CloseUpRoute) {
        change(spot, in: route) { ($0.place, $0.aboveGround) = (nil, nil) }
    }

    public mutating func remove(_ spot: Int, in route: CloseUpRoute) {
        if let edit = route.spots[spot].edit, edits[edit].added != nil { edits.remove(at: edit) } else { change(spot, in: route) { $0.isRemoved = true } }
    }

    /// Adds a spot between one and the next. The height is above the survey's own zero.
    public mutating func add(after spot: Int, at point: Point, height: Double, in route: CloseUpRoute, over site: SiteModel) {
        let spots = route.spots
        guard spots.indices.contains(spot + 1), let ground = site.ground(at: point) else { return }
        // More than one between the same two planned points go in order.
        let leg = spots[spot].leg ?? (spots[spot].point, spots[spot + 1].point)
        let new = PointEdit(pass: route.passes[route.pass(of: spot)].kind, planned: route.frame.coordinate(point), distance: route.distance,
                            added: .init(after: route.frame.coordinate(leg.from), before: route.frame.coordinate(leg.to), aboveGround: min(max(height - ground, Self.overGround), 120)))
        edits.insert(new, at: spots[spot].isAdded ? spots[spot].edit! + 1 : spots[spot + 1].isAdded ? spots[spot + 1].edit! : edits.count)
    }

    private mutating func change(_ spot: Int, in route: CloseUpRoute, _ body: (inout PointEdit) -> Void) {
        let old = route.spots[spot]
        var edit = old.edit.map { edits[$0] } ?? PointEdit(pass: route.passes[route.pass(of: spot)].kind, planned: route.frame.coordinate(old.point), distance: route.distance, isClosing: old.isClosing)
        body(&edit)
        let isNothing = edit.added == nil && edit.place == nil && edit.aboveGround == nil && edit.takesPhoto == nil && !edit.isRemoved
        if let index = old.edit { if isNothing { edits.remove(at: index) } else { edits[index] = edit } } else if !isNothing { edits.append(edit) }
    }

    /// Clears one place that is too close to something: by raising the point next to it, or by adding one there.
    mutating func clear(_ tight: CloseUpRoute.Tight, in route: CloseUpRoute, over site: SiteModel) {
        let height = tight.needed + 0.1, spots = route.spots
        let near = [tight.from, tight.to].compactMap(\.self).filter { spots[$0].point.distance(to: tight.point) < 1.5 && spots[$0].height < height }
        if let end = near.min(by: { spots[$0].point.distance(to: tight.point) < spots[$1].point.distance(to: tight.point) }) ?? (tight.from == nil ? tight.to : tight.to == nil ? tight.from : nil) {
            move(end, to: spots[end].point, height: max(height, spots[end].height + 0.1), in: route, over: site)
        } else if let from = tight.from { add(after: from, at: tight.point, height: height, in: route, over: site) }
    }
}

// MARK: Flying them

extension CloseUpRoute {
    /// All of them, one pass after another.
    public var spots: [CloseUpPass.Spot] { passes.flatMap(\.spots) }

    func pass(of spot: Int) -> Int {
        var left = spot
        return passes.firstIndex { left -= $0.spots.count; return left < 0 }!
    }

    /// Whether a spot can be taken out. Every pass needs somewhere to go to.
    public func canRemove(_ spot: Int) -> Bool { passes[pass(of: spot)].spots.count > 2 }

    /// The curve the drone flies from each spot to the next, both of them included. Heights are above the survey's own zero.
    public func ways(every step: Double) -> [[(point: Point, height: Double)]] {
        let route = spots.map { SIMD3($0.point.x, $0.point.y, $0.height) }
        return route.indices.dropLast().map { FlownCurve.points(route, from: $0, every: step).map { (Point($0.x, $0.y), $0.z) } }
    }

    /// The same with what the pilot changed. Nothing else moves, so anything that ends up too close is for them to see and decide.
    func edited(_ wanted: CloseUps, in site: SiteModel, keeping clearance: Clearance, camera: Camera, capture: Capture) -> CloseUpRoute {
        let spots = spots, kinds = passes.flatMap { pass in pass.spots.map { _ in pass.kind } }
        var changes: [Int: Int] = [:], added: [Int: [Int]] = [:]
        for (index, edit) in wanted.edits.enumerated() {
            // Half way to the next point is still this one. At another distance, all of them have moved by the difference.
            let reach = abs(edit.distance - distance) + wanted.spacing(camera) * 0.6
            func away(_ place: Coordinate, _ spot: Int) -> Double { spots[spot].point.distance(to: frame.point(place)) }
            if let new = edit.added {
                let legs = spots.indices.dropLast()
                let ahead = legs.filter { kinds[$0] == edit.pass }.map { (leg: $0, away: max(away(new.after, $0), away(new.before, $0 + 1))) }.min { $0.away < $1.away }
                // A pass goes the other way round when a wall is left out.
                let back = legs.filter { kinds[$0 + 1] == edit.pass }.map { (leg: $0, away: max(away(new.before, $0), away(new.after, $0 + 1))) }.min { $0.away < $1.away }
                if let ahead, ahead.away <= min(reach, back?.away ?? .infinity) { added[ahead.leg, default: []].append(index) } else if let back, back.away <= reach { added[back.leg, default: []].insert(index, at: 0) }
            } else if let spot = spots.indices.filter({ kinds[$0] == edit.pass && spots[$0].isClosing == edit.isClosing }).min(by: { away(edit.planned, $0) < away(edit.planned, $1) }), away(edit.planned, spot) <= reach {
                if let other = changes[spot], away(wanted.edits[other].planned, spot) <= away(edit.planned, spot) { continue }
                changes[spot] = index
            }
        }

        var route = self, spot = 0, isAfterGap = false
        for pass in passes.indices {
            let here = spot..<spot + passes[pass].spots.count, kept = here.filter { changes[$0].map { !wanted.edits[$0].isRemoved } ?? true }
            var flown: [CloseUpPass.Spot] = []
            func add(_ new: CloseUpPass.Spot) {
                flown.append(new)
                if isAfterGap { flown[flown.count - 1].isHeld = true }
                isAfterGap = false
            }
            for index in here {
                var old = spots[index]
                old.original = (old.point, old.aboveGround)
                if index + 1 < spots.count { old.leg = (old.point, spots[index + 1].point) }
                let edit = changes[index].map { wanted.edits[$0] }
                if edit?.isRemoved == true, kept.count > 1 {
                    if !flown.isEmpty { flown[flown.count - 1].isHeld = true }
                    isAfterGap = true
                } else if let edit {
                    old.edit = changes[index]
                    add(placed(old, edit, in: site, keeping: clearance))
                } else { add(old) }
                for change in added[index] ?? [] {
                    let edit = wanted.edits[change], point = frame.point(edit.planned)
                    guard let ground = site.ground(at: point), let wall = building.walls.indices.min(by: { building.walls[$0].nearest(to: point).distance(to: point) < building.walls[$1].nearest(to: point).distance(to: point) }) else { continue }
                    let way = building.walls[wall].nearest(to: point) - point
                    var new = CloseUpPass.Spot(point: point, height: ground + edit.added!.aboveGround, lowest: 0, ground: ground, wall: wall, bearing: Point(0, 0).bearing(to: way), tilt: 0,
                                               takesPhoto: capture != .photos && old.takesPhoto, aim: old.aim, reach: way.length)
                    (new.original, new.leg, new.isAdded, new.edit) = ((point, edit.added!.aboveGround), old.leg, true, change)
                    // Still the same climb.
                    new.isRaised = old.isRaised
                    add(placed(new, edit, in: site, keeping: clearance))
                }
            }
            route.passes[pass].spots = flown
            spot = here.upperBound
        }
        return route
    }

    /// A spot where the pilot wants it, with the camera still on the same thing. Never lower than what stands there allows.
    private func placed(_ spot: CloseUpPass.Spot, _ edit: PointEdit, in site: SiteModel, keeping clearance: Clearance) -> CloseUpPass.Spot {
        var new = spot
        if let takesPhoto = edit.takesPhoto { new.takesPhoto = takesPhoto }
        guard spot.isAdded || edit.place != nil || edit.aboveGround != nil else { return new }
        let point = edit.place.map(frame.point) ?? spot.point, lowest = site.lowest(at: point, beside: building, keeping: clearance, byHand: true)
        // Another survey may not reach where it was put.
        guard lowest.isFinite, let ground = site.ground(at: point) else { return new }
        let way = spot.point + Point(0, spot.reach).rotated(clockwise: spot.bearing) - point
        (new.point, new.ground, new.lowest, new.isHeld) = (point, ground, lowest, true)
        new.height = max(ground + (edit.aboveGround ?? spot.aboveGround), lowest)
        // Right over what it looks at, any way round will do.
        if way.length > 0.5 { new.bearing = Point(0, 0).bearing(to: way) }
        new.reach = max(way.length, 0.5)
        new.tilt = min(-atan2(new.height - new.aim, new.reach) * 180 / .pi, 0)
        return new
    }
}

// MARK: Room to move

extension SiteModel {
    /// Something that stands near a drone.
    public struct Neighbour: Sendable {
        /// How far it is, how tall, and how far the drone should keep from it.
        public let away, height, limit: Double
        public let kind: Obstacle
        /// Its nearest part, and how high that is above the survey's own zero.
        public let point: Point
        public let level: Double
    }

    /// The nearest thing taller than a garden bed, if there is one this close.
    public func neighbour(of p: Point, height: Double, within metres: Double, keeping clearance: Clearance) -> Neighbour? {
        var nearest: (away: Double, cell: Int, top: Double)?
        near(p, metres) { cell, across in
            guard isTall(cell), let top = self.height(of: cell) else { return }
            let away = hypot(across, max(height - top, 0))
            if away < nearest?.away ?? metres { nearest = (away, cell, top) }
        }
        if let near = marked.neighbour(of: p, up: height, within: min(metres, nearest?.away ?? metres)) { return near }
        return nearest.map { away, cell, top in
            Neighbour(away: away, height: top - Double(ground[cell]), limit: limit(cell, clearance), kind: isBuilding[cell] ? .building : .other, point: point(cell), level: min(top, height))
        }
    }

    /// As near as a drone at this height may go to where the pilot wants it, coming from somewhere it may be. It slides round whatever is in the way.
    public func stop(at wanted: Point, from last: Point, height: Double, beside building: Building, keeping clearance: Clearance) -> Point {
        func isClear(_ p: Point) -> Bool { lowest(at: p, beside: building, keeping: clearance, byHand: true) <= height + 0.005 }
        var p = wanted
        for _ in 0..<40 {
            var worst = marked.push(p, up: height)
            near(p, clearance.furthest) { cell, across in
                guard isTall(cell), let top = self.height(of: cell) else { return }
                let limit = limit(cell, clearance), over = max(height - top, 0)
                let short = over < limit ? (limit * limit - over * over).squareRoot() - across : 0
                if short > worst?.short ?? 0.001 { worst = (short, point(cell)) }
            }
            guard let worst else { break }
            let way = p - worst.from
            p = p + way * ((worst.short + 0.01) / max(way.length, 0.01))
        }
        if p.distance(to: wanted) < 5, isClear(p) { return p }
        // Too far inside something to slide round it, so it goes as far that way as it can.
        let way = wanted - last, steps = Int(way.length / 0.1)
        return (0...steps).map { last + way * (0.1 * Double($0) / max(way.length, 0.1)) }.prefix(while: isClear).last ?? last
    }
}
