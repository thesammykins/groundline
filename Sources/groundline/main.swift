import FlightCore
import Foundation

let usage = """
    groundline plan <plan.json> [folder]     Work a plan out over the ground and write one KMZ per flight
    groundline controller                    List the missions on a plugged-in DJI RC
    groundline send <plan.json> <flight> <mission-id>
                                             Replace a mission on the controller with a flight
    groundline footage <plan.json> <folder> [export folder]
                                             Match clips and photos to a plan, and export images for a splat
    groundline mcp                           Answer an agent's questions about flown plans
    """

let support = URL.applicationSupportDirectory.appending(path: "Groundline")

func load(_ path: String) async throws -> (FlightPlan, Mission, ZoneMap?, ElevationGrid) {
    let saved = try JSONDecoder().decode(SavedPlan.self, from: Data(contentsOf: URL(filePath: path)))
    guard let plan = saved.plan else { throw PlanError.invalid("There is no plan in this file yet") }
    let ground = saved.ground.flatMap { $0.covers([plan.takeOff] + plan.places) ? $0 : nil }
    var grid = if let ground { ground } else { try await Elevation.grid(takeOff: plan.takeOff, places: plan.places) }
    var zones = saved.zones.flatMap { $0.covers([plan.takeOff] + plan.places) ? $0 : nil }
    if zones == nil, let airspace = try? await AirspaceStore(file: support.appending(path: "Airspace.json")).airspace() {
        zones = await .near([plan.takeOff] + plan.places, in: airspace)
    }
    grid.lines = zones?.power?.lines ?? []
    return (plan, try Planner.mission(for: plan, over: grid, avoiding: zones), zones, grid.fitted(to: plan))
}

func controller() throws -> Controller {
    try Controller(USBTransport(.files), backups: support.appending(path: "Backups"))
}

func m(_ value: Double) -> String { "\(Int(value.rounded())) m" }

