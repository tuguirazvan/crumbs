import Foundation

/// The cleanup tools listed above the apps in the sidebar.
enum Tool: String, CaseIterable, Identifiable {
    case caches = "Caches"
    case temporary = "Temporary Files"
    case leftovers = "Leftovers"
    case developer = "Developer"
    case large = "Large & Old Files"
    case installers = "Installers"
    case startup = "Startup Items"

    var id: Self { self }

    var symbol: String {
        switch self {
        case .caches: "square.3.layers.3d"
        case .temporary: "clock"
        case .leftovers: "circle.dotted"
        case .developer: "chevron.left.forwardslash.chevron.right"
        case .large: "doc"
        case .installers: "shippingbox"
        case .startup: "power"
        }
    }

    var summary: String {
        switch self {
        case .caches: "Temporary files that apps and tools recreate. Apps may open slower the first time."
        case .temporary: "Hidden files that apps left behind. Anything in use right now isn't listed."
        case .leftovers: "Files whose app no longer seems to be installed. These are guesses, so check each one."
        case .developer: "Build files and downloads that your tools can recreate, plus old simulators."
        case .large: "The biggest files in your home folder. Filter by size and by when you last used them."
        case .installers: "Installers in Downloads and on your Desktop."
        case .startup: "Background items that start on their own. Removing one stops it from starting again."
        }
    }

    var emptyTitle: String {
        switch self {
        case .caches: "No caches to clear"
        case .temporary: "No temporary files to clear"
        case .leftovers: "No leftovers found"
        case .developer: "No developer files to clear"
        case .large: "No files match these filters"
        case .installers: "No installers found"
        case .startup: "No startup items found"
        }
    }

    func scan() -> [CleanupItem] {
        switch self {
        case .caches: CacheScanner.scan()
        case .temporary: TemporaryScanner.scan()
        case .leftovers: OrphanScanner.scan()
        case .developer: DeveloperScanner.scan()
        case .large: LargeFileScanner.scan()
        case .installers: InstallerScanner.scan()
        case .startup: StartupScanner.scan()
        }
    }
}

struct CleanupItem: Identifiable, Hashable {
    /// Extra work once the file is in the Trash.
    enum Followup: Hashable {
        case none
        case forgetSimulator(udid: String)
        case stopAgent(label: String)
    }

    let id: URL
    var url: URL { id }
    let title: String
    let group: String
    let size: Int64
    /// Shown as "Last used …" or "Changed …".
    var date: Date?
    var dateLabel = "Changed"
    var detail: String?
    /// Something worth knowing before removing it. Shown in orange.
    var warning: String?
    var followup: Followup = .none
    var safety = Safety.review("Crumbs isn't sure about this one")

    var requiresAdmin: Bool { Files.needsAdmin(url) }
}

/// A suggestion, with the reason behind it. Crumbs never ticks anything because of it.
enum Safety: Hashable {
    case safe(String)
    case review(String)
    case careful(String)

    var title: String {
        switch self {
        case .safe: "Safe"
        case .review: "Check first"
        case .careful: "Be careful"
        }
    }

    var reason: String {
        switch self {
        case .safe(let reason), .review(let reason), .careful(let reason): reason
        }
    }

    var isSafe: Bool { if case .safe = self { true } else { false } }
}

// MARK: - Leftovers of apps that are gone

enum OrphanScanner {
    private static let folders: [(String, String)] = [
        ("Library/Application Support", "Application Support"),
        ("Library/Application Scripts", "Application Scripts"),
        ("Library/Containers", "Containers"),
        ("Library/Group Containers", "Containers"),
        ("Library/Preferences", "Preferences"),
        ("Library/Preferences/ByHost", "Preferences"),
        ("Library/Caches", "Caches"),
        ("Library/HTTPStorages", "Web Data"),
        ("Library/WebKit", "Web Data"),
        ("Library/Saved Application State", "Saved State"),
        ("Library/Logs", "Logs"),
        ("/Library/Application Support", "Shared by All Users"),
        ("/Library/Preferences", "Shared by All Users"),
        ("/Library/Caches", "Shared by All Users"),
        ("/Library/Logs", "Shared by All Users"),
    ]

