import Foundation

/// What the pilot asked for. This is the saved document; everything else is derived from it.
public struct FlightPlan: Sendable, Codable, Equatable {
    public var name: String
    public var aircraftID: Aircraft.ID
    public var megapixels: Int
    public var takeOff: Coordinate
    public var route: Route
    public var limits: Limits
    /// Zones the pilot has approval for, or has checked will be open.
    public var approvals: [Zone.ID] = []
    /// What the pilot changed about power lines, and ones they added.
    var wires = WireEdits()
    /// Trees and buildings the pilot put on the map.
    public var things: [Thing] = []

    public init(name: String, aircraftID: Aircraft.ID, megapixels: Int, takeOff: Coordinate, route: Route,
                limits: Limits = Limits()) {
        self.name = name
        self.aircraftID = aircraftID
        self.megapixels = megapixels
        self.takeOff = takeOff
        self.route = route
        self.limits = limits
    }

    public init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        try self.init(
            name: values.decode(String.self, forKey: .name), aircraftID: values.decode(Aircraft.ID.self, forKey: .aircraftID),
            megapixels: values.decode(Int.self, forKey: .megapixels), takeOff: values.decode(Coordinate.self, forKey: .takeOff),
            route: values.decode(Route.self, forKey: .route), limits: values.decode(Limits.self, forKey: .limits))
        // Plans saved before zones were checked have none.
        approvals = try values.decodeIfPresent([Zone.ID].self, forKey: .approvals) ?? []
        wires = try values.decodeIfPresent(WireEdits.self, forKey: .wires) ?? WireEdits()
        things = try values.decodeIfPresent([Thing].self, forKey: .things) ?? []
    }

    func camera() throws(PlanError) -> (Aircraft, Camera) {
        guard let aircraft = Aircraft.all.first(where: { $0.id == aircraftID }) else {
            throw .invalid("\(aircraftID) is not a drone Groundline knows")
        }
        var id = route.subject?.lens ?? aircraft.wide.id
        switch route {
        case .survey(let survey): id = survey.lens ?? id
        case .points(let route): id = route.lens ?? id
        case .paths(let route): id = route.lens
        case .orbit, .tower, .facade: break
        }
        guard let lens = aircraft.lenses.first(where: { $0.id == id }) else {
            throw .invalid("\(aircraft.name) has no \(id) mm lens")
        }
        if let capture = route.capture {
            return (aircraft, capture == .video ? Camera(filming: lens) : Camera(lens, lens.photoModes[0], isTimed: capture == .timed))
        }
        guard let mode = lens.photoModes.first(where: { $0.megapixels == megapixels }) else {
            throw .invalid("The \(id) mm lens on \(aircraft.name) does not take \(megapixels) MP photos")
        }
        let isTimed = if case .survey(let survey) = route { survey.isTimed } else { false }
        return (aircraft, Camera(lens, mode, isTimed: isTimed))
    }

    /// What one pixel covers on a surface facing the camera, in metres. Nil when the drone
    /// does not have the plan's lens or photo size.
    public func pixel(from distance: Double) -> Double? { (try? camera())?.1.pixel(from: distance) }

    /// Tangents of half of what the camera sees from side to side, and from bottom to top.
    public var view: (across: Double, along: Double)? { (try? camera()).map { ($0.1.across, $0.1.along) } }

    /// Places that need ground heights around them.
    public var places: [Coordinate] {
        switch route {
        case .survey(let survey): return survey.area
        case .points(let route): return route.stops.map(\.place)
        case .paths(let route): return route.paths.flatMap { path in path.spots.indices.map(path.place(of:)) }
        case .orbit(let orbit): return places(around: orbit.centre)
        case .tower(let tower): return places(around: tower.centre)
        case .facade(let facade):
            let out = passes.map(\.out).max() ?? 0
            return [facade.left, facade.right, facade.place(along: -out, out: out), facade.place(along: facade.length + out, out: out)]
        }
    }

    private func places(around centre: Coordinate) -> [Coordinate] {
        let frame = LocalFrame(origin: centre), out = passes.map(\.out).max() ?? 0
        return [0, 90, 180, 270].map { frame.coordinate(Point(0, out).rotated(clockwise: $0)) }
    }

    /// Limits away from the passes around a subject. The trips there and back, and Return to
    /// Home, also have to clear the subject, which the ground data does not have.
    public var tripLimits: Limits {
        guard let subject = route.subject else { return limits }
        return Limits(ceiling: limits.ceiling, clearance: max(limits.clearance, subject.height + 10))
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

    /// The same for a pass. Passes are close to the subject, so they go under the clearance;
    /// the pilot has to look for trees, buildings and wires there.
    public func passHeights(over source: ElevationSource) -> ClosedRange<Double> {
        let low = source.passClearance + Site.tolerance
        return low...max(low, ceiling - source.margin - Site.tolerance)
    }

    /// The lowest a leg may get above the ground.
    public func lowest(from a: Waypoint, to b: Waypoint, over source: ElevationSource) -> Double {
        if a.isClose || b.isClose { return CloseUps.overGround }
        if a.isJoin || b.isJoin { return source.passClearance }
        if a.pass != nil, b.pass != nil { return source.passClearance }
        // Straight down beside a pass's first point, or up from its last.
        guard a.pass != nil || b.pass != nil else { return clearance }
        let frame = LocalFrame(origin: a.place)
        return frame.point(b.place).length < Site.beside + 0.5 ? source.passClearance : clearance
    }
}

