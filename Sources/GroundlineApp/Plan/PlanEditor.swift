import FlightCore
import MapKit
import Observation

/// The plan being edited and everything worked out from it. Changes show at once; `commit`
/// hands them to the document, which makes one undo step of them.
@MainActor @Observable
final class PlanEditor {
    /// What is being captured, in the order the app offers it.
    enum Mode: String, CaseIterable {
        case map = "Land"
        case model = "Block"
        case road = "Road"
        case orbit = "House"
        case tower = "Tower"
        case facade = "Wall"
        case points = "Points"
        case paths = "Custom"
    }

    /// Something the pilot is putting on the map.
    enum Adding: Equatable {
        case tree, building, wire
        /// Paths.
        case round, wall, ring, points
    }

    /// Something that can be dragged on the map.
    enum Handle: Equatable {
        case takeOff
        case corner(Int)
        /// The middle of the side or the stretch of road after this corner. Dragging it makes a new corner.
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
        /// One of an orbit's rings, by itself.
        case ring(Int)
        /// A tree or building, and how wide it is. A building also has two ends.
        case thing(Thing.ID)
        case thingWidth(Thing.ID)
        case thingEnd(Thing.ID, Int)
        /// A pole of a power line the pilot drew.
        case pole(PowerLine.ID, Int)
        /// A path, between one of its points and the next.
        case path(Int, after: Int)
        /// A point of the selected path, and what the selected one looks at.
        case spot(Int)
        case aim
    }

    private(set) var plan: FlightPlan?
    private(set) var ground: ElevationGrid?
    private(set) var mission: Mission?
    private(set) var paths: [FlightPath] = []
    /// Why there is no mission.
    private(set) var problem: String?
    private(set) var isLoadingGround = false
    private(set) var groundFailed = false

    /// What would put right what is wrong with the plan, the best first. Nil until it has been worked out.
    private(set) var fixes: [Fix]?

    /// Nil until the zones here have been looked up.
    private(set) var zoneMap: ZoneMap?
    /// The ones that come down to where the drone flies.
    private(set) var zones: [Zone] = []
    private(set) var isLoadingZones = false
    /// Whether the pilot asked for a newer airspace map and there was none to be had.
    private(set) var couldNotUpdateZones = false

    /// Which flight is shown.
    private(set) var flight = 0
    /// The selected corner, stop, ring, row or path.
    var selection: Int?
    /// The selected point of the selected path.
    var spot = 0
    /// The selected power line, or the tree or building the pilot put there. Only one of them.
    private(set) var wire: PowerLine.ID?
    private(set) var thing: Thing.ID?
    /// What the pilot is adding, where they have clicked so far, and the buildings they have picked to go round.
    private(set) var adding: Adding?
    private(set) var clicks: [Coordinate] = []
    private(set) var picked: [Footprint] = []
    /// Every building the site's survey shows.
    private(set) var surveyed: [Footprint] = []
    /// How well the paths see the walls of the buildings they look at.
    private(set) var walls: [WallView] = []
    /// The bearing that is to the right in the side view of an orbit.
    private(set) var facing = 90.0
    /// Metres along the flight, under the pointer or where Play has got to.
    var cursor: Double?
    private(set) var isPlaying = false
    /// How much of a new flight has been drawn, from 0 to 1, to show which way the drone goes.
    private(set) var drawn = 1.0
    /// Where the take-off point is on its way to a better place.
    private(set) var glidingTakeOff: Coordinate?

    @ObservationIgnored var onCommit: (FlightPlan) -> Void = { _ in }
    /// Called when new ground heights or zones are in `saved`.
    @ObservationIgnored var onSite: () -> Void = {}
    @ObservationIgnored private var saved = SavedSite(ground: nil, zones: nil, sent: nil)
    @ObservationIgnored private static let airspace = AirspaceStore(file: .applicationSupportDirectory.appending(path: "Groundline/Airspace.json"))
    @ObservationIgnored private var zoning: Task<Void, Never>?
    /// Whether the zones came from this Mac's newest map, not just from the plan's file.
    @ObservationIgnored private var hasNewestZones = false
    /// Whether the last request for heights failed. A site that is still covered then does not wait for another.
    @ObservationIgnored private var isCutOff = false
    @ObservationIgnored private var lastSurvey: Survey?
    @ObservationIgnored private var lastRoad: Survey?
    @ObservationIgnored private var lastPoints: PointRoute?
    @ObservationIgnored private var lastPaths: PathRoute?
    /// The plan as it was when something was taken hold of, and where that was.
    @ObservationIgnored private var grab: (plan: FlightPlan, at: Coordinate)?
    /// Which survey `surveyed` is from.
    @ObservationIgnored private var surveyedSite: (origin: Coordinate, source: SiteModel.Source)?
    /// The last orbit, tower and facade.
    @ObservationIgnored private var lastSubjects: [Mode: Route] = [:]
    /// For turning them back on as they were.
    @ObservationIgnored private var lastCloseUps: CloseUps?
    /// The detail asked for when the limits last gave a survey a different one.
    @ObservationIgnored private var missed: (wanted: Double, got: Double)?
    /// The plan `mission` was worked out from.
    private var planned: FlightPlan?
    @ObservationIgnored private var wanted: (FlightPlan, ElevationGrid, ZoneMap?)?
    @ObservationIgnored private var isPlanning = false
    @ObservationIgnored private var loading: Task<Void, Never>?
    @ObservationIgnored private var loadedPlaces: [Coordinate] = []
    @ObservationIgnored private var player: Task<Void, Never>?
    @ObservationIgnored private var fixing: Task<Void, Never>?
    @ObservationIgnored private var animation: Task<Void, Never>?
    @ObservationIgnored private var turning: Task<Void, Never>?
    @ObservationIgnored private var isNew = false

    var mode: Mode? { plan?.mode }

    var path: FlightPath? { paths.isEmpty ? nil : paths[min(flight, paths.count - 1)] }

    /// Worked out from the plan as it is now, over its own ground, with nothing blocking.
    var isReady: Bool { canSend && planned == plan }
    /// The same, without waiting for a change made a moment ago.
    var canSend: Bool { mission?.isReady == true && !isLoadingGround && !groundFailed && !isLoadingZones }