    /// Command-line tools, shared SDKs and Apple services that never have an app of their own.
    private static let neverOrphans = [
        "com.vercel.", "com.bugsnag.", "com.crashlytics.", "com.plausiblelabs.", "com.google.sdks",
        "com.google.gmp.", "com.firebase.", "com.launchdarkly.", "com.segment.", "com.telemetrydeck.", "com.breakpad.",
        "com.github.", "is.workflow.", "org.swift.", "org.python.", "org.cups.", "sh.brew.", "homebrew.mxcl.",
    ]

    static func scan() -> [CleanupItem] {
        let inventory = Inventory.build()
        var items: [CleanupItem] = []
        var orphanIDs = Set<String>()

        for (path, group) in folders {
            for url in Files.children(folder(path)) {
                let name = url.lastPathComponent
                guard let id = identifier(in: name, teams: inventory.teamIDs), !inventory.owns(id) else { continue }
                orphanIDs.insert(id.lowercased())
                items.append(item(url, title: name, group: group, vendor: inventory.hasVendor(of: id)))
            }
        }

        // "Blender" counts as a leftover only if "org.blenderfoundation.blender" was one too.
        let orphanNames = Set(orphanIDs.compactMap { id -> String? in
            let parts = id.split(separator: ".")
            guard parts.count == 3, let last = parts.last, last.count >= 4,
                  !LeftoverScanner.genericNames.contains(String(last)) else { return nil }
            return String(last)
        }).subtracting(inventory.names)

        for (path, group) in folders where path.hasSuffix("Application Support") || path.hasSuffix("Caches") || path.hasSuffix("Logs") {
            for url in Files.children(folder(path)) where orphanNames.contains(url.lastPathComponent.lowercased()) {
                items.append(item(url, title: url.lastPathComponent, group: group, vendor: false))
            }
        }
        return items
    }

    private static func folder(_ path: String) -> URL {
        path.hasPrefix("/") ? URL(fileURLWithPath: path) : Files.home.appendingPathComponent(path)
    }

    private static func item(_ url: URL, title: String, group: String, vendor: Bool) -> CleanupItem {
        let changed = Files.modified(url)
        var warning: String?
        if vendor {
            warning = "You have another app from this developer, which may use it"
        } else if let changed, changed > Files.daysAgo(14) {
            warning = "Changed recently, so something may still use it"
        }
        return CleanupItem(
            id: url.standardizedFileURL, title: title, group: group,
            size: LeftoverScanner.size(of: url), date: changed, warning: warning,
            safety: warning.map { .careful($0) } ?? .review("Its app looks gone, but that's a guess")
        )
    }

    /// Pulls "com.vendor.app" out of a file name. Returns nil for anything that doesn't clearly look like one.
    static func identifier(in fileName: String, teams: Set<String>) -> String? {
        var name = fileName
        for ext in [".plist", ".savedState", ".binarycookies", ".log", ".lockfile"] where name.hasSuffix(ext) {
            name.removeLast(ext.count)
        }
        if name.lowercased().hasPrefix("group.") { name.removeFirst(6) }

        // "TEAMID1234.com.vendor.app"
        var parts = name.split(separator: ".", omittingEmptySubsequences: false).map(String.init)
        if let first = parts.first, first.count == 10, first == first.uppercased() {
            if teams.contains(first.lowercased()) { return nil }
            parts.removeFirst()
        }
        // ByHost preferences end in a machine ID.
        if let last = parts.last, UUID(uuidString: last) != nil { parts.removeLast() }

        guard parts.count >= 3, !parts.contains(""),
              let top = parts.first, (2...4).contains(top.count),
              top.allSatisfy({ $0.isASCII && $0.isLowercase }) else { return nil }

        let id = parts.joined(separator: ".")
        let lower = id.lowercased()
        if lower.hasPrefix("com.apple.") || lower.contains(".com.apple.") { return nil }
        if neverOrphans.contains(where: { lower.hasPrefix($0) }) { return nil }
        return id
    }
}

// MARK: - Developer files

