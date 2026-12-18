import AppKit
import SwiftUI

struct AppDetailView: View {
    @Environment(Store.self) private var store
    let app: InstalledApp

    @State private var confirming = false
    @State private var confirmingReset = false

    private var isRunning: Bool { !app.runningInstances.isEmpty }

    var body: some View {
        Screen {
            HStack(spacing: 16) {
                Image(nsImage: app.icon).resizable().frame(width: 52, height: 52).accessibilityHidden(true)
                ScreenTitle(title: app.name, detail: detail, total: store.isScanning ? nil : store.totalSize)
            }
        } content: {
            if store.isScanning {
                Waiting(text: "Looking for its files…")
            } else {
                RowList {
                    ForEach(LeftoverKind.allCases, id: \.self) { kind in
                        let items = store.leftovers.filter { $0.kind == kind }
                        if !items.isEmpty {
                            SectionTitle(title: kind.rawValue) {}
                            ForEach(items) { row($0) }
                        }
                    }
                }
            }
        } footer: {
            Menu("\(store.checkedItems.count) of \(store.leftovers.count) selected, \(Format.bytes(store.checkedSize))") {
                Button("Select All") { store.setAll(true) }
                Button("Select None") { store.setAll(false) }
            }
            .menuStyle(.button)
            .buttonStyle(QuietButton())
            .fixedSize()
            Spacer()
            Button("Reset App…") { confirmingReset = true }
                .buttonStyle(QuietButton())
                .help("Clears the ticked settings and data, but keeps the app.")
                .disabled(store.resettable.isEmpty || store.isScanning || store.isRemoving)
                .confirmationDialog(
                    "Reset \(app.name)? This moves \(store.resettable.count) item\(store.resettable.count == 1 ? "" : "s") to the Trash.",
                    isPresented: $confirmingReset
                ) {
                    Button("Reset App", role: .destructive) { Task { await store.resetApp() } }
                } message: {
                    Text(resetMessage)
                }
            Button("Uninstall…") { confirming = true }
                .buttonStyle(PrimaryButton())
                .keyboardShortcut(.delete, modifiers: .command)
                .disabled(store.checkedItems.isEmpty || store.isScanning || store.isRemoving)
        }
        .confirmationDialog(
            "Move \(store.checkedItems.count) item\(store.checkedItems.count == 1 ? "" : "s") (\(Format.bytes(store.checkedSize))) to the Trash?",
            isPresented: $confirming
        ) {
            Button("Move to Trash", role: .destructive) { Task { await store.removeChecked() } }
        } message: {
            Text((isRunning ? "\(app.name) is open and will be quit first. " : "") + "You can restore everything from the Trash.")
        }
    }

    private var detail: String {
        [app.version.map { "Version \($0)" }, isRunning ? "open now" : nil].compactMap { $0 }.joined(separator: ", ")
    }

    private var resetMessage: String {
        (isRunning ? "\(app.name) will be quit first. " : "")
            + "The app stays, but opens as if it were new. You'll be signed out and lose anything it keeps only on this Mac, unless you restore it from the Trash."
    }

    private func row(_ item: Leftover) -> some View {
        FileRow(
            url: item.url, title: item.url.lastPathComponent,
            detail: (item.url.deletingLastPathComponent().path as NSString).abbreviatingWithTildeInPath,
            warning: item.note, size: item.size, admin: item.requiresAdmin,
            isOn: Binding(get: { store.checked.contains(item.id) }, set: { store.toggle(item, $0) })
        ) {}
    }
}
