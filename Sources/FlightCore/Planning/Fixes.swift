import Foundation

/// A change that puts right what is wrong with a plan. Each has been planned again to make sure, though points may need clearing after a new take-off.
public struct Fix: Sendable, Equatable {
    public enum Kind: Sendable, Equatable {
        /// Take off from somewhere else.
        case takeOff
        /// Fly around less of a tower that is too tall.
        case towerHeight
        /// Fly lower, planned under this many metres. That can take much longer, so it says how long and how many batteries.
        case stayUnder(Double, minutes: Double, batteries: Int)
        /// Fly lower than the clearance allowed, with this much instead.
        case clearance(Double, minutes: Double, batteries: Int)
        /// Raise points placed or moved by hand, or add some between them, until the way past them is clear.
        case clear
        /// Cut the area back to outside a zone.
        case keepOut(Zone.Kind)
    }

    public let kind: Kind
    /// The whole plan with the change made.
    public let plan: FlightPlan
}

extension Planner {
    /// Whatever clears what stops the plan, or keeps Return to Home under the height limits, the best first.
    /// Empty when nothing is wrong or only the pilot can decide what to change.
    public static func fixes(for plan: FlightPlan, _ mission: Mission, over elevation: ElevationGrid, avoiding zones: ZoneMap?) -> [Fix] {
        let elevation = elevation.fitted(to: plan), blocking = mission.flights.flatMap(\.check.blocking)
        if let closed = mission.closedZone {
            // Radar heights are far enough out that the pilot is told the lower limit to plan to.
            let told = elevation.source == .radar30m ? closed.limit - elevation.source.margin : closed.limit
            let lower = closed.limit > 0 ? lowered(plan, under: closed.limit, over: elevation, avoiding: zones, mustFit: false)
                .map { Fix(kind: .stayUnder(told, minutes: $0.mission.minutes, batteries: $0.mission.batteries.count), plan: $0.plan) }
                ?? loweredWithLessClearance(plan, under: closed.limit, over: elevation, avoiding: zones, mustFit: false) : nil
            return [lower, cutBack(plan, mission, over: elevation, avoiding: zones)].compactMap(\.self)
        }
        if mission.closeUpProblem != nil || blocking.contains(where: \.isTakeOffCovered) || blocking.contains(where: \.isTakeOffBeside) {
            return [openTakeOff(for: plan, mission, over: elevation, avoiding: zones)].compactMap(\.self)
        }
        if case .paths = plan.route, blocking.contains(where: { $0.isTooClose || $0.isBelowClearance }), blocking.allSatisfy({ $0.isTooClose || $0.isBelowClearance || $0.isBelowTakeOff }) {
            // Raising points can take them over the ceiling where the ground drops away.
            guard let clear = cleared(plan, over: elevation, avoiding: zones), (try? Planner.mission(for: clear, over: elevation, avoiding: zones))?.isReady == true else { return [] }
            return [Fix(kind: .clear, plan: clear)]
        }
        if !blocking.isEmpty, blocking.allSatisfy(\.isTooClose) {
            return [cleared(plan, mission, over: elevation, avoiding: zones)].compactMap(\.self)
        }
        if !blocking.isEmpty, blocking.allSatisfy(\.isBelowTakeOff) {
            return [betterTakeOff(for: plan, mission, over: elevation, avoiding: zones)].compactMap(\.self)
        }
        if blocking.isEmpty, let way = mission.wayHome, way.isOver {
            let moved = betterTakeOff(for: plan, mission, over: elevation, avoiding: zones)
            guard way.zone != nil else { return [moved].compactMap(\.self) }
            // Moving take-off changes nothing else, but if it isn't enough, flying lower may be.
            if let moved, let after = try? Planner.mission(for: moved.plan, over: elevation, avoiding: zones), after.wayHome?.isOver == false { return [moved] }
            let lower = lowered(plan, under: way.limit, over: elevation, avoiding: zones, mustFit: true)
                .map { Fix(kind: .stayUnder(way.limit, minutes: $0.mission.minutes, batteries: $0.mission.batteries.count), plan: $0.plan) }
                ?? loweredWithLessClearance(plan, under: way.limit, over: elevation, avoiding: zones, mustFit: true)
            return [lower ?? moved].compactMap(\.self)
        }
        if case .tower(let tower) = plan.route, blocking.contains(where: \.isAboveCeiling) {
            return [tallestTower(tower, in: plan, over: elevation, avoiding: zones)].compactMap(\.self)
        }
        return []
    }

