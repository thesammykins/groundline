import FlightCore
import SwiftUI

/// What the plan asks for and what it comes to, beside the map.
struct PlanSettings: View {
    let editor: PlanEditor
    let send: () -> Void
    /// The drone new plans start with.
    @AppStorage("aircraft") private var lastAircraftID = "mini5pro"
    @State private var showsMore = false

    var body: some View {
        VStack(spacing: 0) {
            if let plan = editor.plan {
                ScrollView {
                    VStack(alignment: .leading, spacing: 12) {
                        camera(plan)
                        shape(plan.route)
                        if let detail = editor.detail { self.detail(detail) }
                        Button(showsMore ? "Fewer Settings" : "More Settings") { showsMore.toggle() }
                            .buttonStyle(.plain)
                            .foregroundStyle(.secondary)
                        if showsMore {
                            more(plan.route)
                            limits(plan.limits)
                        }
                    }
                    .padding(16)
                }
                .scrollBounceBehavior(.basedOnSize)
                // Never scrolls away, so why a plan is blocked is always in sight.
                VStack(alignment: .leading, spacing: 12) { results(plan) }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(EdgeInsets(top: 12, leading: 16, bottom: 14, trailing: 16))
            }
        }
        .controlSize(.small)
        .font(.callout)
    }

    // MARK: Settings

    @ViewBuilder private func camera(_ plan: FlightPlan) -> some View {
        menu("Drone", selection: plan.aircraftID, from: Aircraft.all.map { ($0.id, $0.name) }) { id in
            editor.setAircraft(id)
            lastAircraftID = id
        }
        if let camera = editor.camera, camera.aircraft.lenses.count > 1 {
            choice("Lens", selection: camera.lens.id, from: camera.aircraft.lenses.map { ($0.id, "\($0.id) mm") }) { editor.setLens($0) }
        }
        if let capture = editor.capture {
            let video: [(Capture, String)] = plan.route.subject == nil ? [] : [(.video, "Video")]
            choice("Take", selection: capture, from: [(.photos, "Photos"), (.timed, "Timed")] + video) { editor.setCapture($0) }
        }
    }

    /// The size of what is being captured, where it is not drawn on the map.
    @ViewBuilder private func shape(_ route: Route) -> some View {
        switch route {
        case .survey(let survey) where survey.purpose == .road:
            slider("Width", metres(survey.width), survey.width, in: 4...60) { width in editor.changeSurvey { $0.width = width } }
        case .tower(let tower):
            slider("Height", metres(tower.height), tower.height, in: editor.tops) { editor.setTop($0) }
        case .facade(let facade):
            slider("Height", metres(facade.height), facade.height, in: editor.tops) { editor.setTop($0) }
        case .points(let route):
            if let index = editor.selection, route.stops.indices.contains(index) {
                HStack {
                    Text("Point \(index + 1)")
                    Spacer()
                    Button("Remove") { editor.removeSelection() }.buttonStyle(.borderless)
                }
                let height = editor.stopHeight(index) ?? editor.heights.lowerBound, down = -route.stops[index].tilt
                slider("Height", metres(height), height, in: editor.heights) { editor.setStopHeight(index, $0) }
                slider("Camera", down == 90 ? "Straight down" : down == 0 ? "Level" : "\(degrees(down)) down", down, in: 0...90, step: 5) { down in
                    editor.changePoints { $0.stops[index].tilt = -down }
                }
            }
        case .survey, .orbit: EmptyView()
        }
    }

    private func detail(_ detail: Double) -> some View {
        VStack(spacing: 6) {
            row("Detail", "\((detail * 100).formatted(.number.precision(.fractionLength(1)))) cm")
            if !showsMore { DetailPicture(pixel: detail) }
            bare("Detail", detail, in: editor.details, step: 0.00001) { editor.setDetail($0) }
        }
    }

    // MARK: More settings

