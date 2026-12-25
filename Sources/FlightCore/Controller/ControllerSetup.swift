import CryptoKit
import Foundation

/// What an RC 2 needs before a mission can be added to DJI Fly's own list.
///
/// Groundline can't include the two downloads, so the pilot gets them and only those exact files are copied. The pilot
/// then installs one of them and runs `command` on the controller, once for every time it is switched on.
public enum ControllerSetup {
    public struct Download: Sendable {
        /// What it is called on the controller.
        public let name: String
        public let address: URL
        let size: Int
        let sha256: String
    }

    public enum Status: Equatable, Sendable {
        case notRun, starting, ended
        case ready(since: Date)
        case failed(String)
    }

    public static let downloads = [
        Download(name: "DJI-Factory-Assistant.apk",
                 address: URL(string: "https://github.com/456erddgr/rc2-unlock-toolkit/releases/download/v7.19/DJI-Factory-Assistant.apk")!,
                 size: 8_849_471, sha256: "58b176eb1e17cacb7522914d282a69a677603ea9026993fc143c6a390211e44f"),
        Download(name: "adbd-root",
                 address: URL(string: "https://raw.githubusercontent.com/456erddgr/rc2-unlock-toolkit/5db29f5/app/assets/rc331-root-adb/adbd-root")!,
                 size: 1_497_232, sha256: "f45e7917c094e6905557057b8f2af516c658458e675c23eb00de7fe34cb6b3ab"),
    ]

    /// Short, because the pilot types it on the controller.
    public static let command = "sh /sdcard/g"
    private static let scriptName = "g", statusName = "groundline-status.txt"

    /// Finds the downloads by what is in them, because browsers rename files. Leaves out any that aren't there.
    public static func find(in folder: URL) throws -> [String: Data] {
        var found: [String: Data] = [:]
        for file in try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.fileSizeKey, .isRegularFileKey]) {
            let facts = try file.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey])
            guard facts.isRegularFile == true,
                  let download = downloads.first(where: { $0.size == facts.fileSize && found[$0.name] == nil }) else { continue }
            let data = try Data(contentsOf: file)
            if SHA256.hash(data: data).map({ String(format: "%02x", $0) }).joined() == download.sha256 { found[download.name] = data }
        }
        return found
    }

    /// Copies the downloads into the controller's Download folder and the script beside it, and reads each one back.
    public static func copy(_ files: [String: Data], over transport: any MTPTransport) throws {
        if let missing = downloads.first(where: { files[$0.name] == nil }) { throw ControllerError.downloadMissing(missing.name) }
        let session = try MTPSession(transport)
        defer { session.close() }
        guard let (storage, folder) = try session.folder(["Download"]) else { throw ControllerError.noDownloadFolder }
        // The status would be from an earlier run.
        for file in try session.children(of: folder, in: storage) where file.name == statusName { try session.delete(file) }
        for (name, data) in files.sorted(by: { $0.key < $1.key }) { try put(data, name, in: folder) }
        try put(Data(script.utf8), scriptName, in: MTPSession.root)

        func put(_ data: Data, _ name: String, in folder: UInt32) throws {
            let old = try session.children(of: folder, in: storage).filter { !$0.isFolder && $0.name == name }
            if old.count == 1, old[0].size == data.count, try session.read(old[0]) == data { return }
            for file in old { try session.delete(file) }
            try session.add(data, named: name, to: folder, in: storage)
            guard let written = try session.children(of: folder, in: storage).first(where: { $0.name == name }),
                  try session.read(written) == data else { throw ControllerError.copyDamaged(name) }
        }
    }

    /// How the last run of `command` went, from the file it leaves in Download.
    public static func status(over transport: any MTPTransport) throws -> Status {
        let session = try MTPSession(transport)
        defer { session.close() }
        guard let (storage, folder) = try session.folder(["Download"]),
              let file = try session.children(of: folder, in: storage).first(where: { $0.name == statusName }) else { return .notRun }
        let words = String(decoding: try session.read(file), as: UTF8.self).split(whereSeparator: \.isWhitespace).map(String.init)
        switch words.first {
        case "READY": return words.dropFirst().first.flatMap(Double.init).map { .ready(since: Date(timeIntervalSince1970: $0)) } ?? .notRun
        case "FAILED": return .failed(reason(words.dropFirst().first ?? ""))
        case "ENDED": return .ended
        default: return .starting
        }
    }

    private static func reason(_ code: String) -> String {
        switch code {
        case "assistant": "Run the command in 开发助手, not in another app."
        case "model": "This only works on a DJI RC 2."
        case "debugging": "Turn on USB debugging on the controller, then run the command again."
        case "download": "The file adbd-root is missing from Download on the controller, or damaged. Run groundline setup again."
        case "network": "The controller opened a network port, so access was switched off again."
        default: "The controller could not start USB access. Restart it, then run the command again."
        }
    }

    /// Runs on the controller as the assistant, which is the only app there that may replace DJI's locked USB debugging.
    /// Leaves no network port open, unlike the usual way to start `adbd-root`, because that has no password.
    static let script = """
        #!/system/bin/sh
        # Lets Groundline add missions to DJI Fly, over the USB cable only, for 30 minutes or until Camera View opens.
        D=/sdcard/Download
        R=/data/data/com.dpad.fuli/adbd-r
        say() { echo "$1" > $D/\(statusName); }
        good() { [ "$(sha256sum "$1" 2>/dev/null | cut -d' ' -f1)" = \(downloads[1].sha256) ]; }
        stop() { kill $(pidof adbd-r) 2>/dev/null; setprop ctl.start adbd; }
        fail() { say "FAILED $1"; echo "Failed: $1"; exit 1; }

        say STARTING
        [ "$(id -u)" = 1000 ] || fail assistant
        [ "$(getprop ro.product.device)" = rc331 ] || fail model
        [ -e /dev/usb-ffs/adb/ep0 ] || fail debugging
        kill $(pidof adbd-r) 2>/dev/null && sleep 1
        if ! good $R; then
          good $D/adbd-root || fail download
          rm -f $R; cp $D/adbd-root $R && chmod 700 $R && good $R || fail copy
        fi
        echo $$ > $R.run
        setprop ctl.stop adbd
        sleep 2
        setprop service.adb.tcp.port ""
        LD_LIBRARY_PATH=/apex/com.android.adbd/lib64 $R </dev/null >/dev/null 2>&1 &
        sleep 3
        [ -n "$(pidof adbd-r)" ] || { stop; fail start; }
        if ss -ltn | grep -q ':5555 '; then stop; fail network; fi
        # A later run writes its own number, so this timer leaves that one alone.
        ( sleep 1800; [ "$(cat $R.run)" = $$ ] && { stop; say ENDED; } ) </dev/null >/dev/null 2>&1 &
        say "READY $(date +%s)"
        echo "Ready. Go back to the Mac."

        """
}
