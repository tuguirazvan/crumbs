import Foundation

/// Finds files an app leaves behind outside its bundle.
///
/// Rules, in order of trust:
///  1. Bundle identifier matches (com.foo.bar, com.foo.bar.plist, group.com.foo.bar…) → high
///  2. Exact app-name matches ("Google Chrome" folder in Application Support)     → high
///     …unless the name is short or generic                                         → low
///  3. Executable-name matches when it differs from the app name                    → low
///  4. Developer Team ID prefix (shared group containers, e.g. Microsoft Office)    → low
///
/// High-confidence items are pre-checked; low ones are shown but left unchecked.
enum LeftoverScanner {

    private struct Location {
        let path: String          // relative to ~ unless `system`
        let kind: LeftoverKind
        var system = false
        /// Also match "AppName-…" / "AppName_…" (crash reports, logs).
        var namePrefixes = false
    }

    private static let locations: [Location] = [
        // User library
        .init(path: "Library/Application Support", kind: .support),
        .init(path: "Library/Application Scripts", kind: .support),
        .init(path: "Library/Containers", kind: .containers),
        .init(path: "Library/Group Containers", kind: .containers),
        .init(path: "Library/Preferences", kind: .preferences),
        .init(path: "Library/Preferences/ByHost", kind: .preferences),
        .init(path: "Library/Caches", kind: .caches),
        .init(path: "Library/HTTPStorages", kind: .web),
        .init(path: "Library/WebKit", kind: .web),
        .init(path: "Library/Cookies", kind: .web),
        .init(path: "Library/Saved Application State", kind: .state),
        .init(path: "Library/Logs", kind: .logs),
        .init(path: "Library/Logs/DiagnosticReports", kind: .logs, namePrefixes: true),
        .init(path: "Library/LaunchAgents", kind: .launch),
        // System library (usually needs an admin password to remove)
        .init(path: "/Library/Application Support", kind: .support, system: true),
        .init(path: "/Library/Preferences", kind: .preferences, system: true),
        .init(path: "/Library/Caches", kind: .caches, system: true),
        .init(path: "/Library/Logs", kind: .logs, system: true),
        .init(path: "/Library/LaunchAgents", kind: .launch, system: true),
        .init(path: "/Library/LaunchDaemons", kind: .launch, system: true),
        .init(path: "/Library/PrivilegedHelperTools", kind: .launch, system: true),
    ]

    /// Names too common to trust on their own.
    static let genericNames: Set<String> = [
        "app", "apps", "helper", "update", "updater", "updates", "data", "cache", "caches",
        "logs", "log", "settings", "config", "default", "plugins", "plugin", "resources",
        "shared", "common", "backup", "backups", "temp", "tmp", "electron", "launcher",
        "notes", "music", "photos", "mail", "calendar", "messages", "news", "books", "maps",
        "preview", "contacts", "files", "documents", "downloads", "studio", "code", "player",
    ]

    static func scan(_ app: InstalledApp) -> [Leftover] {
        let fm = FileManager.default
        let home = fm.homeDirectoryForCurrentUser

        var results: [Leftover] = []
        var seen = Set<String>()

        // The app bundle itself.
        results.append(Leftover(
            id: app.url, kind: .app, confidence: .high,
            size: size(of: app.url), requiresAdmin: Files.needsAdmin(app.url), note: nil
        ))
        seen.insert(app.url.path)

        let bundleID = app.bundleID?.lowercased()
        let strongNames = variants(of: [app.name] + app.bundleNames)
        let weakNames = variants(of: [app.executableName].compactMap { $0 }).subtracting(strongNames)
        let team = Signature.read(app.url).team?.lowercased()
        // Installed apps whose ID starts with this one's, like Chrome Canary next to Chrome.
        let siblings = AppLibrary.installedApps().filter { other in
            guard let b = bundleID, let o = other.bundleID?.lowercased() else { return false }
            return other.id != app.id && o.hasPrefix(b + ".")
        }

        for location in locations {
            let dir = location.system
                ? URL(fileURLWithPath: location.path, isDirectory: true)
                : home.appendingPathComponent(location.path, isDirectory: true)

            guard let entries = try? fm.contentsOfDirectory(
                at: dir, includingPropertiesForKeys: nil, options: []
            ) else { continue }

            for entry in entries {
                guard var hit = match(
                    entry.lastPathComponent,
                    bundleID: bundleID,
                    strongNames: strongNames,
                    weakNames: weakNames,
                    team: team,
                    namePrefixes: location.namePrefixes
                ) else { continue }

                let lowerName = entry.lastPathComponent.lowercased()
                if let sibling = siblings.first(where: { lowerName.contains($0.bundleID!.lowercased()) }) {
                    hit = (.low, "Belongs to \(sibling.name), which is still installed")
                }

                let url = entry.standardizedFileURL
                guard seen.insert(url.path).inserted else { continue }

                results.append(Leftover(
                    id: url,
                    kind: location.kind,
                    confidence: hit.0,
                    size: size(of: url),
                    requiresAdmin: Files.needsAdmin(url),
                    note: hit.1
                ))
            }
        }

        return results
    }

    // MARK: - Matching

    private static func variants(of names: [String]) -> Set<String> {
        var out = Set<String>()
        for raw in names {
            let n = raw.lowercased().trimmingCharacters(in: .whitespaces)
            guard n.count >= 3 else { continue }
            out.insert(n)
            out.insert(n.replacingOccurrences(of: " ", with: ""))
        }
        return out
    }

    private static func match(
        _ rawName: String,
        bundleID: String?,
        strongNames: Set<String>,
        weakNames: Set<String>,
        team: String?,
        namePrefixes: Bool
    ) -> (Confidence, String?)? {
        let n = rawName.lowercased()
        let stem = (n as NSString).deletingPathExtension

        // 1. Bundle identifier
        if let b = bundleID,
           n == b || stem == b
            || n.hasPrefix(b + ".")          // com.foo.bar.plist, com.foo.bar.savedState, com.foo.bar.helper
            || n.hasSuffix("." + b)          // group.com.foo.bar, TEAMID.com.foo.bar
            || n.contains("." + b + ".") {
            return (.high, nil)
        }

        // 2. App name
        for name in strongNames {
            if stem == name || n == name
                || (namePrefixes && (n.hasPrefix(name + "-") || n.hasPrefix(name + "_"))) {
                if name.count < 4 || genericNames.contains(name) {
                    return (.low, "Matched only by a common name")
                }
                return (.high, nil)
            }
        }

        // 3. Executable name
        for name in weakNames where stem == name || n == name {
            return (.low, "Matched by executable name")
        }

        // 4. Same developer
        if let t = team, n.hasPrefix(t + ".") {
            return (.low, "Shared by apps from the same developer")
        }

        return nil
    }

    // MARK: - Helpers

    static func size(of url: URL) -> Int64 {
        let fm = FileManager.default
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: url.path, isDirectory: &isDir) else { return 0 }

        let key: URLResourceKey = .totalFileAllocatedSizeKey
        guard isDir.boolValue else {
            return Int64((try? url.resourceValues(forKeys: [key]))?.totalFileAllocatedSize ?? 0)
        }

        var total: Int64 = 0
        let walker = fm.enumerator(
            at: url, includingPropertiesForKeys: [key], options: [],
            errorHandler: { _, _ in true }   // skip unreadable bits, keep going
        )
        while let file = walker?.nextObject() as? URL {
            total += Int64((try? file.resourceValues(forKeys: [key]))?.totalFileAllocatedSize ?? 0)
        }
        return total
    }
}
