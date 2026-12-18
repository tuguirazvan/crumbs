import Darwin
import Foundation
import os

/// Where disk space goes. Every measured item belongs to exactly one category.
enum StorageCategory: String, CaseIterable, Identifiable {
    case apps = "Apps"
    case appData = "App Data"
    case caches = "Caches & Logs"
    case developer = "Developer"
    case downloads = "Downloads"
    case folders = "Other Folders"
    case personal = "Documents & Media"
    case trash = "Trash"
    case system = "System Data"

    var id: Self { self }

    var summary: String {
        switch self {
        case .apps: "The apps themselves, without their data."
        case .appData: "What apps keep in your Library: accounts, databases, settings and downloads."
        case .caches: "Temporary files that apps recreate when they need them."
        case .developer: "Xcode, simulators, Homebrew and package managers."
        case .downloads: "Everything in your Downloads folder."
        case .folders: "Other folders in your home folder, including hidden ones."
        case .personal: "Documents, Desktop, Pictures, Movies, Music and iCloud Drive."
        case .trash: "Still takes up space until you empty it."
        case .system: "What macOS keeps outside your own files. Most of it looks after itself."
        }
    }

    /// The cleanup tool that goes with this category.
    var tool: Tool? {
        switch self {
        case .caches: .caches
        case .developer: .developer
        case .appData: .leftovers
        case .downloads: .installers
        case .system: .temporary
        default: nil
        }
    }
}

struct StorageItem: Identifiable, Hashable {
    let id: URL
    var url: URL { id }
    var title: String
    let category: StorageCategory
    var size: Int64 = 0
    /// The installed app this belongs to.
    var owner: URL?
    /// Why it can't be removed here. Nil means it can.
    var lock: String?
    /// Whether everything inside is locked too.
    var locksContents = false
    var warning: String?
    /// What it is, for things with names that don't explain themselves.
    var note: String?
    /// Set when one row stands for several folders.
    var parts: [URL] = []
    /// The part of System Data nothing else accounts for.
    var isRemainder = false

    var canOpen: Bool { !isRemainder && (!parts.isEmpty || isOpenable) }
    private var isOpenable: Bool { Files.isFolder(url) && url.pathExtension != "app" && !isLibraryPackage }
    var isLibraryPackage: Bool { ["photoslibrary", "musiclibrary", "tvlibrary", "library"].contains(url.pathExtension) }
}

struct AppUsage: Identifiable {
    let id: URL
    let name: String
    var app: Int64 = 0
    var data: Int64 = 0
    var cache: Int64 = 0
    var total: Int64 { app + data + cache }
}

struct StorageReport {
    var total: Int64 = 0
    /// What macOS would make available, as System Settings shows it.
    var available: Int64 = 0
    var macOS: Int64 = 0
    var items: [StorageItem] = []
    var canReadTrash = true

    var measured: Int64 { items.reduce(0) { $0 + ($1.category == .system ? 0 : $1.size) } }
    var used: Int64 { total - available }
    /// Whatever is left: system files, logs, other users, and anything Crumbs isn't allowed to see.
    var systemData: Int64 { max(0, used - macOS - measured) }

    func items(in category: StorageCategory) -> [StorageItem] {
        var found = items.filter { $0.category == category && $0.size > 0 }.sorted { $0.size > $1.size }
        if category == .system {
            let rest = systemData - found.reduce(0) { $0 + $1.size }
            if rest > 0 { found.append(SystemDataScanner.remainder(rest)) }
        }
        return found
    }

    func size(of category: StorageCategory) -> Int64 {
        category == .system ? systemData : items.reduce(0) { $0 + ($1.category == category ? $1.size : 0) }
    }

    /// Each app with its data and cache added together.
    var byApp: [AppUsage] {
        var usage: [URL: AppUsage] = [:]
        for item in items {
            guard let owner = item.owner else { continue }
            var entry = usage[owner] ?? AppUsage(id: owner, name: owner.deletingPathExtension().lastPathComponent)
            switch item.category {
            case .apps: entry.app += item.size
            case .caches: entry.cache += item.size
            default: entry.data += item.size
            }
            usage[owner] = entry
        }
        return usage.values.sorted { $0.total > $1.total }
    }

