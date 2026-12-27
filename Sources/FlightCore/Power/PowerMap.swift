import Foundation

/// The power lines two open maps know around a plan. Neither has the lines along most streets.
public struct PowerMap: Sendable, Codable, Equatable {
    public let lines: [PowerLine]
    /// Whether both maps answered.
    public let isWhole: Bool

    static func near(_ box: Box) async -> PowerMap? {
        async let street = try? openStreetMap(box)
        async let national = try? geoscienceAustralia(box)
        let (ours, theirs) = await (street, national)
        guard ours != nil || theirs != nil else { return nil }
        return PowerMap(lines: merged(ours ?? [], theirs ?? []), isWhole: ours != nil && theirs != nil)
    }

    /// Lines of any size, wherever a volunteer has drawn them.
    private static func openStreetMap(_ box: Box) async throws -> [PowerLine] {
        struct Answer: Decodable {
            struct Way: Decodable {
                struct Place: Decodable { let lat, lon: Double }
                let id: Int
                let tags: [String: String]
                let geometry: [Place]
            }
            let elements: [Way]
            /// Only there when it gave up part of the way through.
            let remark: String?
        }
        var url = URLComponents(string: "https://overpass-api.de/api/interpreter")!
        url.queryItems = [.init(name: "data", value: """
            [out:json][timeout:15];way[power~"^(line|minor_line)$"](\(box.south),\(box.west),\(box.north),\(box.east));out tags geom;
            """)]
        let answer = try await JSONDecoder().decode(Answer.self, from: Download.data(url.string!))
        guard answer.remark == nil else { throw PlanError.airspace("OpenStreetMap’s answer was cut short") }
        return try answer.elements.filter { !["underground", "underwater"].contains($0.tags["location"]) }.map { way in
            // Some towers carry two lines, as in "275000;132000".
            let volts = (way.tags["voltage"] ?? "").split(separator: ";").compactMap { Double($0.trimmingCharacters(in: .whitespaces)) }.max()
            return PowerLine(id: "osm-\(way.id)", path: box.trimmed(try way.geometry.map { try Coordinate(latitude: $0.lat, longitude: $0.lon).rounded }),
                             kilovolts: volts.map { $0 / 1_000 }, isSmall: way.tags["power"] == "minor_line")
        }
    }

    /// Lines of 66 kV and up, from the government.
    private static func geoscienceAustralia(_ box: Box) async throws -> [PowerLine] {
        struct Answer: Decodable {
            struct Feature: Decodable {
                struct Properties: Decodable { let globalid: String, capacity_kv: Double? }
                struct Geometry: Decodable {
                    let lines: [[[Double]]]

                    private enum CodingKeys: CodingKey { case type, coordinates }

                    init(from decoder: any Decoder) throws {
                        let values = try decoder.container(keyedBy: CodingKeys.self), isOne = try values.decode(String.self, forKey: .type) == "LineString"
                        lines = try isOne ? [values.decode([[Double]].self, forKey: .coordinates)] : values.decode([[[Double]]].self, forKey: .coordinates)
                    }
                }
                let properties: Properties
                let geometry: Geometry
            }
            let features: [Feature]
        }
        var url = URLComponents(string: "https://services.ga.gov.au/gis/rest/services/Electricity_Infrastructure/MapServer/2/query")!
        url.queryItems = [
            .init(name: "where", value: "FEATURE_SUBTYPE<>'Underground'"), .init(name: "geometry", value: "\(box.west),\(box.south),\(box.east),\(box.north)"),
            .init(name: "geometryType", value: "esriGeometryEnvelope"), .init(name: "spatialRel", value: "esriSpatialRelIntersects"),
            .init(name: "inSR", value: "4326"), .init(name: "outSR", value: "4326"),
            .init(name: "outFields", value: "GLOBALID,CAPACITY_KV"), .init(name: "f", value: "geojson"),
        ]
        return try await JSONDecoder().decode(Answer.self, from: Download.data(url.string!)).features.flatMap { feature in
            try feature.geometry.lines.enumerated().map { index, line in
                let path = try line.map { place in
                    guard place.count >= 2 else { throw PlanError.airspace("A power line has a corner without a place") }
                    return try Coordinate(latitude: place[1], longitude: place[0]).rounded
                }
                return PowerLine(id: "ga-\(feature.properties.globalid)\(index > 0 ? "-\(index)" : "")", path: box.trimmed(path), kilovolts: feature.properties.capacity_kv)
            }
        }
    }

    /// The volunteers' lines, and whatever of the government's isn't one of those again.
    private static func merged(_ ours: [PowerLine], _ theirs: [PowerLine]) -> [PowerLine] {
        guard let origin = theirs.first?.path.first else { return ours }
        let frame = LocalFrame(origin: origin)
        let known = ours.filter { $0.kilovolts ?? ($0.isSmall ? 0 : 66) >= 66 }.flatMap { line in
            let points = line.path.map(frame.point)
            return zip(points, points.dropFirst()).map { ($0, $1) }
        }
        /// Towers in both maps were up to 9 m apart. Two lines side by side are at least 20.
        func isKnown(_ p: Point) -> Bool { known.contains { p.distance(to: $0, $1) < 15 } }
        return ours + theirs.flatMap { line -> [PowerLine] in
            let points = line.path.map(frame.point)
            var runs: [[Coordinate]] = [], isOpen = false
            for i in points.indices.dropLast() {
                guard !(0...4).allSatisfy({ isKnown(points[i] + (points[i + 1] - points[i]) * (Double($0) / 4)) }) else { isOpen = false; continue }
                if isOpen { runs[runs.count - 1].append(line.path[i + 1]) } else { runs.append([line.path[i], line.path[i + 1]]) }
                isOpen = true
            }
            return runs.enumerated().map { PowerLine(id: $0 > 0 ? "\(line.id)/\($0)" : line.id, path: $1, kilovolts: line.kilovolts) }
        }
    }
}

extension Point {
    /// The nearest part of a straight line.
    public func nearest(on a: Point, _ b: Point) -> Point {
        let way = b - a, square = way.x * way.x + way.y * way.y
        return a + way * (square > 0 ? min(max(((x - a.x) * way.x + (y - a.y) * way.y) / square, 0), 1) : 0)
    }

    public func distance(to a: Point, _ b: Point) -> Double { distance(to: nearest(on: a, b)) }
}
