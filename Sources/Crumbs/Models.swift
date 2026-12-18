import AppKit
import Foundation

/// An app bundle found in /Applications or ~/Applications (or dropped onto the window).
struct InstalledApp: Identifiable, Hashable {
    let id: URL
    var url: URL { id }

    /// Name as shown in Finder ("Google Chrome").
    let name: String
    let bundleID: String?
    let version: String?
    /// CFBundleName / CFBundleDisplayName — used for matching leftovers.
    let bundleNames: [String]
    /// CFBundleExecutable — weaker signal, sometimes generic ("Electron").
    let executableName: String?
    let lastOpened: Date?

    init?(url: URL) {
        guard url.pathExtension == "app", let bundle = Bundle(url: url) else { return nil }
        let info = bundle.infoDictionary ?? [:]
        self.id = url.standardizedFileURL
        self.name = url.deletingPathExtension().lastPathComponent
        self.bundleID = bundle.bundleIdentifier
        self.version = info["CFBundleShortVersionString"] as? String
        self.bundleNames = [info["CFBundleName"] as? String, info["CFBundleDisplayName"] as? String]
            .compactMap { $0 }
        self.executableName = info["CFBundleExecutable"] as? String
        self.lastOpened = Files.lastOpened(url)
    }

    var isSystem: Bool { bundleID?.hasPrefix("com.apple.") == true }

    var icon: NSImage { NSWorkspace.shared.icon(forFile: url.path) }

    var runningInstances: [NSRunningApplication] {
        guard let bundleID else { return [] }
        return NSRunningApplication.runningApplications(withBundleIdentifier: bundleID)
    }
}

enum Confidence {
    /// Matched by bundle identifier or exact app name. Checked by default.
    case high
    /// Plausible but could belong to something else. Unchecked by default.
    case low
}

enum LeftoverKind: String, CaseIterable {
    case app = "Application"
    case support = "Application Support"
    case containers = "Containers"
    case preferences = "Preferences"
    case caches = "Caches"
    case web = "Web Data & Cookies"
    case state = "Saved State"
    case logs = "Logs & Crash Reports"
    case launch = "Launch Agents & Helpers"

    var symbol: String {
        switch self {
        case .app: "app.dashed"
        case .support: "folder"
        case .containers: "shippingbox"
        case .preferences: "slider.horizontal.3"
        case .caches: "internaldrive"
        case .web: "globe"
        case .state: "macwindow"
        case .logs: "doc.text"
        case .launch: "bolt"
        }
    }
}

struct Leftover: Identifiable, Hashable {
    let id: URL
    var url: URL { id }
    let kind: LeftoverKind
    let confidence: Confidence
    let size: Int64
    let requiresAdmin: Bool
    let note: String?
}

enum Format {
    static func bytes(_ n: Int64) -> String {
        // Whole numbers where a decimal wouldn't tell you anything.
        let value = Double(n)
        let (amount, unit, digits): (Double, String, Int) = switch value {
        case 100e9...: (value / 1e9, "GB", 0)
        case 1e9...: (value / 1e9, "GB", 1)
        case 1e6...: (value / 1e6, "MB", 0)
        default: (value / 1e3, "KB", 0)
        }
        return "\(amount.formatted(.number.precision(.fractionLength(digits)))) \(unit)"
    }

    static func ago(_ date: Date) -> String {
        date.formatted(.relative(presentation: .named))
    }
}
