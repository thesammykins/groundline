import FlightCore
import MapKit
import SwiftUI

/// A custom flight's paths: what the camera sees from the selected point, how far out and up each path is, and where it looks.
struct PathSettings: View {
    let editor: PlanEditor
    let route: PathRoute

    private enum Look: String {
        case walls = "Walls"
        case spot = "A Spot"
        case ahead = "Ahead"
    }

    var body: some View {
        PathPicture(editor: editor)
        VStack(spacing: 2) {
            SizeHeader(name: "Paths", first: "Out", second: "Up")
            ForEach(route.paths.indices, id: \.self) { index in
                let path = route.paths[index]
                SizeRow(name: "\(index + 1)  \(path.name)", isSelected: index == editor.selection && editor.avoided == nil,
                        first: path.kind == .points ? nil : .init(name: "Out", value: path.out, set: setOut),
                        second: .init(name: "Up", value: path.up) { up in
                            editor.setUp(up)
                            editor.commit()
                        }) { editor.choosePath(index) }
            }
        }
        if editor.avoided == nil, let path = editor.selectedPath, path.spots.indices.contains(editor.spot) { settings(path, editor.spot) }
    }

    @ViewBuilder private func settings(_ path: PathRoute.Path, _ spot: Int) -> some View {
        HStack {
            Text("Aim").foregroundStyle(.secondary)
            Spacer()
            Picker("Aim", selection: Binding(get: { look(of: path) }, set: set)) {
                // Nobody knows of a wall near some paths.
                ForEach([path.buildings.isEmpty ? nil : Look.walls, .spot, .ahead].compactMap(\.self), id: \.self) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .fixedSize()
        }
        LabelledSlider(name: "Speed", text: "\(path.speed.formatted()) m/s", value: path.speed, range: PathRoute.Path.speeds, step: 0.5,
                       change: { speed in editor.changePath { $0.speed = speed } }, commit: editor.commit)
        Metres(name: "Point \(spot + 1) Height", value: path.up(of: spot)) { up in
            editor.setUp(up, of: spot)
            editor.commit()
        }
        VStack(spacing: 8) {
            if path.spots[spot].aim != nil {
                Button { edit { $0.setAim(nil as PathRoute.Target?, of: spot) } } label: { filling("Aim with Path") }
            }
            HStack(spacing: 8) {
                Button { editor.removeSelection() } label: { filling("Remove Point") }.disabled(!editor.canRemoveSelection)
                Button { editor.removePath() } label: { filling("Remove Path") }.disabled(route.paths.count < 2)
            }
        }
        .controlSize(.regular)
    }

    private func filling(_ title: String) -> some View { Text(title).frame(maxWidth: .infinity) }

    private func edit(_ change: (inout PathRoute.Path) -> Void) {
        editor.changePath(change)
        editor.commit()
    }

    private func setOut(_ out: Double) {
        let outs = PathRoute.Path.outs
        edit { $0.out = min(max((out * 2).rounded() / 2, outs.lowerBound), outs.upperBound) }
    }

    private func look(of path: PathRoute.Path) -> Look {
        switch path.aim {
        case .walls: .walls
        case .spot: .spot
        case .ahead: .ahead
        }
    }

    private func set(_ look: Look) {
        switch look {
        case .walls: editor.setAim(.walls)
        // Where the selected point looks already.
        case .spot: if let target = editor.target { editor.setAim(.spot(target)) }
        case .ahead: editor.setAim(.ahead)
        }
    }
}

/// What the camera would see from the selected point, or from wherever the pointer or Play is. Dragging it looks around, which
/// moves what that point looks at.
private struct PathPicture: View {
    let editor: PlanEditor
    @State private var mesh: SiteMesh?
    @State private var held: PlanEditor.Look?
    @State private var width = 1.0
    @FocusState private var isFocused: Bool
    @Environment(\.self) private var environment

    /// What the surface is worked out from.
    private struct Key: Equatable {
        let middle: Coordinate
        let wide: Double
        let buildings: [Footprint]
        let trees: [Thing]
        let origin: Coordinate?
        let source: SiteModel.Source?
    }

    private struct Camera {
        let place: Coordinate
        /// In the same datum as the ground, and above the ground.
        let height, up: Double
        let bearing, tilt: Double
        /// To what it looks at. Nil under the pointer.
        var distance: Double?
    }

