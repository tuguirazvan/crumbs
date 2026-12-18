import AppKit
import Foundation
import Observation

@MainActor
@Observable
final class Store {
    var apps: [InstalledApp] = []
    var selection: SidebarItem? = .overview
    var search = ""

    var leftovers: [Leftover] = []
    var checked: Set<URL> = []

    var isLoadingApps = false
    var isScanning = false
    var isRemoving = false

    var sort = AppSort.name
    var appSizes: [URL: Int64] = [:]

    var tools: [Tool: ToolState] = [:]
    /// Kept here so the pile remembers itself while you're on another screen, and closes up when you come back.
    @ObservationIgnored let crumbs = CrumbPhysics()
    var storage: StorageReport?
    var isMeasuring = false
    /// Where you are inside Storage. Empty means the overview.
    var browse: [BrowsePlace] = []
    var browseItems: [StorageItem] = []
    var browseChecked: Set<URL> = []
    var isBrowsing = false

    var largeMinimum: Int64 = 100_000_000
    /// Days since last use. 0 means any time.
    var largeAge = 0

    /// Shown after a removal.
    var banner: String?
    /// What the last removal couldn't move, and why.
    var failures: [Remover.Failure] = []

    // MARK: Derived

    var filteredApps: [InstalledApp] {
        let q = search.trimmingCharacters(in: .whitespaces)
        let matches = q.isEmpty ? apps : apps.filter {
            $0.name.localizedCaseInsensitiveContains(q)
                || ($0.bundleID?.localizedCaseInsensitiveContains(q) ?? false)
        }
        switch sort {
        case .name: return matches
        case .lastOpened: return matches.sorted { ($0.lastOpened ?? .distantPast) < ($1.lastOpened ?? .distantPast) }
        case .size: return matches.sorted { (appSizes[$0.id] ?? 0) > (appSizes[$1.id] ?? 0) }
        }
    }

    var selectedApp: InstalledApp? {
        guard case .app(let id) = selection else { return nil }
        return apps.first { $0.id == id }
    }

    var checkedItems: [Leftover] { leftovers.filter { checked.contains($0.id) } }
    var checkedSize: Int64 { checkedItems.reduce(0) { $0 + $1.size } }
    /// Ticked items a reset would clear: everything but the app itself and its background helpers.
    var resettable: [Leftover] { checkedItems.filter { $0.kind != .app && $0.kind != .launch } }
    var totalSize: Int64 { leftovers.reduce(0) { $0 + $1.size } }

    // MARK: Actions

    func loadApps() async {
        isLoadingApps = true
        let list = await Task.detached(priority: .userInitiated) {
            AppLibrary.installedApps()
        }.value
        apps = list
        isLoadingApps = false
        if sort == .size { await measureApps() }
    }

    func measureApps() async {
        for url in apps.map(\.id) where appSizes[url] == nil {
            appSizes[url] = await Task.detached(priority: .utility) { LeftoverScanner.size(of: url) }.value
        }
    }

    func scanSelection() async {
        leftovers = []
        checked = []
        guard let app = selectedApp else { isScanning = false; return }

        isScanning = true
        let found = await Task.detached(priority: .userInitiated) {
            LeftoverScanner.scan(app)
        }.value

        // Selection may have changed while we were scanning.
        guard selection == .app(app.id) else { return }
        leftovers = found
        checked = Set(found.filter { $0.confidence == .high }.map(\.id))
        isScanning = false
    }

