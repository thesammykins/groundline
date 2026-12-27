import FlightCore
import SwiftUI

/// Photos from close to a building, flown after the rings by what a survey says stands around it.
struct CloseUpView: View {
    let model: CloseUpModel
    let width: Double
    let done: () -> Void
    /// Until something says what stands there.
    @State private var bare: SiteMesh?
    @State private var shape: SiteShape?
    /// For what the camera sees.
    @State private var near: SiteMesh?
    @State private var camera: SiteCamera?
    @State private var stage = CGSize.zero

    /// What the surface is worked out from.
    private struct Key: Equatable {
        let centre: Coordinate?
        let wide: Double
        let size, height: Double
        let origin: Coordinate?
        let source: SiteModel.Source?
        let isPlanned: Bool
    }

    private var key: Key {
        let orbit = model.orbit, middle = orbit.map { LocalFrame(origin: $0.centre) }, route = model.route
        let out = route.flatMap { route in middle.map { middle in route.passes.flatMap(\.spots).map { middle.point(route.frame.coordinate($0.point)).length }.max() ?? 0 } } ?? 0
        return Key(centre: orbit?.centre, wide: (max(out + 8, (orbit?.size ?? 10) + 16) / 4).rounded(.up) * 4, size: orbit?.size ?? 0, height: model.site == nil ? orbit?.height ?? 0 : 0,
                   origin: model.site?.origin, source: model.site?.source, isPlanned: route != nil)
    }

    /// What the photo is of.
    private struct Subject: Equatable {
        let origin: Coordinate?
        let source: SiteModel.Source?
    }

