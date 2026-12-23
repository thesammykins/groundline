import Foundation

/// The missions DJI Fly has saved on a plugged-in DJI RC.
///
/// DJI Fly has no import. It lists only missions it made itself, so a flight goes in by
/// replacing the file of one of those.
public final class Controller {
    public struct Slot: Sendable, Identifiable {
        /// DJI Fly's own name for the mission's folder and file.
        public let id: String
        public let saved: Date?
        public let waypoints: Int
        public let drone: MissionFile.DroneCode
    }

    private static let folder = ["Android", "data", "dji.go.v5", "files", "waypoint"]

    private let session: MTPSession
    private let backups: URL
    private var storage: UInt32 = 0
    private var waypointFolder: UInt32 = 0

    /// `backups` receives every file before it is replaced.
    public init(_ transport: any MTPTransport, backups: URL) throws {
        self.backups = backups
        session = try MTPSession(transport)
        for storage in try session.storages() {
            var parent: UInt32? = MTPSession.root
            for name in Self.folder {
                guard let here = parent else { break }
                parent = try session.children(of: here, in: storage).first { $0.isFolder && $0.name == name }?.handle
            }
            if let parent {
                self.storage = storage
                waypointFolder = parent
                return
            }
        }
        session.close()
        throw ControllerError.noMissions
    }

    deinit { session.close() }

    /// Saved missions, newest first.
    public func slots() throws -> [Slot] {
        try session.children(of: waypointFolder, in: storage).filter { $0.isFolder && UUID(uuidString: $0.name) != nil }
            .compactMap { folder in
                guard let file = try file(in: folder),
                      let mission = try? MissionFile(reading: session.read(file)) else { return nil }
                return Slot(id: folder.name, saved: file.modified, waypoints: mission.waypointCount, drone: mission.drone)
            }
            .sorted { ($0.saved ?? .distantPast) > ($1.saved ?? .distantPast) }
    }

    /// Replaces a saved mission with a flight. Backs the old file up first, reads the new one
    /// back to compare, and puts the old one back if anything goes wrong. Returns the backup.
    @discardableResult
    public func replace(_ slotID: Slot.ID, with flight: Flight) throws -> URL {
        guard let folder = try session.children(of: waypointFolder, in: storage).first(where: { $0.isFolder && $0.name == slotID }),
              let old = try file(in: folder) else { throw ControllerError.slotGone }
        let original = try session.read(old)
        // Address the file to the drone DJI Fly made the placeholder for.
        let mission = try MissionFile(flight, for: MissionFile(reading: original).drone)

        try FileManager.default.createDirectory(at: backups, withIntermediateDirectories: true)
        let stamp = Date.now.formatted(.verbatim("\(year: .defaultDigits)\(month: .twoDigits)\(day: .twoDigits)-\(hour: .twoDigits(clock: .twentyFourHour, hourCycle: .zeroBased))\(minute: .twoDigits)\(second: .twoDigits)", timeZone: .current, calendar: .current))
        let backup = backups.appending(path: "\(slotID) \(stamp).kmz")
        try original.write(to: backup, options: .withoutOverwriting)

        // MTP cannot overwrite, so the old file has to go before the new one arrives.
        do {
            try session.delete(old)
            try session.add(mission.data, named: old.name, to: folder.handle, in: storage)
            guard let written = try file(in: folder), try session.read(written) == mission.data else {
                throw ControllerError.notVerified
            }
        } catch {
            guard restore(original, named: old.name, to: folder) else { throw ControllerError.slotLeftEmpty(backup: backup) }
            throw error
        }
        return backup
    }

    private func restore(_ data: Data, named name: String, to folder: MTPSession.Object) -> Bool {
        do {
            if let file = try file(in: folder) {
                if try session.read(file) == data { return true }
                try session.delete(file)
            }
            try session.add(data, named: name, to: folder.handle, in: storage)
            return try file(in: folder).map(session.read) == data
        } catch {
            return false
        }
    }

    private func file(in folder: MTPSession.Object) throws -> MTPSession.Object? {
        try session.children(of: folder.handle, in: storage).first { $0.name.lowercased() == folder.name.lowercased() + ".kmz" }
    }
}

public enum ControllerError: Error, Equatable, LocalizedError {
    case notConnected
    case busy
    case notSharingFiles
    case unplugged
    case noMissions
    case slotGone
    case notVerified
    case slotLeftEmpty(backup: URL)
    case refused(UInt16)
    case unexpectedReply

    public var errorDescription: String? {
        switch self {
        case .notConnected: "No DJI controller is plugged in."
        case .busy: "Another app is using the controller. Quit Image Capture, Photos or Android File Transfer."
        case .notSharingFiles: "The controller is plugged in but not sharing files. On its screen, set USB to File Transfer."
        case .unplugged: "The controller was unplugged."
        case .noMissions: "DJI Fly has no saved missions on this controller. Save one with two points, then try again."
        case .slotGone: "That mission is no longer on the controller."
        case .notVerified: "The controller did not store the flight correctly. The mission it replaced is back in place."
        case .slotLeftEmpty(let backup): "The transfer failed and the old mission could not be put back. It is saved at \(backup.path(percentEncoded: false))."
        case .refused(let code): "The controller refused the request (\(String(code, radix: 16)))."
        case .unexpectedReply: "The controller sent something unexpected. Unplug it and try again."
        }
    }
}
