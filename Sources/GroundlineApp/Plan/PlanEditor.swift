import FlightCore
import MapKit
import Observation

/// The plan being edited and everything worked out from it. Changes show at once; `commit`
/// hands them to the document, which makes one undo step of them.
@MainActor @Observable
final class PlanEditor {
    enum Mode: String, CaseIterable {
        case map = "Map"
        case model = "3D Model"
        case points = "Points"
        case orbit = "Orbit"
    }

    /// Something that can be dragged on the map.
    enum Handle: Equatable {
        case takeOff
        case corner(Int)
        /// The middle of the side after this corner. Dragging it makes a new corner.
        case side(Int)
        case stop(Int)
        /// The middle of an orbit's subject, and its edge.
        case centre
        case edge
    }

    private(set) var plan: FlightPlan?
    private(set) var ground: ElevationGrid?
    private(set) var mission: Mission?
    private(set) var paths: [FlightPath] = []
    /// Why there is no mission.
    private(set) var problem: String?
    private(set) var isLoadingGround = false
    private(set) var groundFailed = false

    /// Which flight the profile shows.
    var flight = 0
    /// The selected corner, stop or ring.
    var selection: Int?
    /// Metres along the flight, under the pointer or where Play has got to.
    var cursor: Double?
    private(set) var isPlaying = false

    @ObservationIgnored var onCommit: (FlightPlan) -> Void = { _ in }
    @ObservationIgnored private var lastSurvey: Survey?
    @ObservationIgnored private var lastPoints: PointRoute?
    @ObservationIgnored private var lastOrbit: Orbit?
    /// The detail asked for when the limits last gave a survey a different one.
    @ObservationIgnored private var missed: (wanted: Double, got: Double)?
    /// The plan `mission` was worked out from.
    private var planned: FlightPlan?
    @ObservationIgnored private var wanted: (FlightPlan, ElevationGrid)?
    @ObservationIgnored private var isPlanning = false
    @ObservationIgnored private var loading: Task<Void, Never>?
    @ObservationIgnored private var loadedPlaces: [Coordinate] = []
    @ObservationIgnored private var player: Task<Void, Never>?

    var mode: Mode? {
        switch plan?.route {
        case .survey(let survey): survey.purpose == .map ? .map : .model
        case .points: .points
        case .orbit: .orbit
        case nil: nil
        }
    }

    var path: FlightPath? { paths.isEmpty ? nil : paths[min(flight, paths.count - 1)] }

    /// Worked out from the plan as it is now, over its own ground, with nothing blocking.
    var isReady: Bool { mission?.isReady == true && planned == plan && !isLoadingGround && !groundFailed }

    /// Heights a flight can hold here.
    var heights: ClosedRange<Double> { (plan?.limits ?? Limits()).heights(over: ground?.source ?? .lidar5m) }

    // MARK: Documents

    /// Shows the document's plan: on opening, and after undo or redo.
    func show(_ new: FlightPlan?) {
        guard new != plan else { return }
        let old = mode
        plan = new
        if mode != old { selection = mode == .orbit ? 0 : nil }
        if let count = new?.handleCount, let selection, selection >= count { self.selection = nil }
        update()
        loadGroundIfNeeded()
    }

    func start(at centre: CLLocationCoordinate2D, size: Double, aircraft: Aircraft) {
        guard let middle = try? Coordinate(latitude: centre.latitude, longitude: centre.longitude) else { return }
        let frame = LocalFrame(origin: middle), half = min(max(size / 5, 30), 150)
        plan = FlightPlan(
            name: "Groundline plan", aircraftID: aircraft.id, megapixels: aircraft.wide.photoModes[0].megapixels,
            takeOff: frame.coordinate(Point(0, -half * 1.25)),
            route: .survey(Survey(purpose: .map, area: Self.square(half, in: frame), height: 60)))
        commit()
    }

    func change(_ edit: (inout FlightPlan) -> Void) {
        guard var new = plan else { return }
        edit(&new)
        guard new != plan else { return }
        plan = new
        cursor = nil
        update()
    }

    func commit() {
        guard let plan else { return }
        onCommit(plan)
        loadGroundIfNeeded()
    }

    // MARK: Editing

