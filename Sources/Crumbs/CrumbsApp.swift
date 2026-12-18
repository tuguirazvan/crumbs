import AppKit
import SwiftUI

@main
struct CrumbsApp: App {
    @State private var store = Store()

    var body: some Scene {
        WindowGroup("Crumbs") {
            ContentView()
                .environment(store)
                .frame(minWidth: 860, minHeight: 540)
                .task { await store.loadApps() }
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 960, height: 720)
        .commands {
            CommandGroup(after: .newItem) {
                Button("Reload") {
                    Task {
                        await store.loadApps()
                        if store.selection == .storage { await store.measureStorage() }
                        if case .tool(let tool) = store.selection { await store.scan(tool) }
                    }
                }
                    .keyboardShortcut("r")
            }
        }
    }
}
