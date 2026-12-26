import Foundation

/// The coordinates an Australian survey is in, and where they are for a drone.
///
/// GPS says where something is on the Earth today. Australia moves 7 cm a year, and both of its map systems move with it, so
/// a survey in the older one is about 2 m from where a drone would find it.
public struct MapGrid: Sendable, Equatable {
    public enum Datum: Sendable {
        /// Where everything was at the start of 1994.
        case gda94
        /// Where everything was at the start of 2020.
        case gda2020
        /// As GPS has it.
        case wgs84
    }

    public let datum: Datum
    /// The MGA or UTM zone. Nil for latitude and longitude.
    public let zone: Int?

    init(datum: Datum, zone: Int?) { (self.datum, self.zone) = (datum, zone) }

    /// From an EPSG code. Nil when it isn't one for Australia.
    init?(code: Int) {
        switch code {
        case 28346...28358: self.init(datum: .gda94, zone: code - 28300)
        case 7846...7859: self.init(datum: .gda2020, zone: code - 7800)
        case 32746...32759: self.init(datum: .wgs84, zone: code - 32700)
        case 4283, 4939, 4938: self.init(datum: .gda94, zone: nil)
        case 7844, 7843: self.init(datum: .gda2020, zone: nil)
        case 4326, 4979: self.init(datum: .wgs84, zone: nil)
        default: return nil
        }
    }

    /// From a name, like "GDA94 / MGA zone 54" or the longer kinds with one inside. A name for heights alone isn't one.
    init?(name: String) {
        let name = name.uppercased().replacing(/[_\s\/]+/, with: " ")
        let datum: Datum
        if name.contains(/GDA ?2020|GEOCENTRIC DATUM OF AUSTRALIA 2020/) { datum = .gda2020 }
        else if name.contains(/GDA ?(19)?94|GEOCENTRIC DATUM OF AUSTRALIA 1994/) { datum = .gda94 }
        else if name.contains(/WGS ?(19)?84/) { datum = .wgs84 }
        else { return nil }
        if let zone = name.firstMatch(of: /(?:MGA|UTM)(?: ?(?:94|1994|2020))? ?(?:ZONE)? ?([45]\d)/).flatMap({ Int($0.1) }) {
            self.init(datum: datum, zone: zone)
        } else if !name.contains(/MGA|UTM|PROJC/) {
            self.init(datum: datum, zone: nil)
        } else { return nil }
    }

    /// Where a point of the survey is for a drone flying on a date, and the other way round is `point`.
    func coordinate(x: Double, y: Double, on date: Date) -> Coordinate? {
        let (latitude, longitude) = zone.map { Self.geographic(x, y, zone: $0) } ?? (y, x)
        let moved = shift(on: date).apply(latitude, longitude)
        return try? Coordinate(latitude: moved.latitude, longitude: moved.longitude)
    }

    func point(_ place: Coordinate, on date: Date) -> (x: Double, y: Double) {
        let still = shift(on: date).inverse.apply(place.latitude, place.longitude)
        return zone.map { Self.projected(still.latitude, still.longitude, zone: $0) } ?? (still.longitude, still.latitude)
    }

    // MARK: Between datums

    /// A small turn and shift of the whole Earth, in the coordinate frame convention.
    struct Shift {
        /// In metres.
        var move = (x: 0.0, y: 0.0, z: 0.0)
        /// In seconds of arc.
        var turn = (x: 0.0, y: 0.0, z: 0.0)
        /// In parts per million.
        var scale = 0.0

        /// Good to a tenth of a millimetre for shifts this small.
        var inverse: Shift {
            Shift(move: (-move.x, -move.y, -move.z), turn: (-turn.x, -turn.y, -turn.z), scale: -scale)
        }

        func apply(_ latitude: Double, _ longitude: Double) -> (latitude: Double, longitude: Double) {
            guard move != (0, 0, 0) || turn != (0, 0, 0) else { return (latitude, longitude) }
            let phi = latitude * .pi / 180, lambda = longitude * .pi / 180, second = Double.pi / 648_000
            let n = MapGrid.a / (1 - MapGrid.e2 * sin(phi) * sin(phi)).squareRoot()
            let x = n * cos(phi) * cos(lambda), y = n * cos(phi) * sin(lambda), z = n * (1 - MapGrid.e2) * sin(phi)
            let r = (x: turn.x * second, y: turn.y * second, z: turn.z * second), k = 1 + scale * 1e-6
            let X = move.x + k * (x + r.z * y - r.y * z), Y = move.y + k * (y - r.z * x + r.x * z), Z = move.z + k * (z + r.y * x - r.x * y)
            // Bowring's formula, which is exact enough for anything on the ground.
            let b = MapGrid.a * (1 - MapGrid.f), p = hypot(X, Y), t = atan2(Z * MapGrid.a, p * b)
            let e = MapGrid.e2 / (1 - MapGrid.e2)
            return (atan2(Z + e * b * pow(sin(t), 3), p - MapGrid.e2 * MapGrid.a * pow(cos(t), 3)) * 180 / .pi, atan2(Y, X) * 180 / .pi)
        }
    }

