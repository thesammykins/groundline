import CryptoKit
import Foundation

/// DJI Fly's own list of missions. DJI Fly shows only what is in it, so a new mission has to go in here as well as onto the
/// controller. Works on an RC 2 with access turned on: see docs/RC2-SETUP.md.
///
/// No other app may open the list, so Android loads a small agent into DJI Fly, and that changes one row at a time.
public final class MissionList {
    /// What DJI Fly shows for a mission without opening it.
    public struct Entry: Sendable {
        public let id: Controller.Slot.ID
        public let name: String
        let route: [Coordinate]
        let metres: Double
        let seconds: Double

        public init(id: Controller.Slot.ID, name: String, flight: Flight) {
            self.id = id
            self.name = name.split(whereSeparator: \.isNewline).joined(separator: " ")
            route = flight.waypoints.map(\.place)
            metres = flight.check.distance
            seconds = flight.check.minutes * 60
        }
    }

    struct Statement {
        let sql: String
        let values: [String]
        var text: String { ([sql] + values).joined(separator: "\n") + "\n" }
    }

    private static let app = "dji.go.v5", database = "/data/user_de/0/dji.go.v5/databases/wp_database"
    /// The one place this may write that DJI Fly may load from.
    private static let folder = "/data/app/groundline-agent"
    private static let table = "way_point_main_table"
    private static let missions = "/storage/emulated/0/" + Controller.folder.joined(separator: "/")

    private let shell: ADBSession
    private let agent: Data
    private var isPrepared = false
    /// Whether sending ends access. The replacement `ControllerSetup` starts is the system user, and is only lent. DJI's own USB
    /// debugging is root, and stays on until the controller restarts. OpenKatmai runs the same replacement for its own apps, and
    /// that isn't ours to end. It listens on a network port, which `ControllerSetup` closes.
    public let isLent: Bool

    /// Nil while access is off. `agent` is App/Agent/agent.so.
    public init?(_ transport: any BulkTransport, agent: Data) throws {
        guard let shell = try ADBSession(transport) else { return nil }
        let answers = try shell.shell("id -u; getprop ro.product.device; getprop service.adb.tcp.port").split(separator: "\n")
        guard answers.count >= 2, ["0", "1000"].contains(answers[0]), answers[1] == "rc331" else { return nil }
        isLent = answers[0] == "1000" && answers.count == 2
        self.shell = shell
        self.agent = agent
    }

    /// Whether DJI Fly is hearing from a drone. False when it doesn't say.
    public func isDroneOn() throws -> Bool {
        try prepare()
        return try attach("").contains(" drone")
    }

    /// Changes a mission's entry, or adds one if DJI Fly has none for it. Its file and picture have to be there already: DJI Fly
    /// uploads both to the pilot's account when it sees the change. The latest `date` is first in DJI Fly's list.
    public func put(_ entry: Entry, at date: Date) throws {
        try prepare()
        if try run(Self.update(entry, at: date)) { return }
        guard try run(Self.insert(entry, at: date)) else { throw ControllerError.listChanged }
    }

    /// Clears up, and turns access off if it was lent. The controller then goes back to DJI's own USB debugging about a second later,
    /// which drops both USB connections.
    ///
    /// DJI Fly reads its list each time it shows it. But a mission that was open keeps its old flight until DJI Fly restarts, and
    /// saving it there would write that back, so changing one needs `restarting`.
    public func finish(restarting: Bool) throws {
        try shell.shell("rm -rf \(Self.folder)" + (restarting ? "; am force-stop \(Self.app); \(Self.open)" : ""))
        guard isLent else { return }
        try shell.shell("""
            setsid sh -c 'sleep 1; kill $(pidof adbd-r); echo ENDED > \(ControllerSetup.statusPath); setprop ctl.start adbd' </dev/null >/dev/null 2>&1 &
            """)
    }

    // MARK: Statements

    /// DJI Fly's own columns. An update that adds, drops or renames one makes both statements change nothing.
    private static let isAsExpected: String = {
        let columns = ["missionID", "filePath", "name", "author", "createTime", "updateTime", "coverImagePaths", "pointImagePathStr", "startPointLocation",
                       "wpCount", "elapsedTimeSec", "wpVoyage", "lastSyncTime", "deleteTime", "pointPosition"].sorted().joined(separator: ",")
        return "(SELECT group_concat(name) FROM (SELECT name FROM pragma_table_info('\(table)') ORDER BY name)) = '\(columns)'"
    }()