    private var key: Key? {
        guard let plan = editor.plan, let ground = editor.ground else { return nil }
        let home = LocalFrame(origin: plan.takeOff), middle = home.point(PlanEditor.middle(of: plan))
        // In steps, so moving a point doesn't always mean a new surface.
        let place = home.coordinate(Point((middle.x / 8).rounded() * 8, (middle.y / 8).rounded() * 8)), frame = LocalFrame(origin: place)
        let out = plan.places.map { frame.point($0).length }.max() ?? 0, wide = min(max(((out + 14) / 10).rounded(.up) * 10, 30), 75)
        return Key(middle: place, wide: wide, buildings: editor.buildings.filter { $0.nearest(to: place).away < wide },
                   trees: plan.things.filter { $0.kind == .tree }, origin: ground.isSurveyed ? ground.site?.origin : nil, source: ground.isSurveyed ? ground.site?.source : nil)
    }

    private var camera: Camera? {
        if let cursor = editor.cursor, let here = editor.path?.sample(at: cursor) {
            let place = here.place.coordinate
            return (try? Coordinate(latitude: place.latitude, longitude: place.longitude)).map { Camera(place: $0, height: here.height, up: here.aboveGround, bearing: here.bearing, tilt: here.tilt) }
        }
        return editor.look.map { Camera(place: $0.place, height: $0.eye, up: $0.up, bearing: $0.bearing, tilt: $0.tilt, distance: $0.distance) }
    }

    var body: some View {
        if let view = editor.plan?.view, let camera {
            VStack(spacing: 5) {
                Canvas { context, size in draw(camera, across: view.across, size, in: &context) }
                    .aspectRatio(view.across / view.along, contentMode: .fit)
                    .clipShape(.rect(cornerRadius: 6))
                    .contentShape(.rect)
                    .onGeometryChange(for: Double.self) { $0.size.width } action: { width = $0 }
                    .gesture(looking(across: view.across))
                    .pointerStyle(held == nil ? .grabIdle : .grabActive)
                    .focusable()
                    .focusEffectDisabled()
                    .focused($isFocused)
                    .onMoveCommand(perform: nudge)
                    .accessibilityElement()
                    .accessibilityLabel("What the camera would see")
                HStack(spacing: 8) {
                    Text("\(half(camera.up)) up")
                    Spacer(minLength: 0)
                    Text(camera.tilt > 0.5 ? "\(Int(camera.tilt.rounded()))° up" : "\(Int(-camera.tilt.rounded()))° down")
                    if let distance = camera.distance, let pixel = editor.plan?.pixel(from: distance) {
                        Spacer(minLength: 0)
                        Text("\((pixel * 100).formatted(.number.precision(.fractionLength(1)))) cm")
                    }
                }
                .font(.caption)
                .monospacedDigit()
                .foregroundStyle(.secondary)
                .lineLimit(1)
            }
            .task(id: key) {
                guard let key, let ground = editor.ground else { return mesh = nil }
                let made = await Task.detached(priority: .userInitiated) { SiteMesh(ground, around: key.middle, within: key.wide, buildings: key.buildings, trees: key.trees) }.value
                if !Task.isCancelled { mesh = made }
            }
        }
    }

    private func draw(_ camera: Camera, across: Double, _ size: CGSize, in context: inout GraphicsContext) {
        context.fill(Path(CGRect(origin: .zero, size: size)), with: .color(.primary.opacity(0.04)))
        guard let mesh else { return }
        let point = mesh.frame.point(camera.place), ink = Ink(environment)
        let eye = Eye(at: Spot(x: point.x, y: point.y, z: camera.height), turn: camera.bearing, dip: -camera.tilt, zoom: size.width / 2 / across, in: size)
        context.withCGContext { mesh.draw(eye, [], ink, in: size, on: $0) }
        // Where it aims.
        let middle = CGPoint(x: size.width / 2, y: size.height / 2)
        context.stroke(Path { path in
            for side in [-1.0, 1] {
                path.addLines([CGPoint(x: middle.x + side * 5, y: middle.y), CGPoint(x: middle.x + side * 11, y: middle.y)])
                path.addLines([CGPoint(x: middle.x, y: middle.y + side * 5), CGPoint(x: middle.x, y: middle.y + side * 11)])
            }
        }, with: .color(.primary.opacity(0.7)), lineWidth: 1.5)
    }

    private func looking(across: Double) -> some Gesture {
        DragGesture(minimumDistance: 3)
            .onChanged { value in
                if held == nil {
                    editor.stop()
                    held = editor.look
                    isFocused = true
                }
                guard let held else { return }
                // The picture goes with the pointer.
                let degrees = across / (width / 2) * 180 / .pi
                editor.turn(held, right: -value.translation.width * degrees, up: value.translation.height * degrees)
            }
            .onEnded { _ in
                if held != nil { editor.commit() }
                held = nil
            }
    }

    private func nudge(_ direction: MoveCommandDirection) {
        editor.stop()
        guard let look = editor.look else { return }
        editor.turn(look, right: direction == .right ? 3 : direction == .left ? -3 : 0, up: direction == .up ? 3 : direction == .down ? -3 : 0)
        editor.commit()
    }
}