enum DeveloperScanner {
    static let caches: [(path: String, title: String, warning: String?)] = [
        (".npm/_cacache", "npm cache", nil),
        ("Library/pnpm/store", "pnpm store", nil),
        ("Library/Caches/Yarn", "Yarn cache", nil),
        (".bun/install/cache", "Bun cache", nil),
        ("Library/Caches/Homebrew", "Homebrew downloads", nil),
        (".cache/uv", "uv cache", "Tools started with uvx, such as MCP servers, will need a restart"),
        ("Library/Caches/pip", "pip cache", nil),
        ("Library/Caches/CocoaPods", "CocoaPods cache", nil),
        ("Library/Caches/org.swift.swiftpm", "Swift package cache", nil),
        ("Library/Caches/go-build", "Go build cache", nil),
        (".gradle/caches", "Gradle cache", nil),
        (".cargo/registry/cache", "Cargo downloads", nil),
        ("Library/Caches/ms-playwright", "Playwright browsers", "Run “npx playwright install” to get them back"),
        (".cache/puppeteer", "Puppeteer browsers", "Run “npx puppeteer browsers install” to get them back"),
    ]

    /// Projects and simulators untouched for this long count as forgotten.
    private static let projectAge = 60
    private static let simulatorAge = 90

    static func scan() -> [CleanupItem] {
        xcode() + simulators() + packageCaches() + nodeModules()
    }

    private static func xcode() -> [CleanupItem] {
        let root = Files.home.appendingPathComponent("Library/Developer/Xcode")
        let builds = Files.children(root.appendingPathComponent("DerivedData")).filter(Files.isFolder).map { url in
            // "MyApp-abcdefghijklmnopqrstuvwxyzab" → "MyApp"
            let name = url.lastPathComponent
            let title = name.range(of: "-[a-z]{28}$", options: .regularExpression).map { String(name[..<$0.lowerBound]) } ?? name
            return CleanupItem(
                id: url, title: title, group: "Xcode Build Data",
                size: LeftoverScanner.size(of: url), date: Files.modified(url),
                safety: .safe("Xcode makes this again the next time you build")
            )
        }
        let support = Files.children(root.appendingPathComponent("iOS DeviceSupport")).filter(Files.isFolder).map { url in
            CleanupItem(
                id: url, title: url.lastPathComponent, group: "iOS Device Support",
                size: LeftoverScanner.size(of: url), date: Files.modified(url),
                detail: "Xcode copies this again when you connect the device",
                safety: .safe("Xcode copies this again when you connect the device")
            )
        }
        return builds + support
    }

    private static func simulators() -> [CleanupItem] {
        struct Device: Decodable {
            let udid: String
            let name: String
            let state: String
            let dataPath: String
            let isAvailable: Bool?
            let lastUsedAt: String?
        }
        struct List: Decodable { let devices: [String: [Device]] }

        // simctl only exists with full Xcode. Without it, xcrun could ask to install tools.
        guard FileManager.default.fileExists(atPath: Files.home.path + "/Library/Developer/CoreSimulator/Devices"),
              let list = try? JSONDecoder().decode(
                List.self, from: Data(Shell.run("/usr/bin/xcrun", ["simctl", "list", "devices", "-j"]).utf8)
              ) else { return [] }

        // A device also reads as unavailable while its iOS version is installed but not loaded,
        // so only believe it when that version really is gone.
        let installed = Shell.run("/usr/bin/xcrun", ["simctl", "runtime", "list", "-j"])
        var items: [CleanupItem] = []
        for (runtime, devices) in list.devices {
            let runtimeGone = installed.hasPrefix("{") && !installed.contains("\"\(runtime)\"")
            for device in devices where device.state == "Shutdown" {
                let used = device.lastUsedAt.flatMap { ISO8601DateFormatter().date(from: $0) }
                let unavailable = device.isAvailable == false && runtimeGone
                let old = used.map { $0 < Files.daysAgo(simulatorAge) } ?? false
                guard unavailable || old else { continue }
                let folder = URL(fileURLWithPath: device.dataPath).deletingLastPathComponent()
                guard folder.lastPathComponent == device.udid, Files.isFolder(folder) else { continue }
                let system = runtime.components(separatedBy: "SimRuntime.").last?
                    .replacingOccurrences(of: "-", with: ".")
                    .replacingOccurrences(of: "OS.", with: "OS ") ?? ""
                items.append(CleanupItem(
                    id: folder, title: "\(device.name) (\(system))", group: "Old Simulators",
                    size: LeftoverScanner.size(of: folder), date: used, dateLabel: "Last used",
                    detail: unavailable ? "Its iOS version is no longer installed" : nil,
                    warning: "Apps and data inside this simulator go too",
                    followup: .forgetSimulator(udid: device.udid),
                    safety: .careful("Apps and data inside this simulator go too")
                ))
            }
        }
        return items
    }