    var body: some View {
        HStack(spacing: 0) {
            VStack(spacing: 0) {
                if let camera, shape != nil { bar(camera) }
                ZStack {
                    if let camera, let shape {
                        CloseUpScene(model: model, camera: camera, shape: shape, out: key.wide)
                            .overlay(alignment: .bottomTrailing) { zoom(camera) }
                            .overlay(alignment: .bottomLeading) { if model.photo != nil, camera.photo > 0 { credit } }
                    } else if let bare { BareScene(mesh: bare, turn: turn) }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .onGeometryChange(for: CGSize.self) { $0.size } action: { stage = $0 }
                if let site = model.site, !model.nodes.isEmpty {
                    HStack(alignment: .bottom, spacing: 10) {
                        Button(model.isPlaying ? "Pause" : "Play", systemImage: model.isPlaying ? "pause" : "play") { model.isPlaying ? model.stop() : model.play() }
                            .labelStyle(.iconOnly)
                            .buttonStyle(.borderless)
                            .imageScale(.large)
                            .frame(width: 28, height: 28)
                            .help(model.isPlaying ? "Pause" : "Play")
                        CloseUpProfile(model: model, site: site).frame(height: 104)
                    }
                    .padding(EdgeInsets(top: 4, leading: 12, bottom: 14, trailing: 16))
                }
            }
            VStack(spacing: 0) { side }.frame(width: width)
        }
        .controlSize(.small)
        .font(.callout)
        .background(Color(nsColor: .windowBackgroundColor))
        .onChange(of: key, initial: true) { build() }
        .task(id: Subject(origin: model.site?.origin, source: model.site?.source)) { await model.loadPhoto() }
        .onChange(of: model.nodes.map(\.spot.point)) { model.keepPlace() }
    }

    private func build() {
        guard let orbit = model.orbit, let ground = model.editor.ground else { return (bare, shape, near) = (nil, nil, nil) }
        let key = key
        guard let site = model.site else { return (bare, shape, near) = (SiteMesh(ground, around: orbit, within: key.wide), nil, nil) }
        let lift = model.lift, walls = model.route?.building.walls.map { SiteMesh.Side(a: $0.a, b: $0.b, foot: $0.foot + lift, eave: $0.eave + lift) } ?? []
        (bare, shape) = (nil, SiteShape(ground, around: orbit.centre, within: min(key.wide + 25, site.reach)))
        near = SiteMesh(ground, around: orbit.centre, within: key.wide, cells: 1, building: walls)
        if camera == nil, let near { camera = SiteCamera(turn: turn, middle: near.middle) }
    }

    /// From where the pilot stands, a little to one side.
    private var turn: Double {
        let away = model.editor.plan.flatMap { plan in model.orbit.map { LocalFrame(origin: plan.takeOff).point($0.centre) } } ?? Point(0, 1)
        return atan2(away.x, away.y) * 180 / .pi + 18
    }

    // MARK: Over the site

    /// Everywhere the drone goes.
    private var spots: [Spot] { (model.route?.spots ?? []).map { Spot(x: $0.point.x, y: $0.point.y, z: $0.height + model.lift) } }

    private func bar(_ camera: SiteCamera) -> some View {
        HStack(spacing: 10) {
            Picker("Look", selection: Binding(get: { camera.angle }, set: { new in
                if camera.isLining { camera.setLining(false, over: spots, in: stage) }
                camera.look(new, over: spots, in: stage)
            })) {
                Text("3D").tag(SiteCamera.Angle.turned)
                Text("Above").tag(SiteCamera.Angle.above)
            }
            .fixedSize()
            if model.photo != nil {
                Picker("Show", selection: Binding(get: { camera.skin }, set: { new in
                    if camera.isLining { camera.setLining(false, over: spots, in: stage) }
                    camera.show(new)
                })) {
                    Text(model.site?.isFootage == true ? "Footage" : "LiDAR").tag(SiteCamera.Skin.survey)
                    Text("Both").tag(SiteCamera.Skin.both)
                    Text("Photo").tag(SiteCamera.Skin.photo)
                }
                .fixedSize()
                if model.editor.closeUps != nil, !camera.isLining {
                    Button("Line Up Photo") {
                        model.choose(nil)
                        camera.setLining(true, over: spots, in: stage)
                    }
                }
            }
            Spacer(minLength: 0)
        }
        .pickerStyle(.segmented)
        .labelsHidden()
        .padding(EdgeInsets(top: 10, leading: 12, bottom: 10, trailing: 12))
    }

    private func zoom(_ camera: SiteCamera) -> some View {
        VStack(spacing: 4) {
            ForEach([("Zoom In", "plus", 1.5), ("Zoom Out", "minus", 1 / 1.5)], id: \.0) { name, symbol, times in
                Button(name, systemImage: symbol) {
                    let chosen = model.chosen.flatMap { model.place(of: $0) }.map { Spot(x: $0.point.x, y: $0.point.y, z: $0.height + model.lift) }
                    camera.zoom(by: times, towards: chosen)
                }
                .labelStyle(.iconOnly).frame(width: 24, height: 22).help(name)
            }
        }
        .padding(10)
    }

    /// Apple asks for its name wherever its pictures are.
    private var credit: some View {
        Text("Apple Maps").font(.system(size: 10)).foregroundStyle(.white).shadow(color: .black.opacity(0.8), radius: 1.5).padding(8).allowsHitTesting(false)
    }

    // MARK: Beside it

    @ViewBuilder private var side: some View {
        if let step = model.step {
            VStack(alignment: .leading, spacing: 12) {
                switch step {
                case .reading(let done):
                    Text("Reading the LiDAR around this plan")
                    ProgressView(value: done)
                case .matching(let done):
                    Text("Matching footage to the plan")
                    ProgressView(value: done)
                case .making(let done):
                    Text("Making a model from the footage")
                    ProgressView(value: done)
                    Text("This takes a few minutes, and carries on if you go back to the plan.").foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
                wide(Button { model.cancel() } label: { filling("Cancel") })
            }
            .padding(16)
        } else if model.site == nil {
            VStack(alignment: .leading, spacing: 12) {
                Text("Close-ups fly 5 to 12 m from the walls, so Groundline needs to know what stands there.").fixedSize(horizontal: false, vertical: true)
                if let problem = model.problem { Text(problem).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true) }
                if SiteModel.canUseFootage {
                    Text("Once the rings are flown, it can make a model from their photos or video. That takes a few minutes.")
                        .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true).padding(.top, 8)
                    wide(Button { model.chooseFootage() } label: { filling("Add Footage") }.buttonStyle(.borderedProminent))
                }
                Text("\(model.savedArea.map { "“\($0)” is in Downloads. " } ?? "The government’s free LiDAR also shows most wires. ")In ELVIS, press Order Data, then Load File, and choose the area. Search, tick the newest Point Clouds, and it emails you a link to a file, often several GB.")
                    .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true).padding(.top, 16)
                wide(Button { model.orderLiDAR() } label: { filling("Save Area and Open ELVIS") })
                wide(Button { model.chooseLiDAR() } label: { filling("Add LiDAR File") })
                Spacer(minLength: 0)
                if model.editor.closeUps != nil { wide(Button { model.editor.setCloseUps(false) } label: { filling("Remove Close-ups") }) }
            }
            .padding(16)
            .disabled(model.editor.ground == nil)
        } else if let camera, camera.isLining {
            LiningUp(model: model) { camera.setLining(false, over: spots, in: stage) }
        } else {
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    if let near { ViewHere(model: model, mesh: near) }
                    if let chosen = model.chosen, let route = model.route, route.spots.indices.contains(chosen) { PointSettings(model: model, route: route, index: chosen) } else { settings }
                }
                .besideScrollBar()
            }
            .scrollBounceBehavior(.basedOnSize)
            VStack(alignment: .leading, spacing: 12) { results }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(EdgeInsets(top: 12, leading: 16, bottom: 14, trailing: 16))
        }
    }

    @ViewBuilder private var settings: some View {
        HStack {
            Text("Close-ups").foregroundStyle(.secondary)
            Spacer()
            Toggle("Close-ups", isOn: Binding(get: { model.editor.closeUps != nil }, set: { model.editor.setCloseUps($0) })).toggleStyle(.switch).controlSize(.mini).labelsHidden()
        }
        if let closeUps = model.editor.closeUps, let distances = model.distances {
            slider("How Close", metres(closeUps.distance), closeUps.distance, in: distances) { distance in model.change { $0.distance = distance } }
            slider("Fly Higher", closeUps.higher == 0 ? "0 m" : "+\(metres(closeUps.higher))", closeUps.higher, in: CloseUps.highers) { higher in model.change { $0.higher = higher } }
        }
    }

    @ViewBuilder private var results: some View {
        if let route = model.route {
            if route.passes.isEmpty { Text("Every wall is left out. Click one to fly it.").fixedSize(horizontal: false, vertical: true) } else {
                VStack(alignment: .leading, spacing: 1) {
                    Text(duration(model.flights.reduce(0) { $0 + $1.check.minutes })).font(.system(size: 20))
                    Text("\(model.orbit?.capture == .video ? "Video" : count(route.photos, "photo")), \((route.pixel * 100).formatted(.number.precision(.fractionLength(2)))) cm detail")
                }
                .monospacedDigit()
            }
        }
        if let tight = model.tight, model.editor.closeUps != nil {
            Text(Self.warning(tight)).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
            // Nil while it is worked out, and empty when nothing does it.
            if model.editor.fixes?.isEmpty != true {
                wide(Button { if let fix = model.editor.fixes?.first { model.editor.apply(fix) } } label: { filling(model.editor.fixes?.first?.title ?? "Clear It") }.buttonStyle(.borderedProminent))
                    .disabled(model.editor.fixes == nil)
            }
        } else if let trouble = model.editor.trouble, trouble.isBlocking {
            Text(trouble.text).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true)
            if model.editor.mission?.closedZone == nil, let fix = model.editor.fixes?.first {
                wide(Button { model.editor.apply(fix) } label: { filling(fix.title) }.buttonStyle(.borderedProminent))
            }
        } else if let climbs = model.route?.climbs, climbs > 0, let clearance = model.clearance {
            Text("Climbs in \(count(climbs, "place")) to stay \(tenths(clearance.metres)) clear\(model.site?.isFootage == true ? " of what the footage shows" : clearance.fromPlants > clearance.metres ? ", and \(tenths(clearance.fromPlants)) from trees" : "").").fixedSize(horizontal: false, vertical: true)
        }
        if let problem = model.problem { Text(problem).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true) }
        survey
        wide(Button(action: done) { filling("Done") }.buttonStyle(.borderedProminent))
    }

    /// "Only 3.9 m from the building after point 12".
    private static func warning(_ tight: CloseUpRoute.Tight) -> String {
        let place = tight.from.map { tight.to == nil ? "on the way home" : "after point \($0 + 1)" } ?? "on the way in"
        return "Only \(tenths(tight.away)) from \(tight.kind.name(metres(tight.height))) \(place). Keep \(tenths(tight.limit)) away."
    }

    /// How far the survey can be relied on.
    @ViewBuilder private var survey: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(alignment: .firstTextBaseline) {
                Text(source)
                Spacer(minLength: 4)
                Menu("Replace") {
                    if SiteModel.canUseFootage { Button("Add Footage") { model.chooseFootage() } }
                    Button("Add LiDAR File") { model.chooseLiDAR() }
                }
                .menuStyle(.borderlessButton).fixedSize()
            }
            if model.site?.isFootage == true {
                Text("Footage doesn’t show wires and can miss branches. Look for both, and for anything new, before you fly.").fixedSize(horizontal: false, vertical: true)
            } else {
                Text("Check for wires, and for anything built or grown since.\(model.site?.isGridGuessed == true ? " This file doesn’t say which map grid it uses, so all of it could be 2 m out." : "")")
                    .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var source: String {
        switch model.site?.source {
        case .footage(let flown): "Footage, \(flown.formatted(date: .abbreviated, time: .omitted))"
        case .lidar(let surveyed?): "LiDAR, \(surveyed.formatted(.dateTime.month(.wide).year()))"
        case .lidar(nil), nil: "LiDAR with no date"
        }
    }

    // MARK: Pieces

    private func filling(_ title: String) -> some View { Text(title).frame(maxWidth: .infinity) }
    private func wide(_ button: some View) -> some View { button.controlSize(.large) }
    private func slider(_ name: String, _ text: String, _ value: Double, in range: ClosedRange<Double>, change: @escaping (Double) -> Void) -> some View {
        LabelledSlider(name: name, text: text, value: value, range: range, change: change, commit: model.editor.commit)
    }
}

