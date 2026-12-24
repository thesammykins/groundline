import Foundation

/// Controlled airports, restricted areas and helipads across Australia. The official data is
/// sold, so this comes from OpenAIP, which volunteers keep, and OurAirports.
public struct Airspace: Sendable, Codable {
    struct Airport: Sendable, Codable {
        let code: String
        let name: String
        /// Both ends of each.
        let runways: [[Coordinate]]
    }

    struct Helipad: Sendable, Codable {
        let id: String
        let name: String
        let place: Coordinate
    }

    let airports: [Airport]
    let restricted: [Zone]
    let helipads: [Helipad]
    public let drawn: Date
    public let fetched: Date

    func zones(in box: Box) -> [Zone] {
        // Shapes take work to build, so only for airports close enough to matter.
        let airports = airports.filter { Box(around: $0.runways.flatMap(\.self), by: Self.approachLength + 1_000).intersects(box) }
        let helipads = helipads.map { Zone(id: $0.id, kind: .helipad, name: $0.name, shape: .around([[$0.place]], metres: 1_389)) }
        return (airports.flatMap(Self.zones(around:)) + restricted + helipads).filter { $0.box.intersects(box) }
    }

    // MARK: Airports

    private static let approachLength = 8_500.0

    /// CASA's no-fly zone, drawn the way Attachment C of its RPAS Platform Operating Rules says to.
    private static func zones(around airport: Airport) -> [Zone] {
        var low: [[[Coordinate]]] = [], high: [[[Coordinate]]] = []
        for runway in airport.runways {
            let frame = LocalFrame(origin: runway[0]), ends = runway.map(frame.point)
            /// A shape past one end of the runway, as metres out from it and to each side.
            func area(past end: Point, from other: Point, _ corners: [(out: Double, side: Double)]) -> [[Coordinate]] {
                let ahead = (end - other) * (1 / end.distance(to: other)), side = Point(-ahead.y, ahead.x)
                return [corners.map { frame.coordinate(end + ahead * $0.out + side * $0.side).rounded }]
            }
            // Over the runway itself too.
            let length = ends[0].distance(to: ends[1])
            low.append(area(past: ends[1], from: ends[0], [(-length - 2_000, -500), (2_000, -500), (2_000, 500), (-length - 2_000, 500)]))
            func half(_ out: Double) -> Double { 50 + out * tan(15 * .pi / 180) }
            for (end, other) in [(ends[0], ends[1]), (ends[1], ends[0])] {
                low.append(area(past: end, from: other, [(0, -50), (7_000, -half(7_000)), (7_000, half(7_000)), (0, 50)]))
                high.append(area(past: end, from: other, [(7_000, -half(7_000)), (approachLength, -half(approachLength)),
                                                          (approachLength, half(approachLength)), (7_000, half(7_000))]))
            }
        }
        return [Zone(id: airport.code, kind: .airport, name: airport.name, shape: .around(airport.runways, metres: 5_556)),
                Zone(id: airport.code + " approach", kind: .approach, name: airport.name, shape: .areas(low)),
                Zone(id: airport.code + " far approach", kind: .approach, name: airport.name, shape: .areas(high), openBelow: 90)]
    }

    // MARK: Getting it

    static func download() async throws -> Airspace {
        let ours = "https://davidmegginson.github.io/ourairports-data/"
        async let airspace = Download.data("https://storage.openaip.net/openaip-system-exports/au_asp.geojson")
        async let airports = Download.data(ours + "airports.csv")
        async let runways = Download.data(ours + "runways.csv")
        async let radios = Download.data(ours + "airport-frequencies.csv")
        return try await Airspace(airspace: airspace, airports: airports, runways: runways, radios: radios)
    }

