import Foundation

/// What the pilot asked for. This is the saved document; everything else is derived from it.
public struct FlightPlan: Sendable, Codable, Equatable {
    public var name: String
    public var aircraftID: Aircraft.ID
    public var megapixels: Int
    public var takeOff: Coordinate
    public var route: Route
    public var limits: Limits

    public init(name: String, aircraftID: Aircraft.ID, megapixels: Int, takeOff: Coordinate, route: Route,
                limits: Limits = Limits()) {
        self.name = name
        self.aircraftID = aircraftID
        self.megapixels = megapixels
        self.takeOff = takeOff
        self.route = route
        self.limits = limits
    }

    func camera() throws(PlanError) -> (Aircraft, Camera) {
        guard let aircraft = Aircraft.all.first(where: { $0.id == aircraftID }) else {
            throw .invalid("\(aircraftID) is not a drone Groundline knows")
        }
        guard let mode = aircraft.photoModes.first(where: { $0.megapixels == megapixels }) else {
            throw .invalid("\(aircraft.name) does not take \(megapixels) MP photos")
        }
        return (aircraft, Camera(aircraft, mode))
    }
}

/// Heights above the ground directly below the drone, in metres. CASA's limit is measured
/// the same way.
public struct Limits: Sendable, Codable, Equatable {
    public var ceiling: Double
    /// Enough to clear the tallest tree, building or wire on site. Ground data has none of them.
    public var clearance: Double

    public init(ceiling: Double = 120, clearance: Double = 30) {
        self.ceiling = ceiling
        self.clearance = clearance
    }

    /// Heights that keep a leg following the ground inside the limits, on heights from `source`.
    public func heights(over source: ElevationSource) -> ClosedRange<Double> {
        let low = clearance + Site.tolerance
        return low...max(low, ceiling - source.margin - Site.tolerance)
    }
}

public enum Route: Sendable, Codable, Equatable {
    case survey(Survey)
    case orbit(Orbit)
    case points(PointRoute)

    /// Places that need ground heights around them.
    public var places: [Coordinate] {
        switch self {
        case .survey(let survey): survey.area
        case .orbit(let orbit):
            [0, 90, 180, 270].map { bearing in
                let frame = LocalFrame(origin: orbit.centre)
                return frame.coordinate(Point(0, orbit.radius * 1.5).rotated(clockwise: bearing))
            }
        case .points(let route): route.stops.map(\.place)
        }
    }
}

/// Parallel lines over an area.
public struct Survey: Sendable, Codable, Equatable {
    public enum Purpose: String, Sendable, Codable, CaseIterable {
        /// One set of lines, camera straight down.
        case map
        /// Two sets of lines at right angles, camera tilted to see walls and banks.
        case model
    }

    public var purpose: Purpose
    public var area: [Coordinate]
    /// Above the ground, in metres.
    public var height: Double
    public var frontOverlap: Double
    public var sideOverlap: Double
    /// Compass bearing of the lines. Nil picks the quickest over this ground.
    public var bearing: Double?

    public init(purpose: Purpose, area: [Coordinate], height: Double, frontOverlap: Double = 0.8,
                sideOverlap: Double? = nil, bearing: Double? = nil) {
        self.purpose = purpose
        self.area = area
        self.height = height
        self.frontOverlap = frontOverlap
        self.sideOverlap = sideOverlap ?? (purpose == .map ? 0.7 : 0.75)
        self.bearing = bearing
    }
}

/// Level rings around a building or other structure, camera on its centre.
public struct Orbit: Sendable, Codable, Equatable {
    public var centre: Coordinate
    public var radius: Double
    /// Above the ground at the centre, one ring for each.
    public var heights: [Double]
    /// Where the camera aims, above the ground at the centre.
    public var aim: Double

    public init(centre: Coordinate, radius: Double, heights: [Double], aim: Double) {
        self.centre = centre
        self.radius = radius
        self.heights = heights
        self.aim = aim
    }
}

/// Points placed by hand.
public struct PointRoute: Sendable, Codable, Equatable {
    public struct Stop: Sendable, Codable, Equatable {
        public var place: Coordinate
        public var height: Height
        /// Camera tilt: -90 is straight down, 0 is level.
        public var tilt: Double
        public var facing: Facing
        public var photo: Bool

        public init(place: Coordinate, height: Height, tilt: Double = -90, facing: Facing = .path, photo: Bool = true) {
            self.place = place
            self.height = height
            self.tilt = tilt
            self.facing = facing
            self.photo = photo
        }
    }

    public enum Height: Sendable, Codable, Equatable {
        case aboveGround(Double)
        case aboveTakeOff(Double)
    }

    public var stops: [Stop]
    /// Adds points between stops wherever the ground would pull a straight leg off height.
    public var followsGround: Bool
    /// Takes photos along the whole path at this overlap, as well as at the stops.
    public var overlap: Double?

    public init(stops: [Stop], followsGround: Bool = true, overlap: Double? = nil) {
        self.stops = stops
        self.followsGround = followsGround
        self.overlap = overlap
    }
}

public enum Facing: Sendable, Codable, Equatable {
    case path
    case bearing(Double)
    /// Turns the drone and camera to a place. The height is above take-off.
    case place(Coordinate, height: Double)
}