    /// Keeps the numbers right after a removal without measuring the whole disk again.
    mutating func moveToTrash(_ removed: [URL: Int64]) {
        for (url, size) in removed {
            guard let index = items.firstIndex(where: { item in
                (item.parts.isEmpty ? [item.url] : item.parts).contains { part in
                    let (path, root) = (Files.plain(url.path), Files.plain(part.path))
                    return path == root || path.hasPrefix(root + "/")
                }
            }),
                  items[index].category != .trash else { continue }
            items[index].size = max(0, items[index].size - size)
            let trashed = Files.home.appendingPathComponent(".Trash/" + url.lastPathComponent)
            items.append(StorageItem(id: trashed, title: url.lastPathComponent, category: .trash, size: size, lock: "In the Trash"))
        }
    }
}

/// Measures space used on disk. Counts hard-linked files once across everything it measures.
final class DiskSizer: Sendable {
    private let seen = OSAllocatedUnfairLock(initialState: Set<UInt64>())

    func size(of url: URL) -> Int64 {
        guard let path = strdup(url.path) else { return 0 }
        defer { free(path) }
        var paths: [UnsafeMutablePointer<CChar>?] = [path, nil]
        // Stay on this disk and don't follow symlinks.
        guard let walk = fts_open(&paths, FTS_PHYSICAL | FTS_NOCHDIR | FTS_XDEV, nil) else { return 0 }
        defer { fts_close(walk) }

        var total: Int64 = 0
        while let entry = fts_read(walk) {
            let kind = Int32(entry.pointee.fts_info)
            guard kind == FTS_F || kind == FTS_D || kind == FTS_SL || kind == FTS_DEFAULT,
                  let info = entry.pointee.fts_statp?.pointee else { continue }
            if kind == FTS_F, info.st_nlink > 1 {
                let inode = UInt64(info.st_ino)
                if !seen.withLock({ $0.insert(inode).inserted }) { continue }
            }
            total += Int64(info.st_blocks) * 512
        }
        return total
    }

    func measure(_ items: [StorageItem]) -> [StorageItem] {
        let sizes = OSAllocatedUnfairLock(initialState: [Int: Int64]())
        DispatchQueue.concurrentPerform(iterations: items.count) { index in
            let item = items[index]
            let size = (item.parts.isEmpty ? [item.url] : item.parts).reduce(0) { $0 + self.size(of: $1) }
            sizes.withLock { $0[index] = size }
        }
        let result = sizes.withLock { $0 }
        return items.enumerated().map { index, item in
            var item = item
            item.size = result[index] ?? 0
            return item
        }
    }
}

/// Matches names in the Library to installed apps.
struct OwnerIndex {
    private let byID: [(id: String, url: URL)]
    private var byName: [String: URL] = [:]

    init(_ apps: [InstalledApp] = AppLibrary.installedApps()) {
        // Longest first, so "com.google.chrome.canary" wins over "com.google.chrome".
        byID = apps.compactMap { app in app.bundleID.map { ($0.lowercased(), app.url) } }
            .sorted { $0.id.count > $1.id.count }
        for app in apps {
            for name in [app.name] + app.bundleNames { byName[name.lowercased()] = app.url }
        }
    }

    func owner(of fileName: String) -> URL? {
        let name = fileName.lowercased()
        if let app = byName[name] { return app }
        return byID.first { name == $0.id || name.hasPrefix($0.id + ".") || name.hasSuffix("." + $0.id) || name.contains("." + $0.id + ".") }?.url
    }
}

enum StorageScanner {
    private static let developerFolders: Set<String> = [
        ".npm", ".nvm", ".local", ".colima", ".docker", ".ddev", ".cargo", ".rustup", ".gradle", ".m2", ".bun",
        ".pnpm-store", ".yarn", ".rbenv", ".pyenv", ".gem", ".cocoapods", ".android", ".swiftpm", "go",
    ]
    private static let personalFolders: Set<String> = ["Documents", "Desktop", "Pictures", "Movies", "Music"]

    static func scan() -> StorageReport {
        var report = StorageReport()
        let keys: Set<URLResourceKey> = [
            .volumeTotalCapacityKey, .volumeAvailableCapacityKey, .volumeAvailableCapacityForImportantUsageKey,
        ]
        if let values = try? URL(fileURLWithPath: "/").resourceValues(forKeys: keys) {
            report.total = Int64(values.volumeTotalCapacity ?? 0)
            report.available = max(values.volumeAvailableCapacityForImportantUsage ?? 0, Int64(values.volumeAvailableCapacity ?? 0))
        }
        report.macOS = systemVolumes()
        report.canReadTrash = (try? FileManager.default.contentsOfDirectory(atPath: Files.home.path + "/.Trash")) != nil
        report.items = DiskSizer().measure(inventory() + SystemDataScanner.inventory())
        return report
    }

