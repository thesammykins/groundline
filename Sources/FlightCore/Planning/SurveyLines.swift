import Foundation

/// Parallel lines with photos over an area.
struct SurveyLines {
    let chunks: [[Station]]
    let bearing: Double

    init(_ survey: Survey, camera: Camera, site: Site) throws(PlanError) {
        let area = survey.area.map(site.frame.point)
        guard area.count >= 3, abs(Self.signedArea(area)) > 25 else { throw .invalid("Draw an area with at least three corners") }
        guard (0.3...0.95).contains(survey.frontOverlap), (0.3...0.95).contains(survey.sideOverlap) else {
            throw .invalid("Overlap must be between 30% and 95%")
        }
        guard site.heights.contains(survey.height) else {
            throw .invalid("Fly between \(Int(site.heights.lowerBound)) and \(Int(site.heights.upperBound)) m above this ground")
        }
        let bearing = survey.bearing ?? Self.quickestBearing(over: area, survey, camera: camera, site: site)
        self.bearing = bearing
        switch survey.purpose {
        case .map:
            chunks = Self.lines(over: area, survey, bearing: bearing, tilt: -90, camera: camera, site: site)
        case .model:
            chunks = Self.lines(over: area, survey, bearing: bearing, tilt: -65, camera: camera, site: site)
                + Self.lines(over: area, survey, bearing: bearing + 90, tilt: -65, camera: camera, site: site)
        }
        guard !chunks.isEmpty else { throw .invalid("The area is too small to map from this height") }
    }

    private static func lines(over area: [Point], _ survey: Survey, bearing: Double, tilt: Double, camera: Camera,
                              site: Site) -> [[Station]] {
        // Turn the area so the lines run along +y, and step across it in x.
        let turned = area.map { $0.rotated(clockwise: -bearing) }
        let left = turned.map(\.x).min()! + 0.01, right = turned.map(\.x).max()! - 0.01
        let across = Point(1, 0).rotated(clockwise: bearing)
        var lines: [[Station]] = []
        var x = left
        while true {
            let spans = Self.spans(of: turned, at: x)
            for span in spans {
                let forward = lines.count.isMultiple(of: 2)
                var line = photos(on: span, x: x, forward: forward, survey, bearing: bearing, tilt: tilt, camera: camera, site: site)
                line[0].stops = true
                line[line.count - 1].stops = true
                lines.append(line)
            }
            guard x < right else { return lines }

            // Space the next line for the ground under this one. One gully should not squeeze
            // the whole line, so take the tenth percentile.
            var gaps: [Double] = []
            for span in spans {
                for step in 0...12 {
                    let p = Point(x, span.lowerBound + (span.upperBound - span.lowerBound) * Double(step) / 12).rotated(clockwise: bearing)
                    gaps.append(site.spacing(at: p, towards: across, height: survey.height, reach: camera.across, overlap: survey.sideOverlap))
                }
            }
            gaps.sort()
            let gap = gaps.isEmpty ? 2 * camera.across * survey.height * (1 - survey.sideOverlap) : gaps[gaps.count / 10]
            x = min(x + gap, right)
        }
    }

    /// Photos start and end outside the area so its edges are seen from as many places as its middle.
    private static func photos(on span: ClosedRange<Double>, x: Double, forward: Bool, _ survey: Survey, bearing: Double,
                               tilt: Double, camera: Camera, site: Site) -> [Station] {
        let direction = Point(0, forward ? 1 : -1).rotated(clockwise: bearing)
        let flat = 2 * camera.along * survey.height * (1 - survey.frontOverlap)
        // A tilted camera looks ahead, so it has to start further back.
        let lead = flat + survey.height * tan((90 + tilt) * .pi / 180)
        var y = forward ? span.lowerBound - lead : span.upperBound + lead
        let end = forward ? span.upperBound + flat : span.lowerBound - flat
        var line: [Station] = []
        while true {
            let p = Point(x, y).rotated(clockwise: bearing)
            let gap = site.spacing(at: p, towards: direction, height: survey.height, reach: camera.along, overlap: survey.frontOverlap)
            line.append(Station(point: p, aboveGround: survey.height, tilt: tilt, facing: .path, photo: true, stops: false,
                                speed: min(Site.transitSpeed, gap / camera.mode.interval), level: false))
            if forward ? y >= end : y <= end { return line }
            y += forward ? gap : -gap
        }
    }

    /// Tries a line direction every 15 degrees and along each edge. Turns cost time, and so
    /// does climbing, so on a slope this tends to run along the contour.
    private static func quickestBearing(over area: [Point], _ survey: Survey, camera: Camera, site: Site) -> Double {
        let gap = 2 * camera.across * survey.height * (1 - survey.sideOverlap)
        let speed = min(Site.transitSpeed, 2 * camera.along * survey.height * (1 - survey.frontOverlap) / camera.mode.interval)
        func seconds(_ bearing: Double) -> Double {
            let turned = area.map { $0.rotated(clockwise: -bearing) }
            let left = turned.map(\.x).min()!, right = turned.map(\.x).max()!
            var total = 0.0
            for x in stride(from: left + 0.01, through: right, by: gap) {
                for span in spans(of: turned, at: x) {
                    total += 6 + gap / speed
                    let steps = max(1, Int((span.upperBound - span.lowerBound) / 10))
                    let length = (span.upperBound - span.lowerBound) / Double(steps)
                    var last = site.rise(Point(x, span.lowerBound).rotated(clockwise: bearing)) ?? 0
                    for step in 1...steps {
                        let rise = site.rise(Point(x, span.lowerBound + length * Double(step)).rotated(clockwise: bearing)) ?? last
                        total += max(length / speed, abs(rise - last) / FlightCheck.climbRate)
                        last = rise
                    }
                }
            }
            return total
        }
        let edges = area.indices.map { area[$0].bearing(to: area[($0 + 1) % area.count]).truncatingRemainder(dividingBy: 180) }
        let candidates = edges + stride(from: 0.0, to: 180, by: 15)
        return candidates.min { seconds($0) < seconds($1) }!
    }

    /// Where a line at `x` is inside the polygon.
    private static func spans(of polygon: [Point], at x: Double) -> [ClosedRange<Double>] {
        var crossings: [Double] = []
        for i in polygon.indices {
            let a = polygon[i], b = polygon[(i + 1) % polygon.count]
            if (a.x <= x) != (b.x <= x) { crossings.append(a.y + (x - a.x) / (b.x - a.x) * (b.y - a.y)) }
        }
        crossings.sort()
        return stride(from: 0, to: crossings.count - 1, by: 2).map { crossings[$0]...crossings[$0 + 1] }
    }

    private static func signedArea(_ p: [Point]) -> Double {
        p.indices.reduce(0) { $0 + p[$1].x * p[($1 + 1) % p.count].y - p[($1 + 1) % p.count].x * p[$1].y } / 2
    }
}
