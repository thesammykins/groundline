import FlightCore
import MapKit
import SwiftUI

/// Puts the flights on a plugged-in controller. DJI Fly has no import, so each one takes the
/// place of a mission saved there.
struct SendView: View {
    @State private var model: SendModel
    @State private var isAsking = false
    @State private var hasCopied = false
    /// The zones the flights go through.
    private let zones: [Zone]
    @Environment(\.dismiss) private var dismiss

    init(mission: Mission, plan: FlightPlan, zones: [Zone]) {
        self.zones = zones
        _model = State(initialValue: SendModel(mission: mission, plan: plan))
    }

    var body: some View {
        HStack(alignment: .top, spacing: 28) {
            VStack(alignment: .leading, spacing: 16) {
                ScrollView {
                    VStack(spacing: 14) {
                        ForEach(model.mission.flights.indices, id: \.self, content: flight)
                    }
                }
                .scrollBounceBehavior(.basedOnSize)
                facts
                footer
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
        .onChange(of: model.canSend) { if !model.canSend { isAsking = false } }
    }

    // MARK: Flights

    private func flight(_ index: Int) -> some View {
        let flight = model.mission.flights[index], minutes = "\(Int(flight.check.minutes.rounded(.up))) min"
        return HStack(spacing: 10) {
            FlightNumber(number: index + 1, isFilled: model.sent.contains(index))
            RouteThumbnail(flights: model.mission.flights, shown: index).frame(width: 44, height: 44)
            VStack(alignment: .leading, spacing: 1) {
                Text("Flight \(index + 1)")
                Text(flight.photos.map { "\($0) photos, \(minutes)" } ?? "Video, \(minutes)").font(.callout).foregroundStyle(.secondary)
            }
            .monospacedDigit()
            Spacer(minLength: 4)
            status(index).font(.callout)
        }
    }

    @ViewBuilder private func status(_ index: Int) -> some View {
        if model.sent.contains(index) {
            Label("Sent", systemImage: "checkmark").labelStyle(.titleAndIcon)
        } else if case .sending(index, let step) = model.phase {
            Text(step.title).foregroundStyle(.secondary)
        } else if let slots = model.slots, !model.isSending, !isAsking {
            Picker("Mission flight \(index + 1) replaces", selection: Binding(
                get: { model.picks[index] }, set: { model.choose($0, for: index) })) {
                Text("Not Sent").tag(Controller.Slot.ID?.none)
                ForEach(slots.filter { slot in model.flight(on: slot).map { !model.sent.contains($0) } ?? true }) { slot in
                    Text(slot.title).tag(Optional(slot.id))
                }
            }
            .labelsHidden()
            .fixedSize()
        } else if let slot = model.slots?.first(where: { $0.id == model.picks[index] }) {
            Text(slot.title).foregroundStyle(.secondary).monospacedDigit()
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

    private var footer: some View {
        VStack(alignment: .leading, spacing: 10) {
            if isAsking {
                Text(question)
                if model.mission.returnAboveGround > model.plan.limits.ceiling {
                    Text("Return to Home can reach \(metres(model.mission.returnAboveGround)) above the ground.").foregroundStyle(.red)
                }
                if let low = model.mission.lowPasses(of: model.plan) { Text(low).foregroundStyle(.red) }
            } else if case .failed(let reason, _) = model.phase {
                Text(reason).foregroundStyle(.red).textSelection(.enabled)
            }
            HStack {
                if isAsking {
                    Button("Replace") {
                        isAsking = false
                        model.send()
                    }
                    .buttonStyle(.borderedProminent)
                    Button("Cancel") { isAsking = false }.keyboardShortcut(.cancelAction)
                } else if model.queue.isEmpty, !model.sent.isEmpty {
                    Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
                } else {
                    Button(sendTitle) { if case .failed = model.phase { model.send() } else { isAsking = true } }
                        .buttonStyle(.borderedProminent)
                        .disabled(!model.canSend)
                    Button("Close") { dismiss() }.keyboardShortcut(.cancelAction).disabled(model.isSending)
                }
            }
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    private var sendTitle: String {
        switch model.phase {
        case .sending: "Sending"
        case .failed(_, let isCutOff): isCutOff ? "Finish Sending" : "Send Again"
        case .choosing: "Send \(count(model.queue.isEmpty ? model.mission.flights.count : model.queue.count, "Flight"))"
        }
    }

    private var question: String {
        let most = model.mostPointsReplaced
        return "Replace \(count(model.queue.count, "saved mission"))\(most > 2 ? ", including one with \(most) points" : "")?"
    }

    // MARK: Controller

    @ViewBuilder private var screen: some View {
        if !model.isPluggedIn {
            message("No DJI controller is plugged in.")
        } else if let slots = model.slots {
            ScrollView {
                VStack(spacing: 0) { ForEach(slots, content: row) }.padding(4)
            }
            .scrollBounceBehavior(.basedOnSize)
        } else if let trouble = model.trouble {
            message(trouble)
        } else {
            ProgressView().controlSize(.small)
        }
    }

    private func message(_ text: String) -> some View {
        Text(text).font(.callout).multilineTextAlignment(.center).padding(.horizontal, 18)
    }

    private func row(_ slot: Controller.Slot) -> some View {
        let flight = model.flight(on: slot), isSent = flight.map(model.sent.contains) ?? false
        var progress = 0.0
        if let flight, case .sending(flight, let step) = model.phase { progress = step.progress }
        return HStack(spacing: 8) {
            if let flight { FlightNumber(number: flight + 1, isFilled: isSent) } else { Color.clear.frame(width: 20, height: 20) }
            Text(isSent ? "Just now" : slot.title)
            Spacer(minLength: 4)
            Text(count(isSent ? model.mission.flights[flight!].waypoints.count : slot.waypoints, "point")).foregroundStyle(.secondary)
        }
        .font(.callout)
        .monospacedDigit()
        .lineLimit(1)
        .padding(.horizontal, 8)
        .frame(height: 34)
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

private struct FlightNumber: View {
    let number: Int
    let isFilled: Bool

    var body: some View {
        Text("\(number)")
            .font(.system(size: 11))
            .monospacedDigit()
            .foregroundStyle(isFilled ? Color.white : .primary)
            .frame(width: 20, height: 20)
            .background(isFilled ? Color.accentColor : .clear, in: .circle)
            .overlay { Circle().strokeBorder(Color.accentColor, lineWidth: 1.5) }
    }
}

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
        }
    }

    var progress: Double {
        switch self {
        case .backingUp: 0.25
        case .copying: 0.65
        case .checking: 1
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
