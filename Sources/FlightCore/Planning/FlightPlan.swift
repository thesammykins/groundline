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
        let id = switch route {
        case .orbit(let orbit): orbit.lens
        case .survey(let survey): survey.lens ?? aircraft.wide.id
        case .points: aircraft.wide.id
        }
        guard let lens = aircraft.lenses.first(where: { $0.id == id }) else {
            throw .invalid("\(aircraft.name) has no \(id) mm lens")
        }
        if case .orbit(let orbit) = route {
            return (aircraft, orbit.capture == .video ? Camera(filming: lens) : Camera(lens, lens.photoModes[0]))
        }
        guard let mode = lens.photoModes.first(where: { $0.megapixels == megapixels }) else {
            throw .invalid("The \(id) mm lens on \(aircraft.name) does not take \(megapixels) MP photos")
        }
        return (aircraft, Camera(lens, mode))
    }

    /// What one pixel covers on a surface facing the camera, in metres. Nil when the drone
    /// does not have the plan's lens or photo size.
    public func pixel(from distance: Double) -> Double? { (try? camera())?.1.pixel(from: distance) }

    /// Places that need ground heights around them.
    public var places: [Coordinate] {
        switch route {
        case .survey(let survey): return survey.area
        case .points(let route): return route.stops.map(\.place)
        case .orbit(let orbit):
            let frame = LocalFrame(origin: orbit.centre), reach = rings.map(\.radius).max() ?? orbit.size
            return [0, 90, 180, 270].map { frame.coordinate(Point(0, reach).rotated(clockwise: $0)) }
        }
    }

    /// Limits away from an orbit's rings. The trips there and back, and Return to Home, also
    /// have to clear the subject, which the ground data does not have.
    public var tripLimits: Limits {
        guard case .orbit(let orbit) = route else { return limits }
        return Limits(ceiling: limits.ceiling, clearance: max(limits.clearance, orbit.height + 10))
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

    /// The same for a ring. Rings pass close to the subject, so they go under the clearance;
    /// the pilot has to look for trees and wires there.
    func ringHeights(over source: ElevationSource) -> ClosedRange<Double> {
        let low = source.ringClearance + Site.tolerance
        return low...max(low, ceiling - source.margin - Site.tolerance)
    }

    /// The lowest a leg may get above the ground.
    public func lowest(from a: Waypoint, to b: Waypoint, over source: ElevationSource) -> Double {
        if a.ring != nil, b.ring != nil { return source.ringClearance }
        // Straight down beside a ring's first point, or up from its last.
        guard a.ring != nil || b.ring != nil else { return clearance }
        let frame = LocalFrame(origin: a.place)
        return frame.point(b.place).length < Site.beside + 0.5 ? source.ringClearance : clearance
    }
}

public enum Route: Sendable, Codable, Equatable {
    case survey(Survey)
    case orbit(Orbit)
    case points(PointRoute)
}

/// How the camera records a route. DJI Fly keeps this out of the mission, so the pilot sets it.
public enum Capture: String, Sendable, Codable, CaseIterable {
    /// The mission takes each photo at a waypoint of its own.
    case photos
    /// The pilot starts the camera's own timer, which needs far fewer waypoints.
    case timed
    /// The mission starts and stops the recording.
    case video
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
    /// Nil is the drone's widest.
    public var lens: Lens.ID?
    /// The pilot starts the camera's own timer, so a line only needs waypoints at its ends and
    /// where the ground bends. Otherwise every photo has a waypoint of its own.
    public var isTimed: Bool

    /// Camera tilt: -90 is straight down.
    public var tilt: Double { purpose == .map ? -90 : -65 }

    public init(purpose: Purpose, area: [Coordinate], height: Double, frontOverlap: Double = 0.8,
                sideOverlap: Double? = nil, bearing: Double? = nil, lens: Lens.ID? = nil, isTimed: Bool = true) {
        self.purpose = purpose
        self.area = area
        self.height = height
        self.frontOverlap = frontOverlap
        self.sideOverlap = sideOverlap ?? (purpose == .map ? 0.7 : 0.75)
        self.bearing = bearing
        self.lens = lens
        self.isTimed = isTimed
    }

    public init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        try self.init(
            purpose: values.decode(Purpose.self, forKey: .purpose), area: values.decode([Coordinate].self, forKey: .area),
            height: values.decode(Double.self, forKey: .height), frontOverlap: values.decode(Double.self, forKey: .frontOverlap),
            sideOverlap: values.decode(Double.self, forKey: .sideOverlap), bearing: values.decodeIfPresent(Double.self, forKey: .bearing),
            lens: values.decodeIfPresent(Lens.ID.self, forKey: .lens),
            // Plans saved before there was a choice have a waypoint for every photo.
            isTimed: values.decodeIfPresent(Bool.self, forKey: .isTimed) ?? false)
    }
}

/// Rings around a house, tank or statue, with the camera on the middle of it. All of them sit
/// the same distance from there, so walls and roof get the same detail, apart from rings that
/// are spread wider to take in the surroundings.
public struct Orbit: Sendable, Codable, Equatable {
    public struct Ring: Sendable, Codable, Equatable {
        /// Camera tilt: -90 is straight down, 0 is level. The steeper it is, the higher the ring.
        public var tilt: Double
        /// How many times further out than the other rings.
        public var spread: Double

        public init(tilt: Double, spread: Double = 1) {
            self.tilt = tilt
            self.spread = spread
        }
    }

    public var centre: Coordinate
    /// From the middle of the subject to its edge, in metres.
    public var size: Double
    /// Top of the subject, above the ground at its centre.
    public var height: Double
    public var rings: [Ring]
    /// What one pixel covers on the subject, in metres. The lens turns this into a distance.
    public var detail: Double
    /// Photos around each ring. Unused for video.
    public var photosPerRing: Int
    public var lens: Lens.ID
    public var capture: Capture

    public init(centre: Coordinate, size: Double = 10, height: Double = 7,
                rings: [Ring] = [.init(tilt: -10), .init(tilt: -30), .init(tilt: -50), .init(tilt: -75), .init(tilt: -40, spread: 2.2)],
                detail: Double = 0.009, photosPerRing: Int = 45, lens: Lens.ID, capture: Capture = .photos) {
        self.centre = centre
        self.size = size
        self.height = height
        self.rings = rings
        self.detail = detail
        self.photosPerRing = photosPerRing
        self.lens = lens
        self.capture = capture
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
