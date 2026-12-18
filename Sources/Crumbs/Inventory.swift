import AppKit
import CoreServices
import Foundation
import Security

/// Everything we can learn about which apps are installed, used to decide whether a file still has an owner.
struct Inventory {
    /// Lowercased bundle IDs of apps and the helpers and extensions inside them.
    private(set) var bundleIDs = Set<String>()
    private(set) var teamIDs = Set<String>()
    private(set) var appGroups = Set<String>()
    /// Lowercased app names.
    private(set) var names = Set<String>()

    static func build() -> Inventory {
        var inventory = Inventory()
        var paths = Set(AppLibrary.installedApps().map(\.url.path))

        // Spotlight also knows about apps kept outside /Applications.
        let found = Shell.run("/usr/bin/mdfind", ["kMDItemContentType == 'com.apple.application-bundle'"])
        for line in found.split(separator: "\n") {
            let path = String(line)
            if path.hasPrefix("/System/") || path.contains("/.Trash/") || path.contains("/CoreSimulator/") { continue }
            paths.insert(path)
        }
        for path in paths { inventory.add(URL(fileURLWithPath: path)) }
        return inventory
    }

    private mutating func add(_ app: URL) {
        guard let bundle = Bundle(url: app) else { return }
        names.insert(app.deletingPathExtension().lastPathComponent.lowercased())
        if let name = bundle.infoDictionary?["CFBundleName"] as? String { names.insert(name.lowercased()) }
        if let id = bundle.bundleIdentifier { bundleIDs.insert(id.lowercased()) }

        let signature = Signature.read(app)
        if let team = signature.team { teamIDs.insert(team.lowercased()) }
        appGroups.formUnion(signature.groups.map { $0.lowercased() })

        // Extensions and helpers have their own IDs, and their own containers.
        for folder in ["PlugIns", "Extensions", "Helpers", "XPCServices", "Library/LoginItems", "Library/SystemExtensions"] {
            let dir = app.appendingPathComponent("Contents/" + folder)
            let items = (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? []
            for item in items {
                if let id = Bundle(url: item)?.bundleIdentifier { bundleIDs.insert(id.lowercased()) }
            }
        }
    }

    /// True if an installed app uses this identifier, a parent of it, or a child of it.
    func owns(_ identifier: String) -> Bool {
        let id = identifier.lowercased()
        if bundleIDs.contains(id) || appGroups.contains(id) { return true }
        if bundleIDs.contains(where: { id.hasPrefix($0 + ".") || $0.hasPrefix(id + ".") }) { return true }
        // Last word goes to macOS, which may know an app Spotlight missed.
        return NSWorkspace.shared.urlForApplication(withBundleIdentifier: identifier) != nil
    }

    /// True if another app with the same "com.vendor" start is installed.
    func hasVendor(of identifier: String) -> Bool {
        let parts = identifier.lowercased().split(separator: ".")
        guard parts.count >= 2, parts[1] != "github" else { return false }
        let vendor = parts[0] + "." + parts[1] + "."
        return bundleIDs.contains { $0.hasPrefix(vendor) }
    }
}

enum Signature {
    /// Developer Team ID and app groups from the code signature.
    static func read(_ url: URL) -> (team: String?, groups: [String]) {
        var staticCode: SecStaticCode?
        guard SecStaticCodeCreateWithPath(url as CFURL, [], &staticCode) == errSecSuccess,
              let code = staticCode else { return (nil, []) }
        var info: CFDictionary?
        let flags = SecCSFlags(rawValue: UInt32(kSecCSSigningInformation) | UInt32(kSecCSRequirementInformation))
        guard SecCodeCopySigningInformation(code, flags, &info) == errSecSuccess,
              let dict = info as? [String: Any] else { return (nil, []) }
        let entitlements = dict[kSecCodeInfoEntitlementsDict as String] as? [String: Any]
        return (
            dict[kSecCodeInfoTeamIdentifier as String] as? String,
            entitlements?["com.apple.security.application-groups"] as? [String] ?? []
        )
    }
}

enum Shell {
    /// Runs a tool and returns what it printed. Empty if it couldn't start.
    @discardableResult
    static func run(_ tool: String, _ arguments: [String]) -> String {
        let process = Process()
        let output = Pipe()
        process.executableURL = URL(fileURLWithPath: tool)
        process.arguments = arguments
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        do { try process.run() } catch { return "" }
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return String(decoding: data, as: UTF8.self)
    }
}

enum Files {
    static let home = FileManager.default.homeDirectoryForCurrentUser

    /// macOS writes "/tmp" and "/private/tmp" for the same place. This drops the prefix so they compare equal.
    static func plain(_ path: String) -> String {
        path.hasPrefix("/private/") ? String(path.dropFirst(8)) : path
    }

    static func lastOpened(_ url: URL) -> Date? {
        guard let item = MDItemCreateWithURL(nil, url as CFURL) else { return nil }
        return MDItemCopyAttribute(item, kMDItemLastUsedDate) as? Date
    }

    static func modified(_ url: URL) -> Date? {
        (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
    }

    /// Your hidden temporary and cache folders, inside /private/var/folders.
    static let userTemporary = systemFolder(_CS_DARWIN_USER_TEMP_DIR)
    static let userCache = systemFolder(_CS_DARWIN_USER_CACHE_DIR)

    private static func systemFolder(_ name: Int32) -> URL? {
        var buffer = [CChar](repeating: 0, count: Int(PATH_MAX))
        guard confstr(name, &buffer, buffer.count) > 0 else { return nil }
        return URL(fileURLWithPath: String(cString: buffer), isDirectory: true)
    }

    /// When anything in a folder last changed. Nil if there's too much in it to be sure.
    static func newestChange(_ url: URL) -> Date? {
        guard var newest = modified(url) else { return nil }
        guard isFolder(url) else { return newest }
        guard let walker = FileManager.default.enumerator(
            at: url, includingPropertiesForKeys: [.contentModificationDateKey], errorHandler: { _, _ in true }
        ) else { return nil }
        var count = 0
        while let child = walker.nextObject() as? URL {
            count += 1
            if count > 50_000 { return nil }
            if let date = modified(child), date > newest { newest = date }
        }
        return newest
    }

    static func children(_ url: URL) -> [URL] {
        (try? FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: nil)) ?? []
    }

    /// A real folder. Symlinks don't count.
    static func isFolder(_ url: URL) -> Bool {
        (try? url.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true
    }

    /// True if something is there, even a broken symlink.
    static func exists(_ url: URL) -> Bool {
        (try? FileManager.default.attributesOfItem(atPath: url.path)) != nil
    }

    static func needsAdmin(_ url: URL) -> Bool {
        !FileManager.default.isWritableFile(atPath: url.deletingLastPathComponent().path)
    }

    static func daysAgo(_ days: Int) -> Date {
        Date(timeIntervalSinceNow: -Double(days) * 86_400)
    }

    static var hasFullDiskAccess: Bool {
        // Only readable with access. The per-user copy no longer exists on newer versions of macOS.
        let name = "Library/Application Support/com.apple.TCC/TCC.db"
        return [URL(fileURLWithPath: "/" + name), home.appendingPathComponent(name)].contains { db in
            guard let handle = try? FileHandle(forReadingFrom: db) else { return false }
            try? handle.close()
            return true
        }
    }
}