    private static func cleared(_ plan: FlightPlan, _ mission: Mission, over elevation: ElevationGrid, avoiding zones: ZoneMap?) -> Fix? {
        if case .points(let route) = plan.route { return overMarked(route, in: plan, over: elevation, avoiding: zones) }
        guard case .orbit(var orbit) = plan.route, var wanted = orbit.closeUps, !wanted.edits.isEmpty, let site = elevation.site else { return nil }
        var plan = plan, mission = mission
        // Clearing one place bends the way past the next, so this takes them one at a time.
        for _ in 0..<40 {
            guard !Task.isCancelled, let route = mission.closeUps, let tight = route.tight.first else { return nil }
            wanted.clear(tight, in: route, over: site)
            orbit.closeUps = wanted
            plan.route = .orbit(orbit)
            guard let next = try? Planner.mission(for: plan, over: elevation, avoiding: zones) else { return nil }
            if next.isReady { return Fix(kind: .clear, plan: plan) }
            mission = next
        }
        return nil
    }

    /// Raises points placed by hand where the way past them is too close to a power line, or to something they put on the map.
    private static func overMarked(_ route: PointRoute, in plan: FlightPlan, over elevation: ElevationGrid, avoiding zones: ZoneMap?) -> Fix? {
        guard let home = elevation.ground(at: plan.takeOff) else { return nil }
        var plan = plan, route = route
        for _ in 0..<10 {
            guard !Task.isCancelled, let mission = try? Planner.mission(for: plan, over: elevation, avoiding: zones) else { return nil }
            if mission.isReady { return Fix(kind: .clear, plan: plan) }
            let before = route
            for near in mission.flights.flatMap(\.check.tooClose) {
                let frame = LocalFrame(origin: near.place)
                guard let index = route.stops.indices.min(by: { frame.point(route.stops[$0].place).length < frame.point(route.stops[$1].place).length }),
                      let ground = elevation.ground(at: route.stops[index].place) else { continue }
                let height = switch route.stops[index].height {
                case .aboveGround(let height): height
                case .aboveTakeOff(let height): height + home - ground
                }
                let needed = near.needed + home - ground
                if height < needed { route.stops[index].height = .aboveGround((needed + 0.5).rounded(.up)) }
            }
            guard route != before else { return nil }
            plan.route = .points(route)
        }
        return nil
    }

    /// Raises the points beside every place where the paths are too close to something or too low. Nil when that isn't enough.
    /// `path` leaves the others as they are, however close they are.
    public static func cleared(_ plan: FlightPlan, path: Int? = nil, over elevation: ElevationGrid, avoiding zones: ZoneMap?) -> FlightPlan? {
        guard case .paths(var route) = plan.route else { return nil }
        let elevation = elevation.fitted(to: plan)
        guard let home = elevation.ground(at: plan.takeOff) else { return nil }
        var plan = plan
        for _ in 0..<30 {
            guard !Task.isCancelled, let mission = try? Planner.mission(for: plan, over: elevation, avoiding: zones) else { return nil }
            var wanted: [SIMD2<Int>: Double] = [:]
            for flight in mission.flights {
                let waypoints = flight.waypoints
                /// Has the points at both ends of a leg go at least this high above take-off, or a little higher if they are there already.
                func raise(from index: Int, to needed: Double) {
                    guard let after = waypoints.indices.dropFirst(index + 1).first(where: { waypoints[$0].spot != nil && waypoints[$0].spot != waypoints[index].spot }) else { return }
                    for at in [index, after] {
                        guard let pass = waypoints[at].pass, let spot = waypoints[at].spot, pass == path ?? pass, let ground = elevation.ground(at: route.paths[pass].place(of: spot)) else { continue }
                        let now = route.paths[pass].up(of: spot), up = max(((needed + home - ground) * 2).rounded(.up) / 2, now + 0.5)
                        wanted[SIMD2(pass, spot)] = max(wanted[SIMD2(pass, spot)] ?? 0, up)
                    }
                }
                for near in flight.check.tooClose { raise(from: near.waypoint, to: near.needed) }
                for case .belowClearance(let height, let limit, let waypoint) in flight.check.blocking { raise(from: waypoint, to: waypoints[waypoint].height + limit - height) }
                for case .belowTakeOff(_, let waypoint) in flight.check.blocking { raise(from: waypoint, to: 2) }
            }
            if wanted.isEmpty { return plan }
            for (at, up) in wanted {
                guard up <= plan.limits.ceiling else { return nil }
                route.paths[at.x].setUp(up, of: at.y)
            }
            plan.route = .paths(route)
        }
        return nil
    }

