import AppKit
import FlightCore
import Observation
import UniformTypeIdentifiers

/// A building's close-ups while the pilot is setting them. The plan itself stays with the editor, so every change can be undone.
@MainActor @Observable
final class CloseUpModel {
    /// Somewhere along the close-ups: a photo, or a place on the way past a wall that is left out.
    struct Node {
        let pass: Int
        let index: Int
        let spot: CloseUpPass.Spot
        /// Metres from the first.
        let along: Double
    }

    /// What is under way to find out what stands around the building, and how much of it is done, from 0 to 1.
    enum Step {
        case reading(Double)
        case matching(Double)
        /// Takes minutes, so it carries on when the pilot goes back to the plan.
        case making(Double)
    }

    /// A point on its way somewhere else. Always worked out from how everything was before, because the route only catches up a moment later.
    struct Hold {
        let spot: Int
        fileprivate let before: CloseUps, route: CloseUpRoute
        let start: (point: Point, height: Double)
        /// The height is above the survey's own zero.
        fileprivate(set) var point: Point
        fileprivate(set) var height: Double
        fileprivate var isLetGo = false
    }

    let editor: PlanEditor
    private(set) var step: Step?
    private(set) var problem: String?
    private(set) var savedArea: String?
    private(set) var isPlaying = false
    /// Metres along the close-ups.
    var at = 0.0

    /// The point being changed, counted along all the passes.
    private(set) var chosen: Int?
    /// A change to it under way.
    private(set) var held: Hold?
    /// The site from above, and how far its roofs say to move that. Nil without a connection, and when too few roofs match.
    private(set) var photo: OverheadPhoto?
    private(set) var matched: SIMD2<Double>?

    /// Where the playhead was left, because the line starts somewhere else when a wall is left out, and how many points there were.
    @ObservationIgnored private var mark: (kind: CloseUpPass.Kind, place: Coordinate, count: Int)?
    @ObservationIgnored private var nudging: Task<Void, Never>?
    @ObservationIgnored private var work: Task<Void, Never>?
    /// Which of them it is, because one that was cancelled can still have something to say.
    @ObservationIgnored private var turn = 0
    @ObservationIgnored private var player: Task<Void, Never>?

    init(_ editor: PlanEditor) {
        self.editor = editor
        if orbit != nil, editor.ground?.site != nil, editor.closeUps == nil { editor.setCloseUps(true) }
        Task {
            await editor.settle()
            showBest()
        }
    }

    var orbit: Orbit? { editor.plan?.route.subject as? Orbit }
    var site: SiteModel? { editor.ground?.site }
    /// How far the drone keeps from what stands there, and how close to the walls that lets it fly.
    var clearance: Clearance? { site.flatMap { site in editor.camera?.aircraft.clearance(from: site) } }
    var distances: ClosedRange<Double>? { site.flatMap { site in editor.camera.map { CloseUps.distances($0.aircraft, beside: site) } } }
    /// Nil while there are none, or they can't be flown.
    var route: CloseUpRoute? { editor.closeUps == nil ? nil : editor.mission?.closeUps }

    var nodes: [Node] {
        var along = 0.0, last: Point?
        return (route?.passes ?? []).enumerated().flatMap { pass, close in
            close.spots.enumerated().map { index, spot in
                along += last.map { $0.distance(to: spot.point) } ?? 0
                last = spot.point
                return Node(pass: pass, index: index, spot: spot, along: along)
            }
        }
    }

    /// From the survey's heights to the ones the plan's ground is in.
    var lift: Double {
        guard let route, let plan = editor.plan, let home = editor.ground?.ground(at: plan.takeOff) else { return 0 }
        return home - route.home
    }

    /// The flights that only take close-ups.
    var flights: [Flight] { editor.mission?.flights.filter { $0.waypoints.contains(where: \.isClose) } ?? [] }

    // MARK: Playhead

    /// The nearest photo to a place along the close-ups.
    func node(at along: Double) -> Node? { nodes.min { abs($0.along - along) < abs($1.along - along) } }

    /// Opens on the photo that looks straightest at a wall.
    private func showBest() {
        at = nodes.filter(\.spot.takesPhoto).max { $0.spot.tilt < $1.spot.tilt }?.along ?? 0
        remember()
    }

