import FlightCore
import MapKit
import SwiftUI

/// What the map shows, and where to move it.
@MainActor @Observable
final class MapCamera {
    struct Target: Equatable {
        let id = UUID()
        let rect: MKMapRect

        static func == (a: Target, b: Target) -> Bool { a.id == b.id }
    }

    fileprivate(set) var centre = CLLocationCoordinate2D(latitude: -27, longitude: 133)
    /// Metres across the map.
    fileprivate(set) var width = Double.infinity
    @ObservationIgnored fileprivate var visible = MKMapRect.world
    fileprivate(set) var target: Target?

    func go(to rect: MKMapRect) { target = Target(rect: rect) }
    func shows(_ place: Coordinate) -> Bool { visible.contains(MKMapPoint(place)) }
}

/// The site from above. Corners, stops, subjects and the take-off point can all be dragged.
struct FlightMap: View {
    let editor: PlanEditor
    let camera: MapCamera

    var body: some View {
        MapCanvas(editor: editor, camera: camera, ground: editor.ground, target: camera.target, scene: MapScene(
            plan: editor.plan, survey: editor.mission?.survey, paths: editor.paths, flight: editor.flight,
            selection: editor.selection, cursor: editor.cursor, drawn: editor.drawn, takeOff: editor.glidingTakeOff ?? editor.plan?.takeOff,
            wayHome: editor.wayHome, zones: editor.zones, wires: editor.wires, wire: editor.wire, thing: editor.thing, spot: editor.spot, facing: editor.facing,
            adding: editor.adding, clicks: editor.clicks, picked: editor.picked, buildings: editor.mode == .paths ? editor.buildings : [], walls: editor.walls))
    }
}

private struct MapScene {
    var plan: FlightPlan?
    var survey: SurveyShape?
    var paths: [FlightPath] = []
    var flight = 0
    var selection: Int?
    var cursor: Double?
    /// How much of the flight to draw, from 0 to 1.
    var drawn = 1.0
    var takeOff: Coordinate?
    /// The straight line home, when it goes over a height limit.
    var wayHome: WayHome?
    var zones: [Zone] = []
    var wires: [Wire] = []
    /// The selected one, or the selected tree or building.
    var wire: PowerLine.ID?
    var thing: Thing.ID?
    /// The selected point of the selected path.
    var spot = 0
    /// The bearing that is to the right in the side view.
    var facing = 90.0
    /// What is being added.
    var adding: PlanEditor.Adding?
    var clicks: [Coordinate] = []
    var picked: [Footprint] = []
    var buildings: [Footprint] = []
    var walls: [WallView] = []
    /// Whether a ring can be pulled in or out where the side view's line meets it.
    var hasRing: Bool { wire == nil && thing == nil && adding == nil }

    var path: FlightPath? { paths.isEmpty ? nil : paths[min(flight, paths.count - 1)] }
}

private struct MapCanvas: NSViewRepresentable {
    let editor: PlanEditor
    let camera: MapCamera
    let ground: ElevationGrid?
    let target: MapCamera.Target?
    let scene: MapScene

    func makeCoordinator() -> MapCoordinator { MapCoordinator(editor: editor, camera: camera) }
    func makeNSView(context: Context) -> NSView { context.coordinator.container }
    func updateNSView(_ view: NSView, context: Context) { context.coordinator.show(scene, ground: ground, target: target) }
}

@MainActor
private final class MapCoordinator: NSObject, MKMapViewDelegate {
    let container = MapContainer()
    private let map = MKMapView()
    private let handles: HandlesView
    private let editor: PlanEditor
    private let camera: MapCamera
    private var hasShownPlan = false
    private var shownTarget: MapCamera.Target?
    /// Somewhere to go once the map has a size.
    private var destination: MKMapRect?
    private var shownGround: [Double]?
    private var contours: ContourOverlay?
    private var drawingContours: Task<Void, Never>?

    init(editor: PlanEditor, camera: MapCamera) {
        self.editor = editor
        self.camera = camera
        handles = HandlesView(editor: editor, map: map)
        super.init()
        let style = MKHybridMapConfiguration(elevationStyle: .flat)
        style.pointOfInterestFilter = .excludingAll
        map.preferredConfiguration = style
        map.isRotateEnabled = false
        map.isPitchEnabled = false
        map.showsScale = true
        map.delegate = self
        map.addGestureRecognizer(NSClickGestureRecognizer(target: self, action: #selector(clicked)))
        for view in [map, handles] {
            view.frame = container.bounds
            view.autoresizingMask = [.width, .height]
            container.addSubview(view)
        }
        // The map's own would have the zones drawn over it.
        let zoom = MKZoomControl(mapView: map)
        zoom.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(zoom)
        NSLayoutConstraint.activate([
            zoom.trailingAnchor.constraint(equalTo: container.trailingAnchor, constant: -10), zoom.bottomAnchor.constraint(equalTo: container.bottomAnchor, constant: -10),
        ])
        container.onLayout = { [weak self] in self?.goIfPossible(animated: false) }
        destination = MKMapRect(around: [
            CLLocationCoordinate2D(latitude: -10, longitude: 112), CLLocationCoordinate2D(latitude: -44, longitude: 154),
        ])
    }

    func show(_ scene: MapScene, ground: ElevationGrid?, target: MapCamera.Target?) {
        handles.scene = scene
        if let plan = scene.plan, !hasShownPlan {
            hasShownPlan = true
            let site = MKMapRect(around: ([plan.takeOff] + plan.places).map(CLLocationCoordinate2D.init)), isNew = shownTarget != nil
            // The settings and the profile come in with the plan and make the map smaller.
            Task {
                destination = site
                goIfPossible(animated: isNew)
            }
        } else {
            if let target, target != shownTarget { destination = target.rect }
            goIfPossible(animated: true)
        }
        shownTarget = target
        showContours(of: ground)
    }

    private func goIfPossible(animated: Bool) {
        guard let destination, container.bounds.width > 160, container.bounds.height > 160 else { return }
        self.destination = nil
        map.setVisibleMapRect(destination, edgePadding: NSEdgeInsets(top: 60, left: 60, bottom: 60, right: 60),
                              animated: animated && container.window != nil)
    }

    private func showContours(of ground: ElevationGrid?) {
        let new = ground.map { [$0.west, $0.north, Double($0.columns), Double($0.rows), $0.source.margin] }
        guard new != shownGround else { return }
        shownGround = new
        drawingContours?.cancel()
        guard let ground else {
            replaceContours(with: nil)
            return
        }
        drawingContours = Task {
            let lines = await Task.detached(priority: .utility) { Contours(ground) }.value
            guard !Task.isCancelled else { return }
            replaceContours(with: ContourOverlay(lines))
        }
    }

    private func replaceContours(with new: ContourOverlay?) {
        if let contours { map.removeOverlay(contours) }
        contours = new
        if let new { map.addOverlay(new, level: .aboveRoads) }
    }

    @objc private func clicked(_ recogniser: NSClickGestureRecognizer) {
        handles.clickedMap(at: recogniser.location(in: handles))
    }

    func mapView(_ mapView: MKMapView, regionDidChangeAnimated animated: Bool) { handles.moveLabels() }

    func mapViewDidChangeVisibleRegion(_ mapView: MKMapView) {
        handles.needsDisplay = true
        let rect = mapView.visibleMapRect, centre = mapView.centerCoordinate
        // The map can move while SwiftUI is updating, when nothing it watches may change.
        Task {
            camera.visible = rect
            camera.centre = centre
            camera.width = rect.width / MKMapPointsPerMeterAtLatitude(centre.latitude)
        }
    }

    func mapView(_ mapView: MKMapView, rendererFor overlay: any MKOverlay) -> MKOverlayRenderer {
        guard let contours = overlay as? ContourOverlay else { return MKOverlayRenderer(overlay: overlay) }
        return ContourRenderer(contours)
    }
}

private final class MapContainer: NSView {
    var onLayout: () -> Void = {}

    override func layout() {
        super.layout()
        onLayout()
    }
}

/// Draws the plan over the map and takes the pointer only where there is something to drag,
/// so everywhere else the map still pans and zooms.
private final class HandlesView: NSView {
    var scene = MapScene() {
        didSet {
            needsDisplay = true
            if scene.wires != oldValue.wires { wires = scene.wires.map { ($0, $0.line.path.map(MKMapPoint.init)) } }
            if scene.zones != oldValue.zones { zones = scene.zones.compactMap(ZoneArt.init) }
            // A new route can run over a name, but names that jump about in a drag are worse.
            if drag == nil, scene.zones != oldValue.zones || scene.paths.count != oldValue.paths.count || scene.path?.length != oldValue.path?.length
                || scene.plan?.aircraftID != oldValue.plan?.aircraftID || scene.plan?.approvals != oldValue.plan?.approvals { areLabelsPlaced = false }
        }
    }
    private var zones: [ZoneArt] = []
    private var wires: [(wire: Wire, corners: [MKMapPoint])] = []
    private var hoveredWire: PowerLine.ID? { didSet { if hoveredWire != oldValue { needsDisplay = true } } }
    private var hovered: PlanEditor.Handle? { didSet { if hovered != oldValue { needsDisplay = true } } }
    /// Where the pointer is while something is added.
    private var pointer: CGPoint?
    /// Where each zone's name starts. They move with the map and are placed again once it stops.
    private var labels: [Zone.ID: MKMapPoint] = [:]
    private var areLabelsPlaced = false
    private let editor: PlanEditor
    private let map: MKMapView
    /// `offset` is from the pointer to the handle's own place. A click on the line of a path that is already selected adds a point to it.
    private var drag: (handle: PlanEditor.Handle, offset: CGSize, start: CGPoint, isOther: Bool, moved: Bool)?

    init(editor: PlanEditor, map: MKMapView) {
        self.editor = editor
        self.map = map
        super.init(frame: .zero)
        clipsToBounds = true
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self))
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel("Site map")
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }

    // MARK: Where things are

    /// The map is never turned or tilted, so one scale and offset place everything on it.
    private struct Projection {
        let origin: MKMapPoint
        let offset: CGPoint
        let scale: Double

        func point(_ p: MKMapPoint) -> CGPoint {
            CGPoint(x: offset.x + (p.x - origin.x) * scale, y: offset.y + (p.y - origin.y) * scale)
        }
        func place(_ p: CGPoint) -> MKMapPoint { MKMapPoint(x: origin.x + (p.x - offset.x) / scale, y: origin.y + (p.y - offset.y) / scale) }
        func coordinate(_ p: CGPoint) -> Coordinate? {
            let place = place(p).coordinate
            return try? Coordinate(latitude: place.latitude, longitude: place.longitude)
        }
    }

    private var projection: Projection? {
        let rect = map.visibleMapRect
        guard bounds.width > 0, rect.width > 0 else { return nil }
        let first = MKMapPoint(x: rect.minX, y: rect.minY), last = MKMapPoint(x: rect.maxX, y: rect.maxY)
        let from = map.convert(first.coordinate, toPointTo: self), to = map.convert(last.coordinate, toPointTo: self)
        guard to.x > from.x else { return nil }
        return Projection(origin: first, offset: from, scale: (to.x - from.x) / (last.x - first.x))
    }

    private func places(_ projection: Projection) -> [(handle: PlanEditor.Handle, point: CGPoint)] {
        guard let plan = scene.plan else { return [] }
        var places: [(PlanEditor.Handle, CGPoint)] = [(.takeOff, projection.point(MKMapPoint(scene.takeOff ?? plan.takeOff)))]
        switch plan.route {
        case .survey(let survey):
            let corners = survey.area.map { projection.point(MKMapPoint($0)) }
            for (index, corner) in corners.enumerated() {
                places.append((.corner(index), corner))
                if survey.purpose == .road, index == corners.count - 1 { break }
                let next = corners[(index + 1) % corners.count]
                // Too short a side has no room for a handle between its corners.
                if hypot(next.x - corner.x, next.y - corner.y) > 70 {
                    places.append((.side(index), CGPoint(x: (corner.x + next.x) / 2, y: (corner.y + next.y) / 2)))
                }
            }
            if let crossing = survey.crossing { places.append((.crossing, projection.point(MKMapPoint(crossing)))) }
        case .points(let route):
            places += route.stops.enumerated().map { (.stop($0.offset), projection.point(MKMapPoint($0.element.place))) }
        case .orbit(let orbit):
            let outline = outline(of: orbit.centre, orbit.size, projection)
            places.append((.centre, CGPoint(x: outline.midX, y: outline.midY)))
            // Zoomed out, the two would sit on top of each other.
            if outline.width > 40 {
                let out = outline.width / 2 * 0.5.squareRoot()
                places.append((.edge, CGPoint(x: outline.midX + out, y: outline.midY + out)))
            }
        case .tower(let tower):
            places.append((.centre, projection.point(MKMapPoint(tower.centre))))
        case .facade(let facade):
            places += [(.left, projection.point(MKMapPoint(facade.left))), (.right, projection.point(MKMapPoint(facade.right)))]
        case .paths:
            guard let path = editor.selectedPath, scene.adding == nil else { break }
            places += path.spots.indices.map { (.spot($0), projection.point(MKMapPoint(path.place(of: $0)))) }
            if scene.cursor == nil, let target = editor.target { places.append((.aim, projection.point(MKMapPoint(target.place)))) }
        }
        if let thing = editor.selectedThing {
            let ends = thing.ends.map { projection.point(MKMapPoint($0)) }, side = thing.outline.map { projection.point(MKMapPoint($0)) }
            if thing.kind == .building { places += ends.enumerated().map { (.thingEnd(thing.id, $0.offset), $0.element) } }
            // The middle of a building's side, or the east of a tree.
            places.append((.thingWidth(thing.id), thing.kind == .tree ? side[side.count / 4] : CGPoint(x: (side[0].x + side[1].x) / 2, y: (side[0].y + side[1].y) / 2)))
        }
        if let wire = editor.selectedWire, wire.line.isDrawn {
            places += wire.line.path.enumerated().map { (.pole(wire.id, $0.offset), projection.point(MKMapPoint($0.element))) }
        }
        return places
    }

    /// The circle on the map around the subject of an orbit or tower.
    private func outline(of centre: Coordinate, _ size: Double, _ projection: Projection) -> CGRect {
        let middle = projection.point(MKMapPoint(centre))
        let edge = projection.point(MKMapPoint(LocalFrame(origin: centre).coordinate(Point(size, 0))))
        return CGRect(x: middle.x, y: middle.y, width: 0, height: 0).insetBy(dx: middle.x - edge.x, dy: middle.x - edge.x)
    }

    private func handle(at point: CGPoint) -> PlanEditor.Handle? {
        guard let projection else { return nil }
        let near = places(projection).map { (handle: $0.handle, distance: hypot($0.point.x - point.x, $0.point.y - point.y)) }
            .min { $0.distance < $1.distance }
        if let near, near.distance < 13 { return near.handle }
        if let grip = ringGrip(projection), hypot(grip.x - point.x, grip.y - point.y) < 16, let selection = scene.selection { return .ring(selection) }
        return line(at: point, projection) ?? thing(at: point, projection)
    }