    func setMode(_ new: Mode) {
        guard let plan, new != mode else { return }
        switch plan.route {
        case .survey(let survey): lastSurvey = survey
        case .points(let route): lastPoints = route
        case .orbit(let orbit): lastOrbit = orbit
        }
        stop()
        flight = 0
        change { plan in
            switch new {
            case .map, .model:
                let purpose = new == .map ? Survey.Purpose.map : .model
                let standard = Survey(purpose: purpose, area: lastSurvey?.area ?? Self.area(around: plan), height: 60)
                var survey = lastSurvey ?? standard
                if survey.purpose != purpose { survey.sideOverlap = standard.sideOverlap }
                survey.purpose = purpose
                plan.route = .survey(survey)
                Self.fitCamera(&plan)
                selection = nil
            case .points:
                let survey = lastSurvey
                plan.route = .points(lastPoints ?? PointRoute(stops: (survey?.area ?? Self.area(around: plan)).map {
                    .init(place: $0, height: .aboveGround(survey?.height ?? 60))
                }))
                Self.fitCamera(&plan)
                selection = plan.handleCount > 0 ? 0 : nil
            case .orbit:
                plan.route = .orbit(lastOrbit ?? Orbit(centre: Self.middle(of: plan), lens: 24))
                Self.fitCamera(&plan)
                selection = 0
            }
        }
        commit()
    }

    /// The drone, with the lens a survey uses.
    var camera: (aircraft: Aircraft, lens: Lens)? {
        guard let plan, let aircraft = Aircraft.all.first(where: { $0.id == plan.aircraftID }) else { return nil }
        if case .survey(let survey) = plan.route, let lens = aircraft.lenses.first(where: { $0.id == survey.lens }) { return (aircraft, lens) }
        return (aircraft, aircraft.wide)
    }

    func setAircraft(_ id: Aircraft.ID) { changeCamera { $0.aircraftID = id } }

    func setSurveyLens(_ lens: Lens.ID) {
        changeCamera { plan in
            guard case .survey(var survey) = plan.route else { return }
            survey.lens = lens
            plan.route = .survey(survey)
        }
    }

    /// Moves a survey to where one pixel still covers as much. The limits can rule that height
    /// out, so the detail is remembered: going back to the first lens goes back to its height.
    private func changeCamera(_ edit: (inout FlightPlan) -> Void) {
        var detail: Double?
        if case .survey(let survey) = plan?.route, let now = plan?.pixel(from: survey.height) {
            detail = missed.flatMap { abs($0.got - now) < 1e-9 ? $0.wanted : nil } ?? now
        }
        change { plan in
            edit(&plan)
            Self.fitCamera(&plan)
            guard let detail, case .survey(var survey) = plan.route, let height = Self.height(for: detail, in: plan, heights) else { return }
            survey.height = height
            plan.route = .survey(survey)
            missed = plan.pixel(from: height).map { (detail, $0) }
        }
    }

    /// Keeps the lens and the photo size where the drone has them, or picks the closest lens.
    private static func fitCamera(_ plan: inout FlightPlan) {
        guard let aircraft = Aircraft.all.first(where: { $0.id == plan.aircraftID }) else { return }
        func closest(_ lens: Lens.ID) -> Lens { aircraft.lenses.min { abs($0.id - lens) < abs($1.id - lens) } ?? aircraft.wide }
        var lens = aircraft.wide
        switch plan.route {
        case .survey(var survey):
            lens = survey.lens.map(closest) ?? lens
            survey.lens = lens == aircraft.wide ? nil : lens.id
            plan.route = .survey(survey)
        case .orbit(var orbit):
            orbit.lens = closest(orbit.lens).id
            plan.route = .orbit(orbit)
        case .points: break
        }
        if !lens.photoModes.contains(where: { $0.megapixels == plan.megapixels }) { plan.megapixels = lens.photoModes[0].megapixels }
    }

    private static func height(for detail: Double, in plan: FlightPlan, _ heights: ClosedRange<Double>) -> Double? {
        plan.pixel(from: 1).map { min(max((detail / $0 * 10).rounded() / 10, heights.lowerBound), heights.upperBound) }
    }

