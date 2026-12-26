import CoreLocation
import FlightCore
import Foundation
import Observation

/// Sending a plan's flights: where each one goes, how far it has got, and what is in the way.
@MainActor @Observable
final class SendModel {
    enum Phase: Equatable {
        case choosing
        /// The pilot has asked for the flights to go, and they do as soon as nothing is in the way. See `need`.
        case waiting
        case sending(Int, Controller.Step)
        /// The controller is being left as it was found, after DJI Fly restarts if it has to.
        case finishing(isRestarting: Bool)
        case renaming
        /// `isCutOff` when the mission being replaced is now only in the backup.
        case failed(String, isCutOff: Bool)
    }

    /// What has to happen before the flights can go.
    enum Need {
        /// The pilot says yes to a risk, or to losing a saved mission.
        case answer
        /// The controller is plugged in and shares its files.
        case controller
        /// Groundline Link goes on it.
        case link
        /// Groundline Link is turned on, or finishes starting.
        case access
        /// Another app on this Mac lets go of it.
        case otherApp
        case droneOff
    }

    enum Target: Hashable {
        case new
        case saved(Controller.Slot.ID)
    }

    /// Putting Groundline Link on a controller, once.
    enum LinkStep: CaseIterable { case copy, find, menu, install }

    let mission: Mission
    let plan: FlightPlan
    private(set) var phase: Phase
    private(set) var isPluggedIn = ControllerLink.isPluggedIn
    /// Nil until the controller has been read.
    private(set) var slots: [Controller.Slot]?
    /// Why the controller cannot be read.
    private(set) var trouble: String?
    /// Nil until the controller has been asked.
    private(set) var access: ControllerLink.Access?
    private(set) var isDroneOn = false
    /// Where each flight goes. Nil for one that isn't sent.
    private(set) var picks: [Target?]
    private(set) var sent: Set<Int> = []
    /// The flight that was copying when the cable came out, and whether it was replacing a mission.
    private(set) var cutOff: (flight: Int, isReplacing: Bool)?
    /// Whether what was sent went into DJI Fly's list too.
    private(set) var changedList = false
    /// Whether DJI Fly could still have an old flight open. It only opens again by itself when the controller lets Groundline in.
    private(set) var needsReopening = false
    /// What DJI Fly calls the missions, before "B1".
    var name: String { didSet { if !isNaming { hasNamed = true } } }
    /// What DJI Fly shows beside each mission. Nil until it has been drawn.
    private(set) var pictures: [Data?]
    /// Whether this version of DJI Fly keeps its list in a way Groundline doesn't know. Its missions' files can still be replaced.
    private(set) var hasNewList = false

    /// The step of putting Groundline Link on the controller. Nil until the pilot has said yes to it.
    var linkStep: LinkStep?
    /// Why copying Groundline Link or giving a new name didn't work.
    private(set) var problem: String?

    /// Whether the pilot turned on adding missions, in Settings. Without it flights only replace saved ones, as files.
    private let isExperimental: Bool
    @ObservationIgnored private let link = ControllerLink()
    @ObservationIgnored private let onSent: (SentMissions) -> Void
    private var made: SentMissions
    private var hasAgreed = false
    private var agreed: Set<Controller.Slot.ID> = []
    @ObservationIgnored private var needsReading = true
    @ObservationIgnored private var hasChosen = false
    @ObservationIgnored private var hasNamed = false
    @ObservationIgnored private var isNaming = false
    /// New missions wait until then for their street's name.
    @ObservationIgnored private var nameLimit = Date.distantPast
    @ObservationIgnored private var nextDroneCheck = Date.distantPast
    @ObservationIgnored private var needsRestart = false

    init(mission: Mission, plan: FlightPlan, isExperimental: Bool, sent: SentMissions?, goesByItself: Bool, onSent: @escaping (SentMissions) -> Void) {
        self.mission = mission
        self.plan = plan
        self.isExperimental = isExperimental
        phase = goesByItself ? .waiting : .choosing
        let sent = isExperimental ? sent : nil
        self.onSent = onSent
        // A plan found by its coordinates is called those, which says nothing in a list.
        let isNamed = plan.name != FlightPlan.unnamed && plan.name.contains(where: \.isLetter)
        name = sent?.name ?? "\(isNamed ? plan.name : "Groundline") \(plan.mode.rawValue)"
        made = sent ?? SentMissions(name: "")
        hasNamed = sent != nil || isNamed
        if isExperimental, !hasNamed { nameLimit = .now + 8 }
        picks = Array(repeating: nil, count: mission.flights.count)
        pictures = Array(repeating: nil, count: mission.flights.count)
    }