    private static func tallestTower(_ tower: Tower, in plan: FlightPlan, over elevation: ElevationGrid, avoiding zones: ZoneMap?) -> Fix? {
        let highest = plan.limits.passHeights(over: elevation.source).upperBound
        var plan = plan, tower = tower
        for height in stride(from: tower.height.rounded(.up) - 1, through: 3, by: -1) where !Task.isCancelled {
            tower.height = height
            tower.lowest = min(tower.lowest, height)
            plan.route = .tower(tower)
            if plan.passes.allSatisfy({ $0.height <= highest }), let mission = try? mission(for: plan, over: elevation, avoiding: zones), mission.isReady {
                return Fix(kind: .towerHeight, plan: plan)
            }
        }
        return nil
    }

    /// The closest open ground, for a take-off out of a survey's reach, under a roof or a tree, or beside a power line or something the pilot put on the map.
    private static func openTakeOff(for plan: FlightPlan, _ mission: Mission, over elevation: ElevationGrid, avoiding zones: ZoneMap?) -> Fix? {
        let site = elevation.site, frame = LocalFrame(origin: site?.origin ?? plan.takeOff), old = frame.point(plan.takeOff), step = 2.0, reach = site.map { $0.reach - step } ?? 60
        let marked = site?.marked ?? elevation.marked
        let spots = stride(from: -reach, through: reach, by: step).flatMap { x in stride(from: -reach, through: reach, by: step).map { y in Point(x, y) } }
            .filter { marked.lowest(at: $0) == nil && site?.isOpen(at: $0, 3) != false && plan.isClear(frame.coordinate($0), by: 6) }.sorted { $0.distance(to: old) < $1.distance(to: old) }
        var failed: [Point] = [], moved = plan
        for spot in spots where failed.allSatisfy({ $0.distance(to: spot) > 8 }) {
            guard !Task.isCancelled else { return nil }
            moved.takeOff = frame.coordinate(spot)
            guard let after = try? Planner.mission(for: moved, over: elevation, avoiding: zones) else { return nil }
            if after.isReady { return Fix(kind: .takeOff, plan: moved) }
            // What is left may be something to clear next, from there.
            if after.closeUpProblem == nil, after.flights.flatMap(\.check.blocking).allSatisfy({ !$0.isTakeOffCovered && !$0.isTakeOffBeside }),
               fixes(for: moved, after, over: elevation, avoiding: zones).contains(where: { $0.kind == .clear }) { return Fix(kind: .takeOff, plan: moved) }
            // Something else is wrong with the close-ups, and moving won't help.
            if after.closeUpProblem != nil, after.closeUpProblem == mission.closeUpProblem { return nil }
            failed.append(spot)
            if failed.count > 5 { return nil }
        }
        return nil
    }

