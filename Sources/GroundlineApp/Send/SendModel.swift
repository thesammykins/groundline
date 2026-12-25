import CoreLocation
import FlightCore
import Foundation
import Observation

/// Sending a plan's flights: where each one goes, how far it has got, and what the controller still needs from the pilot.
@MainActor @Observable
final class SendModel {
    enum Phase: Equatable {
        case choosing
        case sending(Int, Controller.Step)
        /// The controller is being left as it was found, after DJI Fly restarts if it has to.
        case finishing(isRestarting: Bool)
        /// `isCutOff` when the mission being replaced is now only in the backup.
        case failed(String, isCutOff: Bool)
    }

    enum Target: Hashable {
        case new
        case saved(Controller.Slot.ID)
    }

    /// What the pilot does on the controller before it takes new missions. The first three are only needed once.
    enum SetupStep: CaseIterable { case copy, debugging, install, open, type }

    let mission: Mission
    let plan: FlightPlan
    private(set) var phase = Phase.choosing
    private(set) var isPluggedIn = ControllerLink.isPluggedIn
    /// Nil until the controller has been read.
    private(set) var slots: [Controller.Slot]?
    /// Why the controller cannot be read.
    private(set) var trouble: String?
    /// Nil until the controller has been asked.
    private(set) var access: ControllerLink.Access?
    /// Where each flight goes. Nil for one that isn't sent.
    private(set) var picks: [Target?]
    private(set) var sent: Set<Int> = []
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

    /// The step the pilot is looking at.
    var step = SetupStep.open
    /// The downloads the pilot has given so far, and the one being copied.
    private(set) var downloads: [String: Data] = [:]
    private(set) var copying: String?
    /// What is wrong with the files they gave, or with copying them.
    private(set) var setupProblem: String?

    /// Whether the pilot turned on adding missions, in Settings. Without it flights only replace saved ones, as files.
    private let isExperimental: Bool
    @ObservationIgnored private let link = ControllerLink()
    @ObservationIgnored private let onSent: (SentMissions) -> Void
    @ObservationIgnored private var made: SentMissions
    @ObservationIgnored private var needsReading = true
    @ObservationIgnored private var hasChosen = false
    @ObservationIgnored private var hasNamed = false
    @ObservationIgnored private var isNaming = false
    /// Turning access off drops the connection for a few seconds with the cable still in.
    @ObservationIgnored private var settled = Date.distantPast

    init(mission: Mission, plan: FlightPlan, isExperimental: Bool, sent: SentMissions?, onSent: @escaping (SentMissions) -> Void) {
        self.mission = mission
        self.plan = plan
        self.isExperimental = isExperimental
        let sent = isExperimental ? sent : nil
        self.onSent = onSent
        // A plan found by its coordinates is called those, which says nothing in a list.
        let isNamed = plan.name != FlightPlan.unnamed && plan.name.contains(where: \.isLetter)
        name = sent?.name ?? "\(isNamed ? plan.name : "Groundline") \(plan.mode.rawValue)"
        made = sent ?? SentMissions(name: "")
        hasNamed = sent != nil || isNamed
        picks = Array(repeating: nil, count: mission.flights.count)
        pictures = Array(repeating: nil, count: mission.flights.count)
    }

    var isSending: Bool {
        switch phase {
        case .sending, .finishing: true
        case .choosing, .failed: false
        }
    }
    /// Flights still to go that have somewhere to go.
    var queue: [Int] { picks.indices.filter { picks[$0] != nil && !sent.contains($0) } }
    var canSend: Bool { slots != nil && !isSending && !queue.isEmpty && !needsAccess }

