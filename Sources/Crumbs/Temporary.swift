import Foundation

/// Temporary folders that macOS hides, plus downloads that never finished.
enum TemporaryScanner {
    /// Files left alone for this long are unlikely to still be in use.
    static let age = 3
    private static let minimumSize: Int64 = 1_000_000

    /// Made by macOS or tools, and never the only copy of anything.
    private static let disposable = [
        "CFNetworkDownload_", "node-compile-cache", "playwright-download-", "playwright_chromiumdev_profile-", "puppeteer_dev_",
        "npm-", "pip-", "phpstan", "jest_", "v8-compile-cache", "metro-", "swift-generated-sources", "TemporaryDirectory.",
    ]

    static func scan() -> [CleanupItem] {
        let open = openPaths()
        return temporary(open) + hiddenCaches(open) + unfinishedDownloads(open)
    }

    private static func temporary(_ open: Set<String>) -> [CleanupItem] {
        let cutoff = Files.daysAgo(age)
        let roots = [URL(fileURLWithPath: "/private/tmp"), Files.userTemporary].compactMap { $0 }
        return roots.flatMap(Files.children).compactMap { url in
            let name = url.lastPathComponent
            guard isCandidate(url), !isOpen(url, open) else { return nil }
            let size = LeftoverScanner.size(of: url)
            guard size >= minimumSize, let changed = Files.newestChange(url), changed < cutoff else { return nil }

            var safety = Safety.review("Crumbs can't tell what made this")
            var warning: String?
            if disposable.contains(where: { name.hasPrefix($0) }) {
                safety = .safe("A temporary file that can be made or downloaded again")
            } else if mayHoldWork(url) {
                safety = .careful("It may be the only copy of unsaved work")
                warning = "May be an autosave. Open it before you remove it"
            }
            return CleanupItem(
                id: url.standardizedFileURL, title: name, group: "Left Behind", size: size, date: changed,
                warning: warning, safety: safety
            )
        }
    }

    private static func hiddenCaches(_ open: Set<String>) -> [CleanupItem] {
        guard let root = Files.userCache else { return [] }
        let owners = OwnerIndex()
        return Files.children(root).compactMap { url in
            let name = url.lastPathComponent
            guard isCandidate(url), !isOpen(url, open) else { return nil }
            let size = LeftoverScanner.size(of: url)
            guard size >= minimumSize else { return nil }
            let owner = owners.owner(of: name)?.deletingPathExtension().lastPathComponent
            return CleanupItem(
                id: url.standardizedFileURL, title: owner ?? name, group: "Hidden Caches", size: size, date: Files.modified(url),
                detail: owner == nil ? nil : name,
                safety: .safe("A cache that's made again when it's needed")
            )
        }
    }

    private static func unfinishedDownloads(_ open: Set<String>) -> [CleanupItem] {
        Files.children(Files.home.appendingPathComponent("Downloads")).compactMap { url in
            guard ["crdownload", "download", "part", "partial", "opdownload"].contains(url.pathExtension.lowercased()),
                  !isOpen(url, open), let changed = Files.newestChange(url), changed < Files.daysAgo(1) else { return nil }
            return CleanupItem(
                id: url.standardizedFileURL, title: url.lastPathComponent, group: "Unfinished Downloads",
                size: LeftoverScanner.size(of: url), date: changed,
                safety: .review("You won't be able to resume this download")
            )
        }
    }

    /// Yours, a real file or folder, and not something macOS looks after.
    private static func isCandidate(_ url: URL) -> Bool {
        let name = url.lastPathComponent
        guard !name.hasPrefix("."), !name.lowercased().hasPrefix("com.apple."),
              let attributes = try? FileManager.default.attributesOfItem(atPath: url.path),
              (attributes[.ownerAccountID] as? NSNumber)?.uint32Value == getuid() else { return false }
        let type = attributes[.type] as? FileAttributeType
        return type == .typeRegular || type == .typeDirectory
    }

    private static func mayHoldWork(_ url: URL) -> Bool {
        let documents: Set<String> = [
            "blend", "psd", "ai", "sketch", "fig", "doc", "docx", "xls", "xlsx", "ppt", "pptx", "pages", "numbers", "key",
            "txt", "md", "rtf", "pdf", "als", "logicx", "drp", "mov", "mp4", "wav", "aif", "aiff",
        ]
        func matches(_ url: URL) -> Bool {
            let name = url.lastPathComponent.lowercased()
            return name.contains("autosave") || name.contains("recover") || name.contains("unsaved")
                || documents.contains(url.pathExtension.lowercased())
        }
        return matches(url) || Files.children(url).contains(where: matches)
    }

    // MARK: In use