    init(airspace: Data, airports: Data, runways: Data, radios: Data, at now: Date = .now) throws {
        struct Properties: Decodable {
            struct Limit: Decodable { let value: Double, unit: Int, referenceDatum: Int }
            let name: String, type: Int, lowerLimit: Limit, updatedAt: String
        }
        let areas = try JSONDecoder().decode(GeoJSON<Properties>.self, from: airspace).features

        var names: [String: (code: String, name: String, place: Coordinate)] = [:], pads: [Helipad] = []
        for row in CSV(airports, keeping: ["\"AU\""]) where row["iso_country"] == "AU" {
            guard let place = row.place("latitude_deg", "longitude_deg") else { continue }
            if row["type"] == "heliport" { pads.append(Helipad(id: row["ident"], name: Self.helipad(row["name"]), place: place)) }
            names[row["ident"]] = ([row["icao_code"], row["gps_code"], row["ident"]].first { !$0.isEmpty }!, Self.airport(row["name"]), place)
        }
        var ends: [String: [[Coordinate]]] = [:]
        for row in CSV(runways, keeping: ["\"Y", "\"AU-"]) where names[row["airport_ident"]] != nil && row["closed"] == "0" {
            guard let a = row.place("le_latitude_deg", "le_longitude_deg"), let b = row.place("he_latitude_deg", "he_longitude_deg"), a != b else { continue }
            ends[row["airport_ident"], default: []].append([a, b])
        }
        var controlled = Set(CSV(radios, keeping: ["\"Y", "\"AU-"]).filter { $0["type"].uppercased().hasPrefix("TWR") }.map { $0["airport_ident"] })
        // OurAirports misses a few towers. Every control zone down to the ground is there for an
        // airport, so one that has none with a tower belongs to its longest runway.
        for area in areas where area.properties.type == 4 && area.properties.lowerLimit.value == 0 {
            guard let outline = area.geometry.areas.first?.first else { continue }
            let shape = ZoneCheck.Shape(.areas([[outline]]), in: LocalFrame(origin: outline[0]))
            let inside = ends.keys.filter { shape.contains(names[$0]!.place) }
            guard controlled.isDisjoint(with: inside) else { continue }
            func longest(_ ident: String) -> Double { ends[ident]!.map { LocalFrame(origin: $0[0]).point($0[1]).length }.max()! }
            if let main = inside.max(by: { longest($0) < longest($1) }) { controlled.insert(main) }
        }
        self.airports = controlled.sorted().compactMap { ident in
            guard let airport = names[ident], let runways = ends[ident] else { return nil }
            return Airport(code: airport.code, name: airport.name, runways: runways)
        }
        restricted = areas.compactMap { area in
            let limit = area.properties.lowerLimit
            // In metres, feet or hundreds of feet.
            let lowest = limit.value * (limit.unit == 0 ? 1 : limit.unit == 1 ? 0.3048 : 30.48)
            // Nowhere in Australia puts a drone at 120 m above this.
            guard area.properties.type == 1, lowest < 2_350 else { return nil }
            return Self.restricted(area.properties.name, .areas(area.geometry.areas), above: lowest, isFromGround: limit.referenceDatum == 0)
        }
        helipads = pads
        // Most of it. A few areas can be redrawn long after the rest.
        let dates = areas.map(\.properties.updatedAt).sorted()
        // A source that changed or was cut short must not pass for a map with few zones.
        guard self.airports.count >= 35, restricted.count >= 100, helipads.count >= 200,
              let drawn = try? Date(dates[dates.count / 2], strategy: Date.ISO8601FormatStyle(includingFractionalSeconds: true)) else {
            throw PlanError.airspace("The airspace map is incomplete")
        }
        self.drawn = drawn
        fetched = now
    }

    /// Named like "R290A MURRAY BRIDGE [NOTAM]".
    private static func restricted(_ name: String, _ shape: Zone.Shape, above lowest: Double, isFromGround: Bool) -> Zone {
        let parts = name.wholeMatch(of: /(\S+\d\S*) (.+?)(?: \[(.*)\])?/)
        return Zone(id: parts.map { String($0.1) } ?? name, kind: .restricted, name: String(parts?.2 ?? name[...]).capitalized, shape: shape,
                    openBelow: isFromGround ? lowest : 0, floor: isFromGround ? 0 : lowest, isAlwaysInUse: parts?.3 == "H24")
    }

    /// "Townsville Airport / RAAF Base Townsville" and "Perth International Airport" as people say them.
    private static func airport(_ name: String) -> String {
        String(name.split(separator: /\ [\/-]\ /, maxSplits: 1)[0]).replacing(/\ \(.*?\)/, with: "").replacing(" International", with: "")
    }

    private static func helipad(_ name: String) -> String {
        name.replacing(/\ \(.*?\)/, with: "").replacing(/\ (Helipad|Heliport|Helicopter Landing Site|HLS|Helicopter Pad)\.?$/.ignoresCase(), with: "")
    }
}

/// Keeps the airspace on this Mac, so it is there without a connection.
public actor AirspaceStore {
    private let file: URL
    private var latest: Airspace?
    private var download: Task<Airspace, any Error>?

    public init(file: URL) { self.file = file }

    /// The newest copy there is. One more than a week old is replaced when there is a connection.
    public func airspace(refreshing: Bool = false) async throws -> Airspace {
        if latest == nil { latest = try? JSONDecoder().decode(Airspace.self, from: Data(contentsOf: file)) }
        if let latest, !refreshing, latest.fetched > .now - 7 * 86_400 { return latest }
        // Every open plan can ask at once.
        let task = download ?? Task { try await Airspace.download() }
        download = task
        defer { download = nil }
        do {
            let new = try await task.value
            latest = new
            try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? JSONEncoder().encode(new).write(to: file, options: .atomic)
            return new
        } catch {
            guard let latest else { throw error }
            return latest
        }
    }
}