    @ViewBuilder private func more(_ route: Route) -> some View {
        switch route {
        case .survey(let survey): more(survey)
        case .points(let route): more(route)
        case .orbit(let orbit): more(orbit)
        case .tower(let tower): more(tower)
        case .facade(let facade): more(facade)
        }
    }

    private func photosPerRing(_ count: Int, change: @escaping (Int) -> Void) -> some View {
        let choices = [36, 40, 45, 60, 72]  // Every 10° to every 5°.
        let index = choices.indices.min { abs(choices[$0] - count) < abs(choices[$1] - count) } ?? 0
        return slider("A photo every", "\((360 / Double(count)).formatted(.number.precision(.fractionLength(0))))°", Double(index),
                      in: 0...Double(choices.count - 1)) { change(choices[Int($0)]) }
    }

    /// Photo size only matters when the planner decides how far apart photos are. A subject's
    /// detail is set directly.
    @ViewBuilder private var photoSize: some View {
        if let modes = editor.camera?.lens.photoModes, modes.count > 1, let plan = editor.plan {
            menu("Size", selection: plan.megapixels, from: modes.map { ($0.megapixels, "\($0.megapixels) MP") }) { size in
                editor.change { $0.megapixels = size }
            }
        }
    }

    @ViewBuilder private func more(_ survey: Survey) -> some View {
        if survey.purpose == .map {
            toggle("Tilted Pass", survey.cross != nil) { isOn in editor.changeSurvey { $0.cross = isOn ? .init() : nil } }
        }
        photoSize
        slider("Front overlap", percent(survey.frontOverlap), survey.frontOverlap, in: 0.6...0.9, step: 0.05) { overlap in
            editor.changeSurvey { $0.frontOverlap = overlap }
        }
        slider("Side overlap", percent(survey.sideOverlap), survey.sideOverlap, in: 0.5...0.9, step: 0.05) { overlap in
            editor.changeSurvey { $0.sideOverlap = overlap }
        }
        if survey.purpose != .road {
            let bearing = (survey.bearing ?? editor.mission?.survey?.bearing ?? 0).truncatingRemainder(dividingBy: 180)
            slider("Line direction", "\(Int(bearing.rounded()))°", bearing, in: 0...179) { bearing in
                editor.changeSurvey { $0.bearing = bearing }
            }
            toggle("Quickest Direction", survey.bearing == nil) { isOn in editor.changeSurvey { $0.bearing = isOn ? nil : bearing.rounded() } }
        }
    }

    @ViewBuilder private func more(_ route: PointRoute) -> some View {
        toggle("Follow Ground", route.followsGround) { isOn in editor.changePoints { $0.followsGround = isOn } }
        toggle("Photos Between Points", route.overlap != nil) { isOn in editor.changePoints { $0.overlap = isOn ? 0.8 : nil } }
        if let overlap = route.overlap {
            photoSize
            slider("Overlap", percent(overlap), overlap, in: 0.6...0.9, step: 0.05) { overlap in editor.changePoints { $0.overlap = overlap } }
        }
    }

    @ViewBuilder private func more(_ orbit: Orbit) -> some View {
        if orbit.capture != .video {
            photosPerRing(orbit.photosPerRing) { count in editor.change(Orbit.self) { $0.photosPerRing = count } }
        }
        if let index = editor.selection, editor.passes.indices.contains(index) {
            let ring = editor.passes[index]
            HStack(spacing: 12) {
                Text("Ring \(index + 1)")
                Spacer()
                Button("Remove") { editor.removeSelection() }.disabled(!editor.canRemoveSelection)
                Button("Add Ring") { editor.addRing() }.disabled(orbit.rings.count > 6)
            }
            .buttonStyle(.borderless)
            slider("Camera tilt", degrees(ring.tilt), ring.tilt.rounded(), in: -85 ... -5) { editor.setTilt($0, ofPass: index) }
            row("Distance", metres(ring.distance))
        }
    }

