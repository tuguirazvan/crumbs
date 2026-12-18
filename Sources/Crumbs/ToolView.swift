import AppKit
import SwiftUI

/// One screen for every cleanup tool.
struct ToolView: View {
    @Environment(Store.self) private var store
    let tool: Tool

    @State private var confirming = false

    private var isScanning: Bool { store.tools[tool]?.isScanning ?? true }
    private var items: [CleanupItem] { store.visibleItems(tool) }
    private var safe: [CleanupItem] { items.filter(\.safety.isSafe) }
    private var checked: [CleanupItem] { store.checkedItems(tool) }

    private var groups: [(name: String, items: [CleanupItem])] {
        Dictionary(grouping: items, by: \.group)
            .map { (name: $0.key, items: $0.value) }
            .sorted { size($0.items) == size($1.items) ? $0.name < $1.name : size($0.items) > size($1.items) }
    }

    var body: some View {
        Screen {
            VStack(alignment: .leading, spacing: 16) {
                ScreenTitle(title: tool.rawValue, detail: tool.summary, total: isScanning || tool == .startup ? nil : size(items))
                if tool == .large { filters }
            }
        } content: {
            if isScanning {
                Waiting(text: "Looking…")
            } else if items.isEmpty {
                Nothing(text: tool.emptyTitle)
            } else {
                RowList {
                    ForEach(groups, id: \.name) { group in
                        let ids = group.items.map(\.id)
                        let allOn = Set(ids).isSubset(of: store.tools[tool]?.checked ?? [])
                        SectionTitle(title: group.name, size: tool == .startup ? nil : size(group.items)) {
                            Button(allOn ? "Select None" : "Select All") { store.set(ids, in: tool, !allOn) }
                                .buttonStyle(QuietButton())
                                .accessibilityLabel("\(allOn ? "Select none" : "Select all") in \(group.name)")
                        }
                        ForEach(group.items) { row($0) }
                    }
                }
            }
        } footer: {
            if !checked.isEmpty {
                Text("\(checked.count) selected, \(Format.bytes(size(checked)))").monospacedDigit().foregroundStyle(Color.quiet)
            } else {
                Button("Scan Again") { Task { await store.scan(tool) } }
                    .buttonStyle(QuietButton())
                    .disabled(isScanning || store.isRemoving)
                if !isScanning, !safe.isEmpty {
                    Button("Select Safe (\(Format.bytes(size(safe))))") { store.set(safe.map(\.id), in: tool, true) }
                        .buttonStyle(QuietButton())
                        .disabled(store.isRemoving)
                        .help("Ticks everything marked Safe, so you can check it before removing")
                }
            }
            Spacer()
            if tool == .startup {
                Button("Login Items in System Settings") {
                    NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.LoginItems-Settings.extension")!)
                }
                .buttonStyle(QuietButton())
                .help("Some apps register their startup item with macOS instead. Turn those off there.")
            }
            Button("Move to Trash…") { confirming = true }
                .buttonStyle(PrimaryButton())
                .keyboardShortcut(.delete, modifiers: .command)
                .disabled(checked.isEmpty || isScanning || store.isRemoving)
        }
        .confirmationDialog(
            "Move \(checked.count) item\(checked.count == 1 ? "" : "s") (\(Format.bytes(size(checked)))) to the Trash?",
            isPresented: $confirming
        ) {
            Button("Move to Trash", role: .destructive) { Task { await store.removeChecked(in: tool) } }
        } message: {
            Text(confirmation)
        }
    }

    private var filters: some View {
        @Bindable var store = store
        return HStack(spacing: 20) {
            Picker("Larger than", selection: $store.largeMinimum) {
                Text("50 MB").tag(LargeFileScanner.minimumSize)
                Text("100 MB").tag(Int64(100_000_000))
                Text("500 MB").tag(Int64(500_000_000))
                Text("1 GB").tag(Int64(1_000_000_000))
            }
            Picker("Not used for", selection: $store.largeAge) {
                Text("Any time").tag(0)
                Text("1 month").tag(30)
                Text("6 months").tag(182)
                Text("1 year").tag(365)
            }
        }
        .buttonStyle(.borderless)
        .foregroundStyle(Color.quiet)
        .fixedSize()
    }

    private var confirmation: String {
        switch tool {
        case .caches: "Quit the apps first. You get the space back when you empty the Trash."
        case .startup: "They'll stop starting on their own. To undo this, put them back from the Trash and log in again."
        case .developer: "Quit Xcode and stop any builds first. You get the space back when you empty the Trash."
        default: "You can restore everything from the Trash. You get the space back when you empty it."
        }
    }

    private func size(_ items: [CleanupItem]) -> Int64 { items.reduce(0) { $0 + $1.size } }

    private func row(_ item: CleanupItem) -> some View {
        FileRow(
            url: item.url, title: item.title,
            detail: [item.date.map { "\(item.dateLabel) \(Format.ago($0))" }, item.detail].compactMap { $0 }.joined(separator: ", "),
            warning: item.warning, size: item.size, admin: item.requiresAdmin,
            isOn: Binding(
                get: { store.tools[tool]?.checked.contains(item.id) ?? false },
                set: { store.set([item.id], in: tool, $0) }
            )
        ) { SafetyLabel(safety: item.safety) }
    }
}
