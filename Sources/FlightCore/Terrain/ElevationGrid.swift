import Foundation

/// Bare-earth ground heights over one area, from exactly one source. Heights are only ever
/// used as differences from the take-off point, so the source's vertical datum cancels out.
/// Mixing two sources in one mission would not cancel, so a grid never does.
public struct ElevationGrid: Sendable {
    private let base: ElevationSource
    public let columns: Int
    public let rows: Int
    /// Centre of the north-west cell, and the size of a cell in degrees.
    public let west: Double
    public let north: Double
    public let cellLongitude: Double
    public let cellLatitude: Double
    /// Row by row from the north-west. NaN where the source has no data.
    public let heights: [Float]
    /// What stands on this ground, where the pilot has a survey of it.
    public var site: SiteModel?
    /// Power lines over it, from maps.
    public var lines: [PowerLine] = []
    /// The same with what the pilot changed and put there, around the plan this was last fitted to.
    private(set) var marked = MarkedRoom()
    /// How far the site's heights are below these.
    private var lift = 0.0
    /// Whether the ground comes from the site's own survey.
    public private(set) var isSurveyed = false

    /// A survey of the site is at least as good as the best national one.
    public var source: ElevationSource { isSurveyed ? .lidar5m : base }

    init(source: ElevationSource, tiff: GeoTIFF) {
        base = source
        columns = tiff.width
        rows = tiff.height
        cellLongitude = tiff.cellWidth
        cellLatitude = tiff.cellHeight
        // GeoTIFF ties the corner of the first cell; a height belongs to the cell's centre.
        west = tiff.west + tiff.cellWidth / 2
        north = tiff.north - tiff.cellHeight / 2
        heights = switch source {
        // The LiDAR service marks places it never surveyed as exactly 0 m, beside real hills.
        // Taken as ground, that would fly the drone into the hill.
        case .lidar5m: tiff.samples.map { $0 == 0 ? .nan : $0 }
        // The radar model covers all of Australia's land, so its zeros are the sea.
        case .radar30m: tiff.samples
        }
    }

    public var highest: Double { Double(heights.max() ?? 0) }

    public var isComplete: Bool { !heights.contains(where: \.isNaN) }

    /// The same with the power lines around a plan and what the pilot put there, and with the ground from the site's survey when that reaches everywhere the plan goes. It is far more exact than either
    /// national source, so rings can go lower. Only for a flight close around something: the two sources don't quite meet at the survey's edge.
    public func fitted(to plan: FlightPlan) -> ElevationGrid {
        var fitted = self
        fitted.isSurveyed = false
        let wires = plan.wires(on: lines), places = [plan.takeOff] + plan.places, home = LocalFrame(origin: plan.takeOff)
        // Only radar heights are far enough out to matter here.
        fitted.marked = MarkedRoom(wires, plan.things, around: places, in: home, margin: base == .radar30m ? base.margin : 0) { fitted.ground(at: home.coordinate($0)) }
        guard let site, plan.route.goesClose else { return fitted }
        let frame = LocalFrame(origin: site.origin), step = max(site.side / 24, 1)
        let gaps = stride(from: 0, to: site.side, by: step).flatMap { row in
            stride(from: 0, to: site.side, by: step).compactMap { column -> Double? in
                let cell = row * site.side + column
                return fitted.ground(at: frame.coordinate(site.point(cell))).map { $0 - Double(site.ground[cell]) }
            }
        }.sorted()
        guard !gaps.isEmpty else { return fitted }
        fitted.lift = gaps[gaps.count / 2]
        fitted.isSurveyed = places.allSatisfy { site.isKnown(at: frame.point($0)) }
        fitted.site!.marked = MarkedRoom(wires, plan.things, around: places, in: frame) { site.ground(at: $0) }
        return fitted
    }

    /// What the site's survey saw around a place, with `cells` of its own to each square, at heights that go with these.
    public func relief(around place: Coordinate, within metres: Double, cells: Int) -> Relief? {
        site?.relief(around: place, within: metres, cells: cells, lift: lift)
    }

    /// Whether nothing is known to stand at a place.
    func isOpen(_ c: Coordinate) -> Bool {
        guard isSurveyed, let site else { return true }
        return site.isOpen(at: LocalFrame(origin: site.origin).point(c), 3)
    }

    /// Whether there is a power line anywhere near the plan this was last fitted to.
    public var hasWires: Bool { marked.hasWires }

    /// How high a power line, or something the pilot put on the map, right over or under a place is, in the same heights as the ground.
    public func marked(at c: Coordinate, for plan: FlightPlan) -> Double? { marked.top(at: LocalFrame(origin: plan.takeOff).point(c)) }

    /// The top of whatever the site's survey saw, or the pilot put, at a place, in the same heights as the ground. Nil where nothing is known to stand.
    public func top(at c: Coordinate, for plan: FlightPlan) -> Double? {
        let seen = isSurveyed ? site.flatMap { site in site.height(at: LocalFrame(origin: site.origin).point(c)).map { $0 + lift } } : nil
        return [seen, marked(at: c, for: plan)].compactMap(\.self).max()
    }

