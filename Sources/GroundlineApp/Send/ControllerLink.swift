import FlightCore
import Foundation

/// The plugged-in controller. USB calls block, so they run one at a time on a queue of their own.
actor ControllerLink {
    /// Whether DJI Fly's list can be changed.
    enum Access: Equatable, Sendable {
        case on
        case off(ControllerSetup.Status, isDebuggingOn: Bool)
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
    private static let agent = Bundle.main.url(forResource: "agent", withExtension: "so").flatMap { try? Data(contentsOf: $0) } ?? Data()

    nonisolated static var isPluggedIn: Bool { USBTransport.isControllerPluggedIn }

    func slots() throws -> [Controller.Slot] {
        try withController { controller in
            let slots = try controller.slots()
            guard !slots.isEmpty else { throw ControllerError.noMissions }
            return slots
        }
    }

    /// Asks again every time, because access ends by itself.
    func access() throws -> Access {
        list = nil
        var isDebuggingOn = true, isBusy = false
        do {
            list = try MissionList(USBTransport(.debugging), agent: Self.agent)
        } catch ControllerError.noAccess {
            isDebuggingOn = false
        } catch ControllerError.debuggingBusy {
            isBusy = true
        } catch {}  // The controller is part-way through turning access on or off.
        if list != nil { return .on }
        let status = try withController { try $0.setupStatus() }
        let isSetUp = ![.notCopied, .notRun].contains(status)
        return .off(isBusy && isSetUp ? .failed(ControllerError.debuggingBusy.localizedDescription) : status, isDebuggingOn: isDebuggingOn)
    }

    func isDroneOn() throws -> Bool { try list?.isDroneOn() ?? false }

    /// Copies the pilot's downloads, giving the name of each as it starts.
    nonisolated func setUp(_ files: [String: Data]) -> AsyncThrowingStream<String, any Error> {
        AsyncThrowingStream { names in
            Task { await run(names) { try $0.setUp(files) { names.yield($0) } } }
        }
    }

    /// Puts a flight on the controller, giving each step as it starts. Ends once the flight has been
    /// read back and matches.
    nonisolated func send(_ flight: Flight, to destination: Destination) -> AsyncThrowingStream<Controller.Step, any Error> {
        AsyncThrowingStream { steps in
            Task { await put(flight, destination, steps) }
        }
    }

    /// Restarts DJI Fly if a mission it had changed, and gives whether access is still on.
    func finish(restarting: Bool) throws -> Bool {
        defer { (controller, list) = (nil, nil) }
        guard let list else { return false }
        try list.finish(restarting: restarting)
        return !list.isLent
    }

    func close() { (controller, list) = (nil, nil) }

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
            (controller, list) = (nil, nil)
            throw error
        }
    }
}