    /// Whether the controller has to let new missions in first.
    var needsAccess: Bool {
        guard slots != nil, !isSending, !hasNewList, let access, access != .on else { return false }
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

    /// Missions from when this plan took more batteries, by what DJI Fly calls them.
    var leftOver: [String] {
        made.ids.indices.dropFirst(mission.flights.count).compactMap { index in
            slots?.contains { $0.id == made.ids[index] } == true ? "\(made.name) B\(index + 1)" : nil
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
        return index == flight ? "Update Mission" : made.ids.count > 1 ? "\(made.name) B\(index + 1)" : made.name
    }

    func isOwn(_ slot: Controller.Slot.ID) -> Bool { made.ids.contains(slot) }
    func flight(on slot: Controller.Slot) -> Int? { picks.firstIndex(of: .saved(slot.id)) }
    /// What the sheet calls a flight, the way DJI Fly's list will.
    func label(of flight: Int) -> String? { mission.flights.count > 1 ? "B\(flight + 1)" : nil }
    func name(of flight: Int) -> String { SentMissions(name: cleanName).name(of: flight, among: mission.flights.count) }
    private var cleanName: String {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        return name.isEmpty ? "Groundline \(plan.mode.rawValue)" : name
    }

    /// The steps left for this controller.
    var steps: [SetupStep] {
        guard case .off(let status, let isDebuggingOn) = access else { return [] }
        let isFirst = [.notCopied, .notRun].contains(status)
        return SetupStep.allCases.filter { step in
            switch step {
            case .copy, .install: isFirst
            case .debugging: !isDebuggingOn
            case .open, .type: true
            }
        }
    }

    /// Why the last try at turning access on didn't work.
    var accessProblem: String? {
        if case .off(.failed(let reason), _) = access { return reason }
        return nil
    }

    // MARK: The controller

    /// Follows the controller being plugged in and out until cancelled. While something is in
    /// the way, such as USB not set to file transfer, it keeps trying.
    func watch() async {
        Task { await lookUpAddress() }
        Task { for flight in pictures.indices { pictures[flight] = await MissionPicture.make(of: mission.flights, shown: flight) } }
        while !Task.isCancelled {
            let isNow = ControllerLink.isPluggedIn
            if isNow != isPluggedIn, Date.now > settled {
                isPluggedIn = isNow
                (slots, trouble, access, needsReading) = (nil, nil, nil, true)
                // A session doesn't outlive the cable, so the next read has to start a new one.
                if !isNow { await link.close() }
            }
            if isPluggedIn, !isSending, copying == nil, Date.now > settled {
                if needsReading { await read() } else if needsAccess { await checkAccess() } else if missing > 0 { await lookForMore() }
            }
            try? await Task.sleep(for: .seconds(1))
        }
        await link.close()
    }

    private func read() async {
        do {
            let found = try await link.slots(), access = isExperimental ? try await link.access() : nil
            (slots, trouble, needsReading) = (found, nil, false)
            if let access { use(access) }
            pick(from: found)
        } catch {
            (slots, trouble) = (nil, error.localizedDescription)
        }
    }

    /// The pilot may be saving placeholders in DJI Fly right now.
    private func lookForMore() async {
        guard let found = try? await link.slots() else { return needsReading = true }
        guard found.map(\.id) != slots?.map(\.id), !isSending else { return }
        slots = found
        pick(from: found)
    }

    private func checkAccess() async {
        do { use(try await link.access()) } catch { needsReading = true }
    }

    private func use(_ new: ControllerLink.Access) {
        guard new != access else { return }
        let isFirst = access == nil
        access = new
        // Moves on when the controller has, and otherwise stays where the pilot is reading.
        switch new {
        case .on: break
        case .off(.starting, _) where !isFirst, .off(.ready, _) where !isFirst: break
        case .off(.failed, _) where !isFirst: step = .type
        case .off(.notCopied, _): step = .copy
        case .off(.notRun, let isDebuggingOn): step = isDebuggingOn ? .install : .debugging
        case .off(_, let isDebuggingOn): step = isDebuggingOn ? .open : .debugging
        }
    }

    /// Flights go back into the missions they made. The rest become new ones on a controller that has been set up for that.
    /// On one that hasn't, only two-point missions are picked: those are placeholders. One that a transfer was cut off in
    /// goes first, because it is no use until something fills it.
    private func pick(from slots: [Controller.Slot]) {
        for flight in picks.indices where !sent.contains(flight) {
            if case .saved(let id) = picks[flight], !slots.contains(where: { $0.id == id }) { picks[flight] = nil }
        }
        guard !hasChosen else { return }
        for flight in picks.indices where picks[flight] == nil {
            if let id = made[flight], slots.contains(where: { $0.id == id }) { picks[flight] = .saved(id) }
        }
        let free = slots.filter { $0.waypoints <= 2 && !picks.contains(.saved($0.id)) && !isOwn($0.id) }
        var spare = (free.filter(\.isUnfinished) + free.filter { !$0.isUnfinished }).makeIterator()
        var isSetUp = takesNew
        if case .off(.notCopied, _) = access { isSetUp = false }
        for flight in picks.indices where picks[flight] == nil { picks[flight] = isSetUp ? .new : spare.next().map { .saved($0.id) } }
    }

    /// Picking a mission another flight had swaps the two.
    func choose(_ target: Target?, for flight: Int) {
        hasChosen = true
        if case .saved = target, let other = picks.firstIndex(of: target), other != flight { picks[other] = picks[flight] }
        picks[flight] = target
        // Setting the controller up is for every flight that has nowhere to go.
        if target == .new, needsAccess { for other in picks.indices where picks[other] == nil { picks[other] = .new } }
    }

    // MARK: Setting it up

    /// Takes the pilot's downloads, together or one at a time, and copies them once both are there.
    func take(_ files: [URL]) {
        guard copying == nil else { return }
        let found = (try? ControllerSetup.find(in: files)) ?? [:]
        downloads.merge(found) { $1 }
        let missing = ControllerSetup.downloads.map(\.name).filter { downloads[$0] == nil }
        guard missing.isEmpty else {
            setupProblem = found.isEmpty ? "That isn’t the version of \(missing.joined(separator: " or ")) this needs. Get it again from the guide."
                : "\(missing[0]) is still missing."
            return
        }
        (setupProblem, copying) = (nil, ControllerSetup.downloads[0].name)
        Task {
            do {
                for try await name in link.setUp(downloads) { copying = name }
            } catch {
                setupProblem = error.localizedDescription
                needsReading = true
            }
            copying = nil
            if setupProblem == nil { await checkAccess() }
        }
    }

    // MARK: Sending

    func send() {
        guard canSend else { return }
        let queue = queue
        phase = .sending(queue[0], .copying)
        Task {
            do {
                // It may have ended since the controller was last asked.
                if access == .on {
                    use(try await link.access())
                    guard access == .on else { return phase = .choosing }
                }
                // Changing a mission restarts DJI Fly, and that is the only screen a pilot has.
                if access == .on, try await link.isDroneOn() { throw ControllerError.droneOn }
            } catch ControllerError.droneOn {
                return phase = .failed(ControllerError.droneOn.localizedDescription, isCutOff: false)
            } catch {
                needsReading = true
                return phase = failure(error, flight: queue[0])
            }
            let start = Date.now
            for flight in queue {
                do {
                    // DJI Fly lists the newest first, so B1 is a second newer than B2.
                    let to = await destination(of: flight, date: start - Double(flight))
                    for try await step in link.send(mission.flights[flight], to: to) { phase = .sending(flight, step) }
                    sent.insert(flight)
                } catch ControllerError.listChanged {
                    hasNewList = true
                    for other in picks.indices where picks[other] == .new { picks[other] = nil }
                    (needsReading, phase) = (true, .choosing)
                    return
                } catch {
                    needsReading = true
                    phase = failure(error, flight: flight)
                    return
                }
            }
            if access != .on { needsReopening = true } else {
                changedList = changesList
                let isRestarting = queue.contains { picks[$0] != .new }
                phase = .finishing(isRestarting: isRestarting)
                // The flights are there by now, so nothing is lost if this fails.
                if (try? await link.finish(restarting: isRestarting)) != true {
                    settled = .now + 12
                    access = .off(.ended, isDebuggingOn: true)
                }
                if isRestarting { try? await Task.sleep(for: .seconds(3)) }
            }
            phase = .choosing
        }
    }

    private func destination(of flight: Int, date: Date) async -> ControllerLink.Destination {
        let id: Controller.Slot.ID
        switch picks[flight] {
        case .saved(let saved):
            guard changesList else { return .file(saved) }
            id = saved
        case .new, nil:
            // One this plan was cut off adding keeps its ID, in case DJI Fly got to know it.
            id = made[flight].flatMap { id in slots?.contains { $0.id == id } == true ? nil : id } ?? UUID().uuidString
        }
        // From here on it is the plan's own.
        made[flight] = id
        made.name = cleanName
        onSent(made)
        var picture = pictures[flight]
        if picture == nil { picture = await MissionPicture.make(of: mission.flights, shown: flight) }
        return .listed(id, name: name(of: flight), picture: picture!, date: date)
    }

    private func failure(_ error: any Error, flight: Int) -> Phase {
        guard case ControllerError.slotLeftEmpty = error else {
            return .failed("\(label(of: flight) ?? "This flight") was not sent. \(error.localizedDescription)", isCutOff: false)
        }
        guard !ControllerLink.isPluggedIn else { return .failed(error.localizedDescription, isCutOff: true) }
        return .failed("The controller was unplugged while \(label(of: flight) ?? "this flight") was copying. The mission it was replacing is safe on this Mac.", isCutOff: true)
    }

    // MARK: Naming

    /// A plan made by moving the map has no address, so it gets the one it was put on.
    private func lookUpAddress() async {
        guard !hasNamed else { return }
        let places = plan.places, count = Double(places.count)
        let middle = CLLocation(latitude: places.reduce(0) { $0 + $1.latitude } / count, longitude: places.reduce(0) { $0 + $1.longitude } / count)
        let found = try? await CLGeocoder().reverseGeocodeLocation(middle).first
        // Where there is no street, the place's own name can be just a postcode.
        let street = found?.thoroughfare.map { [found?.subThoroughfare, $0].compactMap(\.self).joined(separator: " ") }
        guard !hasNamed, let address = street ?? found?.locality ?? found?.name else { return }
        isNaming = true
        name = "\(address) \(plan.mode.rawValue)"
        isNaming = false
    }
}
