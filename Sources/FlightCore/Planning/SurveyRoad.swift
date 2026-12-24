import Foundation

extension SurveyLines {
    /// Lines side by side along a road, at least three, with one past each edge. Every other one is
    /// flown backwards.
    static func lines(along road: [Point], _ survey: Survey, camera: Camera, site: Site) -> [[Station]] {
        let flat = 2 * camera.across * survey.height * (1 - survey.sideOverlap)
        // The ground beside the road decides how far apart the lines are. One gully should not
        // squeeze them all, so take the tenth percentile.
        var gaps: [Double] = []
        for (a, b) in zip(road, road.dropFirst()) where a.distance(to: b) > 0 {
            let along = (b - a) * (1 / a.distance(to: b)), steps = max(1, Int(a.distance(to: b) / 20))
            for step in 0...steps {
                for side in [Point(along.y, -along.x), Point(-along.y, along.x)] {
                    gaps.append(site.spacing(at: a + (b - a) * (Double(step) / Double(steps)), towards: side, height: survey.height,
                                             reach: camera.across, overlap: survey.sideOverlap))
                }
            }
        }
        gaps.sort()
        let gap = gaps.isEmpty ? flat : min(flat, gaps[gaps.count / 10])
        let count = max(3, Int((survey.width / gap).rounded(.up)) + 2)
        // Photos start and end past the ends of the road, so those are seen as often as its middle.
        let past = 2 * camera.along * survey.height * (1 - survey.frontOverlap)
        return (0..<count).map { index in
            var line = moved(road, right: (Double(index) - Double(count - 1) / 2) * gap)
            let last = line.count - 1
            line[0] = line[0] + (line[0] - line[1]) * (past / line[0].distance(to: line[1]))
            line[last] = line[last] + (line[last] - line[last - 1]) * (past / line[last].distance(to: line[last - 1]))
            return photos(along: index.isMultiple(of: 2) ? line : line.reversed(), survey, camera: camera, site: site)
        }
    }

    /// A road's line moved to its right, keeping the same distance from every straight part of it.
    private static func moved(_ road: [Point], right: Double) -> [Point] {
        // Points closer together than this only make the drone hesitate.
        let shortest = 2.0
        var road = road
        while road.count > 2, let close = (1..<road.count).first(where: { road[$0].distance(to: road[$0 - 1]) < shortest }) {
            road.remove(at: close == road.count - 1 ? close - 1 : close)
        }
        var ways = zip(road, road.dropFirst()).map { a, b in (b - a) * (1 / max(a.distance(to: b), 0.01)) }
        var line = road.indices.map { index in
            let into = ways[max(index - 1, 0)], out = ways[min(index, ways.count - 1)]
            let across = Point(into.y + out.y, -into.x - out.x)
            // In the corner of a sharp bend the two sides would only meet far away.
            return road[index] + across * (2 * right / max(across.x * across.x + across.y * across.y, 1))
        }
        // Inside a bend the line can come out backwards where the road is short. Those parts go.
        while ways.count > 1, let short = ways.indices.first(where: { index in
            let part = line[index + 1] - line[index]
            return part.x * ways[index].x + part.y * ways[index].y < shortest
        }) {
            line.replaceSubrange(short...short + 1, with: [(line[short] + line[short + 1]) * 0.5])
            ways.remove(at: short)
        }
        return line
    }

    private static func photos(along line: [Point], _ survey: Survey, camera: Camera, site: Site) -> [Station] {
        var stations: [Station] = []
        for (part, (a, b)) in zip(line, line.dropFirst()).enumerated() {
            let length = a.distance(to: b), along = (b - a) * (1 / max(length, 0.01))
            var places: [(at: Double, gap: Double)] = [], at = 0.0
            while at < length {
                let gap = site.spacing(at: a + along * at, towards: along, height: survey.height, reach: camera.along, overlap: survey.frontOverlap)
                places.append((at, gap))
                at += gap
            }
            // Drawn in a little, so that one lands on the bend.
            let fit = length / max(at, 0.01)
            for (index, place) in places.enumerated() {
                // The timer keeps its own pace, so a short part does not slow the rest of its line.
                let gap = survey.isTimed ? place.gap : place.gap * fit
                // Rounded down, because the file holds one decimal and these can be slow enough for that to matter.
                let speed = (min(Site.transitSpeed, gap / camera.mode.interval) * 10 + 0.05).rounded(.down) / 10
                stations.append(Station(point: a + along * (place.at * fit), aboveGround: survey.height, tilt: survey.tilt, facing: .path,
                                        action: .photo, stops: false, speed: speed,
                                        isBend: part > 0 && index == 0))
            }
        }
        guard var end = stations.last else { return [] }
        end.point = line[line.count - 1]
        end.isBend = false
        stations.append(end)
        stations[0].stops = true
        stations[stations.count - 1].stops = true
        if survey.isTimed {
            let slowest = stations.map(\.speed).min()!
            for index in stations.indices { stations[index].speed = slowest }
        }
        return stations
    }
}