    /// Returns the handle to keep dragging: pulling on a side turns it into a corner.
    func move(_ handle: Handle, to place: Coordinate) -> Handle {
        var result = handle
        change { plan in
            switch (handle, plan.route) {
            case (.takeOff, _): plan.takeOff = place
            case (.corner(let i), .survey(var survey)):
                survey.area[i] = place
                plan.route = .survey(survey)
            case (.side(let i), .survey(var survey)):
                survey.area.insert(place, at: i + 1)
                plan.route = .survey(survey)
                result = .corner(i + 1)
                selection = i + 1
            case (.stop(let i), .points(var route)):
                route.stops[i].place = place
                plan.route = .points(route)
            case (.centre, .orbit(var orbit)):
                orbit.centre = place
                plan.route = .orbit(orbit)
            case (.edge, .orbit(var orbit)):
                let out = LocalFrame(origin: orbit.centre).point(place)
                orbit.size = min(max(hypot(out.x, out.y).rounded(), 3), 30)
                plan.route = .orbit(orbit)
            default: break
            }
        }
        return result
    }

    /// Adds a stop at the end, or between its neighbours when it lands on the flight line.
    func addStop(at place: Coordinate, along: Double?) {
        let before = along.map { along in path?.marks.filter { mark in
            if case .stop = mark.kind { mark.along < along } else { false }
        }.count ?? 0 }
        change { plan in
            guard case .points(var route) = plan.route else { return }
            var stop = selection.flatMap { route.stops.indices.contains($0) ? route.stops[$0] : nil }
                ?? .init(place: place, height: .aboveGround(60))
            stop.height = .aboveGround(selection.flatMap(stopHeight) ?? 60)
            stop.place = place
            let index = min(before ?? route.stops.count, route.stops.count)
            route.stops.insert(stop, at: index)
            plan.route = .points(route)
            selection = index
        }
        commit()
    }

    var canRemoveSelection: Bool {
        guard let selection, let plan, selection < plan.handleCount else { return false }
        return switch plan.route {
        case .survey(let survey): survey.area.count > 3
        case .orbit(let orbit): orbit.rings.count > 1
        case .points: true
        }
    }

    func removeSelection() {
        guard canRemoveSelection, let index = selection else { return }
        change { plan in
            switch plan.route {
            case .survey(var survey):
                survey.area.remove(at: index)
                plan.route = .survey(survey)
                selection = nil
            case .points(var route):
                route.stops.remove(at: index)
                plan.route = .points(route)
                selection = route.stops.isEmpty ? nil : min(index, route.stops.count - 1)
            case .orbit(var orbit):
                orbit.rings.remove(at: index)
                plan.route = .orbit(orbit)
                selection = min(index, orbit.rings.count - 1)
            }
        }
        commit()
    }

    func nudgeSelection(east: Double, north: Double) {
        guard let selection, let plan else { return }
        let handle: Handle, place: Coordinate
        switch plan.route {
        case .survey(let survey) where survey.area.indices.contains(selection): (handle, place) = (.corner(selection), survey.area[selection])
        case .points(let route) where route.stops.indices.contains(selection): (handle, place) = (.stop(selection), route.stops[selection].place)
        case .orbit(let orbit): (handle, place) = (.centre, orbit.centre)
        default: return
        }
        _ = move(handle, to: LocalFrame(origin: place).coordinate(Point(east, north)))
        commit()
    }

    func stopHeight(_ index: Int) -> Double? {
        guard case .points(let route) = plan?.route, route.stops.indices.contains(index) else { return nil }
        return switch route.stops[index].height {
        case .aboveGround(let height): height
        case .aboveTakeOff: path?.mark(forStop: index).map { $0.height - $0.ground }
        }
    }

    func setStopHeight(_ index: Int, _ height: Double) {
        changePoints { if $0.stops.indices.contains(index) { $0.stops[index].height = .aboveGround(clamped(height)) } }
    }

    func setSurveyHeight(_ height: Double) { changeSurvey { $0.height = clamped(height) } }

    func setSurveyDetail(_ detail: Double) {
        guard let height = plan.flatMap({ Self.height(for: detail, in: $0, heights) }) else { return }
        changeSurvey { $0.height = height }
    }