    /// Everything inside a folder, measured. Locks carry over from the folder.
    static func contents(of folder: StorageItem) -> [StorageItem] {
        let inUse = StartupScanner.referencedPaths()
        // "/private/tmp" would standardize to "/tmp", a symlink, so groups keep their paths as they are.
        let urls = folder.parts.count > 1 ? folder.parts : Files.children(folder.parts.first ?? folder.url).map(\.standardizedFileURL)
        let items = urls.map { url -> StorageItem in
            var item = StorageItem(id: url, title: SystemDataScanner.title(url), category: folder.category, owner: folder.owner)
            if folder.locksContents {
                item.lock = folder.lock
                item.locksContents = true
            } else {
                protect(&item)
            }
            let path = url.path
            if item.lock == nil, inUse.contains(where: { $0 == path || $0.hasPrefix(path + "/") }) {
                item.warning = "One of your startup items runs from here"
            }
            return item
        }
        return DiskSizer().measure(items).filter { $0.size > 0 }.sorted { $0.size > $1.size }
    }

    private static func protect(_ item: inout StorageItem) {
        if item.isLibraryPackage {
            item.lock = "Manage this in its own app"
        } else if item.url.lastPathComponent.hasPrefix(".") {
            item.lock = "Hidden file, usually needed by what's around it"
            item.locksContents = true
        } else if !Remover.isSafe(item.url) {
            item.lock = "Open it to choose what to remove"
        }
    }

    private static func inventory() -> [StorageItem] {
        let owners = OwnerIndex()
        let home = Files.home
        var items: [StorageItem] = []

        func add(_ url: URL, _ category: StorageCategory, owner: URL? = nil, lock: String? = nil) {
            var item = StorageItem(id: url.standardizedFileURL, title: url.lastPathComponent, category: category, owner: owner)
            if let lock {
                item.lock = lock
                item.locksContents = true
            } else {
                protect(&item)
            }
            items.append(item)
        }

        // Apps, including ones grouped in a subfolder.
        for root in [URL(fileURLWithPath: "/Applications"), home.appendingPathComponent("Applications")] {
            for url in Files.children(root) {
                let nested = url.pathExtension == "app" ? [] : Files.children(url)
                for app in nested.contains(where: { $0.pathExtension == "app" }) ? nested : [url] {
                    let known = app.pathExtension == "app" && InstalledApp(url: app).map { !$0.isSystem } == true
                    add(app, .apps, owner: known ? app.standardizedFileURL : nil,
                        lock: known ? "Uninstall it from its page" : "Remove this in Finder")
                }
            }
        }

        func addAppData(_ url: URL) {
            let name = url.lastPathComponent
            let owner = owners.owner(of: name)
            add(url, .appData, owner: owner,
                lock: owner != nil ? "Manage it from the app's page"
                    : name.hasPrefix("com.apple.") ? "Managed by macOS" : "Crumbs can't tell which app uses this")
        }
        func addCaches(_ folder: URL) {
            for url in Files.children(folder) {
                add(url, .caches, owner: owners.owner(of: url.lastPathComponent), lock: "Clear it in Caches")
            }
        }

        let library = home.appendingPathComponent("Library")
        for url in Files.children(library) {
            switch url.lastPathComponent {
            case "Caches", "Logs": addCaches(url)
            case "Developer", "pnpm", "Python": Files.children(url).forEach { add($0, .developer, lock: "Clear it in Developer") }
            case "Mobile Documents", "CloudStorage":
                Files.children(url).forEach { add($0, .personal, lock: "Synced, so removing it here would remove it everywhere") }
            case "Application Support", "Containers", "Group Containers", "HTTPStorages", "WebKit": Files.children(url).forEach(addAppData)
            default: add(url, .appData, lock: "Managed by macOS")
            }
        }

        for url in Files.children(home) {
            let name = url.lastPathComponent
            switch name {
            case "Library", "Applications": continue
            case "Downloads": Files.children(url).forEach { add($0, .downloads) }
            case ".Trash": Files.children(url).forEach { add($0, .trash, lock: "In the Trash") }
            case ".cache": addCaches(url)
            case ".npm":
                for child in Files.children(url) {
                    let isCache = child.lastPathComponent == "_cacache"
                    add(child, isCache ? .caches : .developer, lock: isCache ? "Clear it in Caches" : "Managed by npm")
                }
            case _ where personalFolders.contains(name): Files.children(url).forEach { add($0, .personal) }
            case _ where developerFolders.contains(name): add(url, .developer, lock: "Managed by your developer tools")
            case _ where name.hasPrefix("."): add(url, .folders, lock: "Hidden settings folder. Change it only if you know what it's for")
            default: add(url, .folders)
            }
        }

        // Shared by every user on this Mac.
        let shared = URL(fileURLWithPath: "/Library")
        Files.children(shared.appendingPathComponent("Application Support")).forEach(addAppData)
        Files.children(shared.appendingPathComponent("Developer")).forEach { add($0, .developer, lock: "Managed by Xcode") }
        for path in ["/opt/homebrew", "/usr/local"] where Files.isFolder(URL(fileURLWithPath: path)) {
            add(URL(fileURLWithPath: path), .developer, lock: path == "/usr/local" ? "Managed by your developer tools" : "Managed by Homebrew")
        }
        return items
    }