    private func remember() {
        let nodes = nodes
        guard let route, let node = node(at: at) else { return }
        mark = (route.passes[node.pass].kind, route.frame.coordinate(node.spot.point), nodes.count)
    }

    /// Puts the playhead back at its place on the building after the line has changed.
    func keepPlace() {
        guard let route else { return chosen = nil }
        guard !isPlaying, let mark else { return }
        let all = nodes
        // The same point, wherever it has gone.
        if let chosen, mark.count == all.count { return at = all[chosen].along }
        let place = route.frame.point(mark.place), same = all.indices.filter { route.passes[all[$0].pass].kind == mark.kind }
        let nearest = (same.isEmpty ? Array(all.indices) : same).min { all[$0].spot.point.distance(to: place) < all[$1].spot.point.distance(to: place) }
        at = nearest.map { all[$0].along } ?? 0
        if chosen != nil { chosen = nearest }
        self.mark?.count = all.count
    }

    func seek(_ along: Double) {
        choose(nil)
        at = min(max(along, 0), nodes.last?.along ?? 0)
        remember()
    }

    func play() {
        choose(nil)
        guard let length = nodes.last?.along, length > 0 else { return }
        isPlaying = true
        let start = at > length * 0.99 ? 0 : at, began = ContinuousClock.now
        player = Task {
            // All the way round in 24 seconds.
            while !Task.isCancelled, at < length {
                at = min(length, start + began.duration(to: .now) / .seconds(24) * length)
                try? await Task.sleep(for: .milliseconds(16))
            }
            if !Task.isCancelled { stop() }
        }
    }

    func stop() {
        player?.cancel()
        guard isPlaying else { return }
        isPlaying = false
        remember()
    }

    // MARK: Changing them

    func change(_ edit: (inout CloseUps) -> Void) {
        stop()
        editor.changeCloseUps(edit)
    }

    func toggle(wall: Int) {
        guard let route else { return }
        change { $0.toggle(wall: wall, in: route) }
        editor.commit()
    }

    // MARK: One point

    func choose(_ spot: Int?) {
        letGo()
        stop()
        chosen = spot
        guard let spot else { return }
        at = nodes[spot].along
        remember()
    }

    /// The next one along, or the one before, all the way round.
    func chooseNext(_ step: Int) {
        let count = nodes.count
        if count > 0 { choose(((chosen ?? (step > 0 ? -1 : 0)) + step + count) % count) }
    }

    /// Where a point is, or is being moved to. The height is above the survey's own zero.
    func place(of spot: Int) -> (point: Point, height: Double)? {
        if let held, held.spot == spot { return (held.point, held.height) }
        guard let spots = route?.spots, spots.indices.contains(spot) else { return nil }
        return (spots[spot].point, spots[spot].height)
    }

    /// Gets hold of the chosen point. False while the route is still catching up with the last change.
    func take() -> Bool {
        guard let chosen else { return false }
        if let held, held.spot == chosen, !held.isLetGo { return true }
        guard editor.isSettled, let route, let closeUps = editor.closeUps, let place = place(of: chosen) else { return false }
        stop()
        held = Hold(spot: chosen, before: closeUps, route: route, start: place, point: place.point, height: place.height)
        return true
    }

    /// Moves what is held to a place, or as near as whatever stands there lets it.
    func move(to point: Point) {
        guard let site, let clearance, var new = held else { return }
        new.point = site.stop(at: point, from: new.point, height: new.height, beside: new.route.building, keeping: clearance)
        put(new, over: site)
    }

    func raise(to height: Double) {
        guard let site, let clearance, let plan = editor.plan, var new = held, let ground = site.ground(at: new.point) else { return }
        let lowest = site.lowest(at: new.point, beside: new.route.building, keeping: clearance, byHand: true)
        new.height = max(min(height, ground + plan.limits.ceiling), lowest)
        put(new, over: site)
    }

    private func put(_ new: Hold, over site: SiteModel) {
        held = new
        var closeUps = new.before
        closeUps.move(new.spot, to: new.point, height: new.height, in: new.route, over: site)
        editor.changeCloseUps { $0 = closeUps }
    }

