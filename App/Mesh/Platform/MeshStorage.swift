import Foundation

/// Where the mesh runtime keeps its files: `Application Support/Mesh/` (or `Mesh-Mock/` for `-mockMesh`, so a mock
/// run never touches real data). Nothing here is secret (the invite and PINs are in the Keychain), but it is private.
struct MeshStorage {
    let directory: URL

    var appStateURL: URL { directory.appendingPathComponent("app-state.json") }
    var nodeMarksURL: URL { directory.appendingPathComponent("node-marks.json") }
    var rosterURL: URL { directory.appendingPathComponent("roster.json") }

    /// One delivery queue per crew key id: a different crew never shares a queue.
    func deliveryURL(keyId: UInt32) -> URL {
        directory.appendingPathComponent("delivery-" + String(format: "%08x", keyId) + ".json")
    }

    static func standard(mock: Bool) -> MeshStorage {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return MeshStorage(directory: base.appendingPathComponent(mock ? "Mesh-Mock" : "Mesh", isDirectory: true))
    }

    /// Creates the folder with data protection "until first user authentication" and keeps it out of backups.
    func prepare() throws {
        let fm = FileManager.default
        try fm.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try fm.setAttributes([.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication], ofItemAtPath: directory.path)
        var url = directory
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try url.setResourceValues(values)
    }

    /// Deletes every file of this folder (`-mockMesh` starts clean).
    func wipe() {
        try? FileManager.default.removeItem(at: directory)
    }

    func remove(_ url: URL) {
        try? FileManager.default.removeItem(at: url)
        // A moved-aside corrupt copy belongs to the same data.
        let prefix = url.lastPathComponent + ".corrupt-"
        if let names = try? FileManager.default.contentsOfDirectory(atPath: directory.path) {
            for name in names where name.hasPrefix(prefix) {
                try? FileManager.default.removeItem(at: directory.appendingPathComponent(name))
            }
        }
    }
}
