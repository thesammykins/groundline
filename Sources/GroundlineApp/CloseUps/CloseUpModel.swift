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

    let editor: PlanEditor
    private(set) var step: Step?
    private(set) var problem: String?
    private(set) var hasSavedArea = false
    private(set) var isPlaying = false
    /// Metres along the close-ups.
    var at = 0.0

    /// Where the playhead was left, because the line starts somewhere else when a wall is left out.
    @ObservationIgnored private var mark: (kind: CloseUpPass.Kind, place: Coordinate)?
    @ObservationIgnored private var work: Task<Void, Never>?
    /// Which of them it is, because one that was cancelled can still have something to say.
    @ObservationIgnored private var turn = 0
    @ObservationIgnored private var player: Task<Void, Never>?

    init(_ editor: PlanEditor) {
        self.editor = editor
        if editor.ground?.site != nil, editor.closeUps == nil { editor.setCloseUps(true) }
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
        guard let route, let node = node(at: at) else { return }
        mark = (route.passes[node.pass].kind, route.frame.coordinate(node.spot.point))
    }

    /// Puts the playhead back at its place on the building after the line has changed.
    func keepPlace() {
        guard !isPlaying, let route, let mark else { return }
        let place = route.frame.point(mark.place), all = nodes, same = all.filter { route.passes[$0.pass].kind == mark.kind }
        at = (same.isEmpty ? all : same).min { $0.spot.point.distance(to: place) < $1.spot.point.distance(to: place) }?.along ?? 0
    }

    func seek(_ along: Double) {
        stop()
        at = min(max(along, 0), nodes.last?.along ?? 0)
        remember()
    }

    func play() {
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

    /// Heights a photo can be moved to, in metres above the ground.
    func heights(at node: Node) -> ClosedRange<Double> {
        let low = node.spot.lowestAboveGround.rounded(.up)
        return low...max(low + 15, 40)
    }

    func setHeight(_ metres: Double?, at node: Node) {
        guard let route else { return }
        let metres = metres.map { min(max($0.rounded(), heights(at: node).lowerBound), heights(at: node).upperBound) }
        change { $0.setHeight(metres, at: node.index, of: node.pass, in: route) }
    }

    func toggle(wall: Int) {
        guard let route else { return }
        change { $0.toggle(wall: wall, in: route) }
        editor.commit()
    }

    // MARK: LiDAR

    /// How far each way the area for ELVIS and what is kept of its file go, in metres. Take-off has to be inside it too.
    private var reach: Double { min(max((editor.passes.map(\.out).max() ?? 0) + 30, 120), 250) }

    /// Puts the area in Downloads and opens the government's LiDAR site, which asks for it.
    func orderLiDAR() {
        guard let orbit, let plan = editor.plan else { return }
        let name = "\(plan.name) area".replacing("/", with: "-").replacing(":", with: "-")
        do {
            try AreaFile.data(around: orbit.centre, reach: reach + 30).write(to: .downloadsDirectory.appending(path: "\(name).zip"))
            hasSavedArea = true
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
        guard let orbit else { return }
        let reach = reach
        find(.reading(0)) { tell in
            try await SiteModel.lidar(places, around: orbit.centre, reach: reach) { tell(.reading($0)) }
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
            let footage = try await Footage(Footage.files(in: places), on: Course(plan, mission, over: ground)) { tell(.matching($0)) }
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
                if editor.closeUps == nil { editor.setCloseUps(true) }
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
        stop()
        problem = nil
        if case .making = step {} else { cancel() }
    }

    func close() {
        stop()
        cancel()
    }
}