    /// The nearest thing closer than this to a drone some metres above the ground.
    public func neighbour(of place: Coordinate, up: Double, within metres: Double, on plan: FlightPlan) -> SiteModel.Neighbour? {
        guard isSurveyed, let site else {
            return ground(at: place).flatMap { marked.neighbour(of: LocalFrame(origin: plan.takeOff).point(place), up: $0 + up, within: metres) }
        }
        let point = LocalFrame(origin: site.origin).point(place)
        guard let aircraft = try? plan.camera().0, let ground = site.ground(at: point) else { return nil }
        return site.neighbour(of: point, height: ground + up, within: metres, keeping: aircraft.clearance(from: site))
    }

    /// Ground height by bilinear interpolation, or nil outside the data.
    public func ground(at c: Coordinate) -> Double? {
        if isSurveyed, let site, let surveyed = site.ground(at: LocalFrame(origin: site.origin).point(c)) { return surveyed + lift }
        let x = (c.longitude - west) / cellLongitude
        let y = (north - c.latitude) / cellLatitude
        guard x >= 0, y >= 0, x <= Double(columns - 1), y <= Double(rows - 1) else { return nil }
        let i = min(Int(x), columns - 2), j = min(Int(y), rows - 2)
        let fx = x - Double(i), fy = y - Double(j)
        let k = j * columns + i
        let top = Double(heights[k]) * (1 - fx) + Double(heights[k + 1]) * fx
        let bottom = Double(heights[k + columns]) * (1 - fx) + Double(heights[k + columns + 1]) * fx
        let height = top * (1 - fy) + bottom * fy
        return height.isNaN ? nil : height
    }

    /// Whether there are heights for 200 m around each of these places, enough to plan over.
    public func covers(_ places: [Coordinate]) -> Bool {
        places.allSatisfy { place in
            let frame = LocalFrame(origin: place)
            return [(-200.0, -200.0), (200, -200), (200, 200), (-200, 200)].allSatisfy { ground(at: frame.coordinate(Point($0.0, $0.1))) != nil }
        }
    }
}

private extension Route {
    /// Whether what stands on the site matters, and not only the ground.
    var goesClose: Bool { switch self { case .orbit, .paths: true; case .survey, .tower, .facade, .points: false } }
}

extension ElevationGrid: Codable {
    private enum CodingKeys: CodingKey { case source, columns, rows, west, north, cellLongitude, cellLatitude, heights, site }

    /// Saved exactly as they came, so a plan opens with the same waypoints it was saved with.
    public func encode(to encoder: any Encoder) throws {
        var values = encoder.container(keyedBy: CodingKeys.self)
        try values.encode(base, forKey: .source)
        try values.encode(columns, forKey: .columns)
        try values.encode(rows, forKey: .rows)
        try values.encode(west, forKey: .west)
        try values.encode(north, forKey: .north)
        try values.encode(cellLongitude, forKey: .cellLongitude)
        try values.encode(cellLatitude, forKey: .cellLatitude)
        try values.encode(heights.withUnsafeBytes { Data($0) }, forKey: .heights)
        try values.encodeIfPresent(site, forKey: .site)
    }

    public init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        base = try values.decode(ElevationSource.self, forKey: .source)
        columns = try values.decode(Int.self, forKey: .columns)
        rows = try values.decode(Int.self, forKey: .rows)
        west = try values.decode(Double.self, forKey: .west)
        north = try values.decode(Double.self, forKey: .north)
        cellLongitude = try values.decode(Double.self, forKey: .cellLongitude)
        cellLatitude = try values.decode(Double.self, forKey: .cellLatitude)
        let data = try values.decode(Data.self, forKey: .heights)
        let native = base.native
        // A height in the wrong place is worse than none, so the cells have to be the dataset's own.
        guard (2...10_000).contains(columns), (2...10_000).contains(rows), data.count == columns * rows * 4,
              (-180...180).contains(west), (-90...90).contains(north),
              abs(cellLongitude / native.width - 1) < 1e-6, abs(cellLatitude / native.height - 1) < 1e-6 else {
            throw DecodingError.dataCorruptedError(forKey: .heights, in: values, debugDescription: "These are not ground heights")
        }
        heights = data.withUnsafeBytes { bytes in stride(from: 0, to: bytes.count, by: 4).map { bytes.loadUnaligned(fromByteOffset: $0, as: Float.self) } }
        guard heights.allSatisfy(GeoTIFF.heights.contains) else {
            throw DecodingError.dataCorruptedError(forKey: .heights, in: values, debugDescription: "These are not ground heights")
        }
        // The ground is still good without it.
        site = try? values.decodeIfPresent(SiteModel.self, forKey: .site)
    }
}

public enum ElevationSource: String, Sendable, Codable, CaseIterable {
    /// Geoscience Australia's 5 m DEM from LiDAR. Covers towns, the coast and river plains.
    case lidar5m
    /// Geoscience Australia's national 1 second (about 30 m) DEM from the 2000 shuttle radar.
    case radar30m

