import FlightCore
import SwiftUI

extension View {
    /// The same width with or without a scroll bar, which goes in the margin. A picture that got smaller to make room for one could
    /// then fit without it, and the two would take turns for ever.
    func besideScrollBar() -> some View {
        frame(width: PlannerView.settingsWidth - 32).padding([.vertical, .leading], 16).frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// What the plan asks for and what it comes to, beside the map.
struct PlanSettings: View {
    let editor: PlanEditor
    let send: (PlannerView.Sending) -> Void
    let addFootage: () -> Void
    let showCloseUps: () -> Void
    /// Finds out what stands there, for close-ups or a custom flight's paths.
    let closeUps: CloseUpModel?
    let addLiDAR: ((CloseUpModel) -> Void) -> Void
    /// The drone new plans start with.
    @AppStorage("aircraft") private var lastAircraftID = "mini5pro"
    @State private var showsMore = false

    var body: some View {
        VStack(spacing: 0) {
            if let plan = editor.plan {
                ScrollViewReader { scroll in
                    ScrollView {
                        VStack(alignment: .leading, spacing: 12) {
                            if let prompt = editor.prompt { adding(prompt) } else {
                                if case .paths(let route) = plan.route { PathSettings(editor: editor, route: route) }
                                camera(plan)
                                if case .orbit(let orbit) = plan.route { rings(orbit) }
                                avoided(plan).id("Avoid")
                                if editor.mode == .orbit {
                                    HStack {
                                        Text("Close-ups").foregroundStyle(.secondary)
                                        Spacer()
                                        Button(making.map { "Making Model, \(percent($0))" } ?? editor.closeUps.map { "\(metres($0.distance)) Away" } ?? "Add") { showCloseUps() }.monospacedDigit()
                                    }
                                }
                                shape(plan.route)
                                if let detail = editor.detail { self.detail(detail) }
                                if editor.mode == .paths { survey }
                                Button(showsMore ? "Fewer Settings" : "More Settings") { showsMore.toggle() }
                                    .buttonStyle(.plain)
                                    .foregroundStyle(.secondary)
                                if showsMore {
                                    more(plan.route)
                                    limits(plan.limits)
                                }
                            }
                        }
                        .besideScrollBar()
                    }
                    .scrollBounceBehavior(.basedOnSize)
                    // Another kind of plan starts at the top.
                    .id(editor.mode)
                    .onChange(of: editor.avoided) { _, one in
                        guard one != nil else { return }
                        // Once a new one's row is there. At the top, what is said below can grow without covering it.
                        Task { withAnimation { scroll.scrollTo("Avoid", anchor: .top) } }
                    }
                }
                // Never scrolls away, so why a plan is blocked is always in sight.
                VStack(alignment: .leading, spacing: 12) { results(plan) }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(EdgeInsets(top: 12, leading: 16, bottom: 14, trailing: 16))
            }
        }
        .controlSize(.small)
        .font(.callout)
        // Undoing a choice of drone counts too.
        .onChange(of: editor.plan?.aircraftID) { _, id in if let id { lastAircraftID = id } }
    }

    // MARK: On the map

    /// What to click for whatever is being added.
    @ViewBuilder private func adding(_ prompt: String) -> some View {
        Text(prompt).frame(maxWidth: .infinity, alignment: .leading)
        HStack(spacing: 8) {
            if editor.canFinishAdding { wide(Button { editor.finishAdding() } label: { filling("Done") }.buttonStyle(.borderedProminent)) }
            wide(Button { editor.stopAdding() } label: { filling("Cancel") }.keyboardShortcut(.cancelAction))
        }
    }

    @ViewBuilder private func rings(_ orbit: Orbit) -> some View {
        VStack(spacing: 2) {
            SizeHeader(name: "Rings", first: "Out", second: "Up")
            ForEach(editor.passes.indices.prefix(orbit.rings.count), id: \.self) { index in
                let place = editor.place(ofRing: index)
                SizeRow(name: "\(index + 1)", isSelected: index == editor.selection && editor.avoided == nil,
                        first: place.map { place in .init(name: "Out", value: place.out) { out in editor.setRing(index, out: out); editor.commit() } },
                        second: place.map { place in .init(name: "Up", value: place.up) { up in editor.setRing(index, up: up); editor.commit() } }) { editor.selectPass(index) }
            }
        }
        if editor.avoided == nil {
            HStack(spacing: 8) {
                Button { editor.removeSelection() } label: { filling("Remove") }.disabled(!editor.canRemoveSelection)
                Button { editor.addRing() } label: { filling("Add Ring") }.disabled(orbit.rings.count > 6)
            }
            .controlSize(.regular)
        }
    }

    /// Trees and buildings the pilot put on the map, with the power lines they drew, changed or clicked.
    @ViewBuilder private func avoided(_ plan: FlightPlan) -> some View {
        let wires = editor.wires.filter { $0.id == editor.wire || !$0.isGone && ($0.line.isDrawn || $0.isSet) }
        if !plan.things.isEmpty || !wires.isEmpty {
            VStack(alignment: .leading, spacing: 12) {
                VStack(spacing: 2) {
                    SizeHeader(name: "Avoid", first: "Wide", second: "Tall")
                    ForEach(plan.things) { thing in
                        SizeRow(name: name(of: thing, in: plan), isSelected: thing.id == editor.thing,
                                first: .init(name: "Width", value: thing.width) { width in editor.changeThing(thing.id) { $0.width = width }; editor.commit() },
                                second: .init(name: "Height", value: thing.height) { height in editor.changeThing(thing.id) { $0.height = height }; editor.commit() }) { editor.choose(thing: thing.id) }
                    }
                    ForEach(wires) { wire in
                        SizeRow(name: wire.line.name, isSelected: wire.id == editor.wire, first: nil,
                                second: wire.isGone ? nil : .init(name: "Height", value: wire.height) { set($0, wire) }) { editor.choose(wire: wire.id) }
                    }
                }
                if editor.thing != nil { Button { editor.removeAvoided() } label: { filling("Remove") }.controlSize(.regular) } else if let wire = editor.selectedWire { self.wire(wire) }
            }
        }
    }

    /// "Tree", or "Tree 2" when there are more of them.
    private func name(of thing: Thing, in plan: FlightPlan) -> String {
        let same = plan.things.filter { $0.kind == thing.kind }, name = thing.kind.rawValue.capitalized
        return same.count > 1 ? "\(name) \((same.firstIndex { $0.id == thing.id } ?? 0) + 1)" : name
    }

    /// No open map says how high one is, so the pilot can.
    @ViewBuilder private func wire(_ wire: Wire) -> some View {
        if wire.isGone { Button { editor.setGone(false, wire) } label: { filling("Put Back") }.controlSize(.regular) } else {
            if !wire.line.isDrawn || !wire.isSet {
                Text(wire.isSet ? "You set this height" : "Usually \(Int(wire.line.usual.lowerBound)) to \(metres(wire.line.usual.upperBound)) tall").foregroundStyle(.secondary).padding(.horizontal, 8)
            }
            HStack(spacing: 8) {
                if wire.isSet { Button { editor.setHeight(nil, of: wire) } label: { filling("Usual Height") } }
                Button { editor.setGone(true, wire) } label: { filling(wire.line.isDrawn ? "Remove" : "Not There") }
            }
            .controlSize(.regular)
        }
    }

    /// What stands around a custom flight. Groundline only knows the buildings in it, and the ones the pilot puts there.
    @ViewBuilder private var survey: some View {
        let site = editor.ground?.site
        if let closeUps, case .reading(let done) = closeUps.step {
            Text("Reading the LiDAR around this plan")
            ProgressView(value: done)
            Button { closeUps.cancel() } label: { filling("Cancel") }.controlSize(.regular)
        } else {
            HStack {
                Text(site?.label ?? "LiDAR").foregroundStyle(.secondary)
                Spacer(minLength: 4)
                Menu(site == nil ? "Add" : "Replace") {
                    Button("Add LiDAR File") { addLiDAR { $0.chooseLiDAR() } }
                    Button("Save Area and Open ELVIS") { addLiDAR { $0.orderLiDAR() } }
                }
                .fixedSize()
            }
            if let problem = closeUps?.problem { Text(problem).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true) }
            if let area = closeUps?.savedArea { Text("“\(area)” is in Downloads. \(CloseUpModel.ordering)").foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true) }
        }
    }

