import AppKit

enum NSWorkspaceRunning {
    static func appPaths() -> [String] {
        NSWorkspace.shared.runningApplications.compactMap { $0.bundleURL?.standardizedFileURL.path }
    }
}