    /// Where the selected ring is pulled from: on the line the side view looks along.
    private func ringGrip(_ projection: Projection) -> CGPoint? {
        guard case .orbit(let orbit) = scene.plan?.route, scene.hasRing, let selection = scene.selection, editor.passes.indices.contains(selection) else { return nil }
        let circle = outline(of: orbit.centre, editor.passes[selection].out, projection), turn = scene.facing * .pi / 180
        return CGPoint(x: circle.midX + circle.width / 2 * sin(turn), y: circle.midY - circle.width / 2 * cos(turn))
    }

    /// The tree or building under a point.
    private func thing(at point: CGPoint, _ projection: Projection) -> PlanEditor.Handle? {
        guard let place = projection.coordinate(point), let things = scene.plan?.things else { return nil }
        let near = things.map { ($0.id, $0.distance(from: place) * metre(projection)) }.min { $0.1 < $1.1 }
        return near.flatMap { $0.1 < 5 ? .thing($0.0) : nil }
    }

    /// Points for each metre.
    private func metre(_ projection: Projection) -> Double {
        scene.plan.map { MKMapPointsPerMeterAtLatitude($0.takeOff.latitude) * projection.scale } ?? 1
    }

    /// Rings, rows, a wall and paths, which can be taken hold of anywhere along them.
    private func line(at point: CGPoint, _ projection: Projection) -> PlanEditor.Handle? {
        if case .paths = scene.plan?.route { return pathLine(at: point, projection)?.spots.map { .path($0.path, after: $0.after) } }
        guard let out = editor.passes.first?.out, let place = projection.coordinate(point) else { return nil }
        switch scene.plan?.route {
        case .orbit(let orbit):
            // Something the pilot put there is on top of the rings.
            guard thing(at: point, projection) == nil else { return nil }
            let middle = projection.point(MKMapPoint(orbit.centre)), away = hypot(point.x - middle.x, point.y - middle.y), scale = metre(projection)
            let near = editor.passes.indices.map { ($0, abs(away - editor.passes[$0].out * scale) - ($0 == scene.selection && scene.hasRing ? 2 : 0)) }.min { $0.1 < $1.1 }
            return near.flatMap { $0.1 < 7 ? .ring($0.0) : nil }
        case .tower(let tower):
            let ring = outline(of: tower.centre, out, projection)
            return abs(hypot(point.x - ring.midX, point.y - ring.midY) - ring.width / 2) < 9 ? .passes : nil
        case .facade(let facade):
            let here = facade.position(of: place), scale = outline(of: facade.left, 1, projection).width / 2
            if abs(here.out - out) * scale < 9, (-out...facade.length + out).contains(here.along) { return .passes }
            return abs(here.out) * scale < 9 && (0...facade.length).contains(here.along) ? .wall : nil
        default: return nil
        }
    }

    /// The nearest place on any flight's paths, with the selected one's first when two are as near.
    private func pathLine(at point: CGPoint, _ projection: Projection) -> (flight: Int, sample: FlightPath.Sample, spots: (path: Int, after: Int)?)? {
        var best: (away: Double, flight: Int, sample: FlightPath.Sample)?
        for (index, path) in scene.paths.enumerated() {
            for (a, b) in zip(path.samples, path.samples.dropFirst()) where b.spots != nil {
                let from = projection.point(a.place), to = projection.point(b.place)
                let away = Point(point.x, point.y).distance(to: Point(from.x, from.y), Point(to.x, to.y)) - (b.pass == scene.selection ? 2 : 0)
                if away < best?.away ?? 8 { best = (away, index, b) }
            }
        }
        return best.map { best in (best.flight, best.sample, best.sample.pass.flatMap { pass in best.sample.spots.map { (pass, $0.after) } }) }
    }

    /// The power line under a point.
    private func wire(at point: CGPoint) -> PowerLine.ID? {
        guard let projection else { return nil }
        let here = Point(point.x, point.y)
        var best: (away: Double, id: PowerLine.ID)?
        for (wire, corners) in wires {
            let line = corners.map(projection.point).map { Point($0.x, $0.y) }
            for (a, b) in zip(line, line.dropFirst()) {
                let away = here.distance(to: a, b)
                if away < best?.away ?? 8 { best = (away, wire.id) }
            }
        }
        return best?.id
    }

    /// Metres along the shown flight where its line passes under a point.
    private func along(at point: CGPoint) -> Double? {
        guard let projection, let path = scene.path else { return nil }
        var best = (distance: 10.0, along: Double?.none)
        for sample in path.samples {
            let here = projection.point(sample.place), distance = hypot(here.x - point.x, here.y - point.y)
            if distance < best.distance { best = (distance, sample.along) }
        }
        return best.along
    }

    // MARK: Pointer

    override func hitTest(_ point: NSPoint) -> NSView? {
        drag != nil || scene.adding == nil && handle(at: convert(point, from: superview)) != nil ? self : nil
    }

    override func scrollWheel(with event: NSEvent) { map.scrollWheel(with: event) }
    override func magnify(with event: NSEvent) { map.magnify(with: event) }

