import Foundation

/// Where Emend keeps its files: ~/Library/Application Support/Emend.
///
/// The app was called Inkwell up to 0.3.0. The first launch under the new name moves that folder (models, stats, history)
/// across, so nothing is downloaded or lost twice. The bundle identifier and Keychain items kept their old names on
/// purpose: changing them would drop the user's settings, keys and Accessibility permission.
enum AppFolder {
    /// This fork: a folder named after its bundle identifier, apart from the released Emend's
    /// (~/Library/Application Support/Emend), which it never moves or writes to.
    static let support: URL = {
        let fm = FileManager.default
        let base = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let dir = base.appendingPathComponent(AppIdentity.bundleID, isDirectory: true)
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }()

    private static let normalLaunch = Bundle.main.bundleIdentifier != nil && !CommandLine.arguments.dropFirst().contains { $0.hasPrefix("--") }

    /// An update installs the new version over the old one and keeps the old file name, so someone who updates from
    /// Inkwell would still see "Inkwell" in Applications. This renames the app to Emend.app and starts it again from
    /// there. Returns true when the app is about to restart, so the caller should stop setting up.
    static func adoptNewName() -> Bool {
        let fm = FileManager.default
        let here = Bundle.main.bundleURL
        guard normalLaunch, here.lastPathComponent == "Inkwell.app" else { return false }
        let there = here.deletingLastPathComponent().appendingPathComponent("Emend.app")
        guard !fm.fileExists(atPath: there.path), (try? fm.moveItem(at: here, to: there)) != nil else { return false }
        let open = Process()
        open.executableURL = URL(fileURLWithPath: "/usr/bin/open")
        open.arguments = ["-n", there.path]
        // Keep a redirected home folder (used when testing this) for the restarted copy.
        if let home = ProcessInfo.processInfo.environment["CFFIXED_USER_HOME"] { open.arguments! += ["--env", "CFFIXED_USER_HOME=\(home)"] }
        guard (try? open.run()) != nil else { return false }
        return true
    }
}
