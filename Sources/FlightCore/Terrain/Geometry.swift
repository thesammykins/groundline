import Foundation

public struct Coordinate: Hashable, Sendable, Codable {
    public let latitude: Double
    public let longitude: Double

    public init(latitude: Double, longitude: Double) throws(PlanError) {
        guard (-85...85).contains(latitude), (-180...180).contains(longitude) else {
            throw .invalid("\(latitude), \(longitude) is not a place on the map")
        }
        self.latitude = latitude
        self.longitude = longitude
    }

    public init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        try self.init(
            latitude: values.decode(Double.self, forKey: .latitude),
            longitude: values.decode(Double.self, forKey: .longitude)
        )
    }

    /// To about 10 cm, so a place is the same after it has been saved as text.
    var rounded: Coordinate {
        Coordinate(uncheckedLatitude: (latitude * 1e6).rounded() / 1e6, longitude: (longitude * 1e6).rounded() / 1e6)
    }

    fileprivate init(uncheckedLatitude latitude: Double, longitude: Double) {
        self.latitude = latitude
        self.longitude = longitude
    }
}

/// Metres east and north of a `LocalFrame`'s origin.
public struct Point: Hashable, Sendable {
    public var x: Double
    public var y: Double

    public init(_ x: Double, _ y: Double) {
        self.x = x
        self.y = y
    }

    public static func + (a: Point, b: Point) -> Point { Point(a.x + b.x, a.y + b.y) }
    public static func - (a: Point, b: Point) -> Point { Point(a.x - b.x, a.y - b.y) }
    public static func * (a: Point, k: Double) -> Point { Point(a.x * k, a.y * k) }

    public var length: Double { hypot(x, y) }
    public func distance(to other: Point) -> Double { (other - self).length }

    /// Rotates clockwise, the way compass bearings grow.
    func rotated(clockwise degrees: Double) -> Point {
        let r = degrees * .pi / 180
        return Point(x * cos(r) + y * sin(r), y * cos(r) - x * sin(r))
    }

    /// Compass bearing from this point to another, 0 to 360.
    func bearing(to other: Point) -> Double {
        let d = other - self
        let degrees = atan2(d.x, d.y) * 180 / .pi
        return degrees < 0 ? degrees + 360 : degrees
    }
}

/// A flat frame on the WGS84 ellipsoid. A flight stays within sight of the pilot, so
/// treating it as flat costs less than a centimetre.
public struct LocalFrame: Sendable {
    public let origin: Coordinate
    private let metresPerLatitude: Double
    private let metresPerLongitude: Double

    public init(origin: Coordinate) {
        self.origin = origin
        let a = 6_378_137.0, e2 = 0.00669437999014
        let phi = origin.latitude * .pi / 180
        let w = 1 - e2 * sin(phi) * sin(phi)
        metresPerLatitude = a * (1 - e2) / pow(w, 1.5) * .pi / 180
        metresPerLongitude = a / w.squareRoot() * cos(phi) * .pi / 180
    }

    public func point(_ c: Coordinate) -> Point {
        Point((c.longitude - origin.longitude) * metresPerLongitude,
              (c.latitude - origin.latitude) * metresPerLatitude)
    }

    public func coordinate(_ p: Point) -> Coordinate {
        Coordinate(uncheckedLatitude: origin.latitude + p.y / metresPerLatitude,
                   longitude: origin.longitude + p.x / metresPerLongitude)
    }
}

public enum PlanError: Error, Equatable, LocalizedError {
    case invalid(String)
    case terrain(String)
    case airspace(String)
    case unsafe([FlightIssue])
    case mission(String)

    public var errorDescription: String? {
        switch self {
        case .invalid(let text), .terrain(let text), .airspace(let text), .mission(let text): text
        case .unsafe(let issues): issues.map(\.message).joined(separator: "\n")
        }
    }
}