public enum Route: Sendable, Codable, Equatable {
    case survey(Survey)
    case orbit(Orbit)
    case tower(Tower)
    case facade(Facade)
    case points(PointRoute)
    case paths(PathRoute)

    /// What the route goes close around, when it does.
    public var subject: (any Subject)? {
        get {
            switch self {
            case .orbit(let orbit): orbit
            case .tower(let tower): tower
            case .facade(let facade): facade
            case .survey, .points, .paths: nil
            }
        }
        set {
            switch newValue {
            case let orbit as Orbit: self = .orbit(orbit)
            case let tower as Tower: self = .tower(tower)
            case let facade as Facade: self = .facade(facade)
            default: break
            }
        }
    }

    /// How the whole flight is recorded. Nil for surveys and points, whose photos are planned one at a time.
    public var capture: Capture? { if case .paths(let route) = self { route.capture } else { subject?.capture } }
}

/// One thing flown close around in level passes, with the camera on it the whole way.
public protocol Subject: Sendable {
    /// Its top, above the ground at its middle.
    var height: Double { get set }
    /// What one pixel covers on it, in metres. The lens turns this into a distance.
    var detail: Double { get set }
    var lens: Lens.ID { get set }
    var capture: Capture { get set }
    /// The closest the camera may get to what it looks at, in metres.
    var nearest: Double { get }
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

/// Parallel lines over an area, or along a road.
public struct Survey: Sendable, Codable, Equatable {
    public enum Purpose: String, Sendable, Codable, CaseIterable {
        /// One set of lines, camera straight down.
        case map
        /// Two sets of lines at right angles, camera tilted to see walls and banks.
        case model
        /// Lines that follow a road, creek or fence, camera straight down.
        case road

        public var sideOverlap: Double {
            switch self {
            case .map: 0.7
            case .model: 0.75
            case .road: 0.6
            }
        }
    }

    /// Two more lines over a map, at right angles, with the camera tilted. Photos that all look
    /// straight down can bend flat ground into a dome.
    public struct Cross: Sendable, Codable, Equatable {
        /// Where the pilot moved it. Nil is the middle of the area; `Survey.crossing` works that out.
        public var middle: Coordinate?

        public init(middle: Coordinate? = nil) { self.middle = middle }
    }

    public var purpose: Purpose
    /// The corners of the area, or the points along the middle of a road.
    public var area: [Coordinate]
    /// How wide a road is, in metres. The others go by their corners.
    public var width: Double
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
    /// Only a map flies it. Every photo for a model is tilted already.
    public var cross: Cross?

    /// Camera tilt: -90 is straight down.
    public var tilt: Double { purpose == .model ? -65 : -90 }
    /// Studies that added tilted photos to straight-down ones did best 20 to 35 degrees off straight down.
    public static let crossTilt = -60.0

    public init(purpose: Purpose, area: [Coordinate], width: Double = 12, height: Double, frontOverlap: Double = 0.8,
                sideOverlap: Double? = nil, bearing: Double? = nil, lens: Lens.ID? = nil, isTimed: Bool = false, cross: Cross? = Cross()) {
        self.purpose = purpose
        self.area = area
        self.width = width
        self.height = height
        self.frontOverlap = frontOverlap
        self.sideOverlap = sideOverlap ?? purpose.sideOverlap
        self.bearing = bearing
        self.lens = lens
        self.isTimed = isTimed
        self.cross = cross
    }

    public init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        let purpose = try values.decode(Purpose.self, forKey: .purpose)
        try self.init(
            purpose: purpose, area: values.decode([Coordinate].self, forKey: .area),
            width: values.decodeIfPresent(Double.self, forKey: .width) ?? 12,
            height: values.decode(Double.self, forKey: .height), frontOverlap: values.decode(Double.self, forKey: .frontOverlap),
            sideOverlap: values.decode(Double.self, forKey: .sideOverlap), bearing: values.decodeIfPresent(Double.self, forKey: .bearing),
            lens: values.decodeIfPresent(Lens.ID.self, forKey: .lens),
            // Plans saved before there was a choice have a waypoint for every photo.
            isTimed: values.decodeIfPresent(Bool.self, forKey: .isTimed) ?? false,
            // A map saved without a cross stays that way. One first made from a saved model is new.
            cross: values.decodeIfPresent(Cross.self, forKey: .cross) ?? (purpose == .map ? nil : Cross()))
    }
}