    /// The closest place where the whole route stays above take-off and the straight line home stays
    /// under the ceiling and the limits of the zones it crosses. Failing that, one that gets clearly closer to them.
    /// `mayNeedLowering` is for a route that is still too high for a zone, so only the ceiling counts.
    private static func betterTakeOff(for plan: FlightPlan, _ mission: Mission, over elevation: ElevationGrid, avoiding zones: ZoneMap?,
                                      mayNeedLowering: Bool = false) -> Fix? {
        guard let home = elevation.ground(at: plan.takeOff) else { return nil }
        let frame = LocalFrame(origin: plan.takeOff), check = ZoneCheck(plan, zones, over: elevation)
        // The first and last waypoints are above take-off, so they move with it.
        let route = mission.flights.flatMap { $0.waypoints.dropFirst().dropLast() }.map { (point: frame.point($0.place), height: $0.height + home) }
        let site = plan.places.map(frame.point) + [Point(0, 0)]
        guard let lowest = route.map(\.height).min() else { return nil }
        let low = Point(site.map(\.x).min()! - 60, site.map(\.y).min()! - 60), high = Point(site.map(\.x).max()! + 60, site.map(\.y).max()! + 60)
        let across = max(high.x - low.x, high.y - low.y), step = max(5, across / 40), clearance = plan.tripLimits.clearance

        /// How far over a limit the straight line home gets, taking off from here. Less than nothing when it stays under them all.
        func overLimit(to place: Point) -> Double {
            var top = -Double.infinity, lines: [(height: Double, highest: Double)] = []
            for waypoint in route {
                let steps = max(1, Int(place.distance(to: waypoint.point) / 12))
                var highest = Double.infinity
                for step in 0...steps {
                    let p = place + (waypoint.point - place) * (Double(step) / Double(steps))
                    guard let here = elevation.ground(at: frame.coordinate(p)) else { continue }
                    let limit = mayNeedLowering ? plan.limits.ceiling : check.limit(at: p, under: plan.limits.ceiling).metres
                    (highest, top) = (min(highest, here + limit), max(top, here))
                }
                lines.append((waypoint.height, highest))
            }
            return lines.map { max($0.height, top + clearance) - $0.highest }.max() ?? .infinity
        }

        var spots: [Point] = []
        for x in stride(from: low.x, through: high.x, by: step) {
            for y in stride(from: low.y, through: high.y, by: step) {
                let spot = Point(x, y), place = frame.coordinate(spot)
                // Only where there are heights all around, so moving there never needs a connection.
                if let ground = elevation.ground(at: place), ground < lowest - 3, plan.isClear(place, by: max(6, across / 25)), elevation.covers([place]),
                   !check.isNear(place, room), elevation.isOpen(place) {
                    spots.append(spot)
                }
            }
        }
        spots.sort { $0.length < $1.length }

        /// Plans it again from there, because the trips there and back change too.
        func planned(from spot: Point) -> Mission? {
            (try? Planner.mission(for: moved(to: spot).plan, over: elevation, avoiding: zones)).flatMap { mission in
                mission.isReady || mayNeedLowering && mission.flights.flatMap(\.check.blocking).allSatisfy(\.isUnderLimit) ? mission : nil
            }
        }
        func moved(to spot: Point) -> Fix {
            var plan = plan
            plan.takeOff = frame.coordinate(spot)
            return Fix(kind: .takeOff, plan: plan)
        }
        var best: (spot: Point, over: Double)?, failed: [Point] = []
        for spot in spots {
            guard !Task.isCancelled else { return nil }
            guard failed.allSatisfy({ $0.distance(to: spot) > step * 3 }) else { continue }
            let over = overLimit(to: spot)
            if over < best?.over ?? .infinity { best = (spot, over) }
            guard over <= -1 else { continue }
            if let mission = planned(from: spot), mayNeedLowering || mission.wayHome?.isOver == false { return moved(to: spot) }
            failed.append(spot)
            if failed.count > 5 { break }
        }
        guard let best, let better = planned(from: best.spot) else { return nil }
        if mission.isReady, let before = mission.wayHome, let after = better.wayHome, after.isOver, after.over >= before.over - before.aboveGround * 0.15 { return nil }
        return moved(to: best.spot)
    }

    // MARK: Zones

    /// Metres to leave between a drone and a zone it has been moved out of.
    private static let room = 25.0

    /// The same flight lower and lower: a survey or points at each height under a zone's limit, or an orbit's rings closer and closer in.
    private static func lowerFlights(of plan: FlightPlan, under limit: Double, over source: ElevationSource) -> [FlightPlan] {
        let highest = (limit - source.margin).rounded(.down), lowest = plan.limits.heights(over: source).lowerBound
        func with(_ route: Route) -> FlightPlan {
            var plan = plan
            plan.route = route
            return plan
        }
        switch plan.route {
        case .survey(var survey):
            return stride(from: min(survey.height.rounded(.down), highest), through: lowest, by: -1).map { height in
                survey.height = height
                return with(.survey(survey))
            }
        case .orbit(var orbit):
            guard let pixel = plan.pixel(from: 1) else { return [] }
            var plans: [FlightPlan] = []
            while orbit.detail > max(pixel * orbit.nearest, 0.004) {
                orbit.setDetail(max(orbit.detail * 0.94, pixel * orbit.nearest, 0.004))
                plans.append(with(.orbit(orbit)))
            }
            return plans
        case .points(let points):
            return stride(from: highest, through: lowest, by: -1).map { height in
                var lower = points
                for index in lower.stops.indices {
                    if case .aboveGround(let now) = lower.stops[index].height { lower.stops[index].height = .aboveGround(min(now, height)) }
                }
                return with(.points(lower))
            }
        case .paths: return []
        case .tower, .facade:
            // The rings and rows stay where they are, but less clearance lowers the trips there and back.
            return [plan]
        }
    }

