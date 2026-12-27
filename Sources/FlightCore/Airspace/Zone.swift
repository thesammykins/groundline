import Foundation

/// Somewhere drones can't go, or only with something the pilot has to arrange first.
public struct Zone: Sendable, Codable, Equatable, Identifiable {
    public enum Kind: String, Sendable, Codable {
        /// Close to a controlled airport's runways.
        case airport
        /// Where planes come in to those runways and leave them.
        case approach
        /// Closed while it is in use, mostly by Defence but also around telescopes and a reactor.
        case restricted
        /// Run by an agency that lets no drones in without a permit.
        case park
        /// Open, but a helicopter can come at any time.
        case helipad
    }

    public enum Shape: Sendable, Equatable {
        /// Everything within this many metres of these lines. A line can be a single place.
        case around([[Coordinate]], metres: Double)
        /// Areas, each an outline and then any holes in it.
        case areas([[[Coordinate]]])
    }

    /// Stays the same when the map is updated, so an approval does too.
    public let id: String
    public let kind: Kind
    public let name: String
    public let shape: Shape
    /// Drones may fly up to this height above the ground here.
    public var openBelow = 0.0
    /// Where a restricted area starts, in metres above the sea.
    public var floor = 0.0
    /// A restricted area that is in use day and night.
    public var isAlwaysInUse = false

    /// How high above the ground this plan may fly in the zone. Nil when nothing stops it.
    public func limit(for plan: FlightPlan) -> Double? {
        guard kind != .helipad, !plan.approvals.contains(id) else { return nil }
        let isLight = Aircraft.all.first { $0.id == plan.aircraftID }?.isLight == true
        // CASA lets the lightest drones fly low near an airport, clear of where planes come in.
        return kind == .airport && isLight ? 45 : openBelow
    }

    var box: Box {
        switch shape {
        case .around(let lines, let metres): Box(around: lines.flatMap(\.self), by: metres)
        case .areas(let areas): Box(around: areas.compactMap(\.first).flatMap(\.self), by: 0)
        }
    }
}

extension Zone.Shape: Codable {
    private enum CodingKeys: CodingKey { case lines, metres, areas }

    /// A coastline has thousands of corners, so each outline is saved as one line of text.
    public func encode(to encoder: any Encoder) throws {
        func text(_ outline: [Coordinate]) -> String { outline.map { "\($0.latitude),\($0.longitude)" }.joined(separator: " ") }
        var values = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .around(let lines, let metres):
            try values.encode(lines.map(text), forKey: .lines)
            try values.encode(metres, forKey: .metres)
        case .areas(let areas):
            try values.encode(areas.map { $0.map(text) }, forKey: .areas)
        }
    }

    public init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        func outline(_ text: String) throws -> [Coordinate] {
            let places = try text.split(separator: " ").map { place in
                let numbers = place.split(separator: ",").compactMap { Double($0) }
                guard numbers.count == 2 else { throw PlanError.airspace("This is not a zone") }
                return try Coordinate(latitude: numbers[0], longitude: numbers[1])
            }
            guard !places.isEmpty else { throw PlanError.airspace("This is not a zone") }
            return places
        }
        if let metres = try values.decodeIfPresent(Double.self, forKey: .metres) {
            self = try .around(values.decode([String].self, forKey: .lines).map(outline), metres: metres)
        } else {
            self = try .areas(values.decode([[String]].self, forKey: .areas).map { try $0.map(outline) })
        }
    }
}

/// The zones and power lines near a plan, saved with it so it still warns without a connection.
public struct ZoneMap: Sendable, Codable, Equatable {
    public let zones: [Zone]
    /// When OpenAIP last drew the airspace.
    public let drawn: Date
    /// When this Mac last asked for it.
    public let fetched: Date
    /// False when the parks could not be looked up.
    public let hasParks: Bool
    /// Nil when no map of them could be looked up, and in files from before they were.
    public let power: PowerMap?
    private let box: Box

    /// Whether everything answered.
    public var isWhole: Bool { hasParks && hasPower }
    public var hasPower: Bool { power?.isWhole == true }

    /// How far around a plan zones are looked for, and how much of that has to be left as it moves.
    private static let reach = 5_000.0, spare = 1_000.0

    public static func near(_ places: [Coordinate], in airspace: Airspace) async -> ZoneMap {
        let box = Box(around: places, by: reach)
        async let power = PowerMap.near(box)
        let parks = try? await Parks.zones(in: box)
        return await ZoneMap(zones: airspace.zones(in: box) + (parks ?? []), drawn: airspace.drawn, fetched: airspace.fetched, hasParks: parks != nil, power: power, box: box)
    }

    public func covers(_ places: [Coordinate]) -> Bool { box.contains(Box(around: places, by: Self.spare)) }

    /// Whether the zones are the same, however long ago they were asked for.
    public func matches(_ other: ZoneMap) -> Bool {
        zones == other.zones && drawn == other.drawn && hasParks == other.hasParks && power == other.power && box == other.box
    }

    /// Any zone this close to these places.
    public func zones(within metres: Double, of places: [Coordinate]) -> [Zone] {
        let near = Box(around: places, by: metres)
        return zones.filter { $0.box.intersects(near) }
    }
}

struct Box: Sendable, Codable, Equatable {
    let south, west, north, east: Double

    private init(south: Double, west: Double, north: Double, east: Double) {
        (self.south, self.west, self.north, self.east) = (south, west, north, east)
    }

    init(around places: [Coordinate], by metres: Double) {
        let latitudes = places.map(\.latitude), longitudes = places.map(\.longitude)
        self = Box(south: latitudes.min() ?? 0, west: longitudes.min() ?? 0, north: latitudes.max() ?? 0, east: longitudes.max() ?? 0).grown(by: metres)
    }

    func grown(by metres: Double) -> Box {
        // Degrees of longitude are shortest furthest from the equator.
        let up = metres / 110_500, across = metres / (111_320 * cos(max(abs(south), abs(north)) * .pi / 180))
        return Box(south: south - up, west: west - across, north: north + up, east: east + across)
    }

    /// An outline with only the corners that can matter in this box. Corners in a row that are all past
    /// the same side of it can go: the straight line that replaces them stays past that side too.
    func trimmed(_ outline: [Coordinate]) -> [Coordinate] {
        func isPast(_ a: Coordinate, _ b: Coordinate, _ c: Coordinate) -> Bool {
            max(a.latitude, b.latitude, c.latitude) < south || min(a.latitude, b.latitude, c.latitude) > north
                || max(a.longitude, b.longitude, c.longitude) < west || min(a.longitude, b.longitude, c.longitude) > east
        }
        var kept: [Coordinate] = []
        for (index, place) in outline.enumerated() {
            if let last = kept.last, index + 1 < outline.count, isPast(last, place, outline[index + 1]) { continue }
            kept.append(place)
        }
        return kept
    }

    func contains(_ other: Box) -> Bool { south <= other.south && west <= other.west && north >= other.north && east >= other.east }
    func intersects(_ other: Box) -> Bool { south <= other.north && north >= other.south && west <= other.east && east >= other.west }
}