    private static func packageCaches() -> [CleanupItem] {
        caches.compactMap { cache in
            let url = Files.home.appendingPathComponent(cache.path)
            guard Files.isFolder(url) else { return nil }
            let size = LeftoverScanner.size(of: url)
            guard size > 1_000_000 else { return nil }
            return CleanupItem(
                id: url, title: cache.title, group: "Package Caches", size: size,
                detail: "~/" + cache.path, warning: cache.warning,
                safety: cache.warning.map { .review($0) } ?? .safe("Downloaded again when it's needed")
            )
        }
    }

    // MARK: node_modules

    private static func nodeModules() -> [CleanupItem] {
        var items: [CleanupItem] = []
        let inUse = StartupScanner.referencedPaths()
        let cutoff = Files.daysAgo(projectAge)

        func visit(_ folder: URL, depth: Int, insideIdleProject: Bool) {
            guard depth <= 7 else { return }
            let children = Files.children(folder)
            let names = Set(children.map(\.lastPathComponent))
            var idle = insideIdleProject

            // Judge a repo as a whole, so one quiet package in a busy monorepo isn't listed.
            if depth > 0, !idle, names.contains("package.json") || names.contains(".git") {
                let path = folder.path
                if inUse.contains(where: { $0 == path || $0.hasPrefix(path + "/") || path.hasPrefix($0 + "/") }) { return }
                guard isIdle(folder, since: cutoff) else { return }
                idle = true
            }

            for child in children {
                let name = child.lastPathComponent
                if name.hasPrefix(".") || (depth == 0 && name == "Library") { continue }
                guard let values = try? child.resourceValues(forKeys: [.isDirectoryKey, .isPackageKey]),
                      values.isDirectory == true, values.isPackage != true else { continue }
                if name == "node_modules" {
                    guard idle, names.contains("package.json") else { continue }
                    items.append(CleanupItem(
                        id: child, title: folder.lastPathComponent, group: "Forgotten node_modules",
                        size: LeftoverScanner.size(of: child), date: Files.modified(folder),
                        detail: (folder.path as NSString).abbreviatingWithTildeInPath,
                        safety: .safe("Reinstall it from package.json when you need the project again")
                    ))
                } else {
                    visit(child, depth: depth + 1, insideIdleProject: idle)
                }
            }
        }
        visit(Files.home, depth: 0, insideIdleProject: false)
        return items
    }

    /// True if none of the project's own files changed since the date. Gives up, and says no, on huge folders.
    private static func isIdle(_ project: URL, since cutoff: Date) -> Bool {
        let keys: [URLResourceKey] = [.contentModificationDateKey]
        guard let walker = FileManager.default.enumerator(at: project, includingPropertiesForKeys: keys) else { return false }
        var count = 0
        while let url = walker.nextObject() as? URL {
            count += 1
            if count > 50_000 { return false }
            let name = url.lastPathComponent
            if name == ".DS_Store" { continue }
            if name == "node_modules" { walker.skipDescendants(); continue }
            if let date = Files.modified(url), date > cutoff { return false }
        }
        return true
    }
}

// MARK: - Large and old files

enum LargeFileScanner {
    /// The smallest size the filter offers.
    static let minimumSize: Int64 = 50_000_000