    /// The highest of those that stays under the limit, and keeps the trip home under its limits too. When none does that without
    /// more than twice the flying, it is the highest that only stays under itself, or nil if the trip home `mustFit`.
    private static func lowered(_ plan: FlightPlan, under limit: Double, over elevation: ElevationGrid, avoiding zones: ZoneMap?, mustFit: Bool) -> (plan: FlightPlan, mission: Mission)? {
        func fits(_ mission: Mission) -> Bool { mission.isReady && mission.wayHome?.isOver == false }
        let flights = lowerFlights(of: plan, under: limit, over: elevation.source)
        var highest: (plan: FlightPlan, mission: Mission)?
        for lower in flights {
            guard !Task.isCancelled else { return nil }
            guard let mission = try? mission(for: lower, over: elevation, avoiding: zones),
                  !mission.flights.flatMap(\.check.blocking).contains(where: { if case .inZone(_, limit, _) = $0 { true } else { false } }) else { continue }
            if fits(mission) { return (lower, mission) }
            if let highest {
                if mission.minutes > highest.mission.minutes * 2 { break }
            } else {
                highest = (lower, mission)
                // The lowest flight has the lowest trip home, so when that is still too high there is nothing to look for.
                guard let last = flights.last, let lowest = try? Planner.mission(for: last, over: elevation, avoiding: zones), fits(lowest) else { break }
            }
        }
        return mustFit ? nil : highest
    }

    /// The same with the most clearance that leaves room under the limit. It keeps 10 m above the real ground, however far out the heights are.
    private static func loweredWithLessClearance(_ plan: FlightPlan, under limit: Double, over elevation: ElevationGrid, avoiding zones: ZoneMap?, mustFit: Bool) -> Fix? {
        var plan = plan
        for clearance in stride(from: (plan.limits.clearance / 5).rounded(.up) * 5 - 5, through: elevation.source.margin + 10, by: -5) {
            plan.limits.clearance = clearance
            if let lower = lowered(plan, under: limit, over: elevation, avoiding: zones, mustFit: mustFit) {
                return Fix(kind: .clearance(clearance, minutes: lower.mission.minutes, batteries: lower.mission.batteries.count), plan: lower.plan)
            }
        }
        return nil
    }

    /// Cuts an area along one straight line, so what is left can be flown without touching a zone.
    /// Moves take-off as well when that is in the zone.
    private static func cutBack(_ plan: FlightPlan, _ mission: Mission, over elevation: ElevationGrid, avoiding zones: ZoneMap?) -> Fix? {
        guard case .survey(var survey) = plan.route, survey.purpose != .road, let closed = mission.closedZone else { return nil }
        let blocking = mission.flights.flatMap(\.check.blocking)
        // Something with a height limit may only need flying lower, which is offered next.
        let wanted = Set(blocking.compactMap { if case .inZone(let zone, closed.limit, _) = $0 { zone.id } else { nil } })
        let wasOtherwiseFine = blocking.allSatisfy(\.isInZone)
        let frame = LocalFrame(origin: plan.takeOff), check = ZoneCheck(plan, zones, over: elevation), area = survey.area.map(frame.point)
        let low = Point(area.map(\.x).min()! - 130, area.map(\.y).min()! - 130), high = Point(area.map(\.x).max()! + 130, area.map(\.y).max()! + 130)
        let step = min(max(max(high.x - low.x, high.y - low.y) / 100, 6), 30)
        var inside: [Point] = []
        for x in stride(from: low.x, through: high.x, by: step) {
            for y in stride(from: low.y, through: high.y, by: step) where check.isNear(frame.coordinate(Point(x, y)), 0, to: wanted) { inside.append(Point(x, y)) }
        }

        var new = plan
        // Turns and the trips there and back can reach past the area, so cut deeper until they stay out too.
        for gap in stride(from: room + 5, through: 220, by: 10) {
            guard !Task.isCancelled, let left = cut(area, clearOf: inside, by: gap) else { return nil }
            survey.area = left.map(frame.coordinate)
            if survey.cross != nil { survey.cross = .init() }
            new.route = .survey(survey)
            guard var flown = try? Planner.mission(for: new, over: elevation, avoiding: zones) else { continue }
            if check.isNear(new.takeOff, room, to: wanted) {
                guard let moved = betterTakeOff(for: new, flown, over: elevation, avoiding: zones, mayNeedLowering: true),
                      let again = try? Planner.mission(for: moved.plan, over: elevation, avoiding: zones) else { continue }
                (new, flown) = (moved.plan, again)
            }
            guard flown.flights.flatMap(\.check.blocking).allSatisfy({ issue in
                if case .inZone(_, let limit, _) = issue { limit > closed.limit } else { !wasOtherwiseFine }
            }) else { continue }
            if flown.flights.allSatisfy({ !comesNear($0) }) { return Fix(kind: .keepOut(closed.zone.kind), plan: new) }
        }
        return nil

        func comesNear(_ flight: Flight) -> Bool {
            zip(flight.waypoints, flight.waypoints.dropFirst()).contains { from, to in
                let a = frame.point(from.place), b = frame.point(to.place), steps = max(1, Int(a.distance(to: b) / 10))
                return (0...steps).contains { check.isNear(frame.coordinate(a + (b - a) * (Double($0) / Double(steps))), room, to: wanted) }
            }
        }
    }