    /// Whether the controller is being changed, which has to run to its end.
    var isSending: Bool {
        switch phase {
        case .sending, .finishing, .renaming: true
        case .choosing, .waiting, .failed: false
        }
    }
    /// Flights still to go that have somewhere to go.
    var queue: [Int] { picks.indices.filter { picks[$0] != nil && !sent.contains($0) } }
    var isDone: Bool { phase == .choosing && queue.isEmpty && !sent.isEmpty }

    /// What the flights are waiting for. Nil once they can go, and while the controller is being read.
    var need: Need? {
        if hasRisk && !hasAgreed || !replaced.allSatisfy({ agreed.contains($0.id) }) { return .answer }
        guard isPluggedIn, trouble == nil else { return .controller }
        if slots != nil, needsAccess {
            switch access {
            case .notInstalled: return .link
            case .off: return .access
            case .busy: return .otherApp
            case .on, nil: break
            }
        }
        return isDroneOn ? .droneOff : nil
    }

    /// Whether the flights have something their pilot should know first.
    private var hasRisk: Bool { mission.wayHome?.isOver == true || mission.lowFlying(plan) != nil }

    /// Whether the pilot is putting Groundline Link on the controller. Opening it takes the controller off USB for a few seconds with
    /// the cable still in, and what to do next should stay in view.
    private var isInstalling: Bool { linkStep != nil && linkStep != .copy }

    private var needsAccess: Bool {
        guard !hasNewList, let access, access != .on else { return false }
        // The plan's own missions could be replaced without it, but DJI Fly might still open the old flight.
        return queue.contains { flight in if case .saved(let id) = picks[flight] { isOwn(id) } else { true } }
    }

    /// Missions the pilot saved that are about to be replaced. The plan's own are brought up to date without asking.
    var replaced: [Controller.Slot] {
        queue.compactMap { flight in slots?.first { picks[flight] == .saved($0.id) && !isOwn($0.id) } }
    }

    var takesNew: Bool { isExperimental && !hasNewList }

    /// How many more placeholders the flights need. Nothing the pilot planned should have to go to make room.
    var missing: Int {
        guard !takesNew, !hasChosen, slots != nil else { return 0 }
        return picks.count { $0 == nil }
    }

    /// Whether missions go into DJI Fly's list with a name and a picture, not just a new file.
    var changesList: Bool { access == .on && !hasNewList }

    /// Missions from when this plan took more flights, by what DJI Fly calls them.
    var leftOver: [String] {
        made.ids.indices.dropFirst(mission.flights.count).compactMap { index in
            slots?.contains { $0.id == made.ids[index] } == true ? made.title(of: index) : nil
        }
    }

    /// Whether any flight goes in under a name of the pilot's own.
    var namesMissions: Bool {
        !hasNewList && picks.contains { switch $0 {
        case .new: true
        case .saved(let id): changesList || isOwn(id)
        case nil: false
        } }
    }

    /// The name of a mission this plan made, or for the flight that made it, what sending does to it.
    func ownName(of slot: Controller.Slot.ID, for flight: Int? = nil) -> String? {
        guard let index = made.ids.firstIndex(of: slot) else { return nil }
        return index == flight ? "Update Mission" : made.title(of: index)
    }

    func isOwn(_ slot: Controller.Slot.ID) -> Bool { made.ids.contains(slot) }
    func flight(on slot: Controller.Slot) -> Int? { picks.firstIndex(of: .saved(slot.id)) }
    /// What DJI Fly calls a flight's mission, or will.
    func name(of flight: Int) -> String {
        sent.contains(flight) && made[flight] != nil ? made.title(of: flight) : SentMissions.title(cleanName, mission.label(of: flight))
    }
    private var cleanName: String {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        return name.isEmpty ? "Groundline \(plan.mode.rawValue)" : name
    }

    // MARK: The controller

    /// Follows the controller being plugged in and out until cancelled, and sends once the pilot has asked for that and nothing is
    /// in the way.
    func watch() async {
        Task { await lookUpAddress(); nameLimit = .distantPast }
        Task { for flight in pictures.indices { pictures[flight] = await MissionPicture.make(of: mission, shown: flight) } }
        var secondsOut = 0
        while !Task.isCancelled {
            if ControllerLink.isPluggedIn {
                (isPluggedIn, secondsOut) = (true, 0)
                if !isSending, linkStep != .copy {
                    if needsReading { await read() } else if phase == .waiting, needsAccess { await checkAccess() } else if phase == .choosing, missing > 0 { await lookForMore() }
                    if phase == .waiting { await sendIfReady() }
                }
            } else if isPluggedIn {
                // A session doesn't outlive the cable, so the next read has to start a new one.
                needsReading = true
                if !isSending { await link.close() }
                secondsOut += 1
                if !isInstalling || secondsOut > 6 { (isPluggedIn, slots, trouble, access, isDroneOn) = (false, nil, nil, nil, false) }
            }
            try? await Task.sleep(for: .seconds(1))
        }
        await link.close()
    }