/// Rings around a house, tank or statue, with the camera on the middle of it. All of them sit
/// the same distance from there, so walls and roof get the same detail, apart from rings that
/// are spread wider to take in the surroundings, or that the pilot put somewhere else.
public struct Orbit: Subject, Codable, Equatable {
    public struct Ring: Sendable, Codable, Equatable {
        /// Camera tilt: -90 is straight down, 0 is level. The steeper it is, the higher the ring.
        public var tilt: Double
        /// How many times further out than the other rings.
        public var spread: Double
        /// Where the pilot put it, whatever the other two say.
        public internal(set) var place: Place?

        public init(tilt: Double, spread: Double = 1) {
            self.tilt = tilt
            self.spread = spread
        }
    }

    /// Metres from the middle, and above the ground there.
    public struct Place: Sendable, Codable, Equatable {
        public var out: Double
        public var up: Double

        public init(out: Double, up: Double) {
            self.out = out
            self.up = up
        }
    }

    public var centre: Coordinate
    /// From the middle of the subject to its edge, in metres.
    public var size: Double
    public var height: Double
    public var rings: [Ring]
    /// `setDetail` takes the rings the pilot put somewhere along.
    public var detail: Double
    /// Photos around each ring. Unused for video.
    public var photosPerRing: Int
    public var lens: Lens.ID
    public var capture: Capture
    /// Flown after the rings.
    public var closeUps: CloseUps?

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

/// Level rings up a mast, chimney or silo, all with one camera tilt, and one more that looks
/// down on its top.
public struct Tower: Subject, Codable, Equatable {
    public var centre: Coordinate
    /// From the middle to the outside, in metres.
    public var size: Double
    public var height: Double
    /// The lowest a ring may be, above the ground at the centre.
    public var lowest: Double
    public var detail: Double
    /// Camera tilt: -90 is straight down, 0 is level.
    public var tilt: Double
    public var photosPerRing: Int
    /// How much of a photo the ring above sees again.
    public var overlap: Double
    public var hasTopRing: Bool
    public var lens: Lens.ID
    public var capture: Capture

    public init(centre: Coordinate, size: Double = 2, height: Double = 35, lowest: Double = 8, detail: Double = 0.005,
                tilt: Double = -30, photosPerRing: Int = 45, overlap: Double = 0.6, hasTopRing: Bool = true,
                lens: Lens.ID, capture: Capture = .photos) {
        self.centre = centre
        self.size = size
        self.height = height
        self.lowest = lowest
        self.detail = detail
        self.tilt = tilt
        self.photosPerRing = photosPerRing
        self.overlap = overlap
        self.hasTopRing = hasTopRing
        self.lens = lens
        self.capture = capture
    }
}

/// Level rows past one side of a building, a cliff or a bank.
public struct Facade: Subject, Codable, Equatable {
    /// Where the camera points. Each gets rows of its own.
    public enum Look: String, Sendable, Codable, CaseIterable {
        case straight
        case down
        case left
        case right
    }

    /// The wall's two ends as the drone sees them, so swapping them puts it on the other side.
    public var left: Coordinate
    public var right: Coordinate
    public var height: Double
    /// The lowest a row may be, above the ground at the middle of the wall.
    public var lowest: Double
    public var detail: Double
    public var looks: [Look]
    /// Camera tilt of the rows that look down.
    public var downTilt: Double
    /// How much of a photo the next one along the row sees again.
    public var overlapAlong: Double
    /// How much of a photo the row above sees again.
    public var overlapBetween: Double
    public var lens: Lens.ID
    public var capture: Capture

    public init(left: Coordinate, right: Coordinate, height: Double = 14, lowest: Double = 8, detail: Double = 0.005,
                looks: [Look] = [.straight, .down], downTilt: Double = -20, overlapAlong: Double = 0.8,
                overlapBetween: Double = 0.8, lens: Lens.ID, capture: Capture = .photos) {
        self.left = left
        self.right = right
        self.height = height
        self.lowest = lowest
        self.detail = detail
        self.looks = looks
        self.downTilt = downTilt
        self.overlapAlong = overlapAlong
        self.overlapBetween = overlapBetween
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
    /// Nil is the drone's widest.
    public var lens: Lens.ID?

    public init(stops: [Stop], followsGround: Bool = true, overlap: Double? = nil, lens: Lens.ID? = nil) {
        self.stops = stops
        self.followsGround = followsGround
        self.overlap = overlap
        self.lens = lens
    }
}

public enum Facing: Sendable, Codable, Equatable {
    case path
    case bearing(Double)
    /// Turns the drone and camera to a place. The height is above take-off.
    case place(Coordinate, height: Double)
}