    static func scan() -> [CleanupItem] {
        let keys: [URLResourceKey] = [
            .isDirectoryKey, .isRegularFileKey, .totalFileAllocatedSizeKey,
            .contentModificationDateKey, .addedToDirectoryDateKey,
        ]
        guard let walker = FileManager.default.enumerator(
            at: Files.home, includingPropertiesForKeys: keys,
            options: [.skipsHiddenFiles, .skipsPackageDescendants], errorHandler: { _, _ in true }
        ) else { return [] }

        var items: [CleanupItem] = []
        while let url = walker.nextObject() as? URL {
            guard let values = try? url.resourceValues(forKeys: Set(keys)) else { continue }
            if values.isDirectory == true {
                let name = url.lastPathComponent
                if name == "node_modules" || (walker.level == 1 && (name == "Library" || name == "Applications")) {
                    walker.skipDescendants()
                }
                continue
            }
            // Space used on this Mac, so files that only live in iCloud don't count.
            guard values.isRegularFile == true,
                  let size = values.totalFileAllocatedSize, Int64(size) >= minimumSize else { continue }
            // Being added, changed or opened all count as use.
            let dates = [values.contentModificationDate, values.addedToDirectoryDate, Files.lastOpened(url)].compactMap { $0 }
            items.append(CleanupItem(
                id: url, title: url.lastPathComponent, group: kind(of: url), size: Int64(size),
                date: dates.max(), dateLabel: "Last used",
                detail: (url.deletingLastPathComponent().path as NSString).abbreviatingWithTildeInPath,
                safety: .careful("This is your own file, and it may be the only copy")
            ))
        }
        return items
    }

    private static func kind(of url: URL) -> String {
        switch url.pathExtension.lowercased() {
        case "mov", "mp4", "m4v", "mkv", "avi", "webm", "braw", "mxf": "Video"
        case "wav", "aif", "aiff", "mp3", "flac", "m4a", "aac": "Audio"
        case "zip", "dmg", "pkg", "iso", "rar", "7z", "gz", "tar", "xz", "xip": "Archives & Disk Images"
        case "psd", "ai", "sketch", "fig", "png", "jpg", "jpeg", "tif", "tiff", "heic", "raw", "dng", "blend": "Images & Design"
        default: "Other"
        }
    }
}

// MARK: - Installers

enum InstallerScanner {
    static func scan() -> [CleanupItem] {
        let installed = AppLibrary.installedApps().map { squash($0.name) }.filter { $0.count >= 4 }
        var items: [CleanupItem] = []

        for root in ["Downloads", "Desktop"] {
            let top = Files.children(Files.home.appendingPathComponent(root))
            let nested = top.filter { Files.isFolder($0) && $0.pathExtension.isEmpty }.flatMap(Files.children)
            for url in top + nested {
                let ext = url.pathExtension.lowercased()
                var group = "Disk Images & Packages"
                var detail: String?
                var safety = Safety.review("You may not be able to download it again")

                switch ext {
                case "dmg", "pkg", "mpkg", "xip":
                    let name = squash(url.deletingPathExtension().lastPathComponent)
                    if installed.contains(where: { name.hasPrefix($0) }) {
                        detail = "Its app looks installed already"
                        safety = .safe("Its app looks installed already")
                    }
                case "zip":
                    group = "Zip Files"
                    if Files.isFolder(url.deletingPathExtension()) {
                        detail = "There's an unzipped folder with the same name next to it"
                    } else if holdsApp(url) {
                        detail = "Contains an app"
                    } else { continue }
                default: continue
                }
                items.append(CleanupItem(
                    id: url, title: url.lastPathComponent, group: group,
                    size: LeftoverScanner.size(of: url), date: Files.modified(url), dateLabel: "From", detail: detail, safety: safety
                ))
            }
        }
        return items
    }

    /// "Ableton Live 12 Trial" and "ableton_live_trial" → comparable letters only.
    private static func squash(_ name: String) -> String {
        name.lowercased().filter(\.isLetter)
    }

    private static func holdsApp(_ zip: URL) -> Bool {
        Shell.run("/usr/bin/zipinfo", ["-1", zip.path])
            .split(separator: "\n").prefix(200)
            .contains { $0.contains(".app/Contents/") || $0.hasSuffix(".pkg") || $0.hasSuffix(".dmg") }
    }
}

// MARK: - Startup items

