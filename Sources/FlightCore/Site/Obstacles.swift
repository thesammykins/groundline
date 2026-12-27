import Foundation

/// What a drone can be too close to.
public enum Obstacle: Sendable {
    case building, wire, other
}

/// What stands around a plan, by where it is and how high it is from take-off: everything in a survey that reaches everywhere the plan
/// goes, and power lines with or without one.
struct Obstacles: Sendable {
    private let survey: (site: SiteModel, clearance: Clearance)?
    private let wires: WireRoom
    /// From take-off to where the survey's places are counted from.
    private let shift: Point
    /// The ground at take-off, above the zero the survey's heights are counted from.
    private let home: Double

    /// Nil when nothing is known to stand there.
    init?(_ elevation: ElevationGrid, takeOff: Coordinate, for aircraft: Aircraft) {
        if elevation.isSurveyed, let site = elevation.site {
            let takeOff = LocalFrame(origin: site.origin).point(takeOff)
            guard let home = site.ground(at: takeOff) else { return nil }
            (survey, wires, shift, self.home) = ((site, aircraft.clearance(from: site)), site.wires, takeOff, home)
        } else {
            guard !elevation.wires.isEmpty, let home = elevation.ground(at: takeOff) else { return nil }
            (survey, wires, shift, self.home) = (nil, elevation.wires, Point(0, 0), home)
        }
    }

    var hasWires: Bool { !wires.isEmpty }

    /// Whether the drone would go up and come down beside a power line.
    var hasWiresOverTakeOff: Bool { wires.lowest(at: shift) != nil }

    /// How tall what stands over take-off is. Nil on open ground, which is also the only place the survey is sure of the ground's height.
    var overTakeOff: Double? {
        guard let site = survey?.site else { return nil }
        var tallest: Double?
        site.near(shift, 1) { cell, _ in
            if site.isTall(cell), let top = site.height(of: cell) { tallest = max(tallest ?? 0, top - Double(site.ground[cell])) }
        }
        return tallest
    }

    /// The lowest a drone may be here. Nil where nothing is known.
    func lowest(at p: Point) -> Double? {
        let low = survey.map { $0.site.lowest(at: p + shift, beside: nil, keeping: $0.clearance) } ?? wires.lowest(at: p + shift) ?? .infinity
        return low.isFinite ? low - home : nil
    }

    /// How much higher the drone has to be here for power lines.
    func liftOverWires(at p: Point, up: Double) -> Double { wires.lowest(at: p + shift).map { max($0 - home - up, 0) } ?? 0 }

    /// Something closer than a drone should get to it.
    struct Near {
        var away: Double
        /// How tall it is, and how far the drone should keep from it.
        let height, limit: Double
        let kind: Obstacle
        /// How much higher the drone would have to be.
        let lift: Double

        var short: Double { limit - away }
    }

    /// What the drone is too close to by the most, if anything.
    func nearest(to p: Point, up: Double) -> Near? {
        var worst: Near?
        if let wire = wires.nearest(to: p + shift, up: up + home) {
            worst = Near(away: wire.away, height: wire.height, limit: WireRoom.clearance, kind: .wire, lift: liftOverWires(at: p, up: up))
        }
        guard let (site, clearance) = survey else { return worst }
        site.near(p + shift, clearance.furthest) { cell, across in
            guard site.isTall(cell), let top = site.height(of: cell) else { return }
            let limit = site.limit(cell, clearance), over = up + home - top
            let near = Near(away: hypot(across, max(over, 0)), height: top - Double(site.ground[cell]), limit: limit, kind: site.isBuilding[cell] ? .building : .other,
                            lift: max(limit * limit - across * across, 0).squareRoot() - over)
            if near.short > worst?.short ?? 0 { worst = near }
        }
        return worst
    }
}