    @ViewBuilder private func more(_ tower: Tower) -> some View {
        if tower.capture != .video {
            photosPerRing(tower.photosPerRing) { count in editor.change(Tower.self) { $0.photosPerRing = count } }
        }
        slider("Overlap between rings", percent(tower.overlap), tower.overlap, in: 0.4...0.9, step: 0.05) { overlap in
            editor.change(Tower.self) { $0.overlap = overlap }
        }
        slider("Camera tilt", degrees(tower.tilt), tower.tilt, in: -60...0) { tilt in editor.change(Tower.self) { $0.tilt = tilt } }
        let hasRoom = editor.hasRoomForTopRing
        toggle("Ring Over the Top", tower.hasTopRing && hasRoom) { isOn in editor.change(Tower.self) { $0.hasTopRing = isOn } }
            .disabled(!hasRoom)
        distance
    }

    @ViewBuilder private func more(_ facade: Facade) -> some View {
        HStack(spacing: 4) {
            ForEach(Facade.Look.allCases, id: \.self) { look in
                Toggle(look.rawValue.capitalized, isOn: Binding(get: { facade.looks.contains(look) }, set: { editor.setLook(look, $0); editor.commit() }))
                    .toggleStyle(.button).fixedSize()
            }
        }
        if facade.capture != .video {
            slider("Overlap along rows", percent(facade.overlapAlong), facade.overlapAlong, in: 0.6...0.9, step: 0.05) { overlap in
                editor.change(Facade.self) { $0.overlapAlong = overlap }
            }
        }
        slider("Overlap between rows", percent(facade.overlapBetween), facade.overlapBetween, in: 0.4...0.9, step: 0.05) { overlap in
            editor.change(Facade.self) { $0.overlapBetween = overlap }
        }
        if facade.looks.contains(.down) {
            slider("Down tilt", degrees(facade.downTilt), facade.downTilt, in: -45 ... -5) { tilt in
                editor.change(Facade.self) { $0.downTilt = tilt }
            }
        }
        distance
    }

    /// How far out a tower's rings or a facade's rows are, which a longer lens makes further.
    @ViewBuilder private var distance: some View {
        if let pass = editor.passes.first { row("Distance", metres(pass.reach)) }
    }

    /// Keeps enough room between the two for a flight to follow the ground.
    @ViewBuilder private func limits(_ limits: Limits) -> some View {
        stepper("Ceiling", limits.ceiling, in: min(limits.clearance + 20, 120)...120) {
            editor.setLimits(Limits(ceiling: $0, clearance: limits.clearance))
        }
        stepper("Clearance", limits.clearance, in: 5...max(limits.ceiling - 20, 5)) {
            editor.setLimits(Limits(ceiling: limits.ceiling, clearance: $0))
        }
    }

    // MARK: Results

