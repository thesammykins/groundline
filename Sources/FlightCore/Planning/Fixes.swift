import Foundation

/// A change that puts right what is wrong with a plan. Each has been planned again to make sure.
public enum Fix: Sendable, Equatable {
    /// Take off from here instead.
    case takeOff(Coordinate)
    /// Fly around only this much of a tower that is too tall.
    case towerHeight(Double)
}

extension Planner {
    /// Something that clears what stops the plan, or keeps Return to Home under the ceiling. Nil
    /// when nothing is wrong or only the pilot can decide what to change.
    public static func fix(for plan: FlightPlan, _ mission: Mission, over elevation: ElevationGrid) -> Fix? {
        let blocking = mission.flights.flatMap(\.check.blocking)
        if blocking.isEmpty ? mission.returnAboveGround > plan.limits.ceiling : blocking.allSatisfy(\.isBelowTakeOff) {
            return betterTakeOff(for: plan, mission, over: elevation).map(Fix.takeOff)
        }
        if case .tower(let tower) = plan.route, blocking.contains(where: \.isAboveCeiling) {
            return tallestTower(tower, in: plan, over: elevation).map(Fix.towerHeight)
        }
        return nil
    }

    private static func tallestTower(_ tower: Tower, in plan: FlightPlan, over elevation: ElevationGrid) -> Double? {
        let highest = plan.limits.passHeights(over: elevation.source).upperBound
        var plan = plan, tower = tower
        for height in stride(from: tower.height.rounded(.up) - 1, through: 3, by: -1) where !Task.isCancelled {
            tower.height = height
            tower.lowest = min(tower.lowest, height)
            plan.route = .tower(tower)
            if plan.passes.allSatisfy({ $0.height <= highest }), let mission = try? mission(for: plan, over: elevation), mission.isReady { return height }
        }
        return nil
    }

    /// The closest place where the whole route stays above take-off and the straight line home stays
    /// under the ceiling. Failing that, one that gets clearly closer to it.
    private static func betterTakeOff(for plan: FlightPlan, _ mission: Mission, over elevation: ElevationGrid) -> Coordinate? {
        guard let home = elevation.ground(at: plan.takeOff) else { return nil }
        let frame = LocalFrame(origin: plan.takeOff)
        // The first and last waypoints are above take-off, so they move with it.
        let route = mission.flights.flatMap { $0.waypoints.dropFirst().dropLast() }.map { (point: frame.point($0.place), height: $0.height + home) }
        let site = plan.places.map(frame.point) + [Point(0, 0)]
        guard let lowest = route.map(\.height).min() else { return nil }
        let low = Point(site.map(\.x).min()! - 60, site.map(\.y).min()! - 60), high = Point(site.map(\.x).max()! + 60, site.map(\.y).max()! + 60)
        let across = max(high.x - low.x, high.y - low.y), step = max(5, across / 40), clearance = plan.tripLimits.clearance

        /// How high above the ground the straight line home gets, taking off from here.
        func highestReturn(to place: Point) -> Double {
            var top = -Double.infinity, lines: [(height: Double, ground: Double)] = []
            for waypoint in route {
                let steps = max(1, Int(place.distance(to: waypoint.point) / 12))
                var ground = Double.infinity
                for step in 0...steps {
                    guard let here = elevation.ground(at: frame.coordinate(place + (waypoint.point - place) * (Double(step) / Double(steps)))) else { continue }
                    (ground, top) = (min(ground, here), max(top, here))
                }
                lines.append((waypoint.height, ground))
            }
            return lines.map { max($0.height, top + clearance) - $0.ground }.max() ?? .infinity
        }

        var spots: [Point] = []
        for x in stride(from: low.x, through: high.x, by: step) {
            for y in stride(from: low.y, through: high.y, by: step) {
                let spot = Point(x, y), place = frame.coordinate(spot)
                // Only where there are heights all around, so moving there never needs a connection.
                if let ground = elevation.ground(at: place), ground < lowest - 3, plan.isClear(place, by: max(6, across / 25)), elevation.covers([place]) {
                    spots.append(spot)
                }
            }
        }
        spots.sort { $0.length < $1.length }

        /// Plans it again from there, because the trips there and back change too.
        func planned(from spot: Point) -> Mission? {
            var plan = plan
            plan.takeOff = frame.coordinate(spot)
            return (try? Planner.mission(for: plan, over: elevation)).flatMap { $0.isReady ? $0 : nil }
        }
        var best: (spot: Point, height: Double)?, failed: [Point] = []
        for spot in spots {
            guard !Task.isCancelled else { return nil }
            guard failed.allSatisfy({ $0.distance(to: spot) > step * 3 }) else { continue }
            let height = highestReturn(to: spot)
            if height < best?.height ?? .infinity { best = (spot, height) }
            guard height <= plan.limits.ceiling - 1 else { continue }
            if let mission = planned(from: spot), mission.returnAboveGround <= plan.limits.ceiling { return frame.coordinate(spot) }
            failed.append(spot)
            if failed.count > 5 { break }
        }
        guard let best, let better = planned(from: best.spot), !mission.isReady || better.returnAboveGround < mission.returnAboveGround * 0.85 else { return nil }
        return frame.coordinate(best.spot)
    }
}

private extension FlightIssue {
    var isBelowTakeOff: Bool { if case .belowTakeOff = self { true } else { false } }
    var isAboveCeiling: Bool { if case .aboveCeiling = self { true } else { false } }
}

private extension FlightPlan {
    /// Whether there is room to stand here: away from what the drone is flown around, and from
    /// corners and stops, which a take-off point would cover on the map.
    func isClear(_ place: Coordinate, by room: Double) -> Bool {
        func isNear(_ other: Coordinate, _ metres: Double) -> Bool { LocalFrame(origin: other).point(place).length < metres }
        switch route {
        case .survey(let survey): return !(survey.area + [survey.crossing].compactMap(\.self)).contains { isNear($0, room) }
        case .points(let route): return !route.stops.contains { isNear($0.place, room) }
        case .orbit(let orbit): return !isNear(orbit.centre, orbit.size + 10)
        case .tower(let tower): return !isNear(tower.centre, tower.size + 10)
        case .facade(let facade):
            let (along, out) = facade.position(of: place)
            return out > 10 || !(-10...facade.length + 10).contains(along)
        }
    }
}
