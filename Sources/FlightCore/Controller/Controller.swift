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
        /// A transfer was cut off here, so the mission is only in the backup until one finishes.
        public let isUnfinished: Bool
    }

    public enum Step: Sendable { case backingUp, copying, checking }

    private static let folder = ["Android", "data", "dji.go.v5", "files", "waypoint"]

    private let session: MTPSession
    private let backups: URL
    private let storage: UInt32
    private let waypointFolder: UInt32

    /// `backups` receives every file before it is replaced.
    public init(_ transport: any MTPTransport, backups: URL) throws {
        self.backups = backups
        session = try MTPSession(transport)
        guard let found = try session.folder(Self.folder) else {
            session.close()
            throw ControllerError.noMissions
        }
        (storage, waypointFolder) = found
    }

    deinit { session.close() }

    /// Saved missions, newest first, after any that a transfer was cut off in.
    public func slots() throws -> [Slot] {
        try session.children(of: waypointFolder, in: storage).filter { $0.isFolder && UUID(uuidString: $0.name) != nil }
            .compactMap { folder in
                guard let saved = try saved(in: folder) else { return nil }
                return Slot(id: folder.name, saved: saved.file?.modified, waypoints: saved.mission.waypointCount,
                            drone: saved.mission.drone, isUnfinished: saved.backup != nil)
            }
            .sorted { ($0.isUnfinished ? .distantFuture : $0.saved ?? .distantPast) > ($1.isUnfinished ? .distantFuture : $1.saved ?? .distantPast) }
    }

    /// Replaces a saved mission with a flight. Backs the old file up first, reads the new one
    /// back to compare, and puts the old one back if anything goes wrong. Returns the backup.
    ///
    /// Pulling the cable can leave the mission's folder empty. Replacing it again finishes the job.
    @discardableResult
    public func replace(_ slotID: Slot.ID, with flight: Flight, onStep: (Step) -> Void = { _ in }) throws -> URL {
        guard let folder = try session.children(of: waypointFolder, in: storage).first(where: { $0.isFolder && $0.name == slotID }),
              let old = try saved(in: folder) else { throw ControllerError.slotGone }
        // Address the file to the drone DJI Fly made the placeholder for.
        let mission = try MissionFile(flight, for: old.mission.drone)

        onStep(.backingUp)
        let backup = try old.backup ?? backUp(old.mission.data, of: slotID)
        let note = unfinishedNote(slotID)
        try Data(backup.lastPathComponent.utf8).write(to: note, options: .atomic)

        // MTP cannot overwrite, so the old file has to go before the new one arrives.
        let name = old.file?.name ?? "\(slotID).kmz"
        do {
            onStep(.copying)
            if let file = old.file { try session.delete(file) }
            try session.add(mission.data, named: name, to: folder.handle, in: storage)
            onStep(.checking)
            guard let written = try file(in: folder), try session.read(written) == mission.data else {
                throw ControllerError.notVerified
            }
        } catch {
            guard restore(old.mission.data, named: name, to: folder) else { throw ControllerError.slotLeftEmpty(backup: backup) }
            try? FileManager.default.removeItem(at: note)
            throw error
        }
        try? FileManager.default.removeItem(at: note)
        return backup
    }

    private struct Saved {
        let file: MTPSession.Object?
        let mission: MissionFile
        /// Where the mission was read from, when a cut-off transfer left it only there.
        let backup: URL?
    }

    /// The mission in a folder. A cut-off transfer leaves no file or part of one, and then this
    /// is the backup it noted down before it started.
    private func saved(in folder: MTPSession.Object) throws -> Saved? {
        let file = try file(in: folder)
        if let data = try file.map(session.read), let mission = try? MissionFile(reading: data) {
            return Saved(file: file, mission: mission, backup: nil)
        }
        guard let name = try? String(contentsOf: unfinishedNote(folder.name), encoding: .utf8) else { return nil }
        let backup = backups.appending(path: name)
        guard let mission = try? MissionFile(reading: try Data(contentsOf: backup)) else { return nil }
        return Saved(file: file, mission: mission, backup: backup)
    }

    /// Names the backup of a mission whose transfer has started and not finished.
    private func unfinishedNote(_ slotID: Slot.ID) -> URL { backups.appending(path: "\(slotID).unfinished") }

    private func backUp(_ original: Data, of slotID: Slot.ID) throws -> URL {
        try FileManager.default.createDirectory(at: backups, withIntermediateDirectories: true)
        let stamp = Date.now.formatted(.verbatim("\(year: .defaultDigits)\(month: .twoDigits)\(day: .twoDigits)-\(hour: .twoDigits(clock: .twentyFourHour, hourCycle: .zeroBased))\(minute: .twoDigits)\(second: .twoDigits)", timeZone: .current, calendar: .current))
        var backup = backups.appending(path: "\(slotID) \(stamp).kmz"), copy = 1
        while FileManager.default.fileExists(atPath: backup.path(percentEncoded: false)) {  // Sent twice in one second.
            copy += 1
            backup = backups.appending(path: "\(slotID) \(stamp) \(copy).kmz")
        }
        try original.write(to: backup, options: .withoutOverwriting)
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
    case downloadMissing(String)
    case noDownloadFolder
    case copyDamaged(String)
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
        case .downloadMissing(let name): "\(name) isn’t in that folder, or isn’t the exact file Groundline expects."
        case .noDownloadFolder: "The controller has no Download folder in its own storage."
        case .copyDamaged(let name): "\(name) did not copy correctly. Try again."
        case .refused(let code): "The controller refused the request (\(String(code, radix: 16)))."
        case .unexpectedReply: "The controller sent something unexpected. Unplug it and try again."
        }
    }
}