    /// Apps dropped onto the window (e.g. from Downloads or a disk image).
    func add(_ urls: [URL]) -> Bool {
        let dropped = urls.compactMap { InstalledApp(url: $0) }
        guard let first = dropped.first else { return false }
        for app in dropped where !apps.contains(where: { $0.id == app.id }) {
            apps.append(app)
        }
        apps.sort { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        selection = .app(first.id)
        return true
    }

    func toggle(_ item: Leftover, _ on: Bool) {
        if on { checked.insert(item.id) } else { checked.remove(item.id) }
    }

    func setAll(_ on: Bool) {
        checked = on ? Set(leftovers.map(\.id)) : []
    }

    func removeChecked() async {
        await remove(checkedItems)
    }

    /// Clears the app's settings and data but keeps the app.
    func resetApp() async {
        await remove(resettable)
    }

    private func remove(_ items: [Leftover]) async {
        guard let app = selectedApp, !items.isEmpty, !isRemoving else { return }
        isRemoving = true
        defer { isRemoving = false }

        // Quit the app first so it can't rewrite its files on the way out.
        let running = app.runningInstances
        if !running.isEmpty {
            running.forEach { $0.terminate() }
            for _ in 0..<40 where running.contains(where: { !$0.isTerminated }) {
                try? await Task.sleep(for: .milliseconds(150))
            }
            // It may be asking about unsaved work, so don't pull files out from under it.
            if running.contains(where: { !$0.isTerminated }) {
                failures = []
                banner = "\(app.name) is still open, so nothing was removed. Quit it and try again."
                return
            }
        }

        let outcome = Remover.trash(items.map(\.url))
        let trashed = Set(outcome.trashed)
        report(outcome, size: items.filter { trashed.contains($0.url) }.reduce(0) { $0 + $1.size })

        if trashed.contains(app.url) {
            apps.removeAll { $0.id == app.id }
            if selection == .app(app.id) {
                selection = nil
                leftovers = []
                checked = []
            }
        } else {
            leftovers.removeAll { trashed.contains($0.url) }
            checked.subtract(trashed)
        }
        noteRemoved(Dictionary(items.filter { trashed.contains($0.url) }.map { ($0.url, $0.size) }) { a, _ in a })
        // What counts as a leftover has changed.
        tools[.leftovers] = nil
    }

    private func report(_ outcome: Remover.Outcome, size: Int64) {
        let count = outcome.trashed.count
        var message = count == 0 ? "Nothing was removed."
            : "Moved \(count) item\(count == 1 ? "" : "s") (\(Format.bytes(size))) to the Trash."
        if !outcome.failed.isEmpty, count > 0 { message += " \(outcome.failed.count) couldn't be removed." }
        failures = outcome.failed
        banner = message
    }

    // MARK: Tools

    func visibleItems(_ tool: Tool) -> [CleanupItem] {
        let items = tools[tool]?.items ?? []
        guard tool == .large else { return items }
        let cutoff = Files.daysAgo(largeAge)
        return items.filter { $0.size >= largeMinimum && (largeAge == 0 || ($0.date ?? .distantPast) < cutoff) }
    }

    /// Only what's on screen can be removed, even if a filter hid something that was ticked.
    func checkedItems(_ tool: Tool) -> [CleanupItem] {
        let checked = tools[tool]?.checked ?? []
        return visibleItems(tool).filter { checked.contains($0.id) }
    }

    func scan(_ tool: Tool) async {
        guard tools[tool]?.isScanning != true else { return }
        tools[tool] = ToolState(isScanning: true)
        let found = await Task.detached(priority: .userInitiated) {
            tool.scan().sorted { $0.size > $1.size }
        }.value
        tools[tool] = ToolState(items: found)
    }

    /// Runs every tool that hasn't run yet, for the overview.
    func scanEverything(again: Bool = false) async {
        await withTaskGroup(of: Void.self) { group in
            for tool in Tool.allCases where again || tools[tool] == nil {
                group.addTask { await self.scan(tool) }
            }
        }
    }

    func set(_ ids: [URL], in tool: Tool, _ on: Bool) {
        if on { tools[tool]?.checked.formUnion(ids) } else { tools[tool]?.checked.subtract(ids) }
    }

    func removeChecked(in tool: Tool) async {
        let items = checkedItems(tool)
        guard !items.isEmpty, !isRemoving else { return }
        isRemoving = true
        defer { isRemoving = false }

        let outcome = Remover.trash(items.map(\.url))
        let trashed = Set(outcome.trashed)
        let done = items.filter { trashed.contains($0.url) }
        await Task.detached {
            for item in done {
                switch item.followup {
                case .none: break
                case .forgetSimulator(let udid): Shell.run("/usr/bin/xcrun", ["simctl", "delete", udid])
                case .stopAgent(let label): Shell.run("/bin/launchctl", ["bootout", "gui/\(getuid())/\(label)"])
                }
            }
        }.value
        report(outcome, size: done.reduce(0) { $0 + $1.size })
        noteRemoved(Dictionary(done.map { ($0.url, $0.size) }) { a, _ in a })
    }

    /// Keeps every screen in step after something went to the Trash.
    private func noteRemoved(_ removed: [URL: Int64]) {
        storage?.moveToTrash(removed)
        for tool in tools.keys {
            tools[tool]?.items.removeAll { removed[$0.id] != nil }
            tools[tool]?.checked.subtract(removed.keys)
        }
        browseItems.removeAll { removed[$0.id] != nil }
        browseChecked.subtract(removed.keys)
    }

    // MARK: Storage

    func measureStorage() async {
        guard !isMeasuring else { return }
        isMeasuring = true
        defer { isMeasuring = false }
        storage = nil
        browse = []
        storage = await Task.detached(priority: .userInitiated) { StorageScanner.scan() }.value
    }

    func openCategory(_ category: StorageCategory) {
        browse = [BrowsePlace(title: category.rawValue, category: category)]
        Task { await loadBrowse() }
    }

    func openFolder(_ item: StorageItem) {
        browse.append(BrowsePlace(title: item.title, folder: item))
        Task { await loadBrowse() }
    }

    func browseBack() {
        _ = browse.popLast()
        Task { await loadBrowse() }
    }

    private func loadBrowse() async {
        browseItems = []
        browseChecked = []
        isBrowsing = false
        guard let place = browse.last else { return }
        if let category = place.category {
            browseItems = storage?.items(in: category) ?? []
        } else if let folder = place.folder {
            isBrowsing = true
            let found = await Task.detached(priority: .userInitiated) { StorageScanner.contents(of: folder) }.value
            // You may have moved on while it was measuring.
            guard browse.last == place else { return }
            browseItems = found
            isBrowsing = false
        }
    }

    func removeBrowsed() async {
        let items = browseItems.filter { browseChecked.contains($0.id) && $0.lock == nil }
        guard !items.isEmpty, !isRemoving else { return }
        isRemoving = true
        defer { isRemoving = false }
        let outcome = Remover.trash(items.map(\.url))
        let trashed = Set(outcome.trashed)
        let done = items.filter { trashed.contains($0.url) }
        report(outcome, size: done.reduce(0) { $0 + $1.size })
        noteRemoved(Dictionary(done.map { ($0.url, $0.size) }) { a, _ in a })
    }

    /// The one thing in Crumbs that can't be undone. Finder does it, and may ask again.
    func emptyTrash() async {
        guard !isRemoving else { return }
        isRemoving = true
        defer { isRemoving = false }
        let script = "with timeout of 3600 seconds\ntell application \"Finder\" to empty trash\nend timeout\nreturn \"done\""
        let result = await Task.detached { Shell.run("/usr/bin/osascript", ["-e", script]) }.value
        failures = []
        banner = result.hasPrefix("done") ? "Emptied the Trash."
            : "The Trash wasn't emptied. Check that Crumbs may control Finder in Privacy & Security → Automation."
        await measureStorage()
    }
}

enum SidebarItem: Hashable {
    case overview
    case storage
    case tool(Tool)
    case app(URL)
}

enum AppSort: String, CaseIterable {
    case name = "Name"
    case lastOpened = "Least Recently Opened"
    case size = "Size"
}

struct BrowsePlace: Hashable {
    let title: String
    var category: StorageCategory?
    var folder: StorageItem?
}

struct ToolState {
    var items: [CleanupItem] = []
    /// Nothing starts ticked in the tools.
    var checked: Set<URL> = []
    var isScanning = false
}
