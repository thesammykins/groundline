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

    /// Photo size only matters when the planner decides how far apart photos are. An orbit's
    /// detail and spacing are set directly.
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
        lens(orbit.lens) { lens in editor.changeOrbit { $0.lens = lens } }
        choice("Take", selection: orbit.capture, from: [(.photos, "Photos"), (.timed, "Timed"), (.video, "Video")]) { capture in
            editor.changeOrbit { $0.capture = capture }
        }
        let details = editor.details, detail = min(max(orbit.detail, details.lowerBound), details.upperBound)
        slider("Detail", perPixel(detail), detail, in: details, step: 0.0001) { detail in editor.changeOrbit { $0.detail = detail } }
        if orbit.capture != .video {
            let choices = [36, 40, 45, 60, 72]  // Every 10° to every 5°.
            let index = choices.indices.min { abs(choices[$0] - orbit.photosPerRing) < abs(choices[$1] - orbit.photosPerRing) } ?? 0
            slider("A photo every", "\((360 / Double(orbit.photosPerRing)).formatted(.number.precision(.fractionLength(0))))°", Double(index),
                   in: 0...Double(choices.count - 1)) { index in editor.changeOrbit { $0.photosPerRing = choices[Int(index)] } }
        }
        if let index = editor.selection, editor.rings.indices.contains(index) {
            let ring = editor.rings[index]
            HStack(spacing: 12) {
                Text("Ring \(index + 1)")
                Spacer()
                Button("Remove") { editor.removeSelection() }.disabled(!editor.canRemoveSelection)
                Button("Add Ring") { editor.addRing() }.disabled(orbit.rings.count > 6)
            }
            .buttonStyle(.borderless)
            slider("Camera tilt", degrees(ring.tilt), ring.tilt.rounded(), in: -85 ... -5) { editor.setTilt($0, ofRing: index) }
            VStack(spacing: 4) {
                row("Distance", metres(ring.distance))
                row(orbit.capture == .video ? "Frame covers" : "Photo covers", covers(ring.coversAcross, ring.coversAlong))
                row("Speed", perSecond(ring.speed))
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
            VStack(spacing: 4) {
                if mission.camera.capture != .video {
                    let photos = mission.flights.reduce(0) { $0 + ($1.photos ?? 0) }
                    let inTurns = mission.flights.reduce(0) { $0 + $1.timed.count(where: \.isInTurn) }
                    row("Photos", photos.formatted() + (inTurns > 0 ? ", \(inTurns.formatted()) in turns" : ""))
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
            } else if let low = mission.lowRings(under: plan.limits.clearance) {
                Text(low).fixedSize(horizontal: false, vertical: true)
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
    /// Says which rings go under the clearance, where only the pilot can check for trees and wires.
    func lowRings(under clearance: Double) -> String? {
        let low = Set(flights.flatMap(\.waypoints).filter { $0.aboveGround < clearance }.compactMap(\.ring)).sorted().map { $0 + 1 }
        guard let first = low.first, let last = low.last else { return nil }
        let isRun = low.count > 2 && last - first == low.count - 1
        let rings = isRun ? "Rings \(first) to \(last) fly" : low.count > 1 ? "Rings \(low.map(String.init).formatted(.list(type: .and))) fly" : "Ring \(first) flies"
        return "\(rings) below \(metres(clearance)). The map has no trees or wires."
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