    /// Heights a flight can hold here.
    var heights: ClosedRange<Double> { (plan?.limits ?? Limits()).heights(over: ground?.source ?? .lidar5m) }

    // MARK: Documents

    /// Shows the document's plan: on opening, and after undo or redo.
    func show(_ document: PlanDocument) {
        saved = document.site
        // Gone back to a version saved without them.
        if saved.ground == nil, let ground { keep(ground) }
        if saved.zones == nil, let zoneMap { keep(zoneMap) }
        let new = document.plan
        guard new != plan else { return }
        let old = mode
        plan = new
        if mode != old { selection = new?.firstSelection }
        fitSelection()
        update()
        loadGroundIfNeeded()
        loadZonesIfNeeded()
    }

    /// A first plan in the middle of what the map shows.
    func start(_ mode: Mode, at centre: CLLocationCoordinate2D, size: Double, aircraft: Aircraft, name: String?) {
        guard let middle = try? Coordinate(latitude: centre.latitude, longitude: centre.longitude) else { return }
        let isClose = [.orbit, .tower, .facade].contains(mode)
        let frame = LocalFrame(origin: middle), half = isClose ? 30 : min(max(size / 5, 30), 150)
        var plan = FlightPlan(
            name: name ?? FlightPlan.unnamed, aircraftID: aircraft.id, megapixels: aircraft.wide.photoModes[0].megapixels,
            takeOff: frame.coordinate(Point(0, -half * 1.25)),
            route: .survey(Survey(purpose: .map, area: Self.square(half, in: frame), height: 60)))
        plan.route = route(mode, for: plan)
        Self.fitCamera(&plan)
        self.plan = plan
        (selection, spot) = (plan.firstSelection, 0)
        isNew = true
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
        if let thing, plan?.things.contains(where: { $0.id == thing }) != true { self.thing = nil }
        if case .paths(let route) = plan?.route {
            let index = min(selection ?? 0, route.paths.count - 1)
            (selection, spot) = (index, min(spot, route.paths[index].spots.count - 1))
        }
        guard let plan, let selection, selection >= plan.handleCount else { return }
        self.selection = plan.route.subject == nil ? nil : max(plan.handleCount - 1, 0)
    }

    func commit() {
        guard let plan else { return }
        onCommit(plan)
        loadGroundIfNeeded()
        loadZonesIfNeeded()
    }

    // MARK: Editing

    func setMode(_ new: Mode) {
        guard let plan, new != mode else { return }
        switch plan.route {
        case .survey(let survey): if survey.purpose == .road { lastRoad = survey } else { lastSurvey = survey }
        case .points(let route): lastPoints = route
        case .orbit, .tower, .facade: lastSubjects[mode!] = plan.route
        case .paths(let route): lastPaths = route
        }
        let isFirst = new == .paths && lastPaths == nil
        stop()
        flight = 0
        turning?.cancel()
        facing = 90
        stopAdding()
        choose(thing: nil)
        change { plan in
            plan.route = route(new, for: plan)
            Self.fitCamera(&plan)
            (selection, spot) = (plan.firstSelection, 0)
        }
        isNew = true
        if isFirst { clear(path: nil) } else { commit() }
    }

