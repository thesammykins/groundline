import Foundation

/// A tree or a building that the pilot put on the map, because nothing else says it is there.
public struct Thing: Sendable, Equatable, Identifiable {
    public enum Kind: String, Sendable, Codable, CaseIterable {
        case tree, building
    }

    public let id: Int
    public let kind: Kind
    /// The middle of a tree, or of a building's two ends.
    public private(set) var ends: [Coordinate]
    /// Across a tree, or from one side of a building to the other, in metres.
    public var width: Double { didSet { width = Self.fitted(width, Self.widths) } }
    /// Above the ground, in metres.
    public var height: Double { didSet { height = Self.fitted(height, Self.heights) } }

    public static let widths = 1.0...40, heights = 1.0...80

    private static func fitted(_ metres: Double, _ range: ClosedRange<Double>) -> Double { min(max(metres, range.lowerBound), range.upperBound) }

    /// The size a new one starts with. Nil when it doesn't have the places it needs.
    fileprivate init?(_ kind: Kind, at ends: [Coordinate], id: Int) {
        guard ends.count == (kind == .tree ? 1 : 2) else { return nil }
        (self.id, self.kind, self.ends) = (id, kind, ends.map(\.rounded))
        (width, height) = kind == .tree ? (8, 12) : (9, 7)
    }

    public mutating func move(end: Int, to place: Coordinate) { if ends.indices.contains(end) { ends[end] = place.rounded } }

    /// The middle of all of it.
    public var middle: Coordinate {
        let frame = LocalFrame(origin: ends[0])
        return frame.coordinate(frame.point(ends[ends.count - 1]) * 0.5)
    }

    /// Its edge from above: a circle for a tree, and four corners for a building.
    public var outline: [Coordinate] {
        let frame = LocalFrame(origin: ends[0]), half = width / 2
        guard kind == .building else { return (0..<24).map { frame.coordinate(Point(0, half).rotated(clockwise: Double($0) * 15)) } }
        let b = frame.point(ends[1]), length = b.length, side = length > 0.01 ? Point(-b.y, b.x) * (half / length) : Point(0, half)
        return [side, b + side, b - side, side * -1].map(frame.coordinate)
    }

    /// How far a place is from its edge, in metres. Nothing inside it.
    public func distance(from place: Coordinate) -> Double {
        let frame = LocalFrame(origin: place), corners = outline.map(frame.point), here = Point(0, 0)
        guard kind == .building else { return max(frame.point(ends[0]).length - width / 2, 0) }
        let sides = zip(corners, corners.dropFirst() + corners.prefix(1))
        let isInside = Set(sides.map { a, b in a.x * b.y - a.y * b.x > 0 }).count == 1
        return isInside ? 0 : sides.map { here.distance(to: $0, $1) }.min() ?? 0
    }
}

extension Thing: Codable {
    private enum CodingKeys: CodingKey { case id, kind, ends, width, height }

    public init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        guard var thing = try Thing(values.decode(Kind.self, forKey: .kind), at: values.decode([Coordinate].self, forKey: .ends), id: values.decode(Int.self, forKey: .id)) else {
            throw DecodingError.dataCorruptedError(forKey: .ends, in: values, debugDescription: "A tree has one place and a building has two")
        }
        // Setting these keeps them to what can be flown around.
        thing.width = try values.decode(Double.self, forKey: .width)
        thing.height = try values.decode(Double.self, forKey: .height)
        self = thing
    }
}

extension FlightPlan {
    /// Returns the new one's ID, or nil when it doesn't have the places it needs.
    public mutating func addThing(_ kind: Thing.Kind, at ends: [Coordinate]) -> Thing.ID? {
        guard let thing = Thing(kind, at: ends, id: (things.map(\.id).max() ?? 0) + 1) else { return nil }
        things.append(thing)
        return thing.id
    }
}