    func changeSurvey(_ edit: (inout Survey) -> Void) {
        change { plan in
            guard case .survey(var survey) = plan.route else { return }
            edit(&survey)
            plan.route = .survey(survey)
        }
    }

    func changePoints(_ edit: (inout PointRoute) -> Void) {
        change { plan in
            guard case .points(var route) = plan.route else { return }
            edit(&route)
            plan.route = .points(route)
        }
    }

    // MARK: Orbits

    /// Detail that can be asked for: what the limits allow a survey, or from as close as an
    /// orbit may get out to 3 cm per pixel.
    var details: ClosedRange<Double> {
        guard let plan, let pixel = plan.pixel(from: 1) else { return 0.004...0.03 }
        if case .orbit(let orbit) = plan.route { return max(0.004, pixel * orbit.nearest)...0.03 }
        return pixel * heights.lowerBound...pixel * heights.upperBound
    }

    var rings: [RingShape] { plan?.rings ?? [] }

    /// Tilts the camera, which moves the ring up or down.
    func setTilt(_ tilt: Double, ofRing index: Int) {
        changeOrbit { if $0.rings.indices.contains(index) { $0.rings[index].tilt = min(max(tilt.rounded(), -85), -5) } }
    }

    /// Moves a wide ring by itself, and the others together.
    func setDistance(_ distance: Double, ofRing index: Int) {
        guard rings.indices.contains(index) else { return }
        let ring = rings[index], details = details
        changeOrbit { orbit in
            if orbit.rings[index].spread > 1 {
                orbit.rings[index].spread = min(max(orbit.rings[index].spread * distance / ring.distance, 1.2), 4)
            } else {
                orbit.detail = min(max((ring.pixel * distance / ring.distance * 10_000).rounded() / 10_000, details.lowerBound), details.upperBound)
            }
        }
    }

    /// Fills the widest gap between the tilts there are.
    func addRing() {
        changeOrbit { orbit in
            let tilts = ([-85, -5] + orbit.rings.filter { $0.spread == 1 }.map(\.tilt)).sorted()
            guard let gap = zip(tilts, tilts.dropFirst()).max(by: { $0.1 - $0.0 < $1.1 - $1.0 }) else { return }
            let new = Orbit.Ring(tilt: ((gap.0 + gap.1) / 2).rounded())
            let index = orbit.rings.firstIndex { $0.spread > 1 || $0.tilt < new.tilt } ?? orbit.rings.count
            orbit.rings.insert(new, at: index)
            selection = index
        }
        commit()
    }

    func changeOrbit(_ edit: (inout Orbit) -> Void) {
        change { plan in
            guard case .orbit(var orbit) = plan.route else { return }
            edit(&orbit)
            plan.route = .orbit(orbit)
        }
    }

    // MARK: Limits

    /// Brings heights that no longer fit back inside the new limits.
    func setLimits(_ limits: Limits) {
        let heights = limits.heights(over: ground?.source ?? .lidar5m)
        func fitted(_ height: Double) -> Double { min(max(height, heights.lowerBound), heights.upperBound) }
        change { plan in
            plan.limits = limits
            switch plan.route {
            case .survey(var survey):
                survey.height = fitted(survey.height)
                plan.route = .survey(survey)
            case .points(var route):
                for index in route.stops.indices {
                    if case .aboveGround(let height) = route.stops[index].height { route.stops[index].height = .aboveGround(fitted(height)) }
                }
                plan.route = .points(route)
            case .orbit: break
            }
        }
        commit()
    }

    private func clamped(_ height: Double) -> Double { min(max(height.rounded(), heights.lowerBound), heights.upperBound) }

    // MARK: Play

    func play() {
        guard let length = path?.length else { return }
        isPlaying = true
        player = Task {
            let start = ContinuousClock.now, whole = Duration.seconds(9)
            while !Task.isCancelled {
                let t = (ContinuousClock.now - start) / whole
                guard t < 1 else { break }
                cursor = t * length
                try? await Task.sleep(for: .milliseconds(16))
            }
            if !Task.isCancelled { stop() }
        }
    }

    func stop() {
        player?.cancel()
        isPlaying = false
        cursor = nil
    }

    // MARK: Working it out

