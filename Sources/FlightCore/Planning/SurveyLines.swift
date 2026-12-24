import Foundation

/// What a survey's lines came to.
public struct SurveyShape: Sendable {
    /// Compass bearing the lines ended up on. Nil along a road, which has no one direction.
    public let bearing: Double?
    /// Ground covered by one pixel, in metres.
    public let pixel: Double
    /// Ground covered by a photo straight down, in metres.
    public let coversAcross: Double
    public let coversAlong: Double
    /// On the fastest line. Steep ground slows the others.
    public let speed: Double
}

/// Parallel lines with photos over an area, or along a road.
struct SurveyLines {
    /// Each line's photos. A timed survey flies all of a line at the speed its closest two need.
    let chunks: [[Station]]
    let shape: SurveyShape

    init(_ survey: Survey, camera: Camera, site: Site) throws(PlanError) {
        let area = survey.area.map(site.frame.point)
        if survey.purpose == .road {
            guard zip(area, area.dropFirst()).reduce(0, { $0 + $1.0.distance(to: $1.1) }) > 10 else { throw .invalid("Draw a road at least 10 m long") }
            guard (1...200).contains(survey.width) else { throw .invalid("A road can be 1 to 200 m wide") }
        } else {
            guard area.count >= 3, abs(Self.signedArea(area)) > 25 else { throw .invalid("Draw an area with at least three corners") }
        }
        guard (0.3...0.95).contains(survey.frontOverlap), (0.3...0.95).contains(survey.sideOverlap) else {
            throw .invalid("Overlap must be between 30% and 95%")
        }
        guard site.heights.contains(survey.height) else {
            throw .invalid("Fly between \(Int(site.heights.lowerBound)) and \(Int(site.heights.upperBound)) m above this ground")
        }
        guard 2 * camera.along * survey.height * (1 - survey.frontOverlap) / camera.mode.interval >= Site.slowest else {
            throw .invalid("The camera cannot take photos that close together. Fly higher or use less front overlap.")
        }
        let bearing = survey.purpose == .road ? nil : survey.bearing ?? Self.quickestBearing(over: area, survey, camera: camera, site: site)
        var chunks: [[Station]]
        if let bearing {
            chunks = Self.lines(over: area, survey, bearing: bearing, camera: camera, site: site)
            if survey.purpose == .model { chunks += Self.lines(over: area, survey, bearing: bearing + 90, camera: camera, site: site) }
            guard let last = chunks.last?.last else { throw .invalid("The area is too small to map from this height") }
            if let crossing = survey.crossing {
                chunks += Self.cross(at: site.frame.point(crossing), over: area, survey, bearing: bearing, after: last.point, camera: camera, site: site)
            }
        } else {
            chunks = Self.lines(along: area, survey, camera: camera, site: site)
        }
        self.chunks = chunks
        shape = SurveyShape(bearing: bearing, pixel: camera.pixel(from: survey.height), coversAcross: 2 * camera.across * survey.height,
                            coversAlong: 2 * camera.along * survey.height, speed: chunks.joined().map(\.speed).max()!)
    }

    private static func lines(over area: [Point], _ survey: Survey, bearing: Double, camera: Camera, site: Site) -> [[Station]] {
        // Turn the area so the lines run along +y, and step across it in x.
        let turned = area.map { $0.rotated(clockwise: -bearing) }
        // One line runs outside each side, so the edges are seen from both directions.
        let flat = 2 * camera.across * survey.height * (1 - survey.sideOverlap)
        let right = turned.map(\.x).max()! + flat
        let across = Point(1, 0).rotated(clockwise: bearing)
        // A tilted camera looks ahead, so it has to start further back.
        let step = 2 * camera.along * survey.height * (1 - survey.frontOverlap), lead = step + survey.height * tan((90 + survey.tilt) * .pi / 180)
        var lines: [[Station]] = []
        var x = turned.map(\.x).min()! - flat
        while true {
            let spans = Self.spans(of: turned, near: x, within: flat)
            for span in spans {
                let forward = lines.count.isMultiple(of: 2)
                // Photos start and end outside the area so its edges are seen from as many places as its middle.
                let (start, end) = forward ? (span.lowerBound - lead, span.upperBound + step) : (span.upperBound + lead, span.lowerBound - step)
                lines.append(line(from: start, to: end, x: x, tilt: survey.tilt, survey, bearing: bearing, camera: camera, site: site))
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
            let gap = gaps.isEmpty ? flat : gaps[gaps.count / 10]
            x = min(x + gap, right)
        }
    }

    /// Photos all the way from `start` to at least `end`, on the line at `x` for this bearing.
    static func line(from start: Double, to end: Double, x: Double, tilt: Double, _ survey: Survey, bearing: Double,
                     camera: Camera, site: Site) -> [Station] {
        let forward = end > start, direction = Point(0, forward ? 1 : -1).rotated(clockwise: bearing)
        var line: [Station] = [], y = start
        while true {
            let p = Point(x, y).rotated(clockwise: bearing)
            let gap = site.spacing(at: p, towards: direction, height: survey.height, reach: camera.along, overlap: survey.frontOverlap)
            line.append(Station(point: p, aboveGround: survey.height, tilt: tilt, facing: .path, action: .photo, stops: false,
                                speed: min(Site.transitSpeed, gap / camera.mode.interval)))
            if forward ? y >= end : y <= end { break }
            y += forward ? gap : -gap
        }
        line[0].stops = true
        line[line.count - 1].stops = true
        if survey.isTimed {
            let slowest = line.map(\.speed).min()!
            for i in line.indices { line[i].speed = slowest }
        }
        return line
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

    /// The stretches of the polygon a line at `x` is responsible for: everything within
    /// `reach` of it, so slanted edges and corners get photos too.
    private static func spans(of polygon: [Point], near x: Double, within reach: Double) -> [ClosedRange<Double>] {
        let low = polygon.map(\.x).min()! + 0.01, high = polygon.map(\.x).max()! - 0.01
        let corners = polygon.map(\.x).filter { abs($0 - x) < reach }.flatMap { [$0 - 0.01, $0 + 0.01] }
        let places = ([x - reach, x, x + reach] + corners).map { min(max($0, low), high) }
        var merged: [ClosedRange<Double>] = []
        for span in places.flatMap({ spans(of: polygon, at: $0) }).sorted(by: { $0.lowerBound < $1.lowerBound }) {
            if let last = merged.last, span.lowerBound <= last.upperBound {
                merged[merged.count - 1] = last.lowerBound...max(last.upperBound, span.upperBound)
            } else { merged.append(span) }
        }
        return merged
    }

    /// Where a line at `x` is inside the polygon.
    static func spans(of polygon: [Point], at x: Double) -> [ClosedRange<Double>] {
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