    override func mouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        guard let handle = handle(at: point) else { return }
        window?.makeFirstResponder(self)
        editor.stop()
        if let place = projection?.coordinate(point) { editor.take(at: place) }
        var offset = CGSize.zero, isOther = false
        if handle == .wall, case .facade(let facade) = scene.plan?.route,
           let middle = projection?.point(MKMapPoint(facade.place(along: facade.length / 2, out: 0))) {
            offset = CGSize(width: middle.x - point.x, height: middle.y - point.y)
        }
        switch handle {
        case .thing(let id), .thingWidth(let id), .thingEnd(let id, _): editor.choose(thing: id)
        case .pole: break
        case .ring(let index): editor.selectPass(index)
        case .path(let index, let after):
            isOther = index != scene.selection || !scene.hasRing
            let share = projection.flatMap { pathLine(at: point, $0) }?.sample.spots?.share ?? 0
            editor.choosePath(index)
            if let count = editor.selectedPath?.spots.count { editor.spot = share > 0.5 ? (after + 1) % count : after }
            // The line can have been found on another flight than the one shown.
            editor.cursor = nil
        case .spot(let index):
            editor.choose(thing: nil)
            editor.spot = index
        case .corner(let index), .stop(let index):
            editor.choose(thing: nil)
            editor.selection = index
        case .takeOff, .side, .crossing, .centre, .edge, .left, .right, .wall, .passes, .aim: editor.choose(thing: nil)
        }
        drag = (handle, offset, point, isOther, false)
        needsDisplay = true
        NSCursor.closedHand.set()
    }

    override func mouseDragged(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        guard let current = drag,
              let place = projection?.coordinate(CGPoint(x: point.x + current.offset.width, y: point.y + current.offset.height)) else { return }
        // A click with a small slip is still a click.
        guard current.moved || hypot(point.x - current.start.x, point.y - current.start.y) > 2 else { return }
        drag = (editor.move(current.handle, to: place), current.offset, current.start, current.isOther, true)
        pointer = point
    }

    override func mouseUp(with event: NSEvent) {
        if drag?.moved == true { editor.commit() } else if let drag, case .path(_, let after) = drag.handle, !drag.isOther { addSpot(after: after, at: drag.start) }
        (drag, pointer) = (nil, nil)
        mouseMoved(with: event)
    }

    override func mouseMoved(with event: NSEvent) {
        guard drag == nil else { return }
        let point = convert(event.locationInWindow, from: nil)
        if scene.adding != nil {
            (pointer, hovered, hoveredWire) = (point, nil, nil)
            needsDisplay = true
            return NSCursor.crosshair.set()
        }
        hovered = handle(at: point)
        let isOverHandle = hovered != nil
        hoveredWire = isOverHandle ? nil : wire(at: point)
        if isOverHandle { NSCursor.openHand.set() } else if hoveredWire != nil { NSCursor.pointingHand.set() } else if editor.mode == .points { NSCursor.crosshair.set() } else { NSCursor.arrow.set() }
        let isOnLine = switch hovered { case nil, .ring, .path, .passes: true; default: false }
        if !editor.isPlaying { editor.cursor = isOnLine ? along(at: point) : nil }
    }

    override func mouseExited(with event: NSEvent) {
        guard drag == nil else { return }
        NSCursor.arrow.set()
        (hovered, hoveredWire, pointer) = (nil, nil, nil)
        if !editor.isPlaying { editor.cursor = nil }
    }

    func clickedMap(at point: CGPoint) {
        window?.makeFirstResponder(self)
        guard let place = projection?.coordinate(point), scene.plan != nil else { return }
        if scene.adding != nil { return editor.click(at: place) }
        let wire = wire(at: point), wasChosen = scene.wire != nil || scene.thing != nil
        editor.choose(wire: wire)
        // With one chosen, a click beside it only means the pilot is done with it.
        guard wire == nil, !wasChosen, editor.mode == .points else { return }
        editor.addStop(at: place, along: along(at: point))
    }

    /// Puts a point where the pointer is on the line of the selected path.
    private func addSpot(after spot: Int, at point: CGPoint) {
        guard let projection, let sample = pathLine(at: point, projection)?.sample, sample.pass == scene.selection else { return }
        let place = sample.place.coordinate
        guard let place = try? Coordinate(latitude: place.latitude, longitude: place.longitude) else { return }
        editor.addSpot(after: spot, at: place, up: sample.aboveGround)
    }

    override func keyDown(with event: NSEvent) {
        if scene.adding != nil, event.keyCode == 36 || event.keyCode == 76 { return editor.finishAdding() }
        // Escape.
        if event.keyCode == 53, scene.wire != nil || scene.thing != nil { return editor.choose(thing: nil) }
        if editor.mode == .paths, let next = ["]": 1, "[": -1][event.charactersIgnoringModifiers ?? ""] { return editor.chooseNextSpot(next) }
        let step = event.modifierFlags.contains(.shift) ? 10.0 : 1
        switch event.specialKey {
        case .leftArrow: editor.nudgeSelection(east: -step, north: 0)
        case .rightArrow: editor.nudgeSelection(east: step, north: 0)
        case .upArrow: editor.nudgeSelection(east: 0, north: step)
        case .downArrow: editor.nudgeSelection(east: 0, north: -step)
        case .delete, .backspace, .deleteForward: if scene.wire != nil || scene.thing != nil { editor.removeAvoided() } else { editor.removeSelection() }
        default: super.keyDown(with: event)
        }
    }

    // MARK: Drawing

    func moveLabels() {
        areLabelsPlaced = false
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let context = NSGraphicsContext.current?.cgContext, let projection, let plan = scene.plan else { return }
        context.setLineJoin(.round)
        context.setLineCap(.round)
        let pen = Pen(context: context), accent = NSColor.controlAccentColor
        drawZones(plan, projection, pen)
        if case .paths = plan.route { drawBuildings(projection, pen) }
        drawThings(plan, projection, pen)
        drawWires(projection, pen)
        switch plan.route {
        case .paths: drawPaths(projection, pen)
        case .survey, .points:
            drawFlight(plan, projection, pen)
            if scene.cursor == nil { drawWayHome(projection, pen) }
        case .orbit(let orbit): drawPasses(around: CGPath(ellipseIn: outline(of: orbit.centre, orbit.size, projection), transform: nil), projection, pen)
        case .tower(let tower): drawPasses(around: CGPath(ellipseIn: outline(of: tower.centre, tower.size, projection), transform: nil), projection, pen)
        case .facade(let facade): draw(facade, projection, pen)
        }

        if plan.route.capture != nil, scene.cursor == nil { drawWayHome(projection, pen) }
        if case .orbit(let orbit) = plan.route { drawGrip(orbit, projection, pen) }
        drawGhost(projection, pen)
        for (handle, point) in places(projection) {
            switch handle {
            case .takeOff:
                pen.dot(point, 6.5, .black, .white, width: 2)
                let isNearEdge = point.x > bounds.width - 70
                draw("Take-off", at: CGPoint(x: point.x + (isNearEdge ? -60 : 12), y: point.y), size: 12, .white, centred: false)
            case .corner(let index):
                let isSelected = index == scene.selection
                pen.dot(point, 5.5, isSelected ? accent : .white, isSelected ? .white : .black.withAlphaComponent(0.6))
            case .side:
                pen.dot(point, 3, .white.withAlphaComponent(0.7), Pen.casing, width: 1)
            case .crossing:
                pen.dot(point, 6, .white, .systemOrange, width: 2)
            case .stop(let index):
                let isSelected = index == scene.selection
                pen.dot(point, 10, isSelected ? accent : .white, isSelected ? .white : accent, width: 2)
                draw("\(index + 1)", at: point, size: 11, isSelected ? .white : .black, centred: true)
            case .centre:
                pen.dot(point, 7, .white, .black.withAlphaComponent(0.6))
                pen.dot(point, 1.5, .black, .black)
            case .edge, .left, .right:
                pen.dot(point, 5.5, .white, .black.withAlphaComponent(0.6))
            case .thingWidth, .thingEnd, .pole:
                pen.dot(point, 5, .black, .systemYellow, width: 2)
            case .spot(let index):
                let isSelected = index == scene.spot
                pen.dot(point, isSelected ? 7 : hovered == handle ? 6 : 4.5, isSelected ? accent : .white, isSelected ? .white : accent, width: 2)
            case .aim:
                pen.dot(point, hovered == .aim || drag?.handle == .aim ? 9 : 8, .black.withAlphaComponent(0.35), .white, width: 2)
                pen.dot(point, 1.5, .white, .white)
            case .wall, .passes, .ring, .thing, .path: break
            }
        }
        if let cursor = scene.cursor, let path = scene.path {
            let here = path.sample(at: cursor)
            pen.dot(projection.point(here.place), 5.5, here.isOnCross ? .systemOrange : accent, .white, width: 2)
        }
    }

    /// Hatched in red where the drone can't go. White is only to know about: a helipad, a zone the pilot has approval for,
    /// or one near an airport that a Mini may fly low in.
    private func drawZones(_ plan: FlightPlan, _ projection: Projection, _ pen: Pen) {
        let context = pen.context
        let shown = zones.compactMap { art -> (art: ZoneArt, outline: CGPath)? in
            guard let outline = art.outline(at: projection.point(art.origin), scale: projection.scale), outline.boundingBox.intersects(bounds) else { return nil }
            return (art, outline)
        }
        for (art, outline) in shown {
            let isHelipad = art.zone.kind == .helipad, isOpen = art.zone.limit(for: plan) == nil || art.zone.lowLimit(for: plan) != nil
            let ink = isOpen ? NSColor.white : .systemRed
            if !isHelipad {
                context.saveGState()
                context.addPath(outline)
                context.clip()
                context.setFillColor(ink.withAlphaComponent(isOpen ? 0.05 : 0.12).cgColor)
                context.fill(bounds)
                // The lines stay where they are on the ground as the map moves.
                let place = projection.point(art.origin), gap = 9.0, hatch = CGMutablePath()
                for x in stride(from: (place.x + place.y - bounds.height).truncatingRemainder(dividingBy: gap) - bounds.height, to: bounds.width, by: gap) {
                    hatch.move(to: CGPoint(x: x, y: bounds.height))
                    hatch.addLine(to: CGPoint(x: x + bounds.height, y: 0))
                }
                pen.stroke(hatch, ink.withAlphaComponent(isOpen ? 0.2 : 0.4), 1)
                context.restoreGState()
            }
            pen.stroke(outline, Pen.casing, 3.5)
            if isHelipad { context.setLineDash(phase: 0, lengths: [1, 5]) }
            pen.stroke(outline, ink, isHelipad ? 2 : 1.5)
            context.setLineDash(phase: 0, lengths: [])
        }
        if !areLabelsPlaced { placeLabels(shown, plan, projection) }
        for (art, _) in shown {
            guard let place = labels[art.zone.id].map(projection.point) else { continue }
            for (index, text) in art.label(for: plan).enumerated() {
                draw(text, at: CGPoint(x: place.x, y: place.y + 8 + Double(index) * 15), size: 12, .white, centred: false)
            }
        }
    }

    /// Power lines, with a dot at each pole and a band as wide as they could be out. Yellow, because a map's cross is orange.
    private func drawWires(_ projection: Projection, _ pen: Pen) {
        let context = pen.context, ink = NSColor.systemYellow, view = bounds.insetBy(dx: -40, dy: -40)
        for (wire, corners) in wires {
            let points = corners.map(projection.point), line = CGMutablePath(), isUnder = wire.id == scene.wire || wire.id == hoveredWire
            line.addLines(between: points)
            guard let first = corners.first, line.boundingBox.intersects(view) else { continue }
            if !wire.isGone {
                context.setLineCap(.butt)
                pen.stroke(line, ink.withAlphaComponent(0.25), 2 * wire.line.reach * MKMapPointsPerMeterAtLatitude(first.coordinate.latitude) * projection.scale)
                context.setLineCap(.round)
            }
            // One that isn't there is still there to put back.
            if wire.isGone {
                context.setLineDash(phase: 0, lengths: [5, 6])
                pen.stroke(line, isUnder ? ink : .white.withAlphaComponent(0.6), isUnder ? 3 : 1.5)
                context.setLineDash(phase: 0, lengths: [])
                continue
            }
            pen.stroke(line, Pen.casing, isUnder ? 5.5 : 4)
            pen.stroke(line, ink, isUnder ? 3.5 : 2)
            // Zoomed out, they would run into each other.
            let gaps = zip(points, points.dropFirst()).map { hypot($0.x - $1.x, $0.y - $1.y) }.sorted()
            guard let gap = gaps.dropFirst(gaps.count / 2).first, gap > 24 else { continue }
            for point in points where view.contains(point) { pen.dot(point, 3.5, .black, ink, width: 1.5) }
        }
    }

    /// Trees and buildings the pilot put there, in the same yellow as power lines.
    private func drawThings(_ plan: FlightPlan, _ projection: Projection, _ pen: Pen) {
        for thing in plan.things {
            let shape = CGMutablePath(), isUnder = thing.id == scene.thing || hovered == .thing(thing.id)
            shape.addLines(between: thing.outline.map { projection.point(MKMapPoint($0)) })
            shape.closeSubpath()
            pen.context.addPath(shape)
            pen.context.setFillColor(NSColor.systemYellow.withAlphaComponent(0.28).cgColor)
            pen.context.fillPath()
            pen.stroke(shape, Pen.casing, isUnder ? 5 : 3.5)
            pen.stroke(shape, .systemYellow, isUnder ? 3 : 1.5)
        }
    }

    /// What a click would add.
    private func drawGhost(_ projection: Projection, _ pen: Pen) {
        guard let adding = scene.adding else { return }
        let isPath = [.round, .wall, .ring, .points].contains(adding), ink = isPath ? NSColor.controlAccentColor : .systemYellow
        let here = pointer.flatMap(projection.coordinate), points = editor.ghost(at: here).map { projection.point(MKMapPoint($0)) }, line = CGMutablePath()
        if adding == .round || adding == .wall {
            for building in scene.picked + [here.flatMap(editor.building(at:))].compactMap(\.self) where adding == .round {
                let shape = CGMutablePath()
                shape.addLines(between: building.corners.map { projection.point(MKMapPoint($0)) })
                shape.closeSubpath()
                pen.context.addPath(shape)
                pen.context.setFillColor(ink.withAlphaComponent(0.3).cgColor)
                pen.context.fillPath()
            }
            if adding == .wall, let here, let (building, wall) = editor.wall(near: here) {
                line.addLines(between: [wall, (wall + 1) % building.corners.count].map { projection.point(MKMapPoint(building.corners[$0])) })
                pen.stroke(line, .white, 5)
            }
        }
        if points.count > 1 {
            let line = CGMutablePath()
            line.addLines(between: points)
            pen.stroke(line, Pen.casing, 4.5)
            pen.stroke(line, ink, 2.5)
        }
        for place in scene.clicks { pen.dot(projection.point(MKMapPoint(place)), 3.5, isPath ? .white : .black, ink) }
        if adding == .tree, let pointer {
            let radius = 4 * metre(projection), circle = CGPath(ellipseIn: CGRect(x: pointer.x - radius, y: pointer.y - radius, width: radius * 2, height: radius * 2), transform: nil)
            pen.stroke(circle, Pen.casing, 3.5)
            pen.stroke(circle, ink, 1.5)
        }
    }

    /// The line the side view looks along, and where the selected ring can be pulled in or out. That is anywhere on it, but nothing else says so.
    private func drawGrip(_ orbit: Orbit, _ projection: Projection, _ pen: Pen) {
        guard scene.adding == nil, scene.drawn == 1 else { return }
        let far = (editor.passes.map(\.out).max() ?? 0) * metre(projection) + 14, middle = projection.point(MKMapPoint(orbit.centre)), turn = scene.facing * .pi / 180
        let way = CGPoint(x: sin(turn), y: -cos(turn)), line = CGMutablePath()
        line.addLines(between: [CGPoint(x: middle.x - way.x * far, y: middle.y - way.y * far), CGPoint(x: middle.x + way.x * far, y: middle.y + way.y * far)])
        pen.context.setLineDash(phase: 0, lengths: [2, 5])
        pen.stroke(line, .white.withAlphaComponent(0.7), 1)
        pen.context.setLineDash(phase: 0, lengths: [])
        guard let point = ringGrip(projection), let selection = scene.selection else { return }
        let isUnder = hovered == .ring(selection) || drag?.handle == .ring(selection), context = pen.context
        context.saveGState()
        context.translateBy(x: point.x, y: point.y)
        context.rotate(by: turn - .pi / 2)
        let box = CGPath(roundedRect: CGRect(x: -14, y: -9, width: 28, height: 18), cornerWidth: 9, cornerHeight: 9, transform: nil)
        context.addPath(box)
        context.setFillColor((isUnder ? NSColor.white : .controlAccentColor).cgColor)
        context.fillPath()
        pen.stroke(box, .white, 1.75)
        let arrows = CGMutablePath()
        for side in [-1.0, 1] { arrows.addLines(between: [CGPoint(x: side * 5, y: -3.2), CGPoint(x: side * 8.6, y: 0), CGPoint(x: side * 5, y: 3.2)]) }
        pen.stroke(arrows, isUnder ? .black : .white, 1.6)
        context.restoreGState()
        if drag?.handle == .ring(selection), drag?.moved == true, let text = editor.much(ofRing: selection) { tag(text, at: CGPoint(x: point.x, y: point.y - 24)) }
    }

    /// Words with a dark back, kept inside the map.
    private func tag(_ text: String, at place: CGPoint) {
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        let label = NSAttributedString(string: text, attributes: [.font: NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .regular), .foregroundColor: NSColor.white]), size = label.size()
        let middle = CGPoint(x: min(max(place.x, size.width / 2 + 12), bounds.width - size.width / 2 - 12), y: min(max(place.y, 16), bounds.height - 16))
        context.addPath(CGPath(roundedRect: CGRect(x: middle.x - size.width / 2 - 7, y: middle.y - 10, width: size.width + 14, height: 20), cornerWidth: 6, cornerHeight: 6, transform: nil))
        context.setFillColor(NSColor.black.withAlphaComponent(0.7).cgColor)
        context.fillPath()
        label.draw(at: CGPoint(x: middle.x - size.width / 2, y: middle.y - size.height / 2))
    }

    // MARK: Drawing paths

    /// Buildings the paths can go round, and how well what is flown sees their walls: green for 1 cm a pixel or finer, white for coarser and red for not at all.
    private func drawBuildings(_ projection: Projection, _ pen: Pen) {
        for building in scene.buildings {
            let shape = CGMutablePath()
            shape.addLines(between: building.corners.map { projection.point(MKMapPoint($0)) })
            shape.closeSubpath()
            guard shape.boundingBox.intersects(bounds) else { continue }
            pen.context.addPath(shape)
            pen.context.setFillColor(NSColor.white.withAlphaComponent(0.12).cgColor)
            pen.context.fillPath()
            pen.stroke(shape, .white.withAlphaComponent(0.55), 1)
        }
        guard scene.adding == nil else { return }
        pen.context.setLineCap(.butt)
        for wall in scene.walls {
            let a = projection.point(MKMapPoint(wall.a)), b = projection.point(MKMapPoint(wall.b)), count = Double(wall.pixels.count), long = max(hypot(b.x - a.x, b.y - a.y), 0.01)
            // A little outside the wall, so two that share a corner don't cover each other.
            let out = CGPoint(x: -(b.y - a.y) / long * 2, y: (b.x - a.x) / long * 2)
            func at(_ k: Int) -> CGPoint { CGPoint(x: a.x + (b.x - a.x) * Double(k) / count + out.x, y: a.y + (b.y - a.y) * Double(k) / count + out.y) }
            let whole = CGMutablePath()
            whole.addLines(between: [at(0), at(wall.pixels.count)])
            pen.stroke(whole, Pen.casing, 6)
            for (k, pixel) in wall.pixels.enumerated() {
                let piece = CGMutablePath()
                piece.addLines(between: [at(k), at(k + 1)])
                pen.stroke(piece, pixel.map { $0 <= WallView.fine ? .systemGreen : .white } ?? .systemRed, 3.5)
            }
        }
        pen.context.setLineCap(.round)
    }

    /// All the paths, with the selected one heavier, its points, and what the camera takes in from the one that is selected.
    private func drawPaths(_ projection: Projection, _ pen: Pen) {
        let accent = NSColor.controlAccentColor, chosen = scene.adding == nil ? scene.selection : nil
        let count = scene.paths.reduce(0) { $0 + $1.samples.count }
        var left = Int(Double(count) * scene.drawn), joins = CGMutablePath(), lines: [Int: (ok: CGMutablePath, wrong: CGMutablePath)] = [:]
        for (index, path) in scene.paths.enumerated() {
            for (a, b) in zip(path.samples, path.samples.dropFirst()) {
                left -= 1
                guard left > 0 else { break }
                let leg = [projection.point(a.place), projection.point(b.place)]
                if let pass = b.pass {
                    let line = lines[pass] ?? (CGMutablePath(), CGMutablePath())
                    (a.isWrong || b.isWrong ? line.wrong : line.ok).addLines(between: leg)
                    lines[pass] = line
                } else if index == scene.flight { joins.addLines(between: leg) }
            }
        }
        if let here = view(projection) {
            pen.context.addPath(here)
            pen.context.setFillColor(accent.withAlphaComponent(0.22).cgColor)
            pen.context.fillPath()
        }
        pen.context.setLineDash(phase: 0, lengths: [3, 5])
        pen.stroke(joins, .white.withAlphaComponent(0.75), 1.25)
        pen.context.setLineDash(phase: 0, lengths: [])
        for (pass, line) in lines.sorted(by: { ($0.key == chosen ? 1 : 0, $0.key) < ($1.key == chosen ? 1 : 0, $1.key) }) {
            let isUnder = if case .path(pass, _) = hovered { true } else { false }, width = pass == chosen ? 3 : isUnder ? 2.75 : 1.75
            for (piece, ink) in [(line.ok, accent), (line.wrong, .systemRed)] {
                pen.stroke(piece, Pen.casing, width + 2)
                pen.stroke(piece, ink, width)
            }
        }
        guard scene.adding == nil, scene.drawn == 1 else { return }
        for (pass, place) in numbers(projection) {
            pen.dot(place, 8, pass == chosen ? accent : .black.withAlphaComponent(0.65), pass == chosen ? .white : .clear, width: 1.5)
            draw("\(pass + 1)", at: place, size: 11, .white, centred: true)
        }
        guard let path = editor.selectedPath, scene.cursor == nil, let target = editor.target, path.spots.indices.contains(scene.spot) else { return }
        let from = projection.point(MKMapPoint(path.place(of: scene.spot))), to = projection.point(MKMapPoint(target.place)), look = CGMutablePath()
        look.addLines(between: [from, to])
        pen.context.setLineDash(phase: 0, lengths: [2, 4])
        pen.stroke(look, .white, 1.25)
        pen.context.setLineDash(phase: 0, lengths: [])
        guard let drag, drag.moved, let pointer else { return }
        switch drag.handle {
        case .path where path.kind != .points: tag("\(half(path.out)) out", at: CGPoint(x: pointer.x, y: pointer.y - 24))
        case .spot(let index):
            let up = path.up(of: index), near = scene.plan.flatMap { editor.ground?.neighbour(of: path.place(of: index), up: up, within: 12, on: $0) }
            tag(near.map { "\(half($0.away)) from \($0.kind.name($0.height))" } ?? "\(half(up)) up", at: CGPoint(x: from.x, y: from.y - 24))
        default: break
        }
    }

    /// What the camera takes in from the place under the pointer, or from the selected point, over the ground.
    private func view(_ projection: Projection) -> CGPath? {
        guard let plan = scene.plan, let across = plan.view?.across, let here = editor.cameraSample, scene.adding == nil else { return nil }
        let turn = here.bearing * .pi / 180, down = max(-here.tilt * .pi / 180, 0.08), far = min(max((here.aboveGround - 1.5) / tan(down), 4), 40) * metre(projection)
        let from = projection.point(here.place), half = atan(across), path = CGMutablePath()
        path.addLines(between: [from] + [turn - half, turn + half].map { CGPoint(x: from.x + sin($0) * far / cos(half), y: from.y - cos($0) * far / cos(half)) })
        path.closeSubpath()
        return path
    }

    /// Where each path's number goes: beside its line, away from every point and the other numbers.
    private func numbers(_ projection: Projection) -> [(pass: Int, place: CGPoint)] {
        guard case .paths(let route) = scene.plan?.route else { return [] }
        var busy = (editor.selectedPath.map { path in path.spots.indices.map { projection.point(MKMapPoint(path.place(of: $0))) } } ?? []) + [projection.point(MKMapPoint(scene.takeOff ?? scene.plan!.takeOff))]
        let all = scene.paths.flatMap(\.samples).filter { $0.pass != nil }, some = max(all.count / 160, 1)
        let lines = all.enumerated().filter { $0.offset % some == 0 }.map { ($0.element.pass!, projection.point($0.element.place)) }
        return route.paths.indices.compactMap { pass in
            let mine = lines.filter { $0.0 == pass }.map(\.1), others = lines.filter { $0.0 != pass }.map(\.1)
            var best: (room: Double, place: CGPoint)?
            for (a, b) in zip(mine, mine.dropFirst()) {
                let long = max(hypot(b.x - a.x, b.y - a.y), 0.01)
                for side in [-13.0, 13] {
                    let place = CGPoint(x: a.x - (b.y - a.y) / long * side, y: a.y + (b.x - a.x) / long * side)
                    guard bounds.insetBy(dx: 12, dy: 12).contains(place) else { continue }
                    func away(_ points: [CGPoint]) -> Double { points.map { hypot($0.x - place.x, $0.y - place.y) }.min() ?? 99 }
                    let room = min(away(busy), 26) + min(away(others), 16) + min(away(mine), 12)
                    if room > best?.room ?? 0 { best = (room, place) }
                }
            }
            guard let best else { return nil }
            busy.append(best.place)
            return (pass, best.place)
        }
    }

    /// Finds each zone's name the spot inside it that is furthest from the route, the corners and other names.
    private func placeLabels(_ shown: [(art: ZoneArt, outline: CGPath)], _ plan: FlightPlan, _ projection: Projection) {
        areLabelsPlaced = true
        labels = [:]
        let count = scene.paths.reduce(0) { $0 + $1.samples.count }, some = max(count / 250, 1), takeOff = projection.point(MKMapPoint(plan.takeOff))
        var busy = scene.paths.flatMap(\.samples).enumerated().filter { $0.offset % some == 0 }.map { projection.point($0.element.place) }
        busy += places(projection).map(\.point) + [CGPoint(x: takeOff.x + 55, y: takeOff.y)]
        for (art, outline) in shown {
            let label = art.label(for: plan), height = 15.0 * Double(label.count)
            let width = label.map { NSAttributedString(string: $0, attributes: [.font: NSFont.systemFont(ofSize: 12)]).size().width }.max() ?? 0
            // "Under 45 m" would be wrong anywhere that is also in a zone the drone can't enter.
            let closed = art.zone.lowLimit(for: plan) == nil ? [] : shown.filter { $0.art.zone.limit(for: plan) == 0 }.map(\.outline)
            var best = (room: 6.0, spot: CGPoint?.none)
            for x in stride(from: 10.0, to: bounds.width - width - 10, by: 16) {
                for y in stride(from: 40.0, to: bounds.height - height - 30, by: 12) {
                    var room = 90.0
                    for point in busy where room > best.room {
                        room = min(room, hypot(max(x - point.x, 0, point.x - x - width), max(y - point.y, 0, point.y - y - height)))
                    }
                    guard room > best.room else { continue }
                    let corners = [CGPoint(x: x - 4, y: y), CGPoint(x: x + width + 4, y: y), CGPoint(x: x - 4, y: y + height), CGPoint(x: x + width + 4, y: y + height)]
                    guard corners.allSatisfy({ outline.contains($0) }) else { continue }
                    let isInClosed = closed.contains { zone in
                        stride(from: x - 4, through: x + width + 4, by: 8).contains { x in [y, y + height / 2, y + height].contains { zone.contains(CGPoint(x: x, y: $0)) } }
                    }
                    if !isInClosed { best = (room, CGPoint(x: x, y: y)) }
                }
            }
            guard let spot = best.spot else { continue }
            labels[art.zone.id] = projection.place(spot)
            busy += stride(from: 0, through: width, by: 20).flatMap { x in [CGPoint(x: spot.x + x, y: spot.y), CGPoint(x: spot.x + x, y: spot.y + height)] }
        }
    }

    private struct Pen {
        static let casing = NSColor.black.withAlphaComponent(0.35)
        let context: CGContext

        func stroke(_ line: CGPath, _ colour: NSColor, _ width: Double) {
            context.addPath(line)
            context.setStrokeColor(colour.cgColor)
            context.setLineWidth(width)
            context.strokePath()
        }
        func dot(_ centre: CGPoint, _ radius: Double, _ fill: NSColor, _ ring: NSColor, width: Double = 1.5) {
            let circle = CGRect(x: centre.x - radius, y: centre.y - radius, width: radius * 2, height: radius * 2)
            context.setFillColor(fill.cgColor)
            context.fillEllipse(in: circle)
            context.setStrokeColor(ring.cgColor)
            context.setLineWidth(width)
            context.strokeEllipse(in: circle)
        }
    }

    /// The shown flight over the others, and the area it covers. A map's cross is orange on all of them.
    private func drawFlight(_ plan: FlightPlan, _ projection: Projection, _ pen: Pen) {
        let accent = NSColor.controlAccentColor
        func cross(of path: FlightPath) -> CGPath {
            let cross = CGMutablePath()
            for (from, to) in zip(path.samples, path.samples.dropFirst()) where to.isOnCross {
                cross.addLines(between: [projection.point(from.place), projection.point(to.place)])
            }
            return cross
        }
        for (index, path) in scene.paths.enumerated() where index != min(scene.flight, scene.paths.count - 1) {
            let line = CGMutablePath()
            line.addLines(between: path.samples.map { projection.point($0.place) })
            pen.stroke(line, .white.withAlphaComponent(0.45), 1)
            pen.stroke(cross(of: path), Pen.casing, 4)
            pen.stroke(cross(of: path), .systemOrange, 2)
        }
        if case .survey(let survey) = plan.route {
            let outline = CGMutablePath()
            outline.addLines(between: survey.area.map { projection.point(MKMapPoint($0)) })
            if survey.purpose == .road {
                pen.context.setLineCap(.butt)
                pen.stroke(outline, .white.withAlphaComponent(0.45), self.outline(of: survey.area[0], survey.width / 2, projection).width)
                pen.context.setLineCap(.round)
            } else {
                outline.closeSubpath()
                pen.stroke(outline, Pen.casing, 4)
                pen.stroke(outline, .white, 2)
            }
        }
        guard let path = scene.path else { return }
        func colour(_ isOnCross: Bool) -> NSColor { isOnCross ? .systemOrange : accent }
        if case .survey(let survey) = plan.route, let shape = scene.survey, survey.purpose != .road || scene.cursor != nil, scene.drawn == 1 {
            for along in scene.cursor.map({ [$0] }) ?? path.examples {
                guard let corners = path.footprint(at: along, survey, shape) else { continue }
                let photo = CGMutablePath(), colour = colour(path.sample(at: along).isOnCross)
                photo.addLines(between: corners.map(projection.point))
                photo.closeSubpath()
                pen.context.addPath(photo)
                pen.context.setFillColor(colour.withAlphaComponent(0.25).cgColor)
                pen.context.fillPath()
                pen.stroke(photo, colour, 1)
            }
        }
        let whole = CGMutablePath(), outside = CGMutablePath()
        let points = path.samples.map { projection.point($0.place) }
        whole.addLines(between: Array(points.prefix(Int(Double(points.count) * scene.drawn))))
        if scene.drawn < 1 {
            pen.stroke(whole, Pen.casing, 4)
            pen.stroke(whole, accent, 2)
            return
        }
        for i in path.samples.indices.dropFirst() where path.samples[i].isWrong || path.samples[i - 1].isWrong {
            outside.addLines(between: [points[i - 1], points[i]])
        }
        pen.stroke(whole, Pen.casing, 4)
        pen.stroke(whole, accent, 2)
        pen.stroke(cross(of: path), .systemOrange, 2)
        pen.stroke(outside, .systemRed, 2.5)
        for photo in path.timed { pen.dot(projection.point(photo.place), 1.5, .white, photo.isInZone ? .systemRed : colour(photo.isOnCross), width: 1) }
        for mark in path.marks {
            let colour = path.sample(at: mark.along).isInZone ? .systemRed : colour(mark.isOnCross)
            switch mark.kind {
            case .photo: pen.dot(projection.point(mark.place), 1.5, .white, colour, width: 1)
            case .added: pen.dot(projection.point(mark.place), 2.5, .white, colour)
            case .stop, .spot: break
            }
        }
    }

    /// The wall seen from above, and what one of the selected row's photos covers of it.
    private func draw(_ facade: Facade, _ projection: Projection, _ pen: Pen) {
        func at(_ along: Double, _ out: Double) -> CGPoint { projection.point(MKMapPoint(facade.place(along: along, out: out))) }
        let length = facade.length, thickness = 12 / max(outline(of: facade.left, 1, projection).width, 0.01)
        let building = CGMutablePath(), face = CGMutablePath()
        building.addLines(between: [at(0, 0), at(length, 0), at(length, -thickness), at(0, -thickness)])
        building.closeSubpath()
        face.addLines(between: [at(0, 0), at(length, 0)])
        drawPasses(around: building, projection, pen)
        if let index = scene.selection, editor.passes.indices.contains(index), let look = editor.passes[index].kind.look {
            let row = editor.passes[index], turn = look.turn * .pi / 180, half = atan(row.coversAcross / 2 / row.distance)
            let eye = length / 2 - row.out * tan(turn), photo = CGMutablePath()
            photo.addLines(between: [at(eye, row.out)] + [turn - half, turn + half].map { at(eye + row.out * tan($0), 0) })
            photo.closeSubpath()
            pen.context.addPath(photo)
            pen.context.setFillColor(NSColor.controlAccentColor.withAlphaComponent(0.3).cgColor)
            pen.context.fillPath()
            pen.dot(at(eye, row.out), 4.5, .controlAccentColor, .white)
        }
        pen.stroke(face, Pen.casing, 5)
        pen.stroke(face, .white, 3)
    }

    /// A dashed line from where Return to Home would go furthest over a limit, and how high that is.
    private func drawWayHome(_ projection: Projection, _ pen: Pen) {
        guard let home = scene.takeOff, let way = scene.wayHome, scene.drawn == 1 else { return }
        let from = projection.point(MKMapPoint(way.start)), to = projection.point(MKMapPoint(home)), line = CGMutablePath()
        line.addLines(between: [from, to])
        pen.stroke(line, .black.withAlphaComponent(0.5), 4)
        pen.context.setLineDash(phase: 0, lengths: [6, 6])
        pen.stroke(line, .systemRed, 2.5)
        pen.context.setLineDash(phase: 0, lengths: [])
        // Dark behind the label, because it can land on the flight's own lines.
        let middle = CGPoint(x: from.x + (to.x - from.x) * 0.6 + 42, y: from.y + (to.y - from.y) * 0.6)
        pen.context.addPath(CGPath(roundedRect: CGRect(x: middle.x - 32, y: middle.y - 10, width: 64, height: 20), cornerWidth: 6, cornerHeight: 6, transform: nil))
        pen.context.setFillColor(NSColor.black.withAlphaComponent(0.7).cgColor)
        pen.context.fillPath()
        draw("\(way.height) up", at: middle, size: 12, .white, centred: true)
    }

    /// Every flight at once, because rings or rows on different flights belong together, with
    /// the shown flight's in colour and the selected one heavier.
    private func drawPasses(around subject: CGPath, _ projection: Projection, _ pen: Pen) {
        let accent = NSColor.controlAccentColor
        pen.context.addPath(subject)
        pen.context.setFillColor(NSColor.white.withAlphaComponent(0.2).cgColor)
        pen.context.fillPath()
        pen.stroke(subject, Pen.casing, 4)
        pen.stroke(subject, .white, 2)
        let current = min(scene.flight, scene.paths.count - 1), rings = editor.passes.count
        // No ring is the one to look at while close-ups are shown.
        let isClose = scene.path?.samples.contains { $0.pass ?? 0 >= rings } == true
        for (index, path) in scene.paths.enumerated().sorted(by: { ($0.offset == current ? 1 : 0) < ($1.offset == current ? 1 : 0) }) {
            let isShown = index == current, whole = CGMutablePath(), chosen = CGMutablePath(), outside = CGMutablePath(), climbing = CGMutablePath(), this = CGMutablePath()
            let points = path.samples.map { projection.point($0.place) }
            whole.addLines(between: Array(points.prefix(Int(Double(points.count) * scene.drawn))))
            for i in path.samples.indices.dropFirst() where scene.drawn == 1 {
                let leg = [points[i - 1], points[i]]
                if path.samples[i].isWrong || path.samples[i - 1].isWrong {
                    outside.addLines(between: leg)
                } else if let pass = path.samples[i].pass, pass == scene.selection, scene.hasRing, !isClose {
                    chosen.addLines(between: leg)
                }
                if path.samples[i].isClimbing, path.samples[i].pass != nil { climbing.addLines(between: leg) }
                if case .ring(let under) = hovered, path.samples[i].pass == under { this.addLines(between: leg) }
            }
            pen.stroke(whole, Pen.casing, 3)
            pen.stroke(whole, isShown ? accent : .white.withAlphaComponent(0.7), 1.25)
            pen.stroke(this, isShown ? accent : .white, 2.5)
            pen.stroke(chosen, accent, 3)
            // Where it goes higher to clear something on the map.
            pen.stroke(climbing, isShown ? accent : .white.withAlphaComponent(0.8), 4.5)
            pen.stroke(outside, .systemRed, 2.5)
            for mark in path.marks where mark.kind == .photo && isShown && scene.drawn == 1 {
                pen.dot(projection.point(mark.place), 1.5, .white, path.sample(at: mark.along).isWrong ? .systemRed : accent, width: 1)
            }
        }
    }

    private func draw(_ text: String, at point: CGPoint, size: Double, _ colour: NSColor, centred: Bool) {
        var attributes: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: size), .foregroundColor: colour]
        if !centred {
            // Keeps the label readable over bright ground.
            let shadow = NSShadow()
            shadow.shadowColor = .black.withAlphaComponent(0.8)
            shadow.shadowBlurRadius = 3
            attributes[.shadow] = shadow
        }
        let label = NSAttributedString(string: text, attributes: attributes), box = label.size()
        label.draw(at: CGPoint(x: centred ? point.x - box.width / 2 : point.x, y: point.y - box.height / 2))
    }
}

extension MKMapRect {
    init(around places: [CLLocationCoordinate2D]) {
        self = places.map { MKMapRect(origin: MKMapPoint($0), size: MKMapSize(width: 0, height: 0)) }
            .reduce(.null) { $0.union($1) }
    }
}