    /// How far below the legal ceiling a plan stays because the ground height may be wrong.
    ///
    /// LiDAR is specified to 0.30 m at 95%, before resampling to 5 m. The radar DEM's user
    /// guide puts 90% of tested Australian heights within 9.8 m.
    public var margin: Double {
        switch self {
        case .lidar5m: 2
        case .radar30m: 10
        }
    }

    /// The lowest a ring or row may get above the ground: 5 m, plus the radar's error.
    var passClearance: Double {
        switch self {
        case .lidar5m: 5
        case .radar30m: 15
        }
    }

    var service: String {
        switch self {
        case .lidar5m: "DEM_LiDAR_5m_2025"
        case .radar30m: "DEM_SRTM_1Second_2024"
        }
    }

    /// The only coordinate system each service answers in. They are within 2 m of each other.
    var coordinateSystem: String {
        switch self {
        case .lidar5m: "EPSG:4283"
        case .radar30m: "EPSG:4326"
        }
    }

    /// The dataset's own grid: the centre of its north-west cell, its cell size in degrees,
    /// and how many cells it has.
    var native: (west: Double, north: Double, width: Double, height: Double, columns: Double, rows: Double) {
        switch self {
        case .lidar5m: (114.098579728147413, -9.86610996464120404, 5.5063478185957097e-05, 5.16012325277870332e-05, 718_787, 651_083)
        case .radar30m: (113, -10.0002777775851683, 1.0 / 3600, 1.0 / 3600, 147_600, 122_400)
        }
    }
}

public enum Elevation {
    /// Ground heights around the take-off point and every other place, plus `padding` metres.
    /// Uses LiDAR only when it covers the whole area; otherwise the national radar DEM for all of it.
    public static func grid(takeOff: Coordinate, places: [Coordinate], padding: Double = 250) async throws -> ElevationGrid {
        let frame = LocalFrame(origin: takeOff)
        let points = places.map(frame.point) + [Point(0, 0)]
        let low = Point(points.map(\.x).min()! - padding, points.map(\.y).min()! - padding)
        let high = Point(points.map(\.x).max()! + padding, points.map(\.y).max()! + padding)
        guard max(high.x - low.x, high.y - low.y) < 8_000 else {
            throw PlanError.invalid("The area is wider than 8 km, far beyond sight of the drone")
        }
        let southWest = frame.coordinate(low), northEast = frame.coordinate(high)
        for source in ElevationSource.allCases {
            // Exactly 0 is the sea, or somewhere outside Australia.
            if let grid = try await fetch(source, southWest, northEast), grid.isComplete, let home = grid.ground(at: takeOff), home != 0 { return grid }
        }
        throw PlanError.terrain("There are no ground heights here. Groundline covers land in Australia.")
    }

    private static func fetch(_ source: ElevationSource, _ sw: Coordinate, _ ne: Coordinate) async throws -> ElevationGrid? {
        // Ask for whole cells of the dataset's own grid. Anything else makes the service return
        // each height up to half a cell from where it belongs: 24 m of error on a steep hill.
        let native = source.native
        let left = ((sw.longitude - native.west) / native.width).rounded(.down)
        let right = ((ne.longitude - native.west) / native.width).rounded(.up)
        let top = ((native.north - ne.latitude) / native.height).rounded(.down)
        let bottom = ((native.north - sw.latitude) / native.height).rounded(.up)
        guard left >= 0, top >= 0, right < native.columns, bottom < native.rows else { return nil }
        let box = [
            native.west + (left - 0.5) * native.width, native.north - (bottom + 0.5) * native.height,
            native.west + (right + 0.5) * native.width, native.north - (top - 0.5) * native.height,
        ]
        var url = URLComponents(string: "https://services.ga.gov.au/gis/services/\(source.service)/MapServer/WCSServer")!
        url.queryItems = [
            .init(name: "service", value: "WCS"), .init(name: "version", value: "1.0.0"),
            .init(name: "request", value: "GetCoverage"), .init(name: "coverage", value: "1"),
            .init(name: "CRS", value: source.coordinateSystem), .init(name: "FORMAT", value: "GeoTIFF"),
            .init(name: "BBOX", value: box.map { String(format: "%.12f", $0) }.joined(separator: ",")),
            .init(name: "WIDTH", value: "\(Int(right - left) + 1)"), .init(name: "HEIGHT", value: "\(Int(bottom - top) + 1)"),
        ]
        let data: Data, response: URLResponse
        do {
            (data, response) = try await URLSession.shared.data(from: url.url!)
        } catch let error as URLError where error.code != .cancelled {
            throw PlanError.terrain("Geoscience Australia's elevation service cannot be reached. \(error.localizedDescription)")
        }
        guard (response as? HTTPURLResponse)?.statusCode == 200 else {
            throw PlanError.terrain("Geoscience Australia's elevation service is not answering. Try again soon.")
        }
        return ElevationGrid(source: source, tiff: try GeoTIFF(data))
    }
}