do {
    let arguments = Array(CommandLine.arguments.dropFirst())
    switch arguments.first {
    case "plan" where arguments.count >= 2:
        let (plan, mission, zones, ground) = try await load(arguments[1])
        let source = ground.isSurveyed ? ground.site?.isFootage == true ? "its footage" : "its LiDAR" : "\(mission.elevation)"
        print("\(plan.name): \(mission.flights.count) flight\(mission.flights.count == 1 ? "" : "s") on \(mission.batteries.count) batter\(mission.batteries.count == 1 ? "y" : "ies"), ground from \(source)")
        if let survey = mission.survey {
            print((survey.bearing.map { String(format: "lines on %.0f°, ", $0) } ?? "")
                + String(format: "%.1f cm per pixel, a photo covers %.0f × %.0f m, %.1f m/s", survey.pixel * 100,
                         survey.coversAcross, survey.coversAlong, survey.speed))
        }
        for (index, pass) in plan.passes.enumerated() {
            print(String(format: "%d: tilt %.0f°, %.0f m away, %.0f m out, %.0f m up, %.1f cm per pixel, %.1f m/s, %d photos",
                         index + 1, pass.tilt, pass.distance, pass.out, pass.height, pass.pixel * 100, pass.speed, pass.photos))
        }
        if case .paths(let route) = plan.route {
            for (index, path) in route.paths.enumerated() { print("\(index + 1): \(path.name), \(m(path.out)) out, \(m(path.up)) up, \(path.speed.formatted()) m/s, \(path.spots.count) points") }
        }
        for (index, pass) in (mission.closeUps?.passes ?? []).enumerated() {
            let heights = pass.spots.map { $0.height - $0.ground }
            print("\(plan.passes.count + index + 1): close-ups of the \(pass.kind == .roof ? "roof's edges" : "walls"), \(m(heights.min() ?? 0)) to \(m(heights.max() ?? 0)) up, \(pass.spots.count(where: \.takesPhoto)) photos")
        }
        if let problem = mission.closeUpProblem { print("no close-ups: \(problem.localizedDescription)") }
        let camera = mission.camera
        print("set in DJI Fly: \(camera.lens.zoom.formatted())x (\(camera.lens.id) mm), \(camera.capture.rawValue)"
            + (camera.capture == .video ? "" : ", \(camera.photo.megapixels) MP")
            + (camera.shutter.map { ", 1/\($0) s or faster" } ?? ""))
        if let zones {
            print("airspace map from \(zones.drawn.formatted(date: .abbreviated, time: .omitted))\(zones.hasParks ? "" : ", parks not checked")")
            // The name in brackets is what goes in the plan's `approvals`.
            for zone in zones.zones where mission.zones.contains(zone.id) { print("  passes through \(zone.name), \(zone.kind.rawValue) (\(zone.id))") }
        } else { print("no-fly zones not checked") }
        if zones?.hasPower != true { print("power lines not checked") }
        for climbs in mission.climbs { print("climbs in \(climbs.places) place\(climbs.places == 1 ? "" : "s") to stay 6 m from \(climbs.over.name(0))") }
        for (index, flight) in mission.flights.enumerated() {
            let c = flight.check
            let turns = flight.timed.count { $0.isInTurn }
            print("""
                flight \(index + 1), battery \(mission.batteries.firstIndex { $0.contains(index) }! + 1): \(flight.waypoints.count) points, \(flight.photos.map { "\($0) photos" } ?? "video")\(turns > 0 ? " (\(turns) in turns)" : "")\(flight.photosOnCross > 0 ? " (\(flight.photosOnCross) tilted)" : ""), \(m(c.distance)), \(Int(c.minutes.rounded(.up))) min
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
        let (_, mission, _, _) = try await load(arguments[1])
        guard let number = Int(arguments[2]), mission.flights.indices.contains(number - 1) else {
            throw PlanError.invalid("There is no flight \(arguments[2])")
        }
        let backup = try controller().replace(arguments[3], with: mission.flights[number - 1])
        print("Sent and checked. Close DJI Fly on the controller and open it again, or it may still show the old flight. The mission it replaced is at \(backup.path(percentEncoded: false))")
    case "footage" where arguments.count >= 3:
        let (plan, mission, _, ground) = try await load(arguments[1])
        let footage = try await Footage(Footage.files(in: [URL(filePath: arguments[2])]), of: plan, mission, over: ground)
        for file in footage.files {
            let fit = switch file.fit {
            case .used(let legs): legs.isEmpty ? "between" : legs.map { footage.course.name(of: $0) }.joined(separator: ", ")
            case .spare: "already covered"
            case .otherFlight: "another flight"
            case .noPosition: "no position"
            }
            print("\(file.url.lastPathComponent): \(fit)")
        }
        let shots = footage.shots()
        for (index, leg) in footage.course.legs.enumerated() {
            let clips = footage.clips(of: index).map { String(format: "%@ from %.1f to %.1f s", footage.files[$0.file].url.lastPathComponent, $0.from, $0.to) }
            print("\(footage.course.name(of: index)): \(shots.count { $0.leg == index }) images\(footage.isVideo ? "" : ", \(leg.photos) planned")\(clips.isEmpty ? "" : ", " + clips.joined(separator: ", "))")
        }
        for gap in footage.gaps {
            print(String(format: "missing on %@: %.0f of %.0f m%@", footage.course.name(of: gap.leg), gap.along.upperBound - gap.along.lowerBound,
                         footage.course.legs[gap.leg].length, gap.photos.map { ", \($0) photos" } ?? ""))
        }
        if arguments.count >= 4 {
            let export = try await FootageExport.save(footage, shots, as: plan.name, lens: mission.camera.lens, in: URL(filePath: arguments[3])) { _ in }
            print("Saved \(export.images) images in \(export.folder.path(percentEncoded: false))")
        }
    case "mcp": AgentServer.run()
    default:
        print(usage)
    }
} catch {
    FileHandle.standardError.write(Data("\(error.localizedDescription)\n".utf8))
    exit(1)
}