/// Changes show while the slider moves and become one undo step when it is let go.
private struct LabelledSlider: View {
    let name, text: String
    let value: Double
    let range: ClosedRange<Double>
    let change: (Double) -> Void
    let commit: () -> Void

    var body: some View {
        VStack(spacing: 2) {
            HStack {
                Text(name).foregroundStyle(.secondary)
                Spacer(minLength: 4)
                Text(text).monospacedDigit()
            }
            .lineLimit(1)
            Slider(value: Binding(get: { min(max(value, range.lowerBound), range.upperBound) }, set: { change($0.rounded()) }), in: range) { Text(name) } onEditingChanged: { isEditing in
                if !isEditing { commit() }
            }
            .labelsHidden()
        }
    }
}

/// Everything about the chosen point, to the tenth of a metre.
private struct PointSettings: View {
    let model: CloseUpModel
    let route: CloseUpRoute
    let index: Int

    var body: some View {
        let spots = route.spots, spot = spots[index], place = model.place(of: index) ?? (spot.point, spot.height), way = place.point - spot.planned.point
        let ground = model.site?.ground(at: place.point) ?? spot.ground
        HStack {
            Text("Point \(index + 1) of \(spots.count)").monospacedDigit()
            Spacer()
            Button("Close", systemImage: "xmark") { model.choose(nil) }.labelStyle(.iconOnly).buttonStyle(.borderless).help("Back to all close-ups")
        }
        if model.orbit?.capture == .photos {
            HStack {
                Text("Take a Photo").foregroundStyle(.secondary)
                Spacer()
                Toggle("Take a Photo", isOn: Binding(get: { spot.takesPhoto }, set: { model.setPhoto($0) })).toggleStyle(.switch).controlSize(.mini).labelsHidden()
            }
        }
        VStack(spacing: 6) {
            Metres(name: "East", value: way.x) { set($0 - way.x, 0) }
            Metres(name: "North", value: way.y) { set(0, $0 - way.y) }
            Metres(name: "Height", value: place.height - ground) { height in
                guard model.take() else { return }
                model.raise(to: ground + height)
                model.letGo()
            }
        }
        Text(nearest(place)).monospacedDigit().fixedSize(horizontal: false, vertical: true)
        HStack(spacing: 8) {
            Button { model.putBack() } label: { Text("Put Back").frame(maxWidth: .infinity) }.disabled(way.length < 0.05 && abs(place.height - ground - spot.planned.aboveGround) < 0.05)
            Button { model.remove() } label: { Text("Delete").frame(maxWidth: .infinity) }.disabled(!route.canRemove(index))
        }
        .controlSize(.large)
    }