    /// The biggest piece of an area on the open side of a straight line this far from every one of these points.
    private static func cut(_ area: [Point], clearOf points: [Point], by gap: Double) -> [Point]? {
        func size(_ area: [Point]) -> Double {
            abs(zip(area, area.dropFirst() + area.prefix(1)).reduce(0) { $0 + $1.0.x * $1.1.y - $1.1.x * $1.0.y }) / 2
        }
        // Less than an eighth of it is not what was asked for.
        var best = (size: size(area) * 0.12, area: [Point]?.none)
        for bearing in stride(from: 0.0, to: 360, by: 3) {
            let out = Point(0, 1).rotated(clockwise: bearing)
            guard let line = points.map({ $0.x * out.x + $0.y * out.y }).max() else { return nil }
            func side(_ p: Point) -> Double { p.x * out.x + p.y * out.y - line - gap }
            var left: [Point] = []
            for (a, b) in zip(area, area.dropFirst() + area.prefix(1)) {
                if side(a) >= 0 { left.append(a) }
                if (side(a) >= 0) != (side(b) >= 0) { left.append(a + (b - a) * (side(a) / (side(a) - side(b)))) }
            }
            if left.count > 2, size(left) > best.size { best = (size(left), left) }
        }
        guard let left = best.area else { return nil }
        // Corners almost on top of each other are hard to drag.
        let kept = left.indices.filter { left[$0].distance(to: left[($0 + left.count - 1) % left.count]) > 22 }.map { left[$0] }
        return kept.count > 2 ? kept : left
    }
}

private extension FlightIssue {
    var isBelowTakeOff: Bool { if case .belowTakeOff = self { true } else { false } }
    var isBelowClearance: Bool { if case .belowClearance = self { true } else { false } }
    var isTooClose: Bool { if case .tooClose = self { true } else { false } }
    var isTakeOffCovered: Bool { if case .takeOffCovered = self { true } else { false } }
    var isTakeOffBeside: Bool { if case .takeOffBeside = self { true } else { false } }
    var isAboveCeiling: Bool { if case .aboveCeiling = self { true } else { false } }
    var isInZone: Bool { if case .inZone = self { true } else { false } }
    /// In a zone that would be open to a lower flight.
    var isUnderLimit: Bool { if case .inZone(_, let limit, _) = self { limit > 0 } else { false } }
}

private extension FlightPlan {
    /// Whether there is room to stand here: away from what the drone is flown around, and from
    /// corners and stops, which a take-off point would cover on the map.
    func isClear(_ place: Coordinate, by room: Double) -> Bool {
        func isNear(_ other: Coordinate, _ metres: Double) -> Bool { LocalFrame(origin: other).point(place).length < metres }
        switch route {
        case .survey(let survey): return !(survey.area + [survey.crossing].compactMap(\.self)).contains { isNear($0, room) }
        case .points(let route): return !route.stops.contains { isNear($0.place, room) }
        case .paths: return !places.contains { isNear($0, room) }
        case .orbit(let orbit): return !isNear(orbit.centre, orbit.size + 10)
        case .tower(let tower): return !isNear(tower.centre, tower.size + 10)
        case .facade(let facade):
            let (along, out) = facade.position(of: place)
            return out > 10 || !(-10...facade.length + 10).contains(along)
        }
    }
}
