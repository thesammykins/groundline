import FlightCore
import MapKit
import SwiftUI

/// Puts the flights on a plugged-in controller, as new missions or in place of ones saved there. They go by themselves unless the pilot
/// asked to choose where.
struct SendView: View {
    @State private var model: SendModel
    @State private var hasCopied = false
    @FocusState private var isNaming: Bool
    /// The zones the flights go through.
    private let zones: [Zone]
    private let goesByItself: Bool
    @Environment(\.dismiss) private var dismiss

    init(mission: Mission, plan: FlightPlan, zones: [Zone], sent: SentMissions?, goesByItself: Bool,
         onSent: @escaping (SentMissions) -> Void) {
        (self.zones, self.goesByItself) = (zones, goesByItself)
        _model = State(initialValue: SendModel(mission: mission, plan: plan, isExperimental: UserDefaults.standard.bool(forKey: SettingsView.addsMissions),
                                               sent: sent, goesByItself: goesByItself, onSent: onSent))
    }

    var body: some View {
        HStack(alignment: .top, spacing: 28) {
            VStack(alignment: .leading, spacing: 16) {
                if isSettingUp {
                    LinkSetup(model: model)
                } else {
                    if model.namesMissions {
                        TextField("Name in DJI Fly", text: $model.name)
                            .focused($isNaming)
                            .disabled(model.phase != .choosing || !model.sent.isEmpty && !(model.isDone && model.changedList))
                            // The sheet would otherwise open with the name selected, one key away from being lost.
                            .onAppear { Task { isNaming = false } }
                    }
                    ScrollView {
                        VStack(spacing: 14) {
                            ForEach(model.mission.flights.indices, id: \.self, content: flight)
                        }
                    }
                    .scrollBounceBehavior(.basedOnSize)
                    // A scroll bar takes the width that each flight's time needs.
                    .scrollIndicators(.never)
                    facts
                }
                VStack(alignment: .leading, spacing: 10) {
                    notes
                    HStack { buttons }
                }
                .fixedSize(horizontal: false, vertical: true)
            }
            .frame(width: 350)
            VStack(alignment: .leading, spacing: 0) {
                ControllerArt(isPluggedIn: model.isPluggedIn) { screen }
                Spacer(minLength: 12)
                checks
            }
        }
        .padding(24)
        .frame(width: 880, height: 580)
        .interactiveDismissDisabled(model.isSending)
        .task { await model.watch() }
    }

    private var isSettingUp: Bool { model.phase == .waiting && model.need == .link }

    // MARK: Flights

    private func flight(_ index: Int) -> some View {
        let flight = model.mission.flights[index], minutes = "\(Int(flight.check.minutes.rounded(.up))) min"
        return VStack(alignment: .leading, spacing: 14) {
            if startsBattery(index) { Text("Swap Battery").font(.callout).foregroundStyle(.secondary).padding(.leading, 72) }
            HStack(spacing: 10) {
                thumbnail(index, width: 62)
                VStack(alignment: .leading, spacing: 1) {
                    Text(model.mission.label(of: index) ?? "One flight")
                    Text(flight.photos.map { "\($0) photos, \(minutes)" } ?? "Video, \(minutes)").font(.callout).foregroundStyle(.secondary)
                }
                .lineLimit(1)
                .monospacedDigit()
                Spacer(minLength: 4)
                status(index).font(.callout)
            }
        }
    }

    /// Whether the pilot swaps batteries before this flight. That only needs showing where some share one.
    private func startsBattery(_ flight: Int) -> Bool {
        let mission = model.mission
        return flight > 0 && mission.batteries.count < mission.flights.count && mission.batteries.contains { $0.lowerBound == flight }
    }

    /// The picture as DJI Fly's list crops it.
    private func thumbnail(_ flight: Int, width: Double) -> some View {
        Group {
            if let picture = model.pictures[flight].flatMap(NSImage.init(data:)) {
                Image(nsImage: picture).resizable().interpolation(.high).scaledToFill()
            } else {
                RouteThumbnail(flights: model.mission.flights, shown: flight)
            }
        }
        .frame(width: width, height: width * 180 / 265)
        .clipShape(.rect(cornerRadius: 4))
        .accessibilityHidden(true)
    }