    /// Plans off the main thread. While one plan is being worked out only the newest of the
    /// others waits, so a drag never falls behind.
    private func update() {
        guard let plan, let ground else {
            (mission, planned, paths, problem) = (nil, nil, [], nil)
            return
        }
        wanted = (plan, ground)
        guard !isPlanning else { return }
        isPlanning = true
        Task {
            while let (plan, ground) = wanted {
                wanted = nil
                let result = await Task.detached(priority: .userInitiated) { () -> Result<(Mission, [FlightPath]), PlanError> in
                    do throws(PlanError) {
                        let mission = try Planner.mission(for: plan, over: ground)
                        return .success((mission, mission.flights.compactMap { FlightPath($0, plan: plan, ground: ground) }))
                    } catch { return .failure(error) }
                }.value
                guard self.ground != nil else { break }  // The ground went away while this was worked out.
                switch result {
                case .success(let (mission, paths)):
                    (self.mission, self.paths, planned, problem) = (mission, paths, plan, nil)
                    flight = min(flight, max(0, mission.flights.count - 1))
                case .failure(let error):
                    (mission, paths, planned, problem) = (nil, [], nil, error.localizedDescription)
                }
            }
            isPlanning = false
        }
    }

    func loadGroundIfNeeded() {
        guard let plan else { return }
        let places = [plan.takeOff] + plan.places
        // LiDAR is worth asking for again whenever the site changes: it may cover the new one.
        if let ground, places == loadedPlaces || ground.source == .lidar5m && places.allSatisfy({ ground.reaches(200, around: $0) }) {
            loading?.cancel()
            isLoadingGround = false
            groundFailed = false
            return
        }
        loading?.cancel()
        isLoadingGround = true
        groundFailed = false
        loading = Task {
            do {
                let grid = try await Elevation.grid(takeOff: plan.takeOff, places: plan.places)
                guard !Task.isCancelled else { return }
                ground = grid
                loadedPlaces = places
                isLoadingGround = false
                update()
            } catch {
                guard !Task.isCancelled else { return }
                isLoadingGround = false
                groundFailed = true
                (ground, loadedPlaces) = (nil, [])
                update()
                problem = error.localizedDescription
            }
        }
    }

    private static func square(_ half: Double, in frame: LocalFrame) -> [Coordinate] {
        [(-1, -1), (1, -1), (1, 1), (-1, 1)].map { frame.coordinate(Point($0.0 * half, $0.1 * half)) }
    }

    /// Somewhere to start mapping when the plan has no area yet.
    private static func area(around plan: FlightPlan) -> [Coordinate] {
        let frame = LocalFrame(origin: middle(of: plan)), points = plan.places.map(frame.point)
        return square(max(points.map(\.x).max() ?? 60, points.map(\.y).max() ?? 60, 30), in: frame)
    }

    /// The middle of what the plan covers, or the take-off point when that is nothing.
    private static func middle(of plan: FlightPlan) -> Coordinate {
        let frame = LocalFrame(origin: plan.takeOff), points = plan.places.map(frame.point)
        guard let left = points.map(\.x).min(), let right = points.map(\.x).max(),
              let bottom = points.map(\.y).min(), let top = points.map(\.y).max() else { return plan.takeOff }
        return frame.coordinate(Point((left + right) / 2, (bottom + top) / 2))
    }
}

extension FlightPlan {
    /// How many corners, stops or rings there are to select.
    var handleCount: Int {
        switch route {
        case .survey(let survey): survey.area.count
        case .points(let route): route.stops.count
        case .orbit(let orbit): orbit.rings.count
        }
    }
}

extension Route {
    /// What the pilot sees the drone fly one of after another.
    var passName: String {
        switch self {
        case .survey: "line"
        case .orbit: "ring"
        case .points: "leg"
        }
    }
}

private extension ElevationGrid {
    /// Whether there are heights this many metres out in every direction from a place.
    func reaches(_ metres: Double, around place: Coordinate) -> Bool {
        let frame = LocalFrame(origin: place)
        return [(-1.0, -1.0), (1, -1), (1, 1), (-1, 1)].allSatisfy {
            ground(at: frame.coordinate(Point($0.0 * metres, $0.1 * metres))) != nil
        }
    }
}