    /// Everything your programs have open right now, without the "/private" prefix.
    private static func openPaths() -> Set<String> {
        let output = Shell.run("/usr/sbin/lsof", ["-w", "-n", "-P", "-u", "\(getuid())", "-F", "n"])
        return Set(output.split(separator: "\n").compactMap { line in
            line.hasPrefix("n/") ? Files.plain(String(line.dropFirst())) : nil
        })
    }

    private static func isOpen(_ url: URL, _ open: Set<String>) -> Bool {
        let path = Files.plain(url.path)
        return open.contains { $0 == path || $0.hasPrefix(path + "/") }
    }
}

/// Splits System Data into parts with a plain explanation for each.
enum SystemDataScanner {
    static func inventory() -> [StorageItem] {
        let data = "/System/Volumes/Data"
        func children(_ path: String) -> [URL] { Files.children(URL(fileURLWithPath: path)) }

        var simulators: [URL] = [], xcode: [URL] = [], language: [URL] = [], downloads: [URL] = []
        for url in children(data + "/System/Library/AssetsV2") {
            let name = url.lastPathComponent
            if name.contains("SimulatorRuntime") { simulators.append(url) }
            else if name.contains("MetalToolchain") || name.contains("DeveloperDocumentation") { xcode.append(url) }
            else if ["Siri", "Speech", "Linguistic", "TTS", "Translation", "Dictionary", "Voice"].contains(where: name.contains) { language.append(url) }
            else { downloads.append(url) }
        }

        let logNames: Set<String> = ["diagnostics", "uuidtext", "powerlog", "systemstats", "DiagnosticPipeline"]
        let databases = children("/private/var/db")
        let logs = databases.filter { logNames.contains($0.lastPathComponent) }
            + [URL(fileURLWithPath: "/private/var/log"), URL(fileURLWithPath: "/Library/Logs")]
        let separate: Set<String> = ["db", "folders", "log", "tmp", "vm"]
        let settings = databases.filter { !logNames.contains($0.lastPathComponent) }
            + children("/private/var").filter { !separate.contains($0.lastPathComponent) }
            + children(data + "/System/Library").filter { $0.lastPathComponent != "AssetsV2" }
        let shared = children("/Library").filter { !["Application Support", "Developer", "Logs"].contains($0.lastPathComponent) }
            + children("/opt").filter { $0.lastPathComponent != "homebrew" }
            + children("/Users").filter { $0.lastPathComponent != Files.home.lastPathComponent }
        let temporary = ["/private/var/folders", "/private/tmp", "/private/var/tmp"].map { URL(fileURLWithPath: $0) }

        return [
            group("Simulator systems", simulators, "iOS versions for the Simulator. Remove them in Xcode → Settings → Components"),
            group("Xcode extras", xcode, "Build tools and documentation. Manage them in Xcode → Settings → Components"),
            group("Siri and language files", language, "Downloaded by macOS for Siri, dictation and translation"),
            group("Other macOS downloads", downloads, "Files for Photos, search and other built-in features"),
            group("Sleep file", [URL(fileURLWithPath: "/private/var/vm")], "Keeps what's in memory while your Mac sleeps"),
            group("Temporary files", temporary, "Short-lived files from macOS and your apps", lock: "Clear what's safe in Temporary Files"),
            group("System logs", logs, "macOS removes old ones by itself"),
            group("Shared files", shared, "Audio plug-ins, fonts, updates and other files for every account"),
            group("macOS settings and databases", settings, "What macOS needs to remember about this Mac"),
        ].compactMap { $0 }
    }

    /// What's left after everything above, so the parts always add up.
    static func remainder(_ size: Int64) -> StorageItem {
        var item = StorageItem(id: URL(fileURLWithPath: "/"), title: "Can't be measured", category: .system, size: size)
        item.note = Files.hasFullDiskAccess
            ? "The search index, file versions and other places only macOS can open"
            : "Includes files Crumbs isn't allowed to see. Turn on Full Disk Access to see more"
        item.lock = "Only macOS can open this"
        item.locksContents = true
        item.isRemainder = true
        return item
    }

    /// "com_apple_MobileAsset_UAF_Siri_Understanding" → "Siri Understanding"
    static func title(_ url: URL) -> String {
        var name = url.lastPathComponent
        guard name.hasPrefix("com_apple_MobileAsset_") else { return name }
        name.removeFirst("com_apple_MobileAsset_".count)
        if name.hasPrefix("UAF_") { name.removeFirst(4) }
        return name.replacingOccurrences(of: "_", with: " ")
    }

    private static func group(_ title: String, _ parts: [URL], _ note: String, lock: String = "Managed by macOS") -> StorageItem? {
        guard let first = parts.first else { return nil }
        var item = StorageItem(id: first, title: title, category: .system)
        item.parts = parts
        item.note = note
        item.lock = lock
        item.locksContents = true
        return item
    }
}