    private func read() async {
        do {
            let found = try await link.slots(), access = isExperimental ? try await link.access() : nil
            (slots, trouble, needsReading) = (inOrder(found), nil, false)
            if let access { use(access) }
            pick(from: found)
        } catch {
            if !isInstalling { (slots, trouble) = (nil, error.localizedDescription) }
        }
    }

    /// The pilot may be saving placeholders in DJI Fly right now.
    private func lookForMore() async {
        guard let found = try? await link.slots() else { return needsReading = true }
        guard Set(found.map(\.id)) != Set(slots?.map(\.id) ?? []), phase == .choosing else { return }
        slots = inOrder(found)
        pick(from: found)
    }

    /// DJI Fly lists a plan's flights in their order, but the last one sent has the newest file.
    private func inOrder(_ slots: [Controller.Slot]) -> [Controller.Slot] {
        func place(_ slot: Controller.Slot) -> Int { made.ids.firstIndex(of: slot.id) ?? 0 }
        var own = slots.filter { isOwn($0.id) }.sorted { place($0) < place($1) }.makeIterator()
        return slots.map { isOwn($0.id) ? own.next()! : $0 }
    }

    private func checkAccess() async {
        do { use(try await link.access()) } catch { needsReading = true }
    }

    private func use(_ new: ControllerLink.Access) {
        access = new
        if new == .on { linkStep = nil }
    }

    /// Flights go back into the missions they made, and the rest become new ones. When that isn't on, only two-point missions are
    /// picked: those are placeholders. One that a transfer was cut off in goes first, because it is no use until something fills it.
    private func pick(from slots: [Controller.Slot]) {
        for flight in picks.indices {
            if sent.contains(flight) {
                if picks[flight] == .new, let id = made[flight], slots.contains(where: { $0.id == id }) { picks[flight] = .saved(id) }
            } else if case .saved(let id) = picks[flight], !slots.contains(where: { $0.id == id }) {
                picks[flight] = nil
            }
        }
        guard !hasChosen else { return }
        for flight in picks.indices where picks[flight] == nil {
            if let id = made[flight], slots.contains(where: { $0.id == id }) { picks[flight] = .saved(id) }
        }
        let free = slots.filter { $0.waypoints <= 2 && !picks.contains(.saved($0.id)) && !isOwn($0.id) }
        var spare = (free.filter(\.isUnfinished) + free.filter { !$0.isUnfinished }).makeIterator()
        for flight in picks.indices where picks[flight] == nil { picks[flight] = takesNew ? .new : spare.next().map { .saved($0.id) } }
    }

    /// Picking a mission another flight had swaps the two.
    func choose(_ target: Target?, for flight: Int) {
        hasChosen = true
        if case .saved = target, let other = picks.firstIndex(of: target), other != flight { picks[other] = picks[flight] }
        picks[flight] = target
    }

    /// Puts Groundline Link where the pilot can install it.
    func copyLink() {
        (linkStep, problem) = (.copy, nil)
        Task {
            do {
                try await link.copyLink()
                linkStep = .find
            } catch {
                (linkStep, problem, needsReading) = (nil, error.localizedDescription, true)
            }
        }
    }

    // MARK: Sending

    /// Asks for the flights that have somewhere to go to be sent.
    func send() {
        // With fewer placeholders than flights, the pilot has settled for those.
        if missing > 0 { hasChosen = true }
        phase = .waiting
    }

    func agree() {
        hasAgreed = true
        agreed.formUnion(replaced.map(\.id))
    }

    func cancel() { (phase, cutOff) = (.choosing, nil) }

    private func sendIfReady() async {
        guard slots != nil else { return }
        // Only the pilot knows where the rest should go.
        if missing > 0 || queue.isEmpty { return phase = .choosing }
        guard need == nil || need == .droneOff, Date.now >= max(nameLimit, nextDroneCheck) else { return }
        // Changing a mission restarts DJI Fly, and that is the only screen a pilot has.
        if access == .on {
            do { isDroneOn = try await link.isDroneOn() } catch { return await stop(for: error, at: queue[0]) }
            if isDroneOn { nextDroneCheck = .now + 5 }
            guard !isDroneOn, phase == .waiting else { return }
        }
        phase = .sending(queue[0], .copying)
        Task { await sendAll() }
    }

