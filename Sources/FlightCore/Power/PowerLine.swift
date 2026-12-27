import Foundation

/// An overhead power line, from a map or drawn by the pilot. No open map says how high one is, so that goes by its voltage.
public struct PowerLine: Sendable, Codable, Equatable, Identifiable {
    /// Stays the same when the map is updated, so what the pilot said about it does too.
    public let id: String
    /// Mostly one corner for each pole or tower.
    public fileprivate(set) var path: [Coordinate]
    /// Nil where the map doesn't say.
    let kilovolts: Double?
    /// On poles rather than towers, for a line without a voltage.
    var isSmall = false
    public var isDrawn = false

    /// How high lines like this usually are, in metres above the ground, from SA Power Networks, Powerlink, Transgrid and AusNet.
    public var usual: ClosedRange<Double> {
        guard let kilovolts else { return isDrawn ? 6...7 : isSmall ? 6...20 : 10...65 }
        return switch kilovolts {
        case ...1: 6...7
        case ...11: 8...9
        // Nobody publishes heights for the 19 and 22 kV lines between farms, so they count with these.
        case ...66: 10...20
        case ...132: 30...40
        case ...275: 40...60
        case ...330: 40...65
        default: 60...80
        }
    }

    public var name: String {
        guard let kilovolts else { return isDrawn ? "Line you added" : "Power line" }
        return kilovolts <= 1 ? "Street line" : "\(kilovolts.formatted()) kV line"
    }

    /// How far to each side the outermost wire can be, in metres.
    public var reach: Double {
        /// From the middle to the end of the widest crossarm.
        let arm = switch kilovolts ?? (isDrawn || isSmall ? 0 : 500) {
        case ...66: 1.5
        case ...132: 5.0
        case ...275: 7.5
        case ...330: 10.0
        default: 15.0
        }
        // The two maps have the same towers 2.5 m apart half of the time. Lines drawn over the photo are closer than that.
        return arm + (isDrawn ? 1.5 : 4)
    }
}

/// A power line with what the pilot said about it.
public struct Wire: Sendable, Equatable, Identifiable {
    public let line: PowerLine
    /// Above the ground, in metres. The tallest that is usual until the pilot sets it.
    public let height: Double
    public let isSet: Bool
    /// The pilot looked, and there is none.
    public let isGone: Bool

    public var id: PowerLine.ID { line.id }
}

/// What the pilot changed about the power lines on the map.
public struct WireEdits: Sendable, Codable, Equatable {
    fileprivate var heights: [PowerLine.ID: Double] = [:]
    fileprivate var gone: [PowerLine.ID] = []
    fileprivate var drawn: [PowerLine] = []

    public init() {}
}

extension FlightPlan {
    /// How far a drone keeps from one, and from trees and buildings the pilot put on the map, in metres.
    public static let markedClearance = MarkedRoom.clearance
    /// Heights that can be set for a power line.
    public static let wireHeights = 2.0...100

    /// The map's lines and the pilot's own.
    public func wires(on map: [PowerLine]) -> [Wire] {
        (map + wires.drawn).map { line in
            let height = wires.heights[line.id].map { min(max($0, Self.wireHeights.lowerBound), Self.wireHeights.upperBound) }
            return Wire(line: line, height: height ?? line.usual.upperBound, isSet: height != nil, isGone: wires.gone.contains(line.id))
        }
    }

    /// Nil goes back to what is usual.
    public mutating func setHeight(_ height: Double?, of wire: PowerLine.ID) { wires.heights[wire] = height }

    /// Takes a line off the map, or puts it back. One the pilot drew is deleted.
    public mutating func setGone(_ isGone: Bool, _ wire: PowerLine.ID) {
        wires.gone.removeAll { $0 == wire }
        if wires.drawn.contains(where: { $0.id == wire }) {
            wires.drawn.removeAll { $0.id == wire }
            wires.heights[wire] = nil
        } else if isGone { wires.gone.append(wire) }
    }

    /// From pole to pole. Returns the new line's ID.
    public mutating func addWire(along path: [Coordinate]) -> PowerLine.ID {
        let id = "drawn-\((wires.drawn.compactMap { Int($0.id.dropFirst(6)) }.max() ?? 0) + 1)"
        wires.drawn.append(PowerLine(id: id, path: path.map(\.rounded), kilovolts: nil, isDrawn: true))
        return id
    }

    /// Moves a pole of a line the pilot drew. The map's own stay where they are.
    public mutating func move(pole: Int, of wire: PowerLine.ID, to place: Coordinate) {
        guard let index = wires.drawn.firstIndex(where: { $0.id == wire }), wires.drawn[index].path.indices.contains(pole) else { return }
        wires.drawn[index].path[pole] = place.rounded
    }
}
