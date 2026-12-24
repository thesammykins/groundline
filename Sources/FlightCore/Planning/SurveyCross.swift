import Foundation

extension Survey {
    /// Where the cross's lines meet. Nil when the survey does not fly one. It keeps off the edges
    /// of the area, where half of its photos would miss.
    public var crossing: Coordinate? {
        guard purpose == .map, let cross, area.count >= 3 else { return nil }
        let frame = LocalFrame(origin: area[0]), corners = area.map(frame.point), middle = Self.middle(of: corners)
        guard let wanted = cross.middle else { return frame.coordinate(middle) }
        return frame.coordinate(Self.nearest(to: frame.point(wanted), in: corners.map { middle + ($0 - middle) * 0.75 }))
    }

    private static func middle(of corners: [Point]) -> Point {
        var sum = Point(0, 0), doubled = 0.0
        for i in corners.indices {
            let a = corners[i], b = corners[(i + 1) % corners.count], cross = a.x * b.y - b.x * a.y
            sum = sum + (a + b) * cross
            doubled += cross
        }
        // Corners dragged into a line have no area to find the middle of.
        guard abs(doubled) > 1 else { return corners.reduce(Point(0, 0), +) * (1 / Double(corners.count)) }
        return nearest(to: sum * (1 / (3 * doubled)), in: corners)
    }

    /// The point itself when it is inside, or the closest place on the edge.
    private static func nearest(to point: Point, in corners: [Point]) -> Point {
        var isInside = false, best = (distance: Double.infinity, place: point)
        for i in corners.indices {
            let a = corners[i], b = corners[(i + 1) % corners.count], side = b - a
            if (a.y > point.y) != (b.y > point.y), point.x < a.x + side.x * (point.y - a.y) / side.y { isInside.toggle() }
            let along = ((point.x - a.x) * side.x + (point.y - a.y) * side.y) / max(side.x * side.x + side.y * side.y, 1e-9)
            let place = a + side * min(max(along, 0), 1)
            if place.distance(to: point) < best.distance { best = (place.distance(to: point), place) }
        }
        return isInside ? point : best.place
    }
}

extension SurveyLines {
    /// The cross's two lines, one along the others and one across them, in the order and directions
    /// that add the least flying between the last of the others and take-off.
    static func cross(at crossing: Point, over area: [Point], _ survey: Survey, bearing: Double, after last: Point,
                      camera: Camera, site: Site) -> [[Station]] {
        // The camera looks ahead, so each line starts and ends this far short of what it photographs.
        let back = survey.height * tan((90 + Survey.crossTilt) * .pi / 180)
        let both = [0, 1].map { index in
            let bearing = bearing + Double(index) * 90, x = crossing.rotated(clockwise: -bearing).x
            let spans = spans(of: area.map { $0.rotated(clockwise: -bearing) }, at: x)
            guard let low = spans.first?.lowerBound, let high = spans.last?.upperBound else { return [[Station]]() }
            return [(low - back, high - back), (high + back, low + back)].map { start, end in
                var line = line(from: start, to: end, x: x, tilt: Survey.crossTilt, survey, bearing: bearing, camera: camera, site: site)
                for i in line.indices { line[i].cross = index }
                return line
            }
        }
        guard !both[0].isEmpty, !both[1].isEmpty else { return both.compactMap(\.first) }
        let routes = [(0, 1), (1, 0)].flatMap { first, second in both[first].flatMap { a in both[second].map { b in [a, b] } } }
        func between(_ route: [[Station]]) -> Double {
            let ends = [last] + route.flatMap { [$0[0].point, $0[$0.count - 1].point] } + [Point(0, 0)]
            return stride(from: 0, to: ends.count, by: 2).reduce(0) { $0 + ends[$1].distance(to: ends[$1 + 1]) }
        }
        return routes.min { between($0) < between($1) } ?? []
    }
}