    private func sendAll() async {
        cutOff = nil
        let start = Date.now
        for flight in queue {
            do {
                // DJI Fly lists the newest first, so B1 is a second newer than B2.
                let to = try await destination(of: flight, date: start - Double(flight))
                for try await step in link.send(mission.flights[flight], to: to) { phase = .sending(flight, step) }
                sent.insert(flight)
                if picks[flight] != .new { needsRestart = true }
            } catch {
                return await stop(for: error, at: flight)
            }
        }
        if access != .on { needsReopening = true } else {
            changedList = changesList
            phase = .finishing(isRestarting: needsRestart)
            // The flights are there by now, so nothing is lost if this fails.
            try? await link.finish(restarting: needsRestart)
            if needsRestart { try? await Task.sleep(for: .seconds(3)) }
            needsRestart = false
        }
        phase = .choosing
    }

    private func destination(of flight: Int, date: Date) async throws -> ControllerLink.Destination {
        let id: Controller.Slot.ID
        switch picks[flight] {
        case .saved(let saved):
            guard changesList else { return .file(saved) }
            id = saved
        case .new, nil:
            // One cut off while it was being added keeps its ID, in case DJI Fly got to know it. One the pilot deleted gets a new one:
            // DJI Fly deletes the old ID again once it has internet, even if a mission has come back under it.
            if let old = made[flight], try await link.isUnlisted(old) { id = old } else { id = UUID().uuidString }
        }
        // From here on it is the plan's own.
        made.put(flight, in: id, named: cleanName, mission.label(of: flight))
        onSent(made)
        var picture = pictures[flight]
        if picture == nil { picture = await MissionPicture.make(of: mission, shown: flight) }
        return .listed(id, name: name(of: flight), picture: picture!, date: date)
    }

    /// Goes back to waiting when the rest can go by itself later, and otherwise says what went wrong.
    private func stop(for error: any Error, at flight: Int) async {
        needsReading = true
        if error as? ControllerError == .droneOn {
            (phase, isDroneOn, nextDroneCheck) = (.waiting, true, .now + 5)
            return
        }
        if error as? ControllerError == .listChanged {
            hasNewList = true
            for other in picks.indices where picks[other] == .new { picks[other] = nil }
            return phase = .waiting
        }
        let isReplacing = if case ControllerError.slotLeftEmpty = error { true } else { false }
        // The Mac can take a moment to notice that the cable is out.
        try? await Task.sleep(for: .milliseconds(500))
        if !ControllerLink.isPluggedIn {
            (phase, cutOff) = (.waiting, (flight, isReplacing))
        } else if isReplacing {
            phase = .failed(error.localizedDescription, isCutOff: true)
        } else {
            phase = .failed("\(mission.label(of: flight) ?? "This flight") was not sent. \(error.localizedDescription)", isCutOff: false)
        }
    }

    // MARK: Naming

    /// Whether the pilot has typed another name since the missions went.
    var canRename: Bool { isDone && changedList && cleanName != made.name }

    func rename() {
        guard canRename else { return }
        (phase, problem) = (.renaming, nil)
        var new = made
        let entries = sent.sorted().compactMap { flight in
            made[flight].map { id in
                new.put(flight, in: id, named: cleanName, mission.label(of: flight))
                return MissionList.Entry(id: id, name: new.title(of: flight), flight: mission.flights[flight])
            }
        }
        Task { [new] in
            do {
                try await link.rename(entries, at: .now)
                made = new
                onSent(made)
            } catch {
                (problem, needsReading) = (error.localizedDescription, true)
            }
            phase = .choosing
        }
    }

    /// A plan made by moving the map has no address, so it gets the one it was put on.
    private func lookUpAddress() async {
        guard !hasNamed else { return }
        let places = plan.places, count = Double(places.count)
        let middle = CLLocation(latitude: places.reduce(0) { $0 + $1.latitude } / count, longitude: places.reduce(0) { $0 + $1.longitude } / count)
        let found = try? await CLGeocoder().reverseGeocodeLocation(middle).first
        // Where there is no street, the place's own name can be just a postcode.
        let street = found?.thoroughfare.map { [found?.subThoroughfare, $0].compactMap(\.self).joined(separator: " ") }
        guard !hasNamed, !isSending, sent.isEmpty, let address = street ?? found?.locality ?? found?.name else { return }
        isNaming = true
        name = "\(address) \(plan.mode.rawValue)"
        isNaming = false
    }
}