    /// The last route of this kind, or something to start from.
    private func route(_ mode: Mode, for plan: FlightPlan) -> Route {
        switch mode {
        case .map, .model:
            let purpose = mode == .map ? Survey.Purpose.map : .model
            var survey = lastSurvey ?? Survey(purpose: purpose, area: Self.area(around: plan), height: 60)
            if survey.purpose != purpose { survey.sideOverlap = purpose.sideOverlap }
            survey.purpose = purpose
            return .survey(survey)
        case .road:
            return .survey(lastRoad ?? Survey(purpose: .road, area: Self.road(across: Self.area(around: plan)), height: 60))
        case .points:
            return .points(lastPoints ?? PointRoute(stops: (lastSurvey?.area ?? Self.area(around: plan)).map {
                .init(place: $0, height: .aboveGround(lastSurvey?.height ?? 60))
            }))
        case .paths: return .paths(lastPaths ?? newPaths(for: plan))
        case .orbit, .tower, .facade:
            return lastSubjects[mode] ?? Self.subject(mode, for: plan, lowest: max(8, lowests.lowerBound))
        }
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

    /// The drone, with the lens the plan uses.
    var camera: (aircraft: Aircraft, lens: Lens)? {
        guard let plan, let aircraft = Aircraft.all.first(where: { $0.id == plan.aircraftID }) else { return nil }
        let id: Lens.ID? = switch plan.route {
        case .survey(let survey): survey.lens
        case .points(let route): route.lens
        case .paths(let route): route.lens
        case .orbit, .tower, .facade: plan.route.subject?.lens
        }
        return (aircraft, aircraft.lenses.first { $0.id == id } ?? aircraft.wide)
    }

    func setAircraft(_ id: Aircraft.ID) { changeCamera { $0.aircraftID = id } }

    func setLens(_ lens: Lens.ID) {
        changeSubject { $0.lens = lens }
        changePoints { $0.lens = lens }
        changePaths { $0.lens = lens }
        changeCamera { plan in
            guard case .survey(var survey) = plan.route else { return }
            survey.lens = lens
            plan.route = .survey(survey)
        }
    }

    /// Nil for points, which each take one photo.
    var capture: Capture? {
        if case .survey(let survey) = plan?.route { return survey.isTimed ? .timed : .photos }
        return plan?.route.capture
    }

    func setCapture(_ capture: Capture) {
        changeSurvey { $0.isTimed = capture == .timed }
        changeSubject { $0.capture = capture }
        changePaths { $0.capture = capture }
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
        case .points(var route):
            lens = route.lens.map(closest) ?? lens
            route.lens = lens == aircraft.wide ? nil : lens.id
            plan.route = .points(route)
        case .paths(var route):
            route.lens = closest(route.lens).id
            plan.route = .paths(route)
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
            if moveByHand(handle, to: place, in: &plan) { return }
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
        // The cross can be on another flight than the one shown.
        if handle == .crossing { showFlight { $0.photosOnCross > 0 } }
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
        case .survey(let survey): survey.area.count > (survey.purpose == .road ? 2 : 3)
        case .orbit(let orbit): orbit.rings.count > 1
        case .tower, .facade: false
        case .paths(let route): route.paths[selection].spots.count > 2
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
            case .paths(var route):
                route.paths[index].remove(spot)
                plan.route = .paths(route)
            case .tower, .facade: break
            }
        }
        commit()
    }

    func nudgeSelection(east: Double, north: Double) {
        guard let selection, let plan else { return }
        let handle: Handle, place: Coordinate
        if let thing = selectedThing {
            take(at: thing.middle)
            _ = move(.thing(thing.id), to: LocalFrame(origin: thing.middle).coordinate(Point(east, north)))
            return commit()
        }
        switch plan.route {
        case .survey(let survey) where survey.area.indices.contains(selection): (handle, place) = (.corner(selection), survey.area[selection])
        case .points(let route) where route.stops.indices.contains(selection): (handle, place) = (.stop(selection), route.stops[selection].place)
        case .orbit(let orbit): (handle, place) = (.centre, orbit.centre)
        case .tower(let tower): (handle, place) = (.centre, tower.centre)
        case .facade(let facade): (handle, place) = (.wall, facade.place(along: facade.length / 2, out: 0))
        case .paths(let route) where route.paths.indices.contains(selection): (handle, place) = (.spot(spot), route.paths[selection].place(of: spot))
        default: return
        }
        take(at: place)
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

    /// What one pixel covers, in metres. Nil for points.
    var detail: Double? {
        if case .survey(let survey) = plan?.route { return plan?.pixel(from: survey.height) }
        return plan?.route.subject.map { min(max($0.detail, details.lowerBound), details.upperBound) }
    }

    func setDetail(_ detail: Double) {
        if let height = plan.flatMap({ Self.height(for: detail, in: $0, heights) }) { changeSurvey { $0.height = height } }
        let detail = (detail * 10_000).rounded() / 10_000
        changeSubject { if var orbit = $0 as? Orbit { orbit.setDetail(detail); $0 = orbit } else { $0.detail = detail } }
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

    func changePaths(_ edit: (inout PathRoute) -> Void) {
        change { plan in
            guard case .paths(var route) = plan.route else { return }
            edit(&route)
            plan.route = .paths(route)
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

    /// Selects a ring, row or path, and shows the flight that flies it.
    func selectPass(_ index: Int) {
        choose(thing: nil)
        if index != selection { spot = 0 }
        selection = index
        showFlight { $0.flies(index) }
    }

    /// Shows the first flight that does something, unless the one shown does.
    private func showFlight(where does: (Flight) -> Bool) {
        guard let flights = mission?.flights, flights.indices.contains(flight), !does(flights[flight]) else { return }
        flight = flights.firstIndex(where: does) ?? flight
    }

    func showFlight(_ index: Int) {
        stop()
        flight = index
        // Its own rings or rows are the ones to look at.
        guard let plan, plan.route.capture != nil, let mission, mission.flights.indices.contains(index), let selection,
              !mission.flights[index].flies(selection) else { return }
        // Close-ups are set somewhere else.
        self.selection = mission.flights[index].waypoints.lazy.compactMap(\.pass).first { $0 < plan.handleCount } ?? selection
        spot = 0
    }

    /// How tall a subject can be.
    var tops: ClosedRange<Double> {
        switch plan?.route {
        case .orbit: 2...40
        case .tower: 3...120
        default: 3...60
        }
    }

    func setTop(_ height: Double) {
        let tops = tops
        changeSubject { $0.height = min(max(height.rounded(), tops.lowerBound), tops.upperBound) }
        // Never above the top.
        change(Tower.self) { $0.lowest = min($0.lowest, $0.height) }
        change(Facade.self) { $0.lowest = min($0.lowest, $0.height) }
    }

    /// Tilts the camera of a tower's rings or a facade's rows, which moves them up or down. All of them share one tilt.
    func setTilt(_ tilt: Double) {
        let tilt = tilt.rounded()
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

    /// How high above the ground a ring may be put.
    var ringHeights: ClosedRange<Double> { (plan?.limits ?? Limits()).passHeights(over: ground?.source ?? .lidar5m) }

    /// Where a ring is: how far out, and how high above the ground at the middle before that bends it.
    func place(ofRing index: Int) -> Orbit.Place? {
        guard passes.indices.contains(index) else { return nil }
        return Orbit.Place(out: passes[index].out, up: min(max(passes[index].height, ringHeights.lowerBound), ringHeights.upperBound))
    }

    /// Moves one of an orbit's rings by itself, to the nearest half metre. Nil leaves that as it is.
    func setRing(_ index: Int, out: Double? = nil, up: Double? = nil) {
        guard let now = place(ofRing: index) else { return }
        let heights = ringHeights
        change(Orbit.self) { orbit in
            let up = up.map { min(max(($0 * 2).rounded() / 2, heights.lowerBound), heights.upperBound) } ?? now.up
            orbit.move(ring: index, to: .init(out: out.map { ($0 * 2).rounded() / 2 } ?? now.out, up: up))
        }
    }

    /// "26 m out, 0.9 cm detail", for one that is being moved.
    func much(ofRing index: Int) -> String? {
        guard let place = place(ofRing: index), case .orbit(let orbit) = plan?.route else { return nil }
        let isClosest = place.out <= orbit.closest(at: place.up) + 0.3
        return "\(half(place.out)) out, " + (isClosest ? "the closest" : "\((passes[index].pixel * 100).formatted(.number.precision(.fractionLength(1)))) cm detail")
    }

    /// A little higher than the selected one, and as far out.
    func addRing() {
        guard let index = selection, let now = place(ofRing: index) else { return }
        let heights = ringHeights
        change(Orbit.self) { orbit in
            orbit.rings.insert(orbit.rings[index], at: index + 1)
            orbit.move(ring: index + 1, to: .init(out: now.out, up: min(now.up + 6, heights.upperBound)))
            selection = index + 1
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

    // MARK: Close-ups

    var closeUps: CloseUps? { (plan?.route.subject as? Orbit)?.closeUps }

    func setCloseUps(_ isOn: Bool) {
        change(Orbit.self) { $0.closeUps = isOn ? $0.closeUps ?? lastCloseUps ?? CloseUps() : nil }
        commit()
    }

    func changeCloseUps(_ edit: (inout CloseUps) -> Void) {
        change(Orbit.self) { orbit in
            guard var closeUps = orbit.closeUps else { return }
            edit(&closeUps)
            orbit.closeUps = closeUps
            lastCloseUps = closeUps
        }
    }

    /// Keeps a survey of the site with the plan's ground.
    func setSite(_ site: SiteModel) {
        guard var grid = ground else { return }
        grid.site = site
        keep(grid)
        use(grid, for: loadedPlaces)
    }

    // MARK: Things to avoid

    /// Selects one of them, and turns the side view to it. Nil selects none, and so does a line that is.
    func choose(thing id: Thing.ID?) {
        (wire, thing) = (nil, id)
        if let id, let thing = plan?.things.first(where: { $0.id == id }) { face(thing.middle) }
    }

    func choose(wire id: PowerLine.ID?) {
        (wire, thing) = (id, nil)
        guard let line = selectedWire?.line.path, case .orbit(let orbit) = plan?.route else { return }
        // The closest it comes.
        let frame = LocalFrame(origin: orbit.centre), points = line.map(frame.point)
        let spots = zip(points, points.dropFirst()).map { Point(0, 0).nearest(on: $0, $1) }
        if let spot = spots.min(by: { $0.length < $1.length }) { face(frame.coordinate(spot)) }
    }

    /// Turns the side view of an orbit to look along the line to a place. What is on the right stays there while that is dragged round.
    private func face(_ place: Coordinate, isDragging: Bool = false) {
        guard case .orbit(let orbit) = plan?.route else { return }
        let way = LocalFrame(origin: orbit.centre).point(place)
        guard way.length > 1 else { return }
        let bearing = atan2(way.x, way.y) * 180 / .pi, halves = (facing - bearing) / 180
        let isAlong = isDragging || abs(halves - halves.rounded()) < 0.01, end = isAlong ? bearing + halves.rounded() * 180 : bearing < 0 ? bearing + 180 : bearing
        turning?.cancel()
        guard !isDragging, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { return facing = end }
        let start = facing, began = ContinuousClock.now
        turning = Task {
            while !Task.isCancelled {
                let t = min((ContinuousClock.now - began) / .milliseconds(260), 1)
                facing = start + remainder(end - start, 360) * (1 - pow(1 - t, 3))
                guard t < 1 else { return }
                try? await Task.sleep(for: .milliseconds(12))
            }
        }
    }

    var selectedThing: Thing? { thing.flatMap { id in plan?.things.first { $0.id == id } } }

    /// Changes show at once, and `commit` makes a step to undo of them.
    func changeThing(_ id: Thing.ID, _ edit: (inout Thing) -> Void) {
        change { plan in if let index = plan.things.firstIndex(where: { $0.id == id }) { edit(&plan.things[index]) } }
    }

    /// Takes whatever is selected off the map. A line that is on a map of its own can be put back.
    func removeAvoided() {
        if let thing {
            change { $0.things.removeAll { $0.id == thing } }
            self.thing = nil
            commit()
        } else if let wire = selectedWire { setGone(true, wire) }
    }

    /// Notes where everything is, for a drag that goes by how far it has come.
    func take(at place: Coordinate) { grab = plan.map { ($0, place) } }

    /// The handles of rings, paths and things to avoid. False for any other.
    private func moveByHand(_ handle: Handle, to place: Coordinate, in plan: inout FlightPlan) -> Bool {
        guard let grab else { return false }
        let way = LocalFrame(origin: grab.at).point(place)
        func moved(_ old: Coordinate) -> Coordinate { LocalFrame(origin: old).coordinate(way) }
        func half(_ metres: Double) -> Double { (metres * 2).rounded() / 2 }
        func thing(_ id: Thing.ID, _ edit: (_ now: inout Thing, _ old: Thing) -> Void) {
            guard let old = grab.plan.things.first(where: { $0.id == id }), let index = plan.things.firstIndex(where: { $0.id == id }) else { return }
            edit(&plan.things[index], old)
            face(plan.things[index].middle, isDragging: true)
        }
        switch (handle, plan.route) {
        case (.ring(let index), .orbit(var orbit)):
            let old = grab.plan.passes[index], up = min(max(old.height, ringHeights.lowerBound), ringHeights.upperBound)
            orbit.move(ring: index, to: .init(out: half(old.out + place.distance(from: orbit.centre) - grab.at.distance(from: orbit.centre)), up: up))
            plan.route = .orbit(orbit)
        case (.thing(let id), _): thing(id) { now, old in for end in old.ends.indices { now.move(end: end, to: moved(old.ends[end])) } }
        case (.thingEnd(let id, let end), _): thing(id) { now, _ in now.move(end: end, to: place) }
        case (.thingWidth(let id), _):
            thing(id) { now, old in
                let frame = LocalFrame(origin: place), away = Point(0, 0).nearest(on: frame.point(old.ends[0]), frame.point(old.ends[old.ends.count - 1])).length
                now.width = half(away * 2)
            }
        case (.pole(let id, let pole), _): plan.move(pole: pole, of: id, to: place)
        case (.path(let index, let spot), .paths(var route)):
            guard case .paths(let old) = grab.plan.route else { return true }
            var path = old.paths[index]
            if path.kind != .points, let out = path.outward(after: spot) {
                path.out = min(max(half(path.out + way.x * out.x + way.y * out.y), PathRoute.Path.outs.lowerBound), PathRoute.Path.outs.upperBound)
            } else { path.move(east: way.x, north: way.y) }
            route.paths[index] = path
            plan.route = .paths(route)
        case (.spot(let spot), .paths(var route)):
            guard let selection else { return true }
            route.paths[selection].move(spot, to: place)
            plan.route = .paths(route)
        case (.aim, .paths(var route)):
            guard let selection, let now = target else { return true }
            route.paths[selection].setAim(.init(place: place, height: now.height), of: spot)
            plan.route = .paths(route)
        default: return false
        }
        return true
    }

    // MARK: Adding

    func add(_ new: Adding) {
        stop()
        choose(thing: nil)
        (adding, clicks, picked) = (new, [], [])
    }

    func stopAdding() { (adding, clicks, picked) = (nil, [], []) }

    /// What to click next.
    var prompt: String? {
        switch adding {
        case .tree: "Click where the tree is."
        case .building: clicks.isEmpty ? "Click one end of the building." : "Click its other end."
        case .wire: clicks.isEmpty ? "Click where the power line starts." : "Click each pole, then Done."
        case .round: picked.isEmpty ? "Click a building to fly round." : "Click more buildings, or Done."
        case .wall: "Click the wall to fly along."
        case .ring: "Click the middle of the ring."
        case .points: clicks.isEmpty ? "Click where the path starts." : "Click each point, then Done."
        case nil: nil
        }
    }

    /// Whether what has been clicked is enough.
    var canFinishAdding: Bool {
        switch adding {
        case .wire, .points: clicks.count > 1
        case .round: !picked.isEmpty
        case .tree, .building, .wall, .ring, nil: false
        }
    }

    func click(at place: Coordinate) {
        switch adding {
        case .round:
            guard let building = building(at: place) else { return }
            if let index = picked.firstIndex(of: building) { picked.remove(at: index) } else { picked.append(building) }
        case .wall: if let (building, wall) = wall(near: place) { addPath(.along(wall, of: building)) }
        case .ring: addPath(.ring(around: place, near: buildings(near: [place])))
        case .tree, .building, .wire, .points:
            // The second click of a double one.
            if let last = clicks.last, last.distance(from: place) < 0.8 { return }
            clicks.append(place)
            if adding == .tree || adding == .building && clicks.count == 2 { addThing(adding == .tree ? .tree : .building) }
        case nil: break
        }
    }

    private func addThing(_ kind: Thing.Kind) {
        let places = clicks
        stopAdding()
        var new: Thing.ID?
        change { new = $0.addThing(kind, at: places) }
        choose(thing: new)
        commit()
    }

    func finishAdding() {
        guard canFinishAdding else { return }
        let places = clicks
        switch adding {
        case .round: addPath(.round(picked))
        case .points: addPath(.points(places, near: buildings(near: places)))
        default:
            stopAdding()
            var new: PowerLine.ID?
            change { new = $0.addWire(along: places) }
            choose(wire: new)
            commit()
        }
    }

    /// What a click here would add, as a line on the map.
    func ghost(at place: Coordinate?) -> [Coordinate] {
        let places = clicks + [place].compactMap(\.self)
        switch adding {
        case .round:
            let under = place.flatMap(building(at:)).map { picked.contains($0) ? [] : [$0] } ?? []
            return PathRoute.Path.round(picked + under)?.line ?? []
        case .wall: return place.flatMap(wall(near:)).flatMap { PathRoute.Path.along($0.wall, of: $0.building)?.line } ?? []
        case .ring: return place.map { PathRoute.Path.ring(around: $0, near: []).line } ?? []
        case .points: return PathRoute.Path.points(places, near: [])?.line ?? []
        case .wire, .building: return places
        case .tree, nil: return []
        }
    }

    // MARK: Paths

    /// Every building anyone knows of here.
    var buildings: [Footprint] { surveyed + (plan?.things.compactMap(\.footprint) ?? []) }

    /// The ones a path here could look at.
    private func buildings(near places: [Coordinate]) -> [Footprint] {
        buildings.filter { building in places.contains { building.nearest(to: $0).away < 45 } }
    }

    func building(at place: Coordinate) -> Footprint? {
        buildings.map { ($0, $0.nearest(to: place).away) }.min { $0.1 < $1.1 }.flatMap { $0.1 < 1.5 ? $0.0 : nil }
    }

    func wall(near place: Coordinate) -> (building: Footprint, wall: Int)? {
        let frame = LocalFrame(origin: place)
        var best: (away: Double, building: Footprint, wall: Int)?
        for building in buildings {
            let corners = building.corners.map(frame.point)
            for index in corners.indices {
                let away = Point(0, 0).distance(to: corners[index], corners[(index + 1) % corners.count])
                if away < best?.away ?? 6 { best = (away, building, index) }
            }
        }
        return best.map { ($0.building, $0.wall) }
    }

    /// Round the building in the middle, or a ring where nobody knows of one.
    private func newPaths(for plan: FlightPlan) -> PathRoute {
        let middle = Self.middle(of: plan), near = buildings(near: [middle])
        let building = near.min { $0.nearest(to: middle).away < $1.nearest(to: middle).away }.flatMap { $0.nearest(to: middle).away < 20 ? $0 : nil }
        return PathRoute(paths: [building.flatMap { .round([$0]) } ?? .ring(around: middle, near: near)], lens: camera?.lens.id ?? 24, capture: plan.route.capture ?? .video)
    }

    var selectedPath: PathRoute.Path? {
        guard case .paths(let route) = plan?.route, let selection, route.paths.indices.contains(selection) else { return nil }
        return route.paths[selection]
    }

    func changePath(_ edit: (inout PathRoute.Path) -> Void) {
        guard let selection else { return }
        changePaths { if $0.paths.indices.contains(selection) { edit(&$0.paths[selection]) } }
    }

    /// Selects a path and one of its points.
    func choosePath(_ index: Int, spot: Int? = nil) {
        let isOther = index != selection
        selectPass(index)
        if let spot { self.spot = spot } else if isOther { self.spot = min(1, (selectedPath?.spots.count ?? 1) - 1) }
    }

    func chooseNextSpot(_ step: Int) {
        guard let count = selectedPath?.spots.count else { return }
        spot = (spot + step + count) % count
    }

    /// What the selected point looks at. One that looks ahead has a place a little way along.
    var target: PathRoute.Target? {
        guard let path = selectedPath, path.spots.indices.contains(spot) else { return nil }
        let place = path.place(of: spot)
        if let target = path.target(from: place, of: spot) { return target }
        let isLast = !path.isClosed && spot == path.spots.count - 1, other = path.place(of: isLast ? spot - 1 : (spot + 1) % path.spots.count)
        let frame = LocalFrame(origin: place), way = frame.point(other) * (isLast ? -1 : 1)
        return .init(place: frame.coordinate(way * (20 / max(way.length, 0.01))), height: max(path.up(of: spot) - 4, 0))
    }

    /// Where the camera picture is from: under the pointer or in Play, or else the selected point.
    var cameraSample: FlightPath.Sample? {
        if let cursor { return path?.sample(at: cursor) }
        guard let selection, let (path, mark) = paths.lazy.compactMap({ path in path.mark(forSpot: self.spot, of: selection).map { (path, $0) } }).first else { return nil }
        return path.samples.first { $0.along >= mark.along - 0.01 && $0.pass == selection }
    }

    /// Has the whole path look somewhere.
    func setAim(_ aim: PathRoute.Path.Aim) {
        changePath { $0.setAim(aim) }
        commit()
    }

    /// Puts a new point on a path where its line goes through a place.
    func addSpot(after spot: Int, at place: Coordinate, up: Double) {
        changePath { $0.add(after: spot, at: place, up: up) }
        self.spot = spot + 1
        commit()
    }

    private func addPath(_ path: PathRoute.Path?) {
        guard let path else { return }
        stopAdding()
        changePaths { $0.paths.append(path) }
        guard case .paths(let route) = plan?.route else { return }
        selectPass(route.paths.count - 1)
        spot = min(1, path.spots.count - 1)
        clear(path: selection)
    }

    func removePath() {
        guard let selection else { return }
        changePaths { if $0.paths.count > 1 { $0.paths.remove(at: selection) } }
        spot = 0
        commit()
    }

    /// Raises a new path over whatever it would come too close to, all as one step to undo. Nil is every path.
    private func clear(path: Int?) {
        guard let plan, let ground else { return commit() }
        let zones = zoneMap
        Task {
            let cleared = await Task.detached(priority: .userInitiated) { Planner.cleared(plan, path: path, over: ground, avoiding: zones) }.value
            if self.plan == plan, let cleared { change { $0 = cleared } }
            commit()
        }
    }

    /// The buildings that a route's paths look at.
    private nonisolated static func seen(_ buildings: [Footprint], by route: PathRoute) -> [Footprint] {
        let targets = route.paths.flatMap { path in path.spots.indices.compactMap { path.target(from: path.place(of: $0), of: $0)?.place } }
        return buildings.filter { building in targets.contains { building.nearest(to: $0).away < 1 } }
    }

    /// Finds the buildings in a new survey, which takes a moment.
    private func findBuildings() {
        guard let site = ground?.site else { return (surveyed, surveyedSite) = ([], nil) }
        if let last = surveyedSite, last == (site.origin, site.source) { return }
        surveyedSite = (site.origin, site.source)
        Task {
            surveyed = await Task.detached(priority: .userInitiated) { site.footprints }.value
            if mode == .paths { update() }
        }
    }

    // MARK: Power lines

    /// The map's and the pilot's own, with the ones they said aren't there.
    var wires: [Wire] { plan?.wires(on: zoneMap?.power?.lines ?? []) ?? [] }
    var selectedWire: Wire? { wire.flatMap { id in wires.first { $0.id == id } } }

    func setHeight(_ height: Double?, of wire: Wire) {
        change { $0.setHeight(height.map { ($0 * 10).rounded() / 10 }, of: wire.id) }
        commit()
    }

    func setGone(_ isGone: Bool, _ wire: Wire) {
        change { $0.setGone(isGone, wire.id) }
        commit()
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
            case .orbit, .tower, .facade, .paths: break
            }
        }
        commit()
    }

    private func clamped(_ height: Double) -> Double { min(max(height.rounded(), heights.lowerBound), heights.upperBound) }

    // MARK: Fixes

    /// The straight line home, when it goes over a height limit and nothing else is wrong.
    var wayHome: WayHome? {
        guard let mission, mission.isReady, let way = mission.wayHome, way.isOver else { return nil }
        return way
    }

    func apply(_ fix: Fix) {
        guard let plan else { return }
        stop()
        change { $0 = fix.plan }
        // The corners are not the ones they were.
        if case .keepOut = fix.kind { selection = nil }
        if fix.plan.takeOff != plan.takeOff { glide(from: plan.takeOff, to: fix.plan.takeOff) }
        commit()
    }

    /// Lets the plan into a zone the pilot has arranged to be in, or out of that again.
    func setApproval(_ isApproved: Bool, for zone: Zone) {
        change { plan in plan.approvals = plan.approvals.filter { $0 != zone.id } + (isApproved ? [zone.id] : []) }
        commit()
    }

    /// Slides the take-off point across the map, so it is clear where it went.
    private func glide(from old: Coordinate, to new: Coordinate) {
        let frame = LocalFrame(origin: old), way = frame.point(new)
        animate(for: .milliseconds(450)) { [self] t in
            let eased = 1 - pow(1 - t, 3)
            glidingTakeOff = t < 1 ? frame.coordinate(Point(way.x * eased, way.y * eased)) : nil
        }
    }

    /// Calls `step` with 0 to 1, or only 1 when motion is turned down.
    private func animate(for length: Duration, _ step: @escaping @MainActor (Double) -> Void) {
        animation?.cancel()
        (drawn, glidingTakeOff) = (1, nil)
        guard !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { return step(1) }
        animation = Task {
            let start = ContinuousClock.now
            while !Task.isCancelled {
                let t = min((ContinuousClock.now - start) / length, 1)
                step(t)
                guard t < 1 else { return }
                try? await Task.sleep(for: .milliseconds(16))
            }
        }
    }

    private func findFixes() {
        guard let plan = planned, let mission, let ground else { return }
        let zones = zoneMap
        fixing = Task {
            try? await Task.sleep(for: .milliseconds(150))  // Not for every step of a drag.
            guard !Task.isCancelled else { return }
            let search = Task.detached(priority: .userInitiated) { Planner.fixes(for: plan, mission, over: ground, avoiding: zones) }
            let found = await withTaskCancellationHandler { await search.value } onCancel: { search.cancel() }
            if !Task.isCancelled, planned == plan { fixes = found }
        }
    }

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
        fixing?.cancel()
        if fixes != nil { fixes = nil }
        guard let plan, var ground else {
            (mission, planned, paths, walls, problem) = (nil, nil, [], [], nil)
            return
        }
        // A survey of the site only counts while the plan stays inside it, and power lines only where it goes.
        ground.lines = zoneMap?.power?.lines ?? []
        ground = ground.fitted(to: plan)
        self.ground = ground
        wanted = (plan, ground, zoneMap)
        guard !isPlanning else { return }
        isPlanning = true
        Task {
            while let (plan, ground, zones) = wanted {
                wanted = nil
                let buildings = buildings
                let result = await Task.detached(priority: .userInitiated) { () -> Result<(Mission, [FlightPath], [WallView]), PlanError> in
                    do throws(PlanError) {
                        let mission = try Planner.mission(for: plan, over: ground, avoiding: zones), check = ZoneCheck(plan, zones, over: ground)
                        var walls: [WallView] = []
                        if case .paths(let route) = plan.route {
                            walls = Course(plan, mission, over: ground).views(of: Self.seen(buildings, by: route), with: plan, over: ground)
                        }
                        return .success((mission, mission.flights.compactMap { FlightPath($0, plan: plan, ground: ground, zones: check) }, walls))
                    } catch { return .failure(error) }
                }.value
                guard self.ground != nil else { break }  // The ground went away while this was worked out.
                switch result {
                case .success(let (mission, paths, walls)):
                    (self.mission, self.paths, self.walls, planned, problem) = (mission, paths, walls, plan, nil)
                    flight = min(flight, max(0, mission.flights.count - 1))
                    if isNew, !paths.isEmpty {
                        isNew = false
                        animate(for: .milliseconds(900)) { [self] in drawn = $0 }
                    }
                case .failure(let error):
                    (mission, paths, walls, planned, problem) = (nil, [], [], nil, error.localizedDescription)
                }
            }
            isPlanning = false
            findFixes()
        }
    }

    /// Whether the mission matches the plan already.
    var isSettled: Bool { plan != nil && planned == plan }

    /// Returns once the mission matches the plan.
    func settle() async { while isPlanning { try? await Task.sleep(for: .milliseconds(20)) } }

    func loadGroundIfNeeded() {
        guard let plan else { return }
        let places = [plan.takeOff] + plan.places
        loading?.cancel()
        // Heights that came with the file, or before a change that has been undone.
        if ground?.covers(places) != true, let last = saved.ground, last.covers(places) { return use(last, for: places) }
        // LiDAR is worth asking for again whenever the site changes: it may cover the new one.
        if let ground, places == loadedPlaces || (ground.source == .lidar5m || isCutOff) && ground.covers(places) {
            isLoadingGround = false
            groundFailed = false
            return
        }
        isLoadingGround = true
        groundFailed = false
        loading = Task {
            do {
                var grid = try await Elevation.grid(takeOff: plan.takeOff, places: plan.places)
                guard !Task.isCancelled else { return }
                isCutOff = false
                grid.site = ground?.site ?? saved.ground?.site
                keep(grid)
                use(grid, for: places)
            } catch {
                guard !Task.isCancelled else { return }
                isCutOff = true
                // Without a connection, heights that still cover the site are as good as they were.
                if let ground, ground.covers(places) { return use(ground, for: places) }
                isLoadingGround = false
                groundFailed = true
                (ground, loadedPlaces) = (nil, [])
                update()
                problem = error.localizedDescription
            }
        }
    }

    private func keep(_ grid: ElevationGrid) {
        saved.ground = grid
        onSite()
    }

    private func use(_ grid: ElevationGrid, for places: [Coordinate]) {
        (ground, loadedPlaces, isLoadingGround, groundFailed) = (grid, places, false, false)
        findBuildings()
        findLowZones()
        update()
    }

    // MARK: Zones

    /// Whether what is known about zones reaches everywhere the plan goes.
    var knowsZones: Bool {
        guard let plan, let zoneMap else { return false }
        return zoneMap.covers([plan.takeOff] + plan.places)
    }

    private func loadZonesIfNeeded() {
        // Zones that came with the file, or before a change that has been undone.
        if !knowsZones, let last = saved.zones { use(last) }
        if !knowsZones || !hasNewestZones { loadZones() }
    }

    /// Gets the newest airspace there is, however new the copy on this Mac.
    func updateZones() { loadZones(refreshing: true) }

    private func loadZones(refreshing: Bool = false) {
        guard let plan else { return }
        let places = [plan.takeOff] + plan.places
        zoning?.cancel()
        isLoadingZones = refreshing || !knowsZones
        couldNotUpdateZones = false
        zoning = Task { [weak self] in
            var refreshing = refreshing
            while !Task.isCancelled {
                var found: ZoneMap?
                if let airspace = try? await Self.airspace.airspace(refreshing: refreshing) { found = await .near(places, in: airspace) }
                guard !Task.isCancelled, let self else { return }
                isLoadingZones = false
                if refreshing { couldNotUpdateZones = found?.isFresh != true }
                // Without a connection, zones that came with the plan can be better than what is on this Mac.
                if let found, !knowsZones || (found.hasParks || zoneMap?.hasParks == false) && (found.hasPower || zoneMap?.hasPower == false) {
                    if zoneMap?.matches(found) != true || saved.zones == nil { keep(found) }
                    use(found)
                    hasNewestZones = found.isWhole
                }
                if hasNewestZones { return }
                refreshing = false
                try? await Task.sleep(for: .seconds(15))  // Until there is a connection.
            }
        }
    }

    private func keep(_ map: ZoneMap) {
        saved.zones = map
        onSite()
    }

    private func use(_ map: ZoneMap) {
        let isNew = zoneMap?.matches(map) != true
        zoneMap = map
        guard isNew else { return }
        findLowZones()
        update()
    }

    /// Leaves out restricted areas that start above anywhere a drone could be here.
    private func findLowZones() {
        let highest = ground.map { $0.highest + 120 } ?? 0
        zones = zoneMap?.zones.filter { $0.floor < max(highest, 1) } ?? []
    }

    private static func square(_ half: Double, in frame: LocalFrame) -> [Coordinate] {
        [(-1, -1), (1, -1), (1, 1), (-1, 1)].map { frame.coordinate(Point($0.0 * half, $0.1 * half)) }
    }

    /// A road with one gentle bend from one side of an area to the other.
    private static func road(across area: [Coordinate]) -> [Coordinate] {
        let frame = LocalFrame(origin: area[0]), far = frame.point(area[2])
        return [Point(far.x * 0.3, 0), Point(far.x * 0.6, far.y * 0.5), Point(far.x * 0.7, far.y)].map(frame.coordinate)
    }

    /// Somewhere to start mapping when the plan has no area yet.
    private static func area(around plan: FlightPlan) -> [Coordinate] {
        let frame = LocalFrame(origin: middle(of: plan)), points = plan.places.map(frame.point)
        return square(max(points.map(\.x).max() ?? 60, points.map(\.y).max() ?? 60, 30), in: frame)
    }

    /// The middle of what the plan covers, or the take-off point when that is nothing.
    static func middle(of plan: FlightPlan) -> Coordinate {
        let frame = LocalFrame(origin: plan.takeOff), points = plan.places.map(frame.point)
        guard let left = points.map(\.x).min(), let right = points.map(\.x).max(),
              let bottom = points.map(\.y).min(), let top = points.map(\.y).max() else { return plan.takeOff }
        return frame.coordinate(Point((left + right) / 2, (bottom + top) / 2))
    }
}

/// Something on the map that flights keep away from.
enum Avoided: Hashable {
    case thing(Thing.ID)
    case wire(PowerLine.ID)
}

extension PlanEditor {
    /// The selected one.
    var avoided: Avoided? { thing.map(Avoided.thing) ?? wire.map(Avoided.wire) }

    func choose(_ one: Avoided) {
        switch one {
        case .thing(let id): choose(thing: id)
        case .wire(let id): choose(wire: id)
        }
    }

    /// How high above the ground one point of the selected path is, or all of it, to the nearest half metre.
    func setUp(_ metres: Double, of spot: Int? = nil) {
        let metres = (metres * 2).rounded() / 2, ups = PathRoute.Path.ups
        changePath { if let spot { $0.setUp(metres, of: spot) } else { $0.up = min(max(metres, ups.lowerBound), ups.upperBound) } }
    }

    /// The camera at the selected point and what it looks at, with heights in the same datum as the ground.
    struct Look {
        let place: Coordinate
        /// How high the camera is, and how high above the ground that is.
        let eye, up: Double
        /// From the camera to what it looks at, and how high that is.
        fileprivate let way: Point
        fileprivate let aim: Double
        /// Whether it looks the way the drone goes, at nothing in particular.
        fileprivate let isAhead: Bool

        var bearing: Double { atan2(way.x, way.y) * 180 / .pi }
        /// As far as the camera goes.
        var tilt: Double { min(atan2(aim - eye, max(way.length, 0.5)) * 180 / .pi, 20) }
        /// Nil when it looks at nothing in particular.
        var distance: Double? { isAhead ? nil : hypot(way.length, aim - eye) }
    }

    var look: Look? {
        guard let path = selectedPath, path.spots.indices.contains(spot), let target, let ground else { return nil }
        let place = path.place(of: spot), up = path.up(of: spot)
        guard let here = ground.ground(at: place), let there = ground.ground(at: target.place) else { return nil }
        return Look(place: place, eye: here + up, up: up, way: LocalFrame(origin: place).point(target.place), aim: there + target.height, isAhead: path.target(from: place, of: spot) == nil)
    }

    /// Turns the camera at the selected point this many degrees from how it was, which moves what it looks at.
    func turn(_ look: Look, right: Double, up: Double) {
        guard let ground else { return }
        let frame = LocalFrame(origin: look.place), far = max(look.way.length, 2), bearing = (look.bearing + right) * .pi / 180
        let tilt = min(max(atan2(look.aim - look.eye, far) + up * .pi / 180, -1.45), 0.25)
        func place(_ far: Double) -> Coordinate { frame.coordinate(Point(sin(bearing) * far, cos(bearing) * far)) }
        guard let floor = ground.ground(at: place(far)) else { return }
        var target = PathRoute.Target(place: place(far), height: look.eye + far * tan(tilt) - floor)
        // Looking further down than that, it sees the ground before it gets there.
        if target.height < 0 { target = .init(place: place(max(look.eye - floor, 0) / tan(-tilt)), height: 0) }
        changePath { $0.setAim(target, of: spot) }
    }
}

extension FlightPlan {
    /// How many corners, stops, rings or rows there are to select.
    var handleCount: Int {
        switch route {
        case .survey(let survey): survey.area.count
        case .points(let route): route.stops.count
        case .orbit(let orbit): orbit.rings.count
        case .paths(let route): route.paths.count
        case .tower, .facade: passes.count
        }
    }

    /// What a route opens with selected: one from the middle of a tower or facade shows the most.
    var firstSelection: Int? {
        switch route {
        case .survey: nil
        case .points(let route): route.stops.isEmpty ? nil : 0
        case .orbit, .paths: 0
        case .tower, .facade: handleCount / 2
        }
    }
}

extension FlightPlan {
    /// The name of a plan made without searching for a place.
    static let unnamed = "Groundline plan"

    var mode: PlanEditor.Mode {
        switch route {
        case .survey(let survey):
            switch survey.purpose {
            case .map: .map
            case .model: .model
            case .road: .road
            }
        case .points: .points
        case .paths: .paths
        case .orbit: .orbit
        case .tower: .tower
        case .facade: .facade
        }
    }
}

extension Flight {
    /// Whether this ring or row is on this flight.
    func flies(_ pass: Int) -> Bool { waypoints.contains { $0.pass == pass } }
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
        case .paths: "path"
        }
    }
}
