import Foundation

/// Lists third-party apps installed in /Applications and ~/Applications.
enum AppLibrary {
    static func installedApps() -> [InstalledApp] {
        let fm = FileManager.default
        let roots = [
            URL(fileURLWithPath: "/Applications", isDirectory: true),
            fm.homeDirectoryForCurrentUser.appendingPathComponent("Applications", isDirectory: true),
        ]
        let ownID = Bundle.main.bundleIdentifier

        var seen = Set<URL>()
        var apps: [InstalledApp] = []

        for root in roots {
            guard let walker = fm.enumerator(
                at: root,
                includingPropertiesForKeys: [.isDirectoryKey],
                options: [.skipsPackageDescendants, .skipsHiddenFiles]
            ) else { continue }

            for case let url as URL in walker {
                // /Applications/Foo.app and /Applications/Folder/Foo.app — no deeper.
                if walker.level > 2 { walker.skipDescendants(); continue }
                guard url.pathExtension == "app",
                      let app = InstalledApp(url: url),
                      !app.isSystem,
                      app.bundleID != ownID,
                      seen.insert(app.id).inserted
                else { continue }
                apps.append(app)
            }
        }

        return apps.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }
}
