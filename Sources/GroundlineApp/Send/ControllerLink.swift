import FlightCore
import Foundation

/// The plugged-in controller. USB calls block, so they run one at a time on a queue of their own.
actor ControllerLink {
    private let queue = DispatchSerialQueue(label: "au.sammykins.groundline.controller")
    nonisolated var unownedExecutor: UnownedSerialExecutor { queue.asUnownedSerialExecutor() }

    /// Kept open between calls. Any failure drops it, so the next call starts a clean session.
    private var controller: Controller?

    nonisolated static var isPluggedIn: Bool { USBTransport.isControllerPluggedIn }

    func slots() throws -> [Controller.Slot] {
        try withController { controller in
            let slots = try controller.slots()
            guard !slots.isEmpty else { throw ControllerError.noMissions }
            return slots
        }
    }

    /// Replaces a saved mission, giving each step as it starts. Ends once the flight has been
    /// read back and matches.
    nonisolated func replace(_ slot: Controller.Slot.ID, with flight: Flight) -> AsyncThrowingStream<Controller.Step, any Error> {
        AsyncThrowingStream { steps in
            Task { await run(slot, flight, steps) }
        }
    }

    func close() { controller = nil }

    private func run(_ slot: Controller.Slot.ID, _ flight: Flight, _ steps: AsyncThrowingStream<Controller.Step, any Error>.Continuation) {
        do {
            _ = try withController { try $0.replace(slot, with: flight) { steps.yield($0) } }
            steps.finish()
        } catch {
            steps.finish(throwing: error)
        }
    }

    private func withController<Result>(_ work: (Controller) throws -> Result) throws -> Result {
        do {
            let open = try controller ?? Controller(
                USBTransport(), backups: URL.applicationSupportDirectory.appending(path: "Groundline/Backups"))
            controller = open
            return try work(open)
        } catch {
            controller = nil
            throw error
        }
    }
}