    @ViewBuilder private func results(_ plan: FlightPlan) -> some View {
        if let mission = editor.mission {
            let flights = mission.flights, minutes = Int(flights.reduce(0) { $0 + $1.check.minutes }.rounded(.up))
            VStack(alignment: .leading, spacing: 1) {
                Text(minutes < 100 ? "\(minutes) min" : "\(minutes / 60) h \(minutes % 60) min").font(.system(size: 20))
                Text(count(flights.count, "battery", "batteries")
                    + (mission.camera.capture == .video ? ", video" : ", " + count(flights.reduce(0) { $0 + ($1.photos ?? 0) }, "photo", "photos")))
                Text("\(height(of: mission, plan)) above the ground")
            }
            .monospacedDigit()
        }
        let trouble = trouble(in: plan)
        if editor.isLoadingGround {
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text("Getting ground heights").foregroundStyle(.secondary)
            }
        } else if let trouble {
            Text(trouble.text).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true)
            if editor.groundFailed { wide(Button { editor.loadGroundIfNeeded() } label: { filling("Try Again") }) }
            if let fix = editor.fix {
                let button = Button { editor.apply(fix) } label: { filling(fix.title) }
                if trouble.isBlocking { wide(button.buttonStyle(.borderedProminent)) } else { wide(button) }
            }
        }
        if trouble?.isBlocking != true {
            if let mission = editor.mission {
                if !(plan.route.subject is Orbit), let unseen = editor.passes.map(\.lowestSeen).min(), unseen > 0.5 {
                    Text("The lowest \(metres(max(unseen, 1))) isn’t in any photo.").fixedSize(horizontal: false, vertical: true)
                }
                if let low = mission.lowPasses(of: plan) { Text(low).fixedSize(horizontal: false, vertical: true) }
            }
            wide(Button(action: send) { filling("Send to Controller") }.buttonStyle(.borderedProminent).disabled(!editor.canSend))
        }
    }

    private func height(of mission: Mission, _ plan: FlightPlan) -> String {
        if case .survey(let survey) = plan.route { return metres(survey.height) }
        let low = metres(mission.flights.map(\.check.lowestAboveGround).min() ?? 0), high = metres(mission.flights.map(\.check.highestAboveGround).max() ?? 0)
        return low == high ? low : "\(low.dropLast(2)) to \(high)"
    }

    /// What is wrong with the plan, in the pilot's words, and whether it stops the plan being sent.
    private func trouble(in plan: FlightPlan) -> (text: String, isBlocking: Bool)? {
        if let problem = editor.problem { return (problem, true) }
        guard let mission = editor.mission else { return nil }
        let blocked = mission.flights.indices.filter { !mission.flights[$0].check.blocking.isEmpty }
        if let first = blocked.first, let issue = mission.flights[first].check.blocking.first {
            if case .belowTakeOff = issue { return (issue.summary, true) }
            if case .aboveCeiling(_, let limit, _) = issue, case .tower = plan.route, let top = editor.passes.map(\.height).max(), top > limit {
                return ("The top ring would be \(metres(top.rounded(.up))) above the ground. The limit here is \(metres(limit)).", true)
            }
            let batteries = blocked.map { String($0 + 1) }.formatted(.list(type: .and))
            return (issue.summary + (mission.flights.count > 1 ? " This is on \(blocked.count > 1 ? "batteries" : "battery") \(batteries)." : ""), true)
        }
        guard mission.returnAboveGround > plan.limits.ceiling else { return nil }
        return ("Flying straight home would take the drone \(metres(mission.returnAboveGround)) above the ground. The limit is \(metres(plan.limits.ceiling)).", false)
    }

    // MARK: Pieces

    private func filling(_ title: String) -> some View { Text(title).frame(maxWidth: .infinity) }
    private func wide(_ button: some View) -> some View { button.controlSize(.large) }

    private func row(_ name: String, _ value: String) -> some View {
        HStack {
            Text(name).foregroundStyle(.secondary)
            Spacer(minLength: 4)
            Text(value).monospacedDigit()
        }
        .lineLimit(1)
    }

    private func degrees(_ value: Double) -> String { "\(Int(value.rounded()))°".replacing("-", with: "−") }
    private func percent(_ value: Double) -> String { value.formatted(.percent.precision(.fractionLength(0))) }

    private func menu<Value: Hashable>(_ name: String, selection: Value, from options: [(Value, String)],
                                       change: @escaping (Value) -> Void) -> some View {
        HStack {
            Text(name).foregroundStyle(.secondary)
            Spacer()
            Picker(name, selection: Binding(get: { selection }, set: { change($0); editor.commit() })) {
                ForEach(options, id: \.0) { Text($0.1).tag($0.0) }
            }
            .labelsHidden()
            .fixedSize()
        }
    }

    private func choice<Value: Hashable>(_ name: String, selection: Value, from options: [(Value, String)],
                                         change: @escaping (Value) -> Void) -> some View {
        Picker(name, selection: Binding(get: { selection }, set: { change($0); editor.commit() })) {
            ForEach(options, id: \.0) { Text($0.1).tag($0.0) }
        }
        .pickerStyle(.segmented)
        .labelsHidden()
    }

    private func toggle(_ name: String, _ isOn: Bool, change: @escaping (Bool) -> Void) -> some View {
        HStack {
            Text(name).foregroundStyle(.secondary)
            Spacer()
            Toggle(name, isOn: Binding(get: { isOn }, set: { change($0); editor.commit() })).toggleStyle(.switch).controlSize(.mini).labelsHidden()
        }
    }

    private func stepper(_ name: String, _ value: Double, in range: ClosedRange<Double>, change: @escaping (Double) -> Void) -> some View {
        HStack {
            Text(name).foregroundStyle(.secondary)
            Spacer()
            Text(metres(value)).monospacedDigit()
            Stepper(name, value: Binding(get: { value }, set: { change($0) }), in: range, step: 5).labelsHidden()
        }
    }

    private func slider(_ name: String, _ text: String, _ value: Double, in range: ClosedRange<Double>, step: Double = 1,
                        change: @escaping (Double) -> Void) -> some View {
        VStack(spacing: 2) {
            row(name, text)
            bare(name, value, in: range, step: step, change: change)
        }
    }

    /// Changes show while the slider moves and become one undo step when it is let go.
    private func bare(_ name: String, _ value: Double, in range: ClosedRange<Double>, step: Double,
                      change: @escaping (Double) -> Void) -> some View {
        // A step given to Slider draws a tick for every one, so round here.
        Slider(value: Binding(get: { value }, set: { change(($0 / step).rounded() * step) }),
               in: range.lowerBound...max(range.upperBound, range.lowerBound + step)) { Text(name) } onEditingChanged: { isEditing in
            if !isEditing { editor.commit() }
        }
        .labelsHidden()
    }
}

