import FlightCore
import SwiftUI

/// What the plan asks for and what it comes to, beside the map.
struct PlanSettings: View {
    let editor: PlanEditor
    /// The drone new plans start with.
    @AppStorage("aircraft") private var lastAircraftID = "mini5pro"

    var body: some View {
        VStack(spacing: 0) {
            if let plan = editor.plan {
                ScrollView {
                    VStack(alignment: .leading, spacing: 12) {
                        drone(plan)
                        switch plan.route {
                        case .survey(let survey): settings(survey)
                        case .points(let route): settings(route)
                        case .orbit(let orbit): settings(orbit)
                        case .tower(let tower): settings(tower)
                        case .facade(let facade): settings(facade)
                        }
                        limits(plan.limits)
                    }
                    .padding(16)
                }
                .scrollBounceBehavior(.basedOnSize)
                // Never scrolls away, so why a plan is blocked is always in sight.
                VStack(alignment: .leading, spacing: 12) { results(plan) }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 12)
            }
        }
        .controlSize(.small)
        .font(.callout)
    }

    // MARK: Settings

    @ViewBuilder private func drone(_ plan: FlightPlan) -> some View {
        menu("Drone", selection: plan.aircraftID, from: Aircraft.all.map { ($0.id, $0.name) }) { id in
            editor.setAircraft(id)
            lastAircraftID = id
        }
    }

    @ViewBuilder private func lens(_ selection: Lens.ID, change: @escaping (Lens.ID) -> Void) -> some View {
        if let lenses = editor.camera?.aircraft.lenses, lenses.count > 1 {
            choice("Lens", selection: selection, from: lenses.map { ($0.id, "\($0.id) mm") }, change: change)
        }
    }

    /// Lens, photos or video, and detail, which every subject has.
    @ViewBuilder private func camera(_ subject: any Subject) -> some View {
        lens(subject.lens) { lens in editor.changeSubject { $0.lens = lens } }
        choice("Take", selection: subject.capture, from: [(.photos, "Photos"), (.timed, "Timed"), (.video, "Video")]) { capture in
            editor.changeSubject { $0.capture = capture }
        }
    }

    private func detail(_ subject: any Subject) -> some View {
        let details = editor.details, detail = min(max(subject.detail, details.lowerBound), details.upperBound)
        return slider("Detail", perPixel(detail), detail, in: details, step: 0.0001) { detail in editor.changeSubject { $0.detail = detail } }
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

    @ViewBuilder private func settings(_ survey: Survey) -> some View {
        lens(editor.camera?.lens.id ?? 0) { editor.setSurveyLens($0) }
        choice("Take", selection: survey.isTimed, from: [(false, "Photos"), (true, "Timed")]) { isTimed in
            editor.changeSurvey { $0.isTimed = isTimed }
        }
        if survey.purpose == .map {
            toggle("Tilted Pass", survey.cross != nil) { isOn in editor.changeSurvey { $0.cross = isOn ? .init() : nil } }
        }
        photoSize
        let detail = editor.plan?.pixel(from: survey.height) ?? 0
        slider("Detail", perPixel(detail), detail, in: editor.details, step: 0.00001) { editor.setSurveyDetail($0) }
        slider("Front overlap", percent(survey.frontOverlap), survey.frontOverlap, in: 0.6...0.9, step: 0.05) { overlap in
            editor.changeSurvey { $0.frontOverlap = overlap }
        }
        slider("Side overlap", percent(survey.sideOverlap), survey.sideOverlap, in: 0.5...0.9, step: 0.05) { overlap in
            editor.changeSurvey { $0.sideOverlap = overlap }
        }
        let bearing = (survey.bearing ?? editor.mission?.survey?.bearing ?? 0).truncatingRemainder(dividingBy: 180)
        slider("Line direction", "\(Int(bearing.rounded()))°", bearing, in: 0...179) { bearing in
            editor.changeSurvey { $0.bearing = bearing }
        }
        toggle("Quickest Direction", survey.bearing == nil) { isOn in editor.changeSurvey { $0.bearing = isOn ? nil : bearing.rounded() } }
    }

    @ViewBuilder private func settings(_ route: PointRoute) -> some View {
        if let index = editor.selection, route.stops.indices.contains(index) {
            HStack {
                Text("Point \(index + 1)")
                Spacer()
                Button("Remove") { editor.removeSelection() }.buttonStyle(.borderless)
            }
            let height = editor.stopHeight(index) ?? editor.heights.lowerBound
            slider("Above ground", metres(height), height, in: editor.heights) { editor.setStopHeight(index, $0) }
            slider("Camera tilt", degrees(route.stops[index].tilt), route.stops[index].tilt, in: -90...0, step: 5) { tilt in
                editor.changePoints { $0.stops[index].tilt = tilt }
            }
        }
        toggle("Follow Ground", route.followsGround) { isOn in editor.changePoints { $0.followsGround = isOn } }
        toggle("Photos Between Points", route.overlap != nil) { isOn in editor.changePoints { $0.overlap = isOn ? 0.8 : nil } }
        if let overlap = route.overlap {
            photoSize
            slider("Overlap", percent(overlap), overlap, in: 0.6...0.9, step: 0.05) { overlap in editor.changePoints { $0.overlap = overlap } }
        }
    }

    @ViewBuilder private func settings(_ orbit: Orbit) -> some View {
        camera(orbit)
        detail(orbit)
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
            VStack(spacing: 4) {
                row("Distance", metres(ring.distance))
                row(orbit.capture == .video ? "Frame covers" : "Photo covers", covers(ring.coversAcross, ring.coversAlong))
                row("Speed", perSecond(ring.speed))
            }
        }
    }

    @ViewBuilder private func settings(_ tower: Tower) -> some View {
        camera(tower)
        detail(tower)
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
    }

    @ViewBuilder private func settings(_ facade: Facade) -> some View {
        camera(facade)
        HStack(spacing: 4) {
            ForEach(Facade.Look.allCases, id: \.self) { look in
                toggle(look.rawValue.capitalized, facade.looks.contains(look)) { editor.setLook(look, $0) }.toggleStyle(.button).fixedSize()
            }
        }
        detail(facade)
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
        if let mission = editor.mission, let first = mission.flights.first?.check {
            let checks = mission.flights.map(\.check)
            let low = checks.map(\.lowestAboveGround).min() ?? 0, high = checks.map(\.highestAboveGround).max() ?? 0
            if let shape = mission.survey, case .survey(let survey) = plan.route {
                VStack(spacing: 4) {
                    row("Above ground", metres(survey.height))
                    row("Photo covers", covers(shape.coversAcross, shape.coversAlong))
                    row("Speed", perSecond(shape.speed))
                }
            }
            // An orbit's rings differ, so it shows this for the selected one, with its settings.
            if !(plan.route.subject is Orbit), let pass = editor.passes.first {
                VStack(spacing: 4) {
                    row("Distance", metres(pass.reach))
                    row(mission.camera.capture == .video ? "Frame covers" : "Photo covers", covers(pass.coversAcross, pass.coversAlong))
                    if case .tower = plan.route { row("Sky in photo", pass.sky > 0.005 ? percent(pass.sky) : "None") }
                }
            }
            VStack(spacing: 4) {
                if !(plan.route.subject is Orbit), !editor.passes.isEmpty {
                    let gap = zip(editor.passes, editor.passes.dropFirst()).filter { $0.kind == $1.kind }.map { $1.height - $0.height }.max()
                    row("\(plan.route.passName.capitalized)s", "\(editor.passes.count)"
                        + (gap.map { ", \($0.formatted(.number.precision(.fractionLength($0 < 9.95 ? 1 : 0)))) m apart" } ?? ""))
                }
                if mission.camera.capture != .video {
                    let photos = mission.flights.reduce(0) { $0 + ($1.photos ?? 0) }
                    let inTurns = mission.flights.reduce(0) { $0 + $1.timed.count(where: \.isInTurn) }
                    row("Photos", photos.formatted() + (inTurns > 0 ? ", \(inTurns.formatted()) in turns" : ""))
                    let tilted = mission.flights.reduce(0) { $0 + $1.photosOnCross }
                    if tilted > 0 { row("Tilted", "\(tilted.formatted()), \(percent(Double(tilted) / Double(photos)))") }
                }
                if mission.flights.count > 1 {
                    let minutes = Int(checks.reduce(0) { $0 + $1.minutes }.rounded(.up))
                    row("Flights", "\(mission.flights.count), \(minutes < 100 ? "\(minutes) min" : "\(minutes / 60) h \(minutes % 60) min") in all")
                } else {
                    row("Time", "\(Int(first.minutes.rounded(.up))) min")
                }
            }
            VStack(spacing: 4) {
                row("Above take-off", metres(checks.map(\.highestAboveTakeOff).max() ?? 0))
                row("Route above ground", "\(Int(low.rounded()))–\(metres(high))",
                    isBad: checks.contains { $0.blocking.contains(where: \.isAboutHeight) })
                row("Return above ground", metres(mission.returnAboveGround), isBad: mission.returnAboveGround > plan.limits.ceiling)
            }
        }
        if editor.isLoadingGround {
            ProgressView().controlSize(.small)
        } else if let problem = editor.problem {
            warning(problem)
            if editor.groundFailed { Button("Try Again") { editor.loadGroundIfNeeded() } }
        } else if let mission = editor.mission {
            let blocked = mission.flights.indices.filter { !mission.flights[$0].check.blocking.isEmpty }
            if let index = blocked.first, let issue = mission.flights[index].check.blocking.first {
                warning(mission.flights.count > 1 ? "Flight \(index + 1): \(issue.summary)" : issue.summary)
                if blocked.count > 1 { warning("\(blocked.count) flights are blocked.") }
            } else {
                if !(plan.route.subject is Orbit), let unseen = editor.passes.map(\.lowestSeen).min(), unseen > 0.5 {
                    warning("The lowest \(metres(max(unseen, 1))) isn’t in any photo.")
                }
                if let low = mission.lowPasses(of: plan) { Text(low).fixedSize(horizontal: false, vertical: true) }
            }
        }
    }

    // MARK: Pieces

    private func warning(_ text: String) -> some View {
        Text(text).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true)
    }

    private func row(_ name: String, _ value: String, isBad: Bool = false) -> some View {
        HStack {
            Text(name).foregroundStyle(.secondary)
            Spacer(minLength: 4)
            Text(value).monospacedDigit().foregroundStyle(isBad ? .red : .primary)
        }
        .lineLimit(1)
    }

    private func degrees(_ value: Double) -> String { "\(Int(value.rounded()))°".replacing("-", with: "−") }
    private func perPixel(_ value: Double) -> String { "\((value * 100).formatted(.number.precision(.fractionLength(1)))) cm per pixel" }
    private func covers(_ across: Double, _ along: Double) -> String { "\(Int(across.rounded())) × \(metres(along))" }
    private func perSecond(_ value: Double) -> String { "\(value.formatted(.number.precision(.fractionLength(1)))) m/s" }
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
        Toggle(name, isOn: Binding(get: { isOn }, set: { change($0); editor.commit() }))
    }

    private func stepper(_ name: String, _ value: Double, in range: ClosedRange<Double>, change: @escaping (Double) -> Void) -> some View {
        HStack {
            Text(name).foregroundStyle(.secondary)
            Spacer()
            Text(metres(value)).monospacedDigit()
            Stepper(name, value: Binding(get: { value }, set: { change($0) }), in: range, step: 5).labelsHidden()
        }
    }

    /// Changes show while the slider moves and become one undo step when it is let go.
    private func slider(_ name: String, _ text: String, _ value: Double, in range: ClosedRange<Double>, step: Double = 1,
                        change: @escaping (Double) -> Void) -> some View {
        VStack(spacing: 2) {
            row(name, text)
            // A step given to Slider draws a tick for every one, so round here.
            Slider(value: Binding(get: { value }, set: { change(($0 / step).rounded() * step) }),
                   in: range.lowerBound...max(range.upperBound, range.lowerBound + step)) { Text(name) } onEditingChanged: { isEditing in
                if !isEditing { editor.commit() }
            }
            .labelsHidden()
        }
    }
}

extension Mission {
    /// Says which rings or rows go under the clearance, where only the pilot can check for what the ground data leaves out.
    func lowPasses(of plan: FlightPlan) -> String? {
        let clearance = plan.limits.clearance, name = plan.route.passName.capitalized
        let low = Set(flights.flatMap(\.waypoints).filter { $0.aboveGround < clearance }.compactMap(\.pass)).sorted().map { $0 + 1 }
        guard let first = low.first, let last = low.last else { return nil }
        let isRun = low.count > 2 && last - first == low.count - 1
        let passes = isRun ? "\(name)s \(first) to \(last) fly" : low.count > 1 ? "\(name)s \(low.map(String.init).formatted(.list(type: .and))) fly" : "\(name) \(first) flies"
        let missing = if case .tower = plan.route { "trees, buildings, wires or guy ropes" } else { "trees, buildings or wires" }
        return "\(passes) below \(metres(clearance)). The map has no \(missing)."
    }
}

private extension FlightIssue {
    var isAboutHeight: Bool {
        switch self {
        case .aboveCeiling, .belowClearance: true
        default: false
        }
    }
}
