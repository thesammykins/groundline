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
    /// The selected corner, stop, ring or row.
    var selection: Int?
    /// The selected power line.
    var wire: PowerLine.ID?
    /// Where a power line the pilot is adding starts. Nil while they aren't, and empty until they have clicked.
    private(set) var newWire: [Coordinate]?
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
        selection = plan.firstSelection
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
        }
        stop()
        flight = 0
        (wire, newWire) = (nil, nil)
        change { plan in
            plan.route = route(new, for: plan)
            Self.fitCamera(&plan)
            selection = plan.firstSelection
        }
        isNew = true
        commit()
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
        case .orbit, .tower, .facade: plan.route.subject?.lens
        }
        return (aircraft, aircraft.lenses.first { $0.id == id } ?? aircraft.wide)
    }

    func setAircraft(_ id: Aircraft.ID) { changeCamera { $0.aircraftID = id } }

    func setLens(_ lens: Lens.ID) {
        changeSubject { $0.lens = lens }
        changePoints { $0.lens = lens }
        changeCamera { plan in
            guard case .survey(var survey) = plan.route else { return }
            survey.lens = lens
            plan.route = .survey(survey)
        }
    }

    /// Nil for points, which each take one photo.
    var capture: Capture? {
        if case .survey(let survey) = plan?.route { return survey.isTimed ? .timed : .photos }
        return plan?.route.subject?.capture
    }

    func setCapture(_ capture: Capture) {
        changeSurvey { $0.isTimed = capture == .timed }
        changeSubject { $0.capture = capture }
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

    /// What one pixel covers, in metres. Nil for points.
    var detail: Double? {
        if case .survey(let survey) = plan?.route { return plan?.pixel(from: survey.height) }
        return plan?.route.subject.map { min(max($0.detail, details.lowerBound), details.upperBound) }
    }

    func setDetail(_ detail: Double) {
        if let height = plan.flatMap({ Self.height(for: detail, in: $0, heights) }) { changeSurvey { $0.height = height } }
        changeSubject { $0.detail = (detail * 10_000).rounded() / 10_000 }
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

    /// Selects a ring or row, and shows the flight that flies it.
    func selectPass(_ index: Int) {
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
        guard plan?.route.subject != nil, let mission, mission.flights.indices.contains(index), let selection,
              !mission.flights[index].flies(selection) else { return }
        // Close-ups are set somewhere else.
        self.selection = mission.flights[index].waypoints.lazy.compactMap(\.pass).first { $0 < passes.count } ?? selection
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

    func addWire() { (wire, newWire) = (nil, []) }
    func stopAddingWire() { newWire = nil }

    /// Its start, and then its end.
    func addWireEnd(at place: Coordinate) {
        guard let start = newWire?.first else { return newWire = [place] }
        guard start != place else { return }
        newWire = nil
        change { wire = $0.addWire(from: start, to: place) }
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
            case .orbit, .tower, .facade: break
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
            (mission, planned, paths, problem) = (nil, nil, [], nil)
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
                let result = await Task.detached(priority: .userInitiated) { () -> Result<(Mission, [FlightPath]), PlanError> in
                    do throws(PlanError) {
                        let mission = try Planner.mission(for: plan, over: ground, avoiding: zones), check = ZoneCheck(plan, zones, over: ground)
                        return .success((mission, mission.flights.compactMap { FlightPath($0, plan: plan, ground: ground, zones: check) }))
                    } catch { return .failure(error) }
                }.value
                guard self.ground != nil else { break }  // The ground went away while this was worked out.
                switch result {
                case .success(let (mission, paths)):
                    (self.mission, self.paths, planned, problem) = (mission, paths, plan, nil)
                    flight = min(flight, max(0, mission.flights.count - 1))
                    if isNew, !paths.isEmpty {
                        isNew = false
                        animate(for: .milliseconds(900)) { [self] in drawn = $0 }
                    }
                case .failure(let error):
                    (mission, paths, planned, problem) = (nil, [], nil, error.localizedDescription)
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
        case .survey: nil
        case .points(let route): route.stops.isEmpty ? nil : 0
        case .orbit: 0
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
        }
    }
}