    private var isChoosing: Bool {
        switch model.phase {
        case .choosing, .failed: true
        case .waiting, .sending, .finishing, .renaming: false
        }
    }

    @ViewBuilder private func status(_ index: Int) -> some View {
        if model.sent.contains(index) {
            Label("Sent", systemImage: "checkmark").labelStyle(.titleAndIcon)
        } else if case .sending(index, let step) = model.phase {
            Text(step.title).foregroundStyle(.secondary)
        } else if let slots = model.slots, isChoosing {
            Picker("Where \(model.mission.label(of: index) ?? "this flight") goes", selection: Binding(
                get: { model.picks[index] }, set: { model.choose($0, for: index) })) {
                if model.takesNew {
                    Text("New Mission").tag(SendModel.Target?.some(.new))
                    Divider()
                }
                ForEach(slots.filter { slot in model.flight(on: slot).map { !model.sent.contains($0) } ?? true }) { slot in
                    Text(model.ownName(of: slot.id, for: index) ?? slot.title).tag(SendModel.Target?.some(.saved(slot.id)))
                }
                Divider()
                Text("Not Sent").tag(SendModel.Target?.none)
            }
            .labelsHidden()
            .frame(width: 142)
        } else if let slot = model.slots?.first(where: { model.picks[index] == .saved($0.id) }) {
            Text(model.isOwn(slot.id) ? "" : slot.title).foregroundStyle(.secondary).monospacedDigit()
        }
    }

    private var facts: some View {
        let place = model.plan.takeOff, camera = model.mission.camera
        let drone = Aircraft.all.first { $0.id == model.plan.aircraftID }
        return Grid(alignment: .topLeading, horizontalSpacing: 16, verticalSpacing: 5) {
            fact("Take off from", "\(degrees(place.latitude)), \(degrees(place.longitude))")
            Text("Set on the Controller").padding(.top, 8)
            fact("Camera", "\(camera.lens.zoom.formatted())x, the \(camera.lens.id) mm lens."
                + (drone.map { $0.lenses.count > 1 } == true ? " Choose it before you tap GO; it can’t change in flight." : ""))
            switch camera.capture {
            case .photos: fact("Mode", "Photo, Single Shot")
            case .timed: fact("Mode", "Photo, Timed Shot, \(camera.photo.interval.formatted()) s")
            case .video: fact("Mode", "Video, 4K, 30 fps")
            }
            if camera.capture != .video { fact("Size", "\(camera.photo.megapixels) MP") }
            if let shutter = camera.shutter { fact("Shutter", "1/\(shutter) s or faster") }
            fact("White balance", "Any fixed setting, not Auto")
            switch camera.capture {
            case .photos: fact("Start", "The mission takes every photo.")
            case .timed:
                fact("Start", "Press the shutter after you tap GO, and again when the last \(model.plan.route.passName) ends."
                    + (model.mission.flights.count > 1 ? " Do this on every flight." : ""))
            case .video: fact("Start", "The mission starts and stops the recording.")
            }
            fact("Return height", metres(model.mission.returnHeight))
            fact("Return to Home", "Preset. Optimal can ignore Return height.")
            fact("Max altitude", metres(model.mission.maxAltitude))
        }
        .font(.callout)
    }