    /// Ends a change, which makes one step to undo of it.
    func letGo() {
        nudging?.cancel()
        guard let held, !held.isLetGo else { return }
        self.held?.isLetGo = true
        editor.commit()
        Task {
            // Until then the route still has it where it was.
            await editor.settle()
            if self.held?.isLetGo == true { self.held = nil }
        }
    }

    /// A step at a time with the keyboard. The steps until a pause are one change.
    func nudge(_ way: Point, up metres: Double) {
        guard take(), let held else { return }
        if way.length > 0 { move(to: held.point + way) }
        if metres != 0 { raise(to: held.height + metres) }
        nudging?.cancel()
        nudging = Task {
            try? await Task.sleep(for: .milliseconds(500))
            if !Task.isCancelled { letGo() }
        }
    }

    func setPhoto(_ takesPhoto: Bool) { edit { closeUps, spot, route, _ in closeUps.setPhoto(takesPhoto, at: spot, in: route) } }
    func putBack() { edit { closeUps, spot, route, _ in closeUps.putBack(spot, in: route) } }

    func remove() {
        guard let chosen, let route, route.canRemove(chosen) else { return }
        edit(choosing: { min(chosen, $0 - 1) }) { closeUps, spot, route, _ in closeUps.remove(spot, in: route) }
    }

    /// Puts a new point on the way from one to the next.
    func add(after spot: Int, at point: Point, height: Double) {
        choose(spot)
        edit(choosing: { _ in spot + 1 }) { closeUps, spot, route, site in closeUps.add(after: spot, at: point, height: height, in: route, over: site) }
    }

    /// Changes the chosen point once the route has caught up, and then chooses another when there are more or fewer.
    private func edit(choosing next: ((Int) -> Int)? = nil, _ change: @escaping (inout CloseUps, Int, CloseUpRoute, SiteModel) -> Void) {
        letGo()
        stop()
        Task {
            await editor.settle()
            guard let chosen, let route, let site else { return }
            editor.changeCloseUps { change(&$0, chosen, route, site) }
            editor.commit()
            await editor.settle()
            if let next, !nodes.isEmpty { choose(next(nodes.count)) } else { keepPlace() }
        }
    }

    /// Where the way is too close to something, the nearest to the chosen point first.
    var tight: CloseUpRoute.Tight? {
        guard let tight = route?.tight else { return nil }
        guard let chosen else { return tight.first }
        return tight.min { abs(($0.from ?? $0.to ?? 0) - chosen) < abs(($1.from ?? $1.to ?? 0) - chosen) }
    }

    // MARK: Photo

    /// How far the photo is moved, in metres east and north.
    var shift: SIMD2<Double> { editor.closeUps?.photoShift ?? matched ?? .zero }

    /// Gets the photo and works out how far out it is.
    func loadPhoto() async {
        (photo, matched) = (nil, nil)
        guard let site else { return }
        guard let new = await OverheadPhoto.take(of: site.origin, within: site.reach), !Task.isCancelled else { return }
        let picture = new.picture(in: LocalFrame(origin: site.origin))
        let search = Task.detached(priority: .userInitiated) { picture.flatMap { site.shift(of: $0) } }
        let found = await withTaskCancellationHandler { await search.value } onCancel: { search.cancel() }
        if !Task.isCancelled { (matched, photo) = (found, new) }
    }

    /// Nil lines it up by its roofs again. Changes show at once, and `editor.commit` makes a step to undo of them.
    func movePhoto(to shift: SIMD2<Double>?) {
        editor.changeCloseUps { $0.photoShift = shift.map { SIMD2(min(max($0.x, -15), 15), min(max($0.y, -15), 15)) } }
    }

    // MARK: LiDAR

    /// What the survey is around: the building, or the middle of a custom flight's paths.
    private var middle: Coordinate? { orbit?.centre ?? editor.plan.map(PlanEditor.middle) }