    /// Space taken by macOS itself: the system, recovery, startup and swap volumes.
    private static func systemVolumes() -> Int64 {
        let output = Shell.run("/usr/sbin/diskutil", ["apfs", "list", "-plist"])
        guard let plist = try? PropertyListSerialization.propertyList(from: Data(output.utf8), format: nil) as? [String: Any],
              let containers = plist["Containers"] as? [[String: Any]] else { return 0 }
        for container in containers {
            let volumes = container["Volumes"] as? [[String: Any]] ?? []
            let roles = volumes.flatMap { $0["Roles"] as? [String] ?? [] }
            guard roles.contains("System"), roles.contains("Data") else { continue }
            return volumes.reduce(0) { sum, volume in
                let isData = (volume["Roles"] as? [String] ?? []).contains("Data")
                return isData ? sum : sum + ((volume["CapacityInUse"] as? NSNumber)?.int64Value ?? 0)
            }
        }
        return 0
    }
}

// MARK: - Caches tool

enum CacheScanner {
    static func scan() -> [CleanupItem] {
        let owners = OwnerIndex()
        let sizer = DiskSizer()
        let library = Files.home.appendingPathComponent("Library")
        let open = Set(NSWorkspaceRunning.appPaths())
        let known = Dictionary(uniqueKeysWithValues: DeveloperScanner.caches.map {
            (Files.home.appendingPathComponent($0.path).path, $0)
        })

        var urls = Files.children(library.appendingPathComponent("Caches")).map { ($0, "Caches") }
        urls += Files.children(Files.home.appendingPathComponent(".cache")).map { ($0, "Caches") }
        urls += [(Files.home.appendingPathComponent(".npm/_cacache"), "Caches")]
        urls += Files.children(library.appendingPathComponent("Logs")).map { ($0, "Logs") }

        return urls.compactMap { url, group in
            let name = url.lastPathComponent
            // macOS looks after its own.
            guard !name.hasPrefix("."), !name.lowercased().hasPrefix("com.apple."),
                  !["GeoServices", "CloudKit", "FamilyCircle", "PassKit", "DiagnosticReports", "CoreSimulator"].contains(name),
                  Files.exists(url) else { return nil }
            let size = sizer.size(of: url)
            guard size >= 1_000_000 else { return nil }

            let owner = owners.owner(of: name)
            let appName = owner?.deletingPathExtension().lastPathComponent
            let tool = known[url.path]
            let isOpen = owner.map { open.contains($0.path) } ?? false
            let safety: Safety = isOpen ? .review("Quit the app first, then it's safe")
                : tool?.warning.map { .review($0) }
                ?? (group == "Logs" ? .safe("Old activity records") : owner != nil || tool != nil ? .safe("Made again when it's needed")
                    : .review("Crumbs can't tell what uses this"))
            return CleanupItem(
                id: url.standardizedFileURL, title: appName ?? tool?.title ?? name,
                group: group == "Logs" ? "Logs" : owner != nil ? "App Caches" : tool != nil ? "Developer Caches" : "Other Caches",
                size: size, date: Files.modified(url),
                detail: (url.path as NSString).abbreviatingWithTildeInPath,
                warning: owner.flatMap { open.contains($0.path) ? "\(appName ?? "The app") is open. Quit it first" : nil } ?? tool?.warning,
                safety: safety
            )
        }
    }
}
