import FlightCore
import Foundation
import Observation

/// Sending a plan's flights: which saved mission each one replaces, and how far it has got.
@MainActor @Observable
final class SendModel {
    enum Phase: Equatable {
        case choosing
        case sending(Int, Controller.Step)
        /// `isCutOff` when the mission being replaced is now only in the backup.
        case failed(String, isCutOff: Bool)
    }

    let mission: Mission
    let plan: FlightPlan
    private(set) var phase = Phase.choosing
    private(set) var isPluggedIn = ControllerLink.isPluggedIn
    /// Nil until the controller has been read.
    private(set) var slots: [Controller.Slot]?
    /// Why the controller cannot be read.
    private(set) var trouble: String?
    /// The saved mission each flight replaces.
    private(set) var picks: [Controller.Slot.ID?]
    private(set) var sent: Set<Int> = []

    @ObservationIgnored private let link = ControllerLink()
    @ObservationIgnored private var needsReading = true
    @ObservationIgnored private var hasChosen = false

    init(mission: Mission, plan: FlightPlan) {
        self.mission = mission
        self.plan = plan
        picks = Array(repeating: nil, count: mission.flights.count)
    }

    var isSending: Bool { if case .sending = phase { true } else { false } }
    /// Flights still to go that have a mission to replace.
    var queue: [Int] { picks.indices.filter { picks[$0] != nil && !sent.contains($0) } }
    var canSend: Bool { slots != nil && !isSending && !queue.isEmpty }

    /// Most points in any mission about to be replaced. Placeholders have two.
    var mostPointsReplaced: Int {
        queue.compactMap { flight in slots?.first { $0.id == picks[flight] }?.waypoints }.max() ?? 0
    }

    func flight(on slot: Controller.Slot) -> Int? { picks.firstIndex(of: slot.id) }

    /// Follows the controller being plugged in and out until cancelled. While something is in
    /// the way, such as USB not set to file transfer, it keeps trying.
    func watch() async {
        while !Task.isCancelled {
            let isNow = ControllerLink.isPluggedIn
            if isNow != isPluggedIn {
                isPluggedIn = isNow
                (slots, trouble, needsReading) = (nil, nil, true)
                // A session doesn't outlive the cable, so the next read has to start a new one.
                if !isNow { await link.close() }
            }
            if isPluggedIn, needsReading, !isSending { await read() }
            try? await Task.sleep(for: .seconds(1))
        }
        await link.close()
    }

    private func read() async {
        do {
            let found = try await link.slots()
            (slots, trouble, needsReading) = (found, nil, false)
            pick(from: found)
        } catch {
            (slots, trouble) = (nil, error.localizedDescription)
        }
    }

    /// Only ever picks two-point missions by itself: those are placeholders. One that a
    /// transfer was cut off in goes first, because it is no use until something fills it.
    private func pick(from slots: [Controller.Slot]) {
        for flight in picks.indices where !sent.contains(flight) && !slots.contains(where: { $0.id == picks[flight] }) {
            picks[flight] = nil
        }
        guard !hasChosen else { return }
        let free = slots.filter { $0.waypoints <= 2 && !picks.contains($0.id) }
        var spare = (free.filter(\.isUnfinished) + free.filter { !$0.isUnfinished }).makeIterator()
        for flight in picks.indices where picks[flight] == nil { picks[flight] = spare.next()?.id }
    }

    /// Picking a mission another flight had swaps the two.
    func choose(_ slot: Controller.Slot.ID?, for flight: Int) {
        hasChosen = true
        if let slot, let other = picks.firstIndex(of: slot), other != flight { picks[other] = picks[flight] }
        picks[flight] = slot
    }

    func send() {
        guard canSend else { return }
        let queue = queue
        phase = .sending(queue[0], .backingUp)
        Task {
            for flight in queue {
                guard let slot = picks[flight] else { continue }
                do {
                    for try await step in link.replace(slot, with: mission.flights[flight]) { phase = .sending(flight, step) }
                    sent.insert(flight)
                } catch {
                    needsReading = true
                    phase = failure(error, flight: flight)
                    return
                }
            }
            phase = .choosing
        }
    }

    private func failure(_ error: any Error, flight: Int) -> Phase {
        guard case ControllerError.slotLeftEmpty = error else {
            return .failed("Flight \(flight + 1) was not sent. \(error.localizedDescription)", isCutOff: false)
        }
        guard !ControllerLink.isPluggedIn else { return .failed(error.localizedDescription, isCutOff: true) }
        return .failed("The controller was unplugged while flight \(flight + 1) was copying. The mission it was replacing is safe on this Mac.", isCutOff: true)
    }
}