    /// How much of a model for close-ups is made.
    private var making: Double? { if case .making(let done) = closeUps?.step { done } else { nil } }

    private func set(_ height: Double, _ wire: Wire) {
        editor.setHeight(min(max(height, FlightPlan.wireHeights.lowerBound), FlightPlan.wireHeights.upperBound), of: wire)
    }

    // MARK: Settings

    @ViewBuilder private func camera(_ plan: FlightPlan) -> some View {
        menu("Drone", selection: plan.aircraftID, from: Aircraft.all.map { ($0.id, $0.name) }) { id in
            editor.setAircraft(id)
        }
        if let camera = editor.camera, camera.aircraft.lenses.count > 1 {
            choice("Lens", selection: camera.lens.id, from: camera.aircraft.lenses.map { ($0.id, "\($0.id) mm") }) { editor.setLens($0) }
        }
        if let capture = editor.capture {
            let video: [(Capture, String)] = plan.route.capture == nil ? [] : [(.video, "Video")]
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
        case .survey, .orbit, .paths: EmptyView()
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
        case .paths: EmptyView()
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
            let flights = mission.flights.count, batteries = count(mission.batteries.count, "battery", "batteries")
            let photos = mission.camera.capture == .video ? nil : count(mission.flights.reduce(0) { $0 + ($1.photos ?? 0) }, "photo", "photos")
            VStack(alignment: .leading, spacing: 1) {
                Text(duration(mission.minutes)).font(.system(size: 20))
                if flights == mission.batteries.count {
                    Text("\(batteries), \(photos ?? "video")")
                } else {
                    Text("\(count(flights, "flight")) on \(batteries)")
                    Text(photos ?? "Video")
                }
                Text("\(height(of: mission, plan)) above the ground")
            }
            .monospacedDigit()
        }
        let trouble = editor.trouble
        if editor.isLoadingGround {
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text("Getting ground heights").foregroundStyle(.secondary)
            }
        } else if let trouble {
            Text(trouble.text).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true)
            if let cost = editor.fixes?.first?.cost { Text(cost).fixedSize(horizontal: false, vertical: true) }
            if editor.groundFailed { wide(Button { editor.loadGroundIfNeeded() } label: { filling("Try Again") }) }
            if let zone = editor.mission?.closedZone?.zone {
                ways(outOf: zone)
            } else if let fix = editor.fixes?.first {
                let button = Button { editor.apply(fix) } label: { filling(fix.title) }
                if trouble.isBlocking { wide(button.buttonStyle(.borderedProminent)) } else { wide(button) }
            }
        }
        if trouble?.isBlocking != true {
            if let mission = editor.mission {
                if !(plan.route.subject is Orbit), let unseen = editor.passes.map(\.lowestSeen).min(), unseen > 0.5 {
                    Text("The lowest \(metres(max(unseen, 1))) isn’t in any photo.").fixedSize(horizontal: false, vertical: true)
                }
                if let low = mission.lowFlying(plan) { Text(low).fixedSize(horizontal: false, vertical: true) }
            }
        }
        if !editor.isLoadingGround, !editor.groundFailed {
            zoneNotes(plan)
            airspaceMap(plan)
            // Close-ups by themselves say how they get past things.
            if trouble?.isBlocking != true, let mission = editor.mission {
                let climbs = mission.climbs
                ForEach(climbs.indices, id: \.self) { Text(words(for: climbs[$0], plan)).fixedSize(horizontal: false, vertical: true) }
                if editor.ground?.hasWires == true, !climbs.contains(where: { $0.over == .wire }) {
                    Text("Stays \(metres(FlightPlan.markedClearance)) from the power lines shown.").fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        if trouble?.isBlocking != true {
            VStack(spacing: 8) {
                wide(Button { send(.byItself) } label: { filling("Send to Controller") }.buttonStyle(.borderedProminent))
                Button("Choose Missions") { send(.choosing) }.buttonStyle(.plain).foregroundStyle(.secondary)
            }
            .disabled(!editor.canSend)
        }
        // A flight that has been flown has footage even if a zone has closed it since.
        wide(Button { addFootage() } label: { filling("Add Footage") }).disabled(editor.mission == nil)
    }

    /// "Rings 1 and 2 climb to 18 m to stay 6 m from a tree."
    private func words(for climbs: Mission.Climbs, _ plan: FlightPlan) -> String {
        let passes = climbs.passes.filter { $0 < plan.handleCount }.map { "\($0 + 1)" }, name = plan.route.passName.capitalized
        let who = passes.isEmpty ? "Climbs in \(count(climbs.places, "place"))" : passes.count == 1 ? "\(name) \(passes[0]) climbs" : "\(name)s \(passes.formatted(.list(type: .and))) climb"
        return "\(who) to \(metres(climbs.top.rounded(.up))) to stay \(metres(FlightPlan.markedClearance)) from \(climbs.over.name(0))."
    }

    /// Shown all at once, so nothing moves under the pointer.
    @ViewBuilder private func ways(outOf zone: Zone) -> some View {
        if let fixes = editor.fixes {
            VStack(spacing: 8) {
                ForEach(fixes.indices, id: \.self) { index in
                    let button = Button { editor.apply(fixes[index]) } label: { filling(fixes[index].title) }
                    if index == 0 { wide(button.buttonStyle(.borderedProminent)) } else { wide(button) }
                }
                let approve = Button { editor.setApproval(true, for: zone) } label: { filling(zone.approvalTitle) }
                if fixes.isEmpty { wide(approve) }
                if zone.kind == .restricted { Link("Check Times", destination: Zone.times) }
                if !fixes.isEmpty { approve.buttonStyle(.plain).foregroundStyle(.secondary) }
            }
        }
    }

    /// What to know about zones the flight goes through that don't stop it.
    @ViewBuilder private func zoneNotes(_ plan: FlightPlan) -> some View {
        let closed = editor.mission?.closedZone?.zone.id, entered = editor.zones.filter { editor.mission?.zones.contains($0.id) == true }
        ForEach(entered.filter { $0.id != closed }) { zone in
            if plan.approvals.contains(zone.id) {
                HStack(alignment: .firstTextBaseline) {
                    Text(zone.approval).fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 4)
                    Button("Remove") { editor.setApproval(false, for: zone) }.buttonStyle(.borderless)
                }
            } else if zone.kind == .helipad, let away = zone.distance(from: plan) {
                Text("The \(zone.name) helipad is \((away / 1000).formatted(.number.precision(.fractionLength(1)))) km away. If a helicopter comes, land.")
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        // Two airports can be close enough for a flight to be near both.
        let airports = entered.filter { $0.lowLimit(for: plan) != nil }
        if closed == nil, !airports.isEmpty {
            Text("Stay outside \(airports.boundaries), which this map doesn’t show. Only fly at 250 g or less, so not with the Plus battery.")
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    /// How far the airspace map can be relied on. It never says the sky is clear.
    @ViewBuilder private func airspaceMap(_ plan: FlightPlan) -> some View {
        if editor.isLoadingZones {
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text("Checking no-fly zones and power lines").foregroundStyle(.secondary)
            }
        } else if let map = editor.zoneMap, editor.knowsZones {
            if !map.isWhole {
                Text("\(map.hasPower ? "National parks" : map.hasParks ? "Power lines" : "National parks and power lines") haven’t been checked. Connect to the internet.")
                    .fixedSize(horizontal: false, vertical: true)
            }
            if map.isOld {
                Text("This airspace map is \(map.age) old, so zones may have changed." + (editor.couldNotUpdateZones ? " Connect to the internet to update it." : ""))
                    .fixedSize(horizontal: false, vertical: true)
                if !map.isFresh { wide(Button { editor.updateZones() } label: { filling("Update Map") }) }
            } else if map.hasParks, map.zones(within: 1_000, of: [plan.takeOff] + plan.places).allSatisfy({ zone in !editor.zones.contains(zone) }) {
                Text("No known zones here, on \(map.month) airspace map.").foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        } else {
            Text("No-fly zones and power lines haven’t been checked. Connect to the internet.").fixedSize(horizontal: false, vertical: true)
        }
    }

    private func height(of mission: Mission, _ plan: FlightPlan) -> String {
        if case .survey(let survey) = plan.route { return metres(survey.height) }
        let low = metres(mission.flights.map(\.check.lowestAboveGround).min() ?? 0), high = metres(mission.flights.map(\.check.highestAboveGround).max() ?? 0)
        return low == high ? low : "\(low.dropLast(2)) to \(high)"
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

extension PlanEditor {
    /// What is wrong with the plan, in the pilot's words, and whether it stops the plan being sent.
    var trouble: (text: String, isBlocking: Bool)? {
        if let problem { return (problem, true) }
        guard let plan, let mission else { return nil }
        func on(_ flights: [Int]) -> String {
            let names = flights.compactMap(mission.label(of:))
            return names.isEmpty ? "" : " This is on \(names.formatted(.list(type: .and)))."
        }
        if let closed = mission.closedZone {
            var text = FlightIssue.inZone(closed.zone, limit: closed.limit, isWhole: closed.isWhole).summary
            if closed.flights.count < mission.flights.count { text += on(closed.flights) }
            // Otherwise a plan a little under the limit is stopped for being over it.
            if closed.limit > 0, mission.elevation == .radar30m {
                let margin = mission.elevation.margin
                text += " Ground heights here can be \(metres(margin)) out, so plan under \(metres(closed.limit - margin))."
            }
            if case .clearance = fixes?.first?.kind { text += " Your \(metres(plan.limits.clearance)) clearance is too close to that." }
            return (text, true)
        }
        if let problem = mission.closeUpProblem { return (problem.localizedDescription, true) }
        let blocked = mission.flights.indices.filter { !mission.flights[$0].check.blocking.isEmpty }
        if let first = blocked.first, let issue = mission.flights[first].check.blocking.first {
            switch issue {
            case .belowTakeOff, .takeOffCovered: return (issue.summary, true)
            default: break
            }
            if case .aboveCeiling(_, let limit, _) = issue, case .tower = plan.route, let top = passes.map(\.height).max(), top > limit {
                return ("The top ring would be \(metres(top.rounded(.up))) above the ground. The limit here is \(metres(limit)).", true)
            }
            // The height of what is in the way is what decides this one, not the height of the plan.
            if case .aboveCeiling(let height, let limit, let waypoint) = issue, let over = mission.flights[first].waypoints.dropFirst(max(waypoint - 1, 0)).prefix(3).compactMap(\.over).first {
                return ("Clearing \(over.name(0)) would take the drone \(metres(height.rounded(.up))) above the ground. The limit here is \(metres(limit)).", true)
            }
            return (issue.summary + on(blocked), true)
        }
        guard let way = mission.wayHome, way.isOver else { return nil }
        var text = "Flying straight home would take the drone \(way.height) above the ground. \(way.rule)"
        if case .clearance = fixes?.first?.kind { text += " It can’t stay under that with \(metres(plan.limits.clearance)) clearance." }
        return (text, false)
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

private extension Zone {
    /// From the middle of a helipad to the middle of what the plan covers.
    func distance(from plan: FlightPlan) -> Double? {
        guard case .around(let lines, _) = shape, let pad = lines.first?.first else { return nil }
        let points = plan.places.map(LocalFrame(origin: pad).point)
        guard !points.isEmpty else { return nil }
        return hypot(points.map(\.x).reduce(0, +), points.map(\.y).reduce(0, +)) / Double(points.count)
    }
}

extension Mission {
    /// Says which rings or rows go under the clearance, or that a flight with less clearance than usual does what the usual
    /// one prevents. The ground data has nothing on the ground, so only the pilot can check.
    func lowFlying(_ plan: FlightPlan) -> String? {
        let usual = Limits().clearance
        if plan.route.subject == nil, let lowest = flights.map(\.check.lowestAboveGround).min(), min(lowest, lowestWayHome.rounded()) < usual {
            return "\(lowest < usual ? "This flight goes" : "Return to Home can go") below \(metres(usual)). Check for trees, buildings and wires."
        }
        let clearance = plan.limits.clearance, name = plan.route.passName.capitalized, rings = plan.passes.count
        let low = Set(flights.flatMap(\.waypoints).filter { $0.aboveGround < clearance && !$0.isClose }.compactMap(\.pass)).filter { $0 < rings }.sorted().map { $0 + 1 }
        let isRun = low.count > 2 && low[low.count - 1] - low[0] == low.count - 1
        let passes = low.isEmpty ? "" : isRun ? "\(name)s \(low[0]) to \(low[low.count - 1])" : low.count > 1 ? "\(name)s \(low.map(String.init).formatted(.list(type: .and)))" : "\(name) \(low[0])"
        if let closeUps, !closeUps.passes.isEmpty {
            let dangers = closeUps.isFromFootage ? "Footage doesn’t show wires and can miss branches, so look for both and for anything new." : "LiDAR can miss wires and anything new, so check for both."
            return "\(low.isEmpty ? "Close-ups" : "\(passes)\(low.count > 1 && !isRun ? "," : "") and the close-ups") fly below \(metres(clearance)). \(dangers)"
        }
        guard !low.isEmpty else { return nil }
        let dangers = if case .tower = plan.route { "trees, buildings, wires and guy ropes" } else { "trees, buildings and wires" }
        return "\(passes) \(low.count > 1 ? "fly" : "flies") below \(metres(clearance)). Check for \(dangers)."
    }
}