/// A back garden as one of the plan's photos would show it, because centimetres per pixel mean little by themselves.
private struct DetailPicture: View {
    /// What one pixel covers, in metres.
    let pixel: Double
    private static let garden = Bundle.main.url(forResource: "Garden", withExtension: "jpg")
        .flatMap { CGImageSourceCreateWithURL($0 as CFURL, nil) }.flatMap { CGImageSourceCreateImageAtIndex($0, 0, nil) }
    /// How much of the garden the picture shows from side to side, in metres.
    private static let across = 1.6

    var body: some View {
        if let picture {
            Image(decorative: picture, scale: 1).resizable().interpolation(.none).aspectRatio(3 / 2, contentMode: .fit)
                .clipShape(.rect(cornerRadius: 8))
                .accessibilityElement()
                .accessibilityLabel("A cat, a pair of boots and a hose at this detail")
        }
    }

    private var picture: CGImage? {
        guard let garden = Self.garden else { return nil }
        let width = min(max(Int(Self.across / pixel), 6), garden.width), height = width * 2 / 3
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        context.interpolationQuality = .high
        context.draw(garden, in: CGRect(x: 0, y: 0, width: width, height: height))
        return context.makeImage()
    }
}

private extension Fix {
    var title: String {
        switch self {
        case .takeOff: "Move Take-off"
        case .towerHeight: "Lower the Top"
        }
    }
}

extension Mission {
    /// Says which rings or rows go under the clearance. The ground data has nothing on the ground, so only the pilot can check.
    func lowPasses(of plan: FlightPlan) -> String? {
        let clearance = plan.limits.clearance, name = plan.route.passName.capitalized
        let low = Set(flights.flatMap(\.waypoints).filter { $0.aboveGround < clearance }.compactMap(\.pass)).sorted().map { $0 + 1 }
        guard let first = low.first, let last = low.last else { return nil }
        let isRun = low.count > 2 && last - first == low.count - 1
        let passes = isRun ? "\(name)s \(first) to \(last) fly" : low.count > 1 ? "\(name)s \(low.map(String.init).formatted(.list(type: .and))) fly" : "\(name) \(first) flies"
        let dangers = if case .tower = plan.route { "trees, buildings, wires and guy ropes" } else { "trees, buildings and wires" }
        return "\(passes) below \(metres(clearance)). Check for \(dangers)."
    }
}