    private func set(_ east: Double, _ north: Double) {
        guard model.take(), let start = model.held?.start else { return }
        model.move(to: start.point + Point(east, north))
        model.letGo()
    }

    private func nearest(_ place: (point: Point, height: Double)) -> String {
        guard let site = model.site, let clearance = model.clearance, let near = site.neighbour(of: place.point, height: place.height, within: 12, keeping: clearance) else { return "Nothing within 12 m" }
        return "\(tenths(near.away)) from \(near.kind.name(metres(near.height)))"
    }
}

private extension Obstacle {
    func name(_ height: String) -> String {
        switch self {
        case .building: "a building"
        case .wire: "a power line"
        case .other: "something \(height) tall"
        }
    }
}

/// A length that can be typed.
struct Metres: View {
    let name: String
    let value: Double
    let set: (Double) -> Void
    @State private var typed = 0.0
    @FocusState private var isFocused: Bool

    /// What it shows, so nothing is ever "-0.0".
    private var shown: Double { abs(value) < 0.05 ? 0 : (value * 10).rounded() / 10 }

    var body: some View {
        HStack(spacing: 6) {
            Text(name).foregroundStyle(.secondary)
            Spacer()
            TextField(name, value: $typed, format: .number.precision(.fractionLength(1)))
                .multilineTextAlignment(.trailing)
                .monospacedDigit()
                .frame(width: 72)
                .focused($isFocused)
                .labelsHidden()
                .onSubmit(send)
                .onChange(of: isFocused) { if !isFocused { send() } }
                .onChange(of: shown, initial: true) { typed = shown }
            Text("m").foregroundStyle(.secondary)
        }
    }

