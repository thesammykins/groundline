import FlightCore
import Foundation

let usage = """
    groundline plan <plan.json> [folder]     Work a plan out over the ground and write one KMZ per flight
    groundline controller                    List the missions on a plugged-in DJI RC
    groundline send <plan.json> <flight> <mission-id>
                                             Replace a mission on the controller with a flight
    groundline setup <folder>                Experimental: copy the two downloads in docs/RC2-SETUP.md to an RC 2
    groundline setup                         Experimental: say whether the RC 2 is ready for new missions
    """

let support = URL.applicationSupportDirectory.appending(path: "Groundline")

func load(_ path: String) async throws -> (FlightPlan, Mission, ZoneMap?) {
    let saved = try JSONDecoder().decode(SavedPlan.self, from: Data(contentsOf: URL(filePath: path)))
    guard let plan = saved.plan else { throw PlanError.invalid("There is no plan in this file yet") }
    let ground = saved.ground.flatMap { $0.covers([plan.takeOff] + plan.places) ? $0 : nil }
    let grid = if let ground { ground } else { try await Elevation.grid(takeOff: plan.takeOff, places: plan.places) }
    var zones = saved.zones.flatMap { $0.covers([plan.takeOff] + plan.places) ? $0 : nil }
    if zones == nil, let airspace = try? await AirspaceStore(file: support.appending(path: "Airspace.json")).airspace() {
        zones = await .near([plan.takeOff] + plan.places, in: airspace)
    }
    return (plan, try Planner.mission(for: plan, over: grid, avoiding: zones), zones)
}

func controller() throws -> Controller {
    try Controller(USBTransport(.files), backups: support.appending(path: "Backups"))
}

func m(_ value: Double) -> String { "\(Int(value.rounded())) m" }

do {
    let arguments = Array(CommandLine.arguments.dropFirst())
    switch arguments.first {
    case "plan" where arguments.count >= 2:
        let (plan, mission, zones) = try await load(arguments[1])
        print("\(plan.name): \(mission.flights.count) flight\(mission.flights.count == 1 ? "" : "s"), ground from \(mission.elevation)")
        if let survey = mission.survey {
            print((survey.bearing.map { String(format: "lines on %.0f°, ", $0) } ?? "")
                + String(format: "%.1f cm per pixel, a photo covers %.0f × %.0f m, %.1f m/s", survey.pixel * 100,
                         survey.coversAcross, survey.coversAlong, survey.speed))
        }
        for (index, pass) in plan.passes.enumerated() {
            print(String(format: "%d: tilt %.0f°, %.0f m away, %.0f m out, %.0f m up, %.1f cm per pixel, %.1f m/s, %d photos",
                         index + 1, pass.tilt, pass.distance, pass.out, pass.height, pass.pixel * 100, pass.speed, pass.photos))
        }
        let camera = mission.camera
        print("set in DJI Fly: \(camera.lens.zoom.formatted())x (\(camera.lens.id) mm), \(camera.capture.rawValue)"
            + (camera.capture == .video ? "" : ", \(camera.photo.megapixels) MP")
            + (camera.shutter.map { ", 1/\($0) s or faster" } ?? ""))
        if let zones {
            print("airspace map from \(zones.drawn.formatted(date: .abbreviated, time: .omitted))\(zones.hasParks ? "" : ", parks not checked")")
            // The name in brackets is what goes in the plan's `approvals`.
            for zone in zones.zones where mission.zones.contains(zone.id) { print("  passes through \(zone.name), \(zone.kind.rawValue) (\(zone.id))") }
        } else { print("no-fly zones not checked") }
        for (index, flight) in mission.flights.enumerated() {
            let c = flight.check
            let turns = flight.timed.count { $0.isInTurn }
            print("""
                flight \(index + 1): \(flight.waypoints.count) points, \(flight.photos.map { "\($0) photos" } ?? "video")\(turns > 0 ? " (\(turns) in turns)" : "")\(flight.photosOnCross > 0 ? " (\(flight.photosOnCross) tilted)" : ""), \(m(c.distance)), \(Int(c.minutes.rounded(.up))) min
                  above ground \(m(c.lowestAboveGround)) to \(m(c.highestAboveGround)), above take-off up to \(m(c.highestAboveTakeOff))
                  set in DJI Fly: max altitude \(m(max(c.highestAboveTakeOff, c.returnHeight) + 10)), return height \(m(c.returnHeight)) (up to \(m(c.returnAboveGround)) above ground)
                """)
            for issue in c.blocking { print("  blocked: \(issue.message)") }
            if arguments.count >= 3 {
                let folder = URL(filePath: arguments[2])
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                try MissionFile(flight).data.write(to: folder.appending(path: "flight-\(index + 1).kmz"))
            }
        }
    case "controller":
        for slot in try controller().slots() {
            print(slot.id, slot.saved.map { $0.formatted(date: .abbreviated, time: .shortened) } ?? "no date", "\(slot.waypoints) points")
        }
    case "send" where arguments.count == 4:
        let (_, mission, _) = try await load(arguments[1])
        guard let number = Int(arguments[2]), mission.flights.indices.contains(number - 1) else {
            throw PlanError.invalid("There is no flight \(arguments[2])")
        }
        let backup = try controller().replace(arguments[3], with: mission.flights[number - 1])
        print("Sent and checked. Close DJI Fly on the controller and open it again, or it may still show the old flight. The mission it replaced is at \(backup.path(percentEncoded: false))")
    case "setup" where arguments.count == 2:
        let folder = URL(filePath: arguments[1])
        let found = try ControllerSetup.find(in: [folder])
        for download in ControllerSetup.downloads where found[download.name] == nil {
            print("Not in that folder: \(download.name), from \(download.address)")
        }
        guard found.count == ControllerSetup.downloads.count else { exit(1) }
        try ControllerSetup.copy(found, over: USBTransport(.files))
        print("Copied to Download on the controller. Next, install \(ControllerSetup.downloads[0].name) there and send:\n\n    \(ControllerSetup.command)\n")
    case "setup" where arguments.count == 1:
        switch try ControllerSetup.status(over: USBTransport(.files)) {
        case .notCopied: print("Not set up yet. Copy the downloads with groundline setup <folder>.")
        case .notRun: print("The files are on the controller. Install \(ControllerSetup.downloads[0].name) there, then send this in it: \(ControllerSetup.command)")
        case .starting: print("Starting. Check again in a few seconds.")
        case .ready(let since): print("The controller said it was ready at \(since.formatted(date: .omitted, time: .shortened)). That lasts 30 minutes, or until it restarts.")
        case .ended: print("Access is off. To turn it on, send this on the controller: \(ControllerSetup.command)")
        case .failed(let reason): print(reason)
        }
    default:
        print(usage)
    }
} catch {
    FileHandle.standardError.write(Data("\(error.localizedDescription)\n".utf8))
    exit(1)
}
