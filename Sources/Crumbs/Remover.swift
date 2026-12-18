import AppKit
import Foundation

/// Moves files to the Trash. Never deletes outright, so everything can be put back.
@MainActor
enum Remover {
    struct Failure: Identifiable, Hashable {
        var id: URL { url }
        let url: URL
        let reason: String
    }

    struct Outcome {
        var trashed: [URL] = []
        var failed: [Failure] = []
    }

    private enum FinderResult { case ok, cancelled, notAllowed, failed }

    static func trash(_ urls: [URL]) -> Outcome {
        var outcome = Outcome()
        var ordinary: [URL] = []
        var containers: [URL] = []

        for url in urls {
            guard isSafe(url) else {
                outcome.failed.append(Failure(url: url, reason: "Crumbs never removes this folder."))
                continue
            }
            do {
                try FileManager.default.trashItem(at: url, resultingItemURL: nil)
                outcome.trashed.append(url)
            } catch {
                if !Files.exists(url) { outcome.trashed.append(url) }   // already gone
                else if isContainer(url) { containers.append(url) }
                else { ordinary.append(url) }
            }
        }

        // Finder can ask for the admin password. Try everything together first, so it asks once,
        // then one by one so a single blocked file can't hold up the rest.
        var result = FinderResult.ok
        if !ordinary.isEmpty { result = finderDelete(ordinary) }
        var remaining = ordinary.filter(Files.exists)
        if ordinary.count == 1 { remaining = [] }

        for url in remaining + containers {
            if result == .cancelled || result == .notAllowed { break }
            result = finderDelete([url])
        }

        for url in ordinary + containers {
            if Files.exists(url) {
                outcome.failed.append(Failure(url: url, reason: reason(for: url, result)))
            } else {
                outcome.trashed.append(url)
            }
        }
        return outcome
    }

    private static func reason(for url: URL, _ result: FinderResult) -> String {
        switch result {
        case .cancelled: return "You cancelled the password prompt."
        case .notAllowed: return "Allow Crumbs to control Finder in Privacy & Security → Automation."
        case .ok, .failed:
            if isContainer(url) {
                return Files.hasFullDiskAccess
                    ? "macOS protects this folder. It's safe to leave."
                    : "macOS protects this folder. Turning on Full Disk Access may help."
            }
            return "You don't have permission to remove it."
        }
    }

    private static func isContainer(_ url: URL) -> Bool {
        ["Containers", "Group Containers"].contains(url.deletingLastPathComponent().lastPathComponent)
    }

    /// Last line of defence: never touch a top-level or shared folder itself.
    nonisolated static func isSafe(_ url: URL) -> Bool {
        let path = url.standardizedFileURL.path
        let home = Files.home.path
        if path.hasPrefix("/System/") || path == home || home.hasPrefix(path + "/") { return false }
        // Hidden system folders: only what's inside your own temporary and cache folders.
        let hidden = Files.plain(path)
        if hidden == "/var" || hidden.hasPrefix("/var/") {
            return [Files.userTemporary, Files.userCache].compactMap { $0 }.contains { root in
                hidden.hasPrefix(Files.plain(root.path) + "/")
            }
        }
        let library = [home + "/Library", "/Library"]
        for root in library where path == root || (path as NSString).deletingLastPathComponent == root { return false }
        if path.hasPrefix(home + "/") { return (path as NSString).deletingLastPathComponent != home || !Files.isFolder(url) }
        return path.split(separator: "/").count >= 2
    }

    private static func finderDelete(_ urls: [URL]) -> FinderResult {
        let items = urls
            .map { "(POSIX file \"\(escape($0.path))\" as alias)" }
            .joined(separator: ", ")
        let source = """
        set theItems to {\(items)}
        tell application "Finder" to delete theItems
        """
        var error: NSDictionary?
        NSAppleScript(source: source)?.executeAndReturnError(&error)
        guard let error else { return .ok }
        NSLog("Crumbs: Finder delete failed: \(error)")
        switch error[NSAppleScript.errorNumber] as? Int {
        case -128: return .cancelled
        case -1743: return .notAllowed
        default: return .failed
        }
    }

    private static func escape(_ s: String) -> String {
        s.replacingOccurrences(of: "\\", with: "\\\\")
         .replacingOccurrences(of: "\"", with: "\\\"")
    }
}
