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
        case tower = "Tower"
        case facade = "Facade"
    }

    /// Something that can be dragged on the map.
    enum Handle: Equatable {
        case takeOff
        case corner(Int)
        /// The middle of the side after this corner. Dragging it makes a new corner.
        case side(Int)
        case stop(Int)
        /// Where a map's cross meets.
        case crossing
        /// The middle of a subject with rings around it, and an orbit's edge.
        case centre
        case edge
        /// The ends of a wall as the drone sees them, and all of it.
        case left
        case right
        case wall
        /// A tower's rings or a facade's rows, which move in and out together.
        case passes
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
    /// The selected corner, stop, ring or row.
    var selection: Int?
    /// Metres along the flight, under the pointer or where Play has got to.
    var cursor: Double?
    private(set) var isPlaying = false

    @ObservationIgnored var onCommit: (FlightPlan) -> Void = { _ in }
    @ObservationIgnored private var lastSurvey: Survey?
    @ObservationIgnored private var lastPoints: PointRoute?
    /// The last orbit, tower and facade.
    @ObservationIgnored private var lastSubjects: [Mode: Route] = [:]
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
        case .tower: .tower
        case .facade: .facade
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
        if mode != old { selection = new?.firstSelection }
        fitSelection()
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
        fitSelection()
        cursor = nil
        update()
    }

    /// Rings and rows come and go as a subject's settings change, and one is always selected.
    private func fitSelection() {
        guard let plan, let selection, selection >= plan.handleCount else { return }
        self.selection = plan.route.subject == nil ? nil : max(plan.handleCount - 1, 0)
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
        case .orbit, .tower, .facade: lastSubjects[mode!] = plan.route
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
                selection = plan.firstSelection
            case .points:
                let survey = lastSurvey
                plan.route = .points(lastPoints ?? PointRoute(stops: (survey?.area ?? Self.area(around: plan)).map {
                    .init(place: $0, height: .aboveGround(survey?.height ?? 60))
                }))
                Self.fitCamera(&plan)
                selection = plan.handleCount > 0 ? 0 : nil
            case .orbit, .tower, .facade:
                plan.route = lastSubjects[new] ?? Self.subject(new, for: plan, lowest: max(8, lowests.lowerBound))
                Self.fitCamera(&plan)
                selection = plan.firstSelection
            }
        }
        commit()
    }

    /// Something to start from in the middle of what the plan covers.
    private static func subject(_ mode: Mode, for plan: FlightPlan, lowest: Double) -> Route {
        let centre = middle(of: plan)
        guard mode == .facade else {
            return mode == .tower ? .tower(Tower(centre: centre, lowest: lowest, lens: 24)) : .orbit(Orbit(centre: centre, lens: 24))
        }
        // A wall that faces take-off.
        let frame = LocalFrame(origin: centre), home = frame.point(plan.takeOff), away = hypot(home.x, home.y)
        let side = away > 1 ? Point(home.y / away * 18, -home.x / away * 18) : Point(-18, 0)
        return .facade(Facade(left: frame.coordinate(side), right: frame.coordinate(Point(-side.x, -side.y)),
                               lowest: lowest, lens: 24))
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
        case .orbit, .tower, .facade:
            guard var subject = plan.route.subject else { break }
            subject.lens = closest(subject.lens).id
            plan.route.subject = subject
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
            case (.crossing, .survey(var survey)):
                survey.cross = .init(middle: place)
                survey.cross = .init(middle: survey.crossing)  // Pulled past the edge, it stays inside.
                plan.route = .survey(survey)
            case (.stop(let i), .points(var route)):
                route.stops[i].place = place
                plan.route = .points(route)
            case (.centre, .orbit(var orbit)):
                orbit.centre = place
                plan.route = .orbit(orbit)
            case (.edge, .orbit(var orbit)):
                orbit.size = min(max(place.distance(from: orbit.centre).rounded(), 3), 30)
                plan.route = .orbit(orbit)
            case (.centre, .tower(var tower)):
                tower.centre = place
                plan.route = .tower(tower)
            case (.passes, .tower(let tower)):
                Self.setReach(place.distance(from: tower.centre) - tower.size, in: &plan)
            case (.left, .facade(var facade)):
                facade.left = Self.end(place, from: facade.right) ?? facade.left
                plan.route = .facade(facade)
            case (.right, .facade(var facade)):
                facade.right = Self.end(place, from: facade.left) ?? facade.right
                plan.route = .facade(facade)
            case (.wall, .facade(var facade)):
                let old = LocalFrame(origin: facade.place(along: facade.length / 2, out: 0)), new = LocalFrame(origin: place)
                (facade.left, facade.right) = (new.coordinate(old.point(facade.left)), new.coordinate(old.point(facade.right)))
                plan.route = .facade(facade)
            case (.passes, .facade(var facade)):
                let out = facade.position(of: place).out
                // Pulled through the wall, the rows are on its other side.
                if out < 0 { (facade.left, facade.right) = (facade.right, facade.left) }
                plan.route = .facade(facade)
                Self.setReach(abs(out), in: &plan)
            default: break
            }
        }
        // The cross can be on another battery than the one shown.
        if handle == .crossing, let flights = mission?.flights, flights.indices.contains(flight), flights[flight].photosOnCross == 0,
           let first = flights.firstIndex(where: { $0.photosOnCross > 0 }) { flight = first }
        return result
    }

    /// Where a wall's end lands: up to 150 m from the other, and nowhere closer than 4 m.
    private static func end(_ place: Coordinate, from other: Coordinate) -> Coordinate? {
        let frame = LocalFrame(origin: other), point = frame.point(place), length = hypot(point.x, point.y)
        guard length >= 4 else { return nil }
        let share = min(1, 150 / length)
        return frame.coordinate(Point(point.x * share, point.y * share))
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
        case .tower, .facade: false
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
            case .tower, .facade: break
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
        case .tower(let tower): (handle, place) = (.centre, tower.centre)
        case .facade(let facade): (handle, place) = (.wall, facade.place(along: facade.length / 2, out: 0))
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

    // MARK: Subjects

    /// Detail that can be asked for: what the limits allow a survey, or from as close as the
    /// drone may get to a subject.
    var details: ClosedRange<Double> {
        guard let plan, let pixel = plan.pixel(from: 1) else { return 0.004...0.03 }
        guard let subject = plan.route.subject else { return pixel * heights.lowerBound...pixel * heights.upperBound }
        return Self.details(of: subject, pixel)
    }

    private static func details(of subject: any Subject, _ pixel: Double) -> ClosedRange<Double> {
        let range = subject is Orbit ? 0.004...0.03 : 0.002...0.02
        return max(range.lowerBound, pixel * subject.nearest)...range.upperBound
    }

    /// The rings or rows around the subject.
    var passes: [PassShape] { plan?.passes ?? [] }

    /// Whether the camera's tilt can be set by pulling a ring or row.
    func canTilt(_ index: Int) -> Bool { passes.indices.contains(index) && passes[index].kind != .top && passes[index].kind.look ?? .down == .down }

    /// Tilts the camera, which moves the ring or row up or down. A tower's rings and a facade's rows share one tilt.
    func setTilt(_ tilt: Double, ofPass index: Int) {
        let tilt = tilt.rounded()
        change(Orbit.self) { if $0.rings.indices.contains(index) { $0.rings[index].tilt = min(max(tilt, -85), -5) } }
        change(Tower.self) { $0.tilt = min(max(tilt, -60), 0) }
        change(Facade.self) { $0.downTilt = min(max(tilt, -45), -5) }
    }

    /// Moves a tower's rings or a facade's rows this far from the outside of it.
    func setReach(_ reach: Double) { change { Self.setReach(reach, in: &$0) } }

    private static func setReach(_ reach: Double, in plan: inout FlightPlan) {
        guard var subject = plan.route.subject, let pixel = plan.pixel(from: 1) else { return }
        let tilt = (subject as? Tower)?.tilt ?? 0, details = details(of: subject, pixel)
        subject.detail = min(max((pixel * reach / cos(tilt * .pi / 180) * 10_000).rounded() / 10_000, details.lowerBound), details.upperBound)
        plan.route.subject = subject
    }

    /// The lowest a tower's rings or a facade's rows may be set to, up to the top.
    var lowests: ClosedRange<Double> {
        let low = (plan?.limits ?? Limits()).passHeights(over: ground?.source ?? .lidar5m).lowerBound
        return low...max(low, plan?.route.subject?.height ?? low)
    }

    func setLowest(_ height: Double) {
        let lowest = min(max(height.rounded(), lowests.lowerBound), lowests.upperBound)
        change(Tower.self) { $0.lowest = lowest }
        change(Facade.self) { $0.lowest = lowest }
    }

    /// Whether a ring over the top of the tower fits under the ceiling.
    var hasRoomForTopRing: Bool {
        guard var plan, case .tower(var tower) = plan.route else { return false }
        tower.hasTopRing = true
        plan.route = .tower(tower)
        return plan.passes.contains { $0.kind == .top }
    }

    /// Turns a facade's rows in one direction on or off. The last one stays.
    func setLook(_ look: Facade.Look, _ isOn: Bool) {
        change(Facade.self) { facade in
            let looks = Facade.Look.allCases.filter { $0 == look ? isOn : facade.looks.contains($0) }
            if !looks.isEmpty { facade.looks = looks }
        }
        selection = passes.firstIndex { $0.kind == .row(look) } ?? 0
    }

    /// Moves one of an orbit's wide rings by itself, and the others together.
    func setDistance(_ distance: Double, ofRing index: Int) {
        guard passes.indices.contains(index) else { return }
        let ring = passes[index], details = details
        change(Orbit.self) { orbit in
            if orbit.rings[index].spread > 1 {
                orbit.rings[index].spread = min(max(orbit.rings[index].spread * distance / ring.distance, 1.2), 4)
            } else {
                orbit.detail = min(max((ring.pixel * distance / ring.distance * 10_000).rounded() / 10_000, details.lowerBound), details.upperBound)
            }
        }
    }

    /// Fills the widest gap between the tilts there are.
    func addRing() {
        change(Orbit.self) { orbit in
            let tilts = ([-85, -5] + orbit.rings.filter { $0.spread == 1 }.map(\.tilt)).sorted()
            guard let gap = zip(tilts, tilts.dropFirst()).max(by: { $0.1 - $0.0 < $1.1 - $1.0 }) else { return }
            let new = Orbit.Ring(tilt: ((gap.0 + gap.1) / 2).rounded())
            let index = orbit.rings.firstIndex { $0.spread > 1 || $0.tilt < new.tilt } ?? orbit.rings.count
            orbit.rings.insert(new, at: index)
            selection = index
        }
        commit()
    }

    func changeSubject(_ edit: (inout any Subject) -> Void) {
        change { plan in
            guard var subject = plan.route.subject else { return }
            edit(&subject)
            plan.route.subject = subject
        }
    }

    /// Does nothing when the plan's subject is of another kind.
    func change<Kind: Subject>(_ kind: Kind.Type, _ edit: (inout Kind) -> Void) {
        changeSubject { subject in
            guard var known = subject as? Kind else { return }
            edit(&known)
            subject = known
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
            case .orbit, .tower, .facade: break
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
    /// How many corners, stops, rings or rows there are to select.
    var handleCount: Int {
        switch route {
        case .survey(let survey): survey.area.count
        case .points(let route): route.stops.count
        case .orbit(let orbit): orbit.rings.count
        case .tower, .facade: passes.count
        }
    }

    /// What a route opens with selected: one from the middle of a tower or facade shows the most.
    var firstSelection: Int? {
        switch route {
        case .survey, .points: nil
        case .orbit: 0
        case .tower, .facade: handleCount / 2
        }
    }
}

extension PassShape.Kind {
    var look: Facade.Look? { if case .row(let look) = self { look } else { nil } }
}

private extension Coordinate {
    /// In metres.
    func distance(from other: Coordinate) -> Double {
        let point = LocalFrame(origin: other).point(self)
        return hypot(point.x, point.y)
    }
}

extension Route {
    /// What the pilot sees the drone fly one of after another.
    var passName: String {
        switch self {
        case .survey: "line"
        case .orbit, .tower: "ring"
        case .facade: "row"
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
