import AppKit

/// Lys was released as Kero Remote under another bundle id. On the first launch
/// under the new id, copy the old app's settings (projects, hosts, tunnels,
/// sidebar order, window layouts) and its tunnel pid file across, so nothing
/// has to be set up again. The old app's data is left in place.
enum LysMigration {
    private static let previousIdentifiers = [
        "sh.lys.app": "sh.kero.remote",
        "sh.lys.dev": "sh.kero.dev",
    ]
    private static let doneKey = "LysMigratedFromBundleIdentifier"

    /// Runs before anything reads UserDefaults, so the copied values are the
    /// ones the app starts with.
    /// True when nothing of an earlier install was found at launch: no saved
    /// settings under this id or the previous one, and no config.toml. Only
    /// then does the welcome window open by itself.
    private(set) static var isFreshInstall = false

    static func run() {
        let defaults = UserDefaults.standard
        let current = Bundle.main.bundleIdentifier ?? ""
        let previous = previousIdentifiers[current]
        let ownEmpty = defaults.persistentDomain(forName: current)?.isEmpty ?? true
        let previousEmpty = previous.map {
            defaults.persistentDomain(forName: $0)?.isEmpty ?? true
        } ?? true
        isFreshInstall = ownEmpty && previousEmpty
            && !FileManager.default.fileExists(atPath: AppSettings.configURL.path)

        guard let previous else { return }
        guard defaults.string(forKey: doneKey) == nil else { return }

        if let old = defaults.persistentDomain(forName: previous), !old.isEmpty {
            // Values already saved under the new id win over the old ones.
            let existing = defaults.persistentDomain(forName: current) ?? [:]
            defaults.setPersistentDomain(
                old.merging(existing) { _, new in new }, forName: current)
        }
        copyTunnelPIDs(from: previous, to: current)
        defaults.set(previous, forKey: doneKey)
    }

    /// The pid file lets the app end ssh forwards a previous run left behind.
    /// While the old app runs, those forwards are its live ones: copying them
    /// would make Lys end them at startup and fight it for the ports.
    private static func copyTunnelPIDs(from previous: String, to current: String) {
        guard NSRunningApplication.runningApplications(withBundleIdentifier: previous).isEmpty
        else { return }
        let fm = FileManager.default
        guard let support = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
        else { return }
        let source = support.appendingPathComponent(previous).appendingPathComponent("tunnels.pids")
        let folder = support.appendingPathComponent(current)
        let target = folder.appendingPathComponent("tunnels.pids")
        guard fm.fileExists(atPath: source.path), !fm.fileExists(atPath: target.path) else { return }
        try? fm.createDirectory(at: folder, withIntermediateDirectories: true)
        try? fm.copyItem(at: source, to: target)
    }
}

/// App bundles this fork has shipped as. Files linked into one of them were
/// installed by Lys (or Kero Remote before it), not by upstream Kero.
enum LysBundles {
    private static let names = ["Lys.app", "Lys Debug.app", "Kero Remote.app"]

    static func owns(_ target: URL) -> Bool {
        let path = target.standardizedFileURL.path
        let own = Bundle.main.bundleURL.standardizedFileURL.path + "/Contents/Resources/"
        if path.hasPrefix(own) { return true }
        return names.contains { path.contains("/\($0)/Contents/Resources/") }
    }
}

/// The home folder the skill and agent integrations install into. A Debug
/// build honours LYS_TEST_HOME so trying the installer never touches the
/// real ~/.claude or ~/.agents.
enum LysHome {
    static var url: URL {
        #if DEBUG
        if let path = ProcessInfo.processInfo.environment["LYS_TEST_HOME"], !path.isEmpty {
            return URL(fileURLWithPath: path, isDirectory: true)
        }
        #endif
        return FileManager.default.homeDirectoryForCurrentUser
    }
}
