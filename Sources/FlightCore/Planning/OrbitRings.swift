import Foundation

extension Orbit {
    /// The camera looks at half the subject's height.
    public var aim: Double { height / 2 }

    /// 5 m clear of a ball around the whole subject.
    public var nearest: Double { hypot(size, height / 2) + 5 }

    /// Wider than the app offers, to keep a damaged or hand-written file from being planned.
    var isValid: Bool {
        (1...50).contains(size) && (1...60).contains(height) && (0.001...0.1).contains(detail) && (12...120).contains(photosPerRing)
            && (1...10).contains(rings.count) && rings.allSatisfy { (-85 ... -5).contains($0.tilt) && (1...5).contains($0.spread) && $0.place?.isValid != false }
    }

    func shapes(camera: Camera, ceiling: Double) -> [PassShape] {
        let near = max(nearest, detail / camera.pixel(from: 1))
        return rings.map { ring in
            if let place = ring.place {
                // A camera looking up at a tall building would mostly see sky.
                let out = max(place.out, closest(at: place.up)), tilt = -atan2(max(place.up - aim, 0), out) * 180 / .pi
                return .ring(tilt: tilt, out: out, reach: out, height: place.up, photos: photosPerRing, camera: camera, capture: capture)
            }
            let distance = near * ring.spread
            var up = -ring.tilt * .pi / 180
            // A long lens would put a wide ring over the ceiling, so it looks along the ground more.
            if ring.spread > 1 { up = min(up, asin(min(max((ceiling - 20 - aim) / distance, 0), 1))) }
            let out = distance * cos(up)
            return .ring(tilt: -up * 180 / .pi, out: out, reach: out, height: aim + distance * sin(up), photos: photosPerRing,
                         camera: camera, capture: capture)
        }
    }

    /// How far out a ring at this height has to be, in metres.
    public func closest(at up: Double) -> Double { max(4, max(nearest * nearest - (up - aim) * (up - aim), 0).squareRoot()) }

    /// Puts a ring somewhere by itself, as near as the drone may go.
    public mutating func move(ring: Int, to place: Place) {
        rings[ring].place = Place(out: min(max(place.out, closest(at: place.up)), Place.outs.upperBound), up: min(max(place.up, Place.ups.lowerBound), Place.ups.upperBound))
    }

    /// Rings the pilot put somewhere go in or out with the others.
    public mutating func setDetail(_ new: Double) {
        let share = new / detail
        for index in rings.indices {
            guard let place = rings[index].place else { continue }
            rings[index].place = Place(out: min(place.out * share, Place.outs.upperBound), up: min(max(aim + (place.up - aim) * share, Place.ups.lowerBound), Place.ups.upperBound))
        }
        detail = new
    }

    func stations(camera: Camera, site: Site) throws(PlanError) -> [[Station]] {
        guard isValid else { throw .invalid("This orbit has a size, height, ring or detail that Groundline cannot fly") }
        let rings = try site.rings(shapes(camera: camera, ceiling: site.limits.ceiling), around: centre, capture: capture)
        return rings.map { site.lifted($0, around: site.frame.point(centre)) }
    }
}

private extension Orbit.Place {
    static let outs = 0.5...250, ups = 1.0...150

    var isValid: Bool { Self.outs.contains(out) && Self.ups.contains(up) }
}

private extension Site {
    /// The same ring, higher wherever it would come too close to something that stands there.
    func lifted(_ ring: [Station], around middle: Point) -> [Station] {
        guard let obstacles, ring.count > 1 else { return ring }
        /// DJI Fly rounds a ring's corners off, so both the straight way and the round one have to be clear.
        func need(_ a: Point, _ b: Point) -> Double {
            let steps = max(1, Int(a.distance(to: b).rounded(.up))), out = middle.distance(to: a)
            return (0...steps).flatMap { step -> [Double] in
                let p = a + (b - a) * (Double(step) / Double(steps)), way = p - middle
                return [obstacles.lowest(at: p), obstacles.lowest(at: middle + way * (out / max(way.length, 0.01)))].compactMap(\.self)
            }.max() ?? -.infinity
        }
        // It can come down to where a ring starts and leave from where one ends.
        func outward(_ p: Point) -> Double { need(p, p + (p - middle) * (Self.beside / max(middle.distance(to: p), 0.01))) }
        let way = ring.map(\.point), ends = [way[0], way[way.count - 1]].map { $0 + ($0 - middle) * (Self.beside / max(middle.distance(to: $0), 0.01)) }
        let route = [ends[0]] + way + [ends[1]]
        let legs = [outward(way[0])] + way.indices.dropLast().map { i in
            max(need(way[i], way[i + 1]), FlownCurve.points(route, from: i + 1, every: 1).compactMap(obstacles.lowest(at:)).max() ?? -.infinity)
        } + [outward(way[way.count - 1])]
        let before = ring.map(up)
        var heights = ring.indices.map { max(before[$0], legs[$0], legs[$0 + 1]) }
        guard heights != before else { return ring }
        let steps = zip(ring, ring.dropFirst()).map { $0.point.distance(to: $1.point) }
        for i in steps.indices { heights[i + 1] = max(heights[i + 1], heights[i] - steps[i] * CloseUps.slope) }
        for i in steps.indices.reversed() { heights[i] = max(heights[i], heights[i + 1] - steps[i] * CloseUps.slope) }
        return ring.indices.map { i in
            guard heights[i] > before[i] else { return ring[i] }
            var station = raised(ring[i], by: heights[i] - before[i])
            station.over = obstacles.over(at: station.point, up: before[i])
            return station
        }
    }
}
