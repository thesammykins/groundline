import FlightCore
import Foundation

/// The plugged-in controller. USB calls block, so they run one at a time on a queue of their own.
actor ControllerLink {
    /// Whether DJI Fly's list can be changed.
    enum Access: Equatable, Sendable {
        case on
        /// Groundline Link is on the controller, and is off or hasn't started yet.
        case off
        /// Another app on this Mac is using the controller's USB debugging.
        case busy
        /// Groundline Link has never been opened on this controller.
        case notInstalled
    }

    enum Destination: Sendable {
        /// A mission that is there already. DJI Fly keeps its old name and picture for it.
        case file(Controller.Slot.ID)
        /// A mission in DJI Fly's list, there already or not yet. The latest `date` is first in the list.
        case listed(Controller.Slot.ID, name: String, picture: Data, date: Date)
    }

    private let queue = DispatchSerialQueue(label: "au.sammykins.groundline.controller")
    nonisolated var unownedExecutor: UnownedSerialExecutor { queue.asUnownedSerialExecutor() }

    /// Kept open between calls. Any failure drops both, so the next call starts a clean session.
    private var controller: Controller?
    private var list: MissionList?
    private static let agent = resource("agent.so"), app = resource(LinkApp.fileName)

    private static func resource(_ name: String) -> Data {
        Bundle.main.url(forResource: name, withExtension: nil).flatMap { try? Data(contentsOf: $0) } ?? Data()
    }

    nonisolated static var isPluggedIn: Bool { USBTransport.isControllerPluggedIn }

    func slots() throws -> [Controller.Slot] {
        try withController { controller in
            let slots = try controller.slots()
            guard !slots.isEmpty else { throw ControllerError.noMissions }
            return slots
        }
    }

    /// Asks again every time, because the pilot can turn access off on the controller.
    func access() throws -> Access {
        list = nil
        do {
            list = try MissionList(USBTransport(.debugging), agent: Self.agent)
        } catch ControllerError.debuggingBusy {
            return .busy
        } catch {}  // Off, or part-way through going on or off.
        if list != nil { return .on }
        return try withController { try $0.hasLink() } ? .off : .notInstalled
    }

    func isDroneOn() throws -> Bool { try withController { _ in try list?.isDroneOn() ?? false } }

    func copyLink() throws { try withController { try $0.copyLink(Self.app) } }

    /// Whether adding this mission began and never finished.
    func isUnlisted(_ id: Controller.Slot.ID) throws -> Bool { try withController { $0.isUnlisted(id) } }

    /// Puts a flight on the controller, giving each step as it starts. Ends once the flight has been
    /// read back and matches.
    nonisolated func send(_ flight: Flight, to destination: Destination) -> AsyncThrowingStream<Controller.Step, any Error> {
        AsyncThrowingStream { steps in
            Task { await put(flight, destination, steps) }
        }
    }

    /// Restarts DJI Fly if a mission it had changed.
    func finish(restarting: Bool) throws {
        defer { close() }
        try list?.finish(restarting: restarting)
    }

    /// Gives missions already in DJI Fly's list new names.
    func rename(_ entries: [MissionList.Entry], at date: Date) throws {
        guard try access() == .on, let list else { throw ControllerError.noAccess }
        try withController { _ in
            // The newest is first in the list, so the first of these goes last.
            for (index, entry) in entries.enumerated() { try list.put(entry, at: date - Double(index)) }
        }
        close()
    }

    func close() {
        try? list?.clear()
        (controller, list) = (nil, nil)
    }

    private func put(_ flight: Flight, _ destination: Destination, _ steps: AsyncThrowingStream<Controller.Step, any Error>.Continuation) {
        run(steps) { controller in
            switch destination {
            case .file(let id): try controller.replace(id, with: flight) { steps.yield($0) }
            case .listed(let id, let name, let picture, let date):
                guard let list else { throw ControllerError.noAccess }
                try put(flight, .init(id: id, name: name, flight: flight), picture, date, on: controller, in: list) { steps.yield($0) }
            }
        }
    }

    private func put(_ flight: Flight, _ entry: MissionList.Entry, _ picture: Data, _ date: Date, on controller: Controller, in list: MissionList,
                     onStep: (Controller.Step) -> Void) throws {
        let id = entry.id
        do {
            if try controller.slots().contains(where: { $0.id == id }) {
                try controller.replace(id, with: flight, onStep: onStep)
            } else {
                try controller.add(flight, as: id, onStep: onStep)
            }
            try controller.setPicture(picture, of: id)
            onStep(.listing)
            try list.put(entry, at: date)
            controller.markListed(id)
        } catch {
            try? controller.remove(id)
            throw error
        }
    }

    private func run<Step>(_ steps: AsyncThrowingStream<Step, any Error>.Continuation, _ work: (Controller) throws -> Void) {
        do {
            try withController(work)
            steps.finish()
        } catch {
            steps.finish(throwing: error)
        }
    }

    private func withController<Result>(_ work: (Controller) throws -> Result) throws -> Result {
        do {
            let open = try controller ?? Controller(
                USBTransport(.files), backups: URL.applicationSupportDirectory.appending(path: "Groundline/Backups"))
            controller = open
            return try work(open)
        } catch {
            close()
            throw error
        }
    }
}
