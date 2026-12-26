import FlightCore
import SwiftUI

/// Photos from close to a building, flown after the rings by what a survey says stands around it.
struct CloseUpView: View {
    let model: CloseUpModel
    let width: Double
    let done: () -> Void
    @State private var mesh: SiteMesh?
    /// Finer, for what the camera sees.
    @State private var near: SiteMesh?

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

    var body: some View {
        HStack(spacing: 0) {
            VStack(spacing: 0) {
                ZStack { if let mesh { CloseUpScene(model: model, mesh: mesh) } }.frame(maxWidth: .infinity, maxHeight: .infinity)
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
        .onChange(of: model.nodes.map(\.spot.point)) { model.keepPlace() }
    }

    private func build() {
        guard let orbit = model.orbit, let ground = model.editor.ground else { return (mesh, near) = (nil, nil) }
        let key = key
        guard model.site != nil else { return (mesh, near) = (SiteMesh(ground, around: orbit, within: key.wide), nil) }
        let lift = model.lift, walls = model.route?.building.walls.map { SiteMesh.Side(a: $0.a, b: $0.b, foot: $0.foot + lift, eave: $0.eave + lift) } ?? []
        mesh = SiteMesh(ground, around: orbit.centre, within: key.wide, cells: 2, building: walls)
        near = SiteMesh(ground, around: orbit.centre, within: key.wide, cells: 1, building: walls)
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
                Text("\(model.hasSavedArea ? "The area is in Downloads. " : "The government’s free LiDAR also shows most wires. ")Upload the area to ELVIS and tick the newest Point Clouds. It emails you a link to a file, often several GB.")
                    .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true).padding(.top, 16)
                wide(Button { model.orderLiDAR() } label: { filling("Save Area and Open ELVIS") })
                wide(Button { model.chooseLiDAR() } label: { filling("Add LiDAR File") })
                Spacer(minLength: 0)
                if model.editor.closeUps != nil { wide(Button { model.editor.setCloseUps(false) } label: { filling("Remove Close-ups") }) }
            }
            .padding(16)
            .disabled(model.editor.ground == nil)
        } else {
            ScrollView {
                VStack(alignment: .leading, spacing: 12) { settings }.besideScrollBar()
            }
            .scrollBounceBehavior(.basedOnSize)
            VStack(alignment: .leading, spacing: 12) { results }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(EdgeInsets(top: 12, leading: 16, bottom: 14, trailing: 16))
        }
    }

    @ViewBuilder private var settings: some View {
        if let near { ViewHere(model: model, mesh: near) }
        HStack {
            Text("Close-ups").foregroundStyle(.secondary)
            Spacer()
            Toggle("Close-ups", isOn: Binding(get: { model.editor.closeUps != nil }, set: { model.editor.setCloseUps($0) })).toggleStyle(.switch).controlSize(.mini).labelsHidden()
        }
        if let closeUps = model.editor.closeUps, let distances = model.distances {
            slider("How Close", metres(closeUps.distance), closeUps.distance, in: distances) { distance in model.change { $0.distance = distance } }
            slider("Fly Higher", closeUps.higher == 0 ? "0 m" : "+\(metres(closeUps.higher))", closeUps.higher, in: CloseUps.highers) { higher in model.change { $0.higher = higher } }
            HeightHere(model: model)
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
        if let trouble = model.editor.trouble, trouble.isBlocking {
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

/// How high the drone is at the playhead, which can be set by hand.
private struct HeightHere: View {
    let model: CloseUpModel

    var body: some View {
        if let node = model.node(at: model.at) {
            LabelledSlider(name: "Height Here", text: metres(node.spot.aboveGround), value: node.spot.aboveGround, range: model.heights(at: node),
                           change: { model.setHeight($0, at: node) }, commit: model.editor.commit)
                .overlay(alignment: .top) {
                    if node.spot.isSet {
                        Button("Reset") {
                            model.setHeight(nil, at: node)
                            model.editor.commit()
                        }
                        .buttonStyle(.borderless)
                    }
                }
        }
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