    /// How far each way the area for ELVIS and what is kept of its file go, in metres. Take-off has to be inside it too.
    private var reach: Double {
        let frame = middle.map(LocalFrame.init), out = editor.passes.map(\.out).max() ?? editor.plan?.places.compactMap { frame?.point($0).length }.max() ?? 0
        return min(max(out + 30, 120), 250)
    }

    static let ordering = "In ELVIS, press Order Data, then Load File, and choose the area. Search, tick the newest Point Clouds, and it emails you a link to a file, often several GB."

    /// Puts the area in Downloads and opens the government's LiDAR site, which asks for it.
    func orderLiDAR() {
        guard let middle, let plan = editor.plan else { return }
        let name = "\(plan.name) area.json".replacing("/", with: "-").replacing(":", with: "-")
        do {
            try AreaFile.data(around: middle, reach: reach + 30).write(to: .downloadsDirectory.appending(path: name))
            savedArea = name
            problem = nil
            NSWorkspace.shared.open(URL(string: "https://elevation.fsdf.org.au/")!)
        } catch { problem = error.localizedDescription }
    }

    func chooseLiDAR() {
        Task {
            let panel = NSOpenPanel()
            (panel.canChooseDirectories, panel.canChooseFiles, panel.allowsMultipleSelection) = (true, true, true)
            panel.allowedContentTypes = [.zip] + ["las", "laz"].compactMap { UTType(filenameExtension: $0) }
            panel.directoryURL = .downloadsDirectory
            panel.prompt = "Add"
            if await panel.begin() == .OK { read(panel.urls) }
        }
    }

    private func read(_ places: [URL]) {
        guard let middle else { return }
        let reach = reach
        find(.reading(0)) { tell in
            try await SiteModel.lidar(places, around: middle, reach: reach) { tell(.reading($0)) }
        }
    }

    // MARK: Footage

    func chooseFootage() {
        Task {
            let places = await FootageModel.choose()
            if !places.isEmpty { await make(from: places) }
        }
    }

    private func make(from places: [URL]) async {
        await editor.settle()
        guard let orbit, let plan = editor.plan, let mission = editor.mission, let ground = editor.ground else { return }
        find(.matching(0)) { tell in
            let footage = try await Footage(Footage.files(in: places), of: plan, mission, over: ground) { tell(.matching($0)) }
            tell(.making(0))
            // Keeps the Mac awake for it.
            let activity = ProcessInfo.processInfo.beginActivity(options: .userInitiated, reason: "Making a model from footage")
            defer { ProcessInfo.processInfo.endActivity(activity) }
            return try await SiteModel.footage(footage, lens: mission.camera.lens, around: orbit, over: ground) { tell(.making($0)) }
        }
    }

    // MARK: Either

    private func find(_ first: Step, _ work: @escaping @Sendable (_ tell: @escaping @Sendable (Step) -> Void) async throws -> SiteModel) {
        stop()
        self.work?.cancel()
        turn += 1
        let turn = turn
        (problem, step) = (nil, first)
        self.work = Task {
            do {
                let site = try await work { step in Task { @MainActor in self.take(step, from: turn) } }
                try Task.checkCancellation()
                editor.setSite(site)
                if orbit != nil, editor.closeUps == nil { editor.setCloseUps(true) }
                if let nearest = distances?.lowerBound, let distance = editor.closeUps?.distance, distance < nearest { editor.changeCloseUps { $0.distance = nearest } }
                await editor.settle()
                showBest()
            } catch { if !Task.isCancelled { problem = error.localizedDescription } }
            if !Task.isCancelled { step = nil }
        }
    }

    /// They can come out of order.
    private func take(_ new: Step, from turn: Int) {
        guard turn == self.turn else { return }
        switch (step, new) {
        case (.reading(let last), .reading(let done)) where done > last: step = new
        case (.matching(let last), .matching(let done)) where done > last: step = new
        case (.matching, .making): step = new
        case (.making(let last), .making(let done)) where done > last: step = new
        default: break
        }
    }

    func cancel() {
        work?.cancel()
        step = nil
    }

    /// Back to the plan. Making a model takes minutes, so that goes on.
    func leave() {
        choose(nil)
        problem = nil
        if case .making = step {} else { cancel() }
    }

    func close() {
        stop()
        cancel()
    }
}