    private func send() {
        if abs(typed - shown) > 0.04 { set(typed) }
        // It can end up somewhere else, when something is in the way.
        typed = shown
    }
}

/// For when the roofs in the photo aren't where the survey has them.
private struct LiningUp: View {
    let model: CloseUpModel
    let done: () -> Void

    var body: some View {
        let shift = model.shift, isMatched = model.editor.closeUps?.photoShift == nil && model.matched != nil, isOriginal = shift == .zero
        VStack(alignment: .leading, spacing: 12) {
            Text("Line Up Photo")
            VStack(alignment: .leading, spacing: 2) {
                Text(CloseUpScene.shift(Point(shift.x, shift.y))).monospacedDigit()
                Text(isMatched ? "Matched to the roofs" : isOriginal ? "Where Apple Maps puts it" : "Moved by hand").foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
            Group {
                if !isOriginal { Button { move(.zero) } label: { filling("Show the Original") } }
                if !isMatched, model.matched != nil { Button { move(nil) } label: { filling("Match the Roofs") } }
                Button(action: done) { filling("Done") }.buttonStyle(.borderedProminent)
            }
            .controlSize(.large)
        }
        .padding(16)
    }

    private func filling(_ title: String) -> some View { Text(title).frame(maxWidth: .infinity) }

    private func move(_ shift: SIMD2<Double>?) {
        model.movePhoto(to: shift)
        model.editor.commit()
    }
}

/// What the survey says the camera would see at the playhead.
private struct ViewHere: View {
    let model: CloseUpModel
    let mesh: SiteMesh

    var body: some View {
        if let drone = CloseUpDrone(model) {
            VStack(spacing: 5) {
                CloseUpPicture(model: model, mesh: mesh, drone: drone)
                    .aspectRatio(drone.across / drone.along, contentMode: .fit)
                    .clipShape(.rect(cornerRadius: 6))
                HStack(spacing: 8) {
                    Text("\(model.route?.passes[drone.node.pass].kind == .roof ? "Roof edge" : "Wall"), \(metres(drone.height - drone.node.spot.ground)) up")
                    Spacer(minLength: 0)
                    Text("\(Int((-drone.tilt).rounded()))° down")
                }
                .font(.caption)
                .monospacedDigit()
                .foregroundStyle(.secondary)
                .lineLimit(1)
            }
        }
    }
}

private struct CloseUpPicture: View {
    let model: CloseUpModel
    let mesh: SiteMesh
    let drone: CloseUpDrone
    @Environment(\.self) private var environment

    var body: some View {
        Canvas { context, size in
            guard model.route != nil else { return }
            let ink = Ink(environment), place = Spot(x: drone.point.x, y: drone.point.y, z: drone.height + model.lift)
            context.fill(Path(CGRect(origin: .zero, size: size)), with: .color(.primary.opacity(0.04)))
            context.withCGContext { mesh.draw(Eye(at: place, turn: drone.bearing, dip: -drone.tilt, zoom: size.width / 2 / drone.across, in: size), [], ink, in: size, on: $0) }
        }
        .accessibilityLabel("What the camera would see")
    }
}
