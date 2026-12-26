import Foundation

/// Groundline Link, the app on an RC 2 that lets Groundline in. Its source is in Link, and docs/RC2-ROOT.md says how it works.
public enum LinkApp {
    static let package = "au.sammykins.groundline.link"
    /// What it is called in the controller's Download folder.
    public static let fileName = "GroundlineLink.apk"

    /// Lets Link change Android's own USB debugging setting, which holds when USB changes, and puts its tile in the panel. Only
    /// the first time, so a tile the pilot takes out stays out.
    static let pairing = """
        pm path \(package) >/dev/null 2>&1 || exit 0
        dumpsys package \(package) | grep -q 'WRITE_SECURE_SETTINGS: granted=true' && exit 0
        pm grant \(package) android.permission.WRITE_SECURE_SETTINGS && cmd statusbar add-tile \(package)/.LinkTile
        exit 0
        """
}

extension Controller {
    /// Whether Groundline Link has been opened on this controller. Android makes its folder then, and removes it with the app.
    public func hasLink() throws -> Bool { try session.folder(["Android", "data", LinkApp.package]) != nil }

    /// Copies Groundline Link into Download, where the pilot can install it, and reads it back.
    public func copyLink(_ app: Data) throws {
        guard let (storage, folder) = try session.folder(["Download"]) else { throw ControllerError.noDownloadFolder }
        try session.put(app, named: LinkApp.fileName, in: folder, storage)
    }
}