enum StartupScanner {
    private static let folders = [
        (Files.home.path + "/Library/LaunchAgents", "Starts When You Log In"),
        ("/Library/LaunchAgents", "Starts for Every User"),
        ("/Library/LaunchDaemons", "Starts with the Mac"),
    ]

    static func scan() -> [CleanupItem] {
        let running = runningLabels()
        var items: [CleanupItem] = []
        for (folder, group) in folders {
            for url in Files.children(URL(fileURLWithPath: folder)) where url.pathExtension == "plist" {
                let job = read(url)
                let label = job["Label"] as? String ?? url.deletingPathExtension().lastPathComponent
                let program = job["Program"] as? String ?? (job["ProgramArguments"] as? [String])?.first
                let isDaemon = folder.hasSuffix("LaunchDaemons")

                var parts: [String] = []
                if running.contains(label) { parts.append("Running now") }
                if let owner = owner(label: label, program: program, job: job) { parts.append(owner) }

                var warning: String?
                var safety = Safety.careful("Whatever it runs will stop working in the background")
                if let program, isMissing(program) {
                    safety = .safe("The program it starts is gone")
                    warning = "The program it starts is gone, so it does nothing"
                } else if let directory = job["WorkingDirectory"] as? String, isMissing(directory) {
                    safety = .safe("The folder it runs in is gone")
                    warning = "The folder it runs in is gone, so it can't start properly"
                } else if isDaemon {
                    warning = "Keeps running until you restart your Mac"
                }
                items.append(CleanupItem(
                    id: url, title: label, group: group, size: LeftoverScanner.size(of: url),
                    date: Files.modified(url), dateLabel: "Added",
                    detail: parts.isEmpty ? program : parts.joined(separator: " · "),
                    warning: warning,
                    followup: isDaemon ? .none : .stopAgent(label: label),
                    safety: safety
                ))
            }
        }
        return items
    }

    /// Absolute paths mentioned by your startup items, so their projects aren't called forgotten.
    static func referencedPaths() -> [String] {
        var paths: [String] = []
        for (folder, _) in folders {
            for url in Files.children(URL(fileURLWithPath: folder)) where url.pathExtension == "plist" {
                let job = read(url)
                let values = [job["WorkingDirectory"] as? String].compactMap { $0 } + (job["ProgramArguments"] as? [String] ?? [])
                paths += values.filter { $0.hasPrefix(Files.home.path + "/") }
            }
        }
        return paths
    }

    private static func read(_ url: URL) -> [String: Any] {
        guard let data = try? Data(contentsOf: url) else { return [:] }
        return (try? PropertyListSerialization.propertyList(from: data, format: nil)) as? [String: Any] ?? [:]
    }

    private static func owner(label: String, program: String?, job: [String: Any]) -> String? {
        if let program, let app = program.split(separator: "/").first(where: { $0.hasSuffix(".app") }) {
            return "Added by " + app.dropLast(4)
        }
        if label.hasPrefix("sh.brew.") || label.hasPrefix("homebrew.mxcl.") { return "Added by Homebrew" }
        if let folder = job["WorkingDirectory"] as? String {
            return "Runs in " + (folder as NSString).abbreviatingWithTildeInPath
        }
        return nil
    }

    /// True only if we can see the folder and the program isn't in it.
    private static func isMissing(_ program: String) -> Bool {
        guard program.hasPrefix("/"), !program.hasPrefix("/Volumes/") else { return false }
        let fm = FileManager.default
        if fm.fileExists(atPath: program) { return false }
        var parent = URL(fileURLWithPath: program).deletingLastPathComponent()
        while !fm.fileExists(atPath: parent.path), parent.path != "/" { parent.deleteLastPathComponent() }
        return fm.isReadableFile(atPath: parent.path) && fm.isExecutableFile(atPath: parent.path)
    }

    private static func runningLabels() -> Set<String> {
        // "PID  Status  Label". The PID is "-" when it isn't running.
        Set(Shell.run("/bin/launchctl", ["list"]).split(separator: "\n").compactMap { line in
            let columns = line.split(separator: "\t")
            guard columns.count == 3, Int(columns[0]) != nil else { return nil }
            return String(columns[2])
        })
    }
}