    /// What only the pilot can check, on the day.
    private var checks: some View {
        Grid(alignment: .topLeading, horizontalSpacing: 16, verticalSpacing: 6) {
            Text("Before You Fly")
            fact("Temporary bans", "Look up this spot in ok2fly on the day.")
            GridRow {
                Color.clear.frame(width: 0, height: 0)
                HStack(spacing: 14) {
                    Button(hasCopied ? "Copied" : "Copy Location") {
                        let place = model.plan.takeOff
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(String(format: "%.5f, %.5f", place.latitude, place.longitude), forType: .string)
                        hasCopied = true
                    }
                    Link("Open ok2fly", destination: URL(string: "https://ok2fly.com.au")!)
                    Spacer(minLength: 0)
                }
                .buttonStyle(.link)
            }
            ForEach(zones.filter { model.plan.approvals.contains($0.id) }) { zone in
                switch zone.kind {
                case .restricted where !zone.isAlwaysInUse:
                    GridRow {
                        Text("Restricted area").foregroundStyle(.secondary)
                        HStack(spacing: 14) {
                            Text("Check that \(zone.id) isn’t in use.")
                            Link("Check Times", destination: Zone.times)
                        }
                    }
                default: fact("Take with you", "Your \(zone.kind == .park ? "permit" : "approval") for \(zone.name)\(zone.kind == .approach ? "’s flight path" : "")")
                }
            }
            if model.namesMissions { fact("Mission sync", "If it’s on, DJI Fly uploads these to your DJI account.") }
            let airports = zones.filter { $0.lowLimit(for: model.plan) != nil }
            if !airports.isEmpty {
                fact("Airport grounds", "Stay outside \(airports.boundaries).")
                fact("Weight", "250 g or less, so not the Plus battery")
            }
        }
        .font(.callout)
    }