    private func shift(on date: Date) -> Shift {
        guard datum != .wgs84 else { return Shift() }
        // ICSM's published values: EPSG 8048 from GDA94 to GDA2020, and 8049 for how fast the plate turns from there.
        let years = date.timeIntervalSince(Date(timeIntervalSince1970: 1_577_836_800)) / 31_557_600
        let plate = (x: -0.00150379 * years, y: -0.00118346 * years, z: -0.00120716 * years)
        guard datum == .gda94 else { return Shift(turn: plate) }
        return Shift(move: (0.06155, -0.01087, -0.04019), turn: (plate.x - 0.0394924, plate.y - 0.0327221, plate.z - 0.0328979), scale: -0.009994)
    }

    // MARK: Between metres and degrees

    private static let a = 6_378_137.0, f = 1 / 298.257222101
    private static let e2 = f * (2 - f)

    private static func middle(_ zone: Int) -> Double { Double(zone * 6 - 183) }

    /// Krüger's series, good to a millimetre anywhere in a zone.
    private static let series: (radius: Double, to: [Double], from: [Double]) = {
        let n = f / (2 - f), n2 = n * n, n3 = n2 * n, n4 = n3 * n
        return (a / (1 + n) * (1 + n2 / 4 + n4 / 64),
                [n / 2 - 2 * n2 / 3 + 5 * n3 / 16 + 41 * n4 / 180, 13 * n2 / 48 - 3 * n3 / 5 + 557 * n4 / 1440, 61 * n3 / 240 - 103 * n4 / 140, 49_561 * n4 / 161_280],
                [n / 2 - 2 * n2 / 3 + 37 * n3 / 96 - n4 / 360, n2 / 48 + n3 / 15 - 437 * n4 / 1440, 17 * n3 / 480 - 37 * n4 / 840, 4_397 * n4 / 161_280])
    }()

    private static func geographic(_ east: Double, _ north: Double, zone: Int) -> (latitude: Double, longitude: Double) {
        let xi = (north - 10_000_000) / 0.9996 / series.radius, eta = (east - 500_000) / 0.9996 / series.radius
        var x = xi, y = eta
        for (index, k) in series.from.enumerated() {
            let j = 2 * Double(index + 1)
            x -= k * sin(j * xi) * cosh(j * eta)
            y -= k * cos(j * xi) * sinh(j * eta)
        }
        let e = e2.squareRoot(), chi = sin(x) / cosh(y), tau = chi / (1 - chi * chi).squareRoot()
        var t = tau
        for _ in 0..<5 {
            let sigma = sinh(e * atanh(e * t / (1 + t * t).squareRoot())), now = t * (1 + sigma * sigma).squareRoot() - sigma * (1 + t * t).squareRoot()
            t += (tau - now) / (1 + now * now).squareRoot() * (1 + (1 - e2) * t * t) / ((1 - e2) * (1 + t * t).squareRoot())
        }
        return (atan(t) * 180 / .pi, middle(zone) + atan2(sinh(y), cos(x)) * 180 / .pi)
    }

    private static func projected(_ latitude: Double, _ longitude: Double, zone: Int) -> (x: Double, y: Double) {
        let t = tan(latitude * .pi / 180), lambda = (longitude - middle(zone)) * .pi / 180, e = e2.squareRoot()
        let sigma = sinh(e * atanh(e * t / (1 + t * t).squareRoot())), tau = t * (1 + sigma * sigma).squareRoot() - sigma * (1 + t * t).squareRoot()
        let xi = atan2(tau, cos(lambda)), eta = asinh(sin(lambda) / hypot(tau, cos(lambda)))
        var x = xi, y = eta
        for (index, k) in series.to.enumerated() {
            let j = 2 * Double(index + 1)
            x += k * sin(j * xi) * cosh(j * eta)
            y += k * cos(j * xi) * sinh(j * eta)
        }
        return (500_000 + 0.9996 * series.radius * y, 10_000_000 + 0.9996 * series.radius * x)
    }
}