    /// What both statements set. DJI Fly fills in when it last uploaded a mission, so only a new one says never.
    private static func values(_ entry: Entry, at date: Date) -> KeyValuePairs<String, String> {
        [
            "filePath": "\(missions)/\(entry.id)/\(entry.id).kmz",
            "name": entry.name,
            "updateTime": String(Int(date.timeIntervalSince1970 * 1000)),
            "coverImagePaths": "\(missions)/\(Controller.pictures)/\(entry.id)/\(entry.id).jpg",
            "pointImagePathStr": "",
            "startPointLocation": entry.route.first.map { "\($0.latitude),\($0.longitude)" } ?? "",
            "wpCount": String(entry.route.count),
            "elapsedTimeSec": String(Int(entry.seconds.rounded())),
            "wpVoyage": String(Int(entry.metres.rounded())),
            "deleteTime": "-1",
            "pointPosition": "[" + entry.route.map { "{\"a\":\($0.latitude),\"b\":\($0.longitude)}" }.joined(separator: ",") + "]",
        ]
    }

    static func update(_ entry: Entry, at date: Date) -> Statement {
        let values = values(entry, at: date)
        return Statement(sql: "UPDATE \(table) SET \(values.map { "\($0.key)=?" }.joined(separator: ",")) WHERE missionID=? AND \(isAsExpected)",
                         values: values.map(\.value) + [entry.id])
    }

    /// The author is the pilot's DJI account, which only the missions already there know.
    static func insert(_ entry: Entry, at date: Date) -> Statement {
        let values = values(entry, at: date).map { ($0.key, $0.value) }
            + [("missionID", entry.id), ("createTime", String(Int(date.timeIntervalSince1970 * 1000))), ("lastSyncTime", "-1")]
        return Statement(sql: """
            INSERT INTO \(table) (\(values.map(\.0).joined(separator: ",")),author) \
            SELECT \(values.map { _ in "?" }.joined(separator: ",")),author FROM \(table) \
            WHERE length(author) > 0 AND \(isAsExpected) ORDER BY updateTime DESC LIMIT 1
            """, values: values.map(\.1))
    }

    // MARK: Running them

    private static let open = "monkey -p \(app) -c android.intent.category.LAUNCHER 1 >/dev/null 2>&1"
    /// Named by what is in it, so a file DJI Fly already has loaded is never written over.
    private var library: String { "\(Self.folder)/\(SHA256.hash(data: agent).prefix(4).map { String(format: "%02x", $0) }.joined()).so" }

    private func prepare() throws {
        guard !isPrepared else { return }
        try shell.shell("""
            mkdir -p \(Self.folder) && chmod 755 \(Self.folder) || exit 1
            [ -f \(library) ] || { echo \(agent.base64EncodedString()) | base64 -d > \(library) && chmod 644 \(library); } || exit 1
            pidof \(Self.app) >/dev/null && exit
            \(Self.open)
            tries=0
            until pidof \(Self.app) >/dev/null || [ $tries -ge 20 ]; do sleep 0.5; tries=$((tries + 1)); done
            sleep 1
            pidof \(Self.app) >/dev/null
            """)
        isPrepared = true
    }

    /// Whether the statement changed its one row.
    private func run(_ statement: Statement) throws -> Bool {
        let file = "\(Self.folder)/statement"
        try shell.shell("echo \(Data(statement.text.utf8).base64EncodedString()) | base64 -d > \(file) && chmod 644 \(file)")
        // It holds places and has to be readable by DJI Fly, so it goes as soon as it has been used.
        defer { _ = try? shell.shell("rm -f \(file)") }
        let log = try attach("|\(Self.database)|\(file)")
        if log.contains(" done") { return true }
        if log.contains(" drone") { throw ControllerError.droneOn }
        if log.contains(" failed statement") { throw ControllerError.listChanged }
        guard log.contains(" changed 0") else { throw ControllerError.commandFailed }
        return false
    }

    /// Runs the agent once and gives what it logged. DJI Fly can take 10 seconds to answer when it has just started.
    private func attach(_ options: String) throws -> String {
        let token = UUID().uuidString
        return try shell.shell("""
            am attach-agent \(Self.app) '\(library)=\(token)\(options)'
            tries=0
            until logcat -d -s GroundlineList | grep -qE '\(token) (done|unchanged)' || [ $tries -ge 100 ]; do sleep 0.3; tries=$((tries + 1)); done
            logcat -d -s GroundlineList | grep '\(token) '
            """)
    }
}