    private func fact(_ name: String, _ value: String) -> some View {
        GridRow {
            Text(name).foregroundStyle(.secondary)
            Text(value).monospacedDigit().textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func degrees(_ value: Double) -> String { value.formatted(.number.precision(.fractionLength(5))).replacing("-", with: "−") }

    // MARK: Buttons

    @ViewBuilder private var notes: some View {
        switch model.phase {
        case .choosing: advice
        case .waiting: waiting
        case .failed(let reason, _): Text(reason).foregroundStyle(.red).textSelection(.enabled)
        case .sending, .finishing, .renaming: EmptyView()
        }
    }

    /// What the flights are waiting for. They go by themselves once it is there.
    @ViewBuilder private var waiting: some View {
        switch model.need {
        case .answer:
            if model.hasNewList { newList }
            if let question { Text(question).fixedSize(horizontal: false, vertical: true) }
            if let way = model.mission.wayHome, way.isOver {
                Text("Return to Home can reach \(way.height) above the ground. \(way.rule)").foregroundStyle(.red)
            }
            if let low = model.mission.lowFlying(model.plan) { Text(low).foregroundStyle(.red) }
        case .controller:
            if let cut = model.cutOff {
                Text("\(model.mission.label(of: cut.flight) ?? "This flight") was cut off. Plug the controller back in and it carries on."
                    + (cut.isReplacing ? " The mission it was replacing is safe on this Mac." : ""))
            } else if model.isPluggedIn {
                Text("This sends by itself once the controller is ready.")
            } else {
                Text("Plug in the controller and this sends by itself.")
            }
        case .link: if let problem = model.problem { Text(problem).foregroundStyle(.red) }
        case .access: Text("Groundline Link isn’t letting this Mac in. If the RC 2 has finished starting, turn Link on and this sends by itself.")
        case .otherApp: Text("Another app is using the controller’s USB debugging. Quit Android Studio, or run adb kill-server, and this sends by itself.")
        case .droneOff: Text("The drone is on. Turn it off and this sends by itself.")
        case nil: EmptyView()
        }
    }

    private var newList: some View {
        Text("DJI Fly’s last update changed how it lists missions, so flights can only replace saved ones for now.")
    }

    @ViewBuilder private var advice: some View {
        if let problem = model.problem {
            Text(problem).foregroundStyle(.red)
        } else if model.needsReopening {
            Text("Close DJI Fly on the controller and open it again. Until then it can open the old flight, and saving there would bring that back.")
        } else if model.hasNewList, model.sent.isEmpty {
            newList
        } else if model.missing > 0 {
            Text(model.missing == 1 ? "Save another mission in DJI Fly to send \(model.picks.count == 1 ? "this flight" : "every flight"). Two points are enough."
                : "Save \(model.missing) more missions in DJI Fly to send every flight, one for each. Two points are enough.")
        } else if model.slots != nil, model.queue.isEmpty, model.sent.isEmpty {
            Text("Pick where \(model.picks.count == 1 ? "this flight" : "each flight") goes.")
        } else if !model.leftOver.isEmpty {
            Text("\(model.leftOver.formatted()) \(model.leftOver.count == 1 ? "is" : "are") still on the controller. Delete \(model.leftOver.count == 1 ? "it" : "them") in DJI Fly if you don’t need \(model.leftOver.count == 1 ? "it" : "them").")
        }
    }

    @ViewBuilder private var buttons: some View {
        switch model.phase {
        case .choosing where model.isDone:
            if model.canRename {
                Button("Rename", action: model.rename).keyboardShortcut(.defaultAction)
            } else {
                Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
            }
        case .choosing:
            Button("Send \(count(model.queue.isEmpty ? model.mission.flights.count : model.queue.count, "Flight"))", action: model.send)
                .buttonStyle(.borderedProminent)
                .disabled(model.slots == nil || model.queue.isEmpty)
            Button("Close") { dismiss() }.keyboardShortcut(.cancelAction)
        case .failed(_, let isCutOff):
            Button(isCutOff ? "Finish Sending" : "Send Again", action: model.send).buttonStyle(.borderedProminent)
            Button("Close") { dismiss() }.keyboardShortcut(.cancelAction)
        case .waiting:
            switch model.need {
            case .answer:
                Button(!model.replaced.isEmpty ? "Replace" : goesByItself ? "Send Anyway" : "Send", action: model.agree).buttonStyle(.borderedProminent)
            case .link:
                if model.linkStep == nil { Button("Copy It to the RC 2", action: model.copyLink).buttonStyle(.borderedProminent) }
            case nil: sending
            case .controller, .access, .otherApp, .droneOff: EmptyView()
            }
            Button(model.cutOff == nil ? "Cancel" : "Stop") { if goesByItself { dismiss() } else { model.cancel() } }.keyboardShortcut(.cancelAction)
        case .sending, .finishing: sending
        case .renaming: Button("Rename") {}.disabled(true)
        }
    }

    private var sending: some View { Button("Sending") {}.buttonStyle(.borderedProminent).disabled(true) }

    private var question: String? {
        let replaced = model.replaced, most = replaced.map(\.waypoints).max() ?? 0
        guard !replaced.isEmpty else { return nil }
        let which = replaced.allSatisfy { $0.waypoints == most } ? "each" : "the longest"
        let what = replaced.count == 1 ? "a saved mission with \(count(most, "point"))" : "\(replaced.count) saved missions, \(which) with \(count(most, "point"))"
        return "Replace \(what)? This Mac keeps a copy."
            + (model.changesList ? "" : " DJI Fly keeps \(replaced.count == 1 ? "its" : "their") old name, picture and distance.")
    }

    // MARK: Controller

    @ViewBuilder private var screen: some View {
        if !model.isPluggedIn {
            message("No DJI controller is plugged in.")
        } else if isSettingUp {
            LinkPicture(model: model)
        } else if model.phase == .finishing(isRestarting: true) {
            message("Restarting DJI Fly").foregroundStyle(.secondary)
        } else if let slots = model.slots {
            ScrollView {
                VStack(spacing: 0) {
                    ForEach(topRows, id: \.self) { flight in
                        row(flight: flight, title: model.name(of: flight), points: model.mission.flights[flight].waypoints.count, date: nil)
                    }
                    ForEach(slots.filter { slot in model.flight(on: slot).map { !topRows.contains($0) } ?? true }) { slot in
                        let flight = model.flight(on: slot), isSent = flight.map(model.sent.contains) ?? false
                        let name = flight.flatMap { model.isOwn(slot.id) || isSent && model.changedList ? model.name(of: $0) : nil } ?? model.ownName(of: slot.id)
                        row(flight: flight, title: name ?? (isSent ? "Just now" : slot.title),
                            points: isSent ? model.mission.flights[flight!].waypoints.count : slot.waypoints, date: name == nil || isSent ? nil : slot.title)
                    }
                }
                .padding(4)
                .animation(.easeOut(duration: 0.25), value: topRows)
            }
            .scrollBounceBehavior(.basedOnSize)
        } else if let trouble = model.trouble {
            message(trouble)
        } else {
            ProgressView().controlSize(.small)
        }
    }

    /// New missions, as the pilot plans them and then as each one arrives. DJI Fly moves the ones it updates up to join them.
    private var topRows: [Int] {
        model.picks.indices.filter { flight in
            if model.sent.contains(flight), model.changesList || model.changedList { return true }
            guard model.picks[flight] == .new else { return false }
            if case .sending(flight, _) = model.phase { return true }
            return isChoosing || model.sent.contains(flight)
        }
    }

    private func message(_ text: String) -> some View {
        Text(text).font(.callout).multilineTextAlignment(.center).padding(.horizontal, 18)
    }

    private func row(flight: Int?, title: String, points: Int, date: String?) -> some View {
        var progress = 0.0
        if let flight, case .sending(flight, let step) = model.phase { progress = step.progress }
        return HStack(spacing: 8) {
            if let flight { thumbnail(flight, width: 40) } else { Color.clear.frame(width: 40, height: 27) }
            VStack(alignment: .leading, spacing: 0) {
                Text(title).truncationMode(.middle)
                Text(count(points, "point") + (date.map { ", \($0)" } ?? "")).font(.caption).foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
        }
        .font(.callout)
        .monospacedDigit()
        .lineLimit(1)
        .padding(.horizontal, 8)
        .frame(height: 36)
        .background {
            Color.accentColor.opacity(0.2)
                .scaleEffect(x: progress, anchor: .leading)
                .clipShape(.rect(cornerRadius: 7))
                .animation(.easeOut(duration: 0.2), value: progress)
        }
    }
}

/// How many of something, in words.
func count(_ number: Int, _ name: String, _ plural: String? = nil) -> String { "\(number.formatted()) \(number == 1 ? name : plural ?? name + "s")" }

/// One flight's route among the others.
private struct RouteThumbnail: View {
    let flights: [Flight]
    let shown: Int

    var body: some View {
        Canvas { context, size in
            let routes = flights.map { $0.waypoints.map { MKMapPoint($0.place) } }
            let box = MKMapRect(around: routes.joined().map(\.coordinate))
            let scale = min((size.width - 4) / max(box.width, 1), (size.height - 4) / max(box.height, 1))
            func draw(_ index: Int, _ colour: Color, _ width: Double) {
                let line = Path { $0.addLines(routes[index].map { CGPoint(x: 2 + ($0.x - box.minX) * scale, y: 2 + ($0.y - box.minY) * scale) }) }
                context.stroke(line, with: .color(colour), lineWidth: width)
            }
            for index in flights.indices where index != shown { draw(index, .secondary.opacity(0.4), 0.75) }
            draw(shown, .accentColor, 1.25)
        }
        .accessibilityHidden(true)
    }
}

private extension Controller.Step {
    var title: String {
        switch self {
        case .backingUp: "Backing up"
        case .copying: "Copying"
        case .checking: "Checking"
        case .listing: "Adding"
        }
    }

    var progress: Double {
        switch self {
        case .backingUp: 0.25
        case .copying: 0.55
        case .checking: 0.8
        case .listing: 1
        }
    }
}

private extension Controller.Slot {
    var title: String {
        if isUnfinished { return "Empty" }
        guard let saved else { return "No date" }
        let time = saved.formatted(.dateTime.hour().minute())
        return Calendar.current.isDateInToday(saved) ? "Today \(time)" : "\(saved.formatted(.dateTime.day().month())) \(time)"
    }
}
