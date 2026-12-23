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
                        case .orbit: EmptyView()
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
            editor.change { plan in
                plan.aircraftID = id
                let modes = Aircraft.all.first { $0.id == id }?.photoModes ?? []
                if !modes.contains(where: { $0.megapixels == plan.megapixels }), let first = modes.first { plan.megapixels = first.megapixels }
            }
            lastAircraftID = id
        }
        if spacesPhotos(plan.route), let aircraft = Aircraft.all.first(where: { $0.id == plan.aircraftID }) {
            menu("Photos", selection: plan.megapixels, from: aircraft.photoModes.map { ($0.megapixels, "\($0.megapixels) MP") }) { size in
                editor.change { $0.megapixels = size }
            }
        }
    }

    /// Photo size only matters when the planner decides how far apart photos are.
    private func spacesPhotos(_ route: Route) -> Bool {
        if case .points(let route) = route { route.overlap != nil } else { true }
    }

    @ViewBuilder private func settings(_ survey: Survey) -> some View {
        slider("Above ground", metres(survey.height), survey.height, in: editor.heights) { editor.setSurveyHeight($0) }
        slider("Front overlap", percent(survey.frontOverlap), survey.frontOverlap, in: 0.6...0.9, step: 0.05) { overlap in
            editor.changeSurvey { $0.frontOverlap = overlap }
        }
        slider("Side overlap", percent(survey.sideOverlap), survey.sideOverlap, in: 0.5...0.9, step: 0.05) { overlap in
            editor.changeSurvey { $0.sideOverlap = overlap }
        }
        let bearing = (survey.bearing ?? editor.mission?.bearing ?? 0).truncatingRemainder(dividingBy: 180)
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
            slider("Camera tilt", "\(Int(route.stops[index].tilt))°".replacing("-", with: "−"), route.stops[index].tilt, in: -90...0, step: 5) { tilt in
                editor.changePoints { $0.stops[index].tilt = tilt }
            }
        }
        toggle("Follow Ground", route.followsGround) { isOn in editor.changePoints { $0.followsGround = isOn } }
        toggle("Photos Between Points", route.overlap != nil) { isOn in editor.changePoints { $0.overlap = isOn ? 0.8 : nil } }
        if let overlap = route.overlap {
            slider("Overlap", percent(overlap), overlap, in: 0.6...0.9, step: 0.05) { overlap in editor.changePoints { $0.overlap = overlap } }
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
            VStack(spacing: 4) {
                if let pixel = mission.pixel {
                    row("Detail", "\((pixel * 100).formatted(.number.precision(.fractionLength(1)))) cm per pixel")
                }
                row("Photos", "\(checks.reduce(0) { $0 + $1.photos })")
                if mission.flights.count > 1 {
                    row("Flights", "\(mission.flights.count), one battery each")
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

private extension FlightIssue {
    var isAboutHeight: Bool {
        switch self {
        case .aboveCeiling, .belowClearance: true
        default: false
        }
    }
}
