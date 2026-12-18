import AppKit
import SwiftUI

/// The disk at a glance. Each category opens to show what's inside.
struct StorageView: View {
    @Environment(Store.self) private var store

    var body: some View {
        Group {
            if let place = store.browse.last {
                BrowseView(place: place).id(place)
            } else if let report = store.storage {
                StorageOverview(report: report)
            } else {
                Waiting(text: "Measuring your disk…")
            }
        }
        .task { if store.storage == nil { await store.measureStorage() } }
    }
}

/// Follows System Settings where the categories match: red documents, orange apps, yellow developer, grey system.
private extension StorageCategory {
    var color: Color {
        switch self {
        case .apps: Color(light: 0xE9821E, dark: 0xF09A48)
        case .appData: Color(light: 0x9257E0, dark: 0xA97BF0)
        case .caches: Color(light: 0x12998F, dark: 0x35B5AC)
        case .developer: Color(light: 0xD9A800, dark: 0xF2CC45)
        case .downloads: Color(light: 0x35A447, dark: 0x5CC466)
        case .folders: Color(light: 0x2F7BEA, dark: 0x4C93F5)
        case .personal: Color(light: 0xE2403C, dark: 0xEE5550)
        case .trash: Color(light: 0xB4B4B8, dark: 0x6A6A6E)
        case .system: Color(light: 0x8E8E93, dark: 0x8E8E93)
        }
    }
}

private struct Part: Identifiable {
    let id: String
    let size: Int64
    let help: String
    var category: StorageCategory?
    var color: Color { category?.color ?? Color(light: 0x8E8E93, dark: 0x8E8E93) }
}

private struct StorageOverview: View {
    @Environment(Store.self) private var store
    let report: StorageReport
    @State private var confirmingEmpty = false
    /// Pointing at a row lights up its part of the bar, and the other way round.
    @State private var hovered: String?

    private var parts: [Part] {
        var parts = StorageCategory.allCases.map { Part(id: $0.rawValue, size: report.size(of: $0), help: $0.summary, category: $0) }
        let macOS = Part(id: "macOS", size: report.macOS, help: "The system, recovery and memory swap. Can't be removed.")
        parts.insert(macOS, at: parts.count - 1)
        return parts
    }

    var body: some View {
        let parts = parts
        let largest = max(parts.map(\.size).max() ?? 1, 1)

        Screen {
            VStack(alignment: .leading, spacing: 18) {
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    Text(Format.bytes(report.available)).font(.system(size: 40, weight: .medium)).tracking(-0.8)
                    Text("free of \(Format.bytes(report.total))").font(.system(size: 15)).foregroundStyle(Color.quiet)
                }
                bar(parts)
            }
        } content: {
            RowList {
                ForEach(parts) { row($0, largest: largest) }
                SectionTitle(title: "Largest apps, with their data") {}
                ForEach(report.byApp.prefix(8)) { appRow($0) }
            }
        } footer: {
            Button("Measure Again") { Task { await store.measureStorage() } }.buttonStyle(QuietButton())
            Spacer()
            Button("Storage in System Settings") {
                NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.settings.Storage")!)
            }
            .buttonStyle(QuietButton())
        }
        .confirmationDialog("Empty the Trash?", isPresented: $confirmingEmpty) {
            Button("Empty Trash", role: .destructive) { Task { await store.emptyTrash() } }
        } message: {
            Text("This permanently deletes everything in it, including the Trash on connected drives. You can't undo this.")
        }
    }

    private func bar(_ parts: [Part]) -> some View {
        let shown = parts.filter { $0.size > 0 }
        return GeometryReader { geometry in
            HStack(spacing: 2) {
                ForEach(shown) { part in
                    Rectangle()
                        .fill(part.color.opacity(hovered == nil || hovered == part.id ? 1 : 0.3))
                        .frame(width: max(2, (geometry.size.width - 20) * Double(part.size) / Double(max(report.total, 1))))
                        .contentShape(Rectangle())
                        .onHover { hover(part.id, $0) }
                        .help("\(part.id), \(Format.bytes(part.size))")
                }
                Rectangle().fill(Color.track)
            }
            .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
        }
        .frame(height: 18)
        .animation(.easeOut(duration: 0.15), value: hovered)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Disk usage")
        .accessibilityValue(shown.map { "\($0.id) \(Format.bytes($0.size))" }.joined(separator: ", "))
    }

    private func hover(_ id: String, _ inside: Bool) {
        if inside { hovered = id } else if hovered == id { hovered = nil }
    }

    @ViewBuilder
    private func row(_ part: Part, largest: Int64) -> some View {
        let locked = part.category == .trash && !report.canReadTrash
        let line = HStack(spacing: 16) {
            Text(part.id).frame(width: 150, alignment: .leading)
            GeometryReader { geometry in
                RoundedRectangle(cornerRadius: 3, style: .continuous)
                    .fill(part.color)
                    .frame(width: part.size == 0 ? 0 : max(4, geometry.size.width * Double(part.size) / Double(largest)))
            }
            .frame(height: 10)
            .accessibilityHidden(true)
            Text(locked ? "Hidden" : Format.bytes(part.size))
                .monospacedDigit().foregroundStyle(Color.quiet).frame(width: 72, alignment: .trailing)
        }

        HStack(spacing: 12) {
            if let category = part.category {
                Button {
                    if category == .caches { store.selection = .tool(.caches) } else { store.openCategory(category) }
                } label: { line.contentShape(Rectangle()) }
                    .buttonStyle(.plain)
            } else {
                line
            }
            Group {
                if part.category == .trash {
                    Button("Empty…") { confirmingEmpty = true }
                        .buttonStyle(QuietButton())
                        .padding(.vertical, -6)
                        .disabled(store.isRemoving || (!locked && part.size == 0))
                } else if part.category != nil {
                    Chevron()
                } else {
                    Color.clear.frame(height: 1)
                }
            }
            .frame(width: 52, alignment: .trailing)
        }
        .modifier(RowBackground())
        .onHover { hover(part.id, $0) }
        .help(locked ? "Turn on Full Disk Access to see what's in it." : part.help)
    }

    private func appRow(_ usage: AppUsage) -> some View {
        let pieces = [("app", usage.app), ("data", usage.data), ("cache", usage.cache)]
            .filter { $0.1 > 0 }.map { "\(Format.bytes($0.1)) \($0.0)" }
        return Button { store.selection = .app(usage.id) } label: {
            HStack(spacing: 12) {
                Image(nsImage: NSWorkspace.shared.icon(forFile: usage.id.path)).resizable().frame(width: 24, height: 24)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(usage.name)
                    Text(pieces.joined(separator: ", ")).font(.system(size: 11)).foregroundStyle(Color.quiet)
                }
                Spacer()
                Text(Format.bytes(usage.total)).monospacedDigit().foregroundStyle(Color.quiet)
                Chevron().frame(width: 52, alignment: .trailing)
            }
            .modifier(RowBackground())
        }
        .buttonStyle(.plain)
    }
}

private struct Chevron: View {
    var body: some View {
        Image(systemName: "chevron.right").font(.system(size: 10, weight: .medium)).foregroundStyle(Color.quiet)
            .accessibilityHidden(true)
    }
}

// MARK: - Looking inside a category or folder

private struct BrowseView: View {
    @Environment(Store.self) private var store
    let place: BrowsePlace
    @State private var confirming = false
    @State private var showingSmall = false

    private static let small: Int64 = 1_000_000

    private var checked: [StorageItem] { store.browseItems.filter { store.browseChecked.contains($0.id) && $0.lock == nil } }
    private var checkedSize: Int64 { checked.reduce(0) { $0 + $1.size } }

    var body: some View {
        Screen {
            HStack(alignment: .firstTextBaseline, spacing: 14) {
                Button { store.browseBack() } label: {
                    Image(systemName: "chevron.left").font(.system(size: 15, weight: .medium))
                }
                .buttonStyle(QuietButton())
                .help("Back")
                .accessibilityLabel("Back")
                .keyboardShortcut("[", modifiers: .command)
                .disabled(store.isRemoving)
                ScreenTitle(title: place.title, detail: detail,
                            total: store.isBrowsing ? nil : store.browseItems.reduce(0) { $0 + $1.size })
            }
        } content: {
            list
        } footer: {
            if !checked.isEmpty {
                Text("\(checked.count) selected, \(Format.bytes(checkedSize))").monospacedDigit().foregroundStyle(Color.quiet)
            } else if store.browseItems.contains(where: { $0.locksContents && $0.note == nil }) {
                Text("Point at a lock to see why it's there.").foregroundStyle(Color.quiet)
            }
            Spacer()
            if let tool = store.browse.first?.category?.tool {
                Button("Open \(tool.rawValue)") { store.selection = .tool(tool) }.buttonStyle(QuietButton())
            }
            if store.browseItems.contains(where: { $0.lock == nil }) {
                Button("Move to Trash…") { confirming = true }
                    .buttonStyle(PrimaryButton())
                    .keyboardShortcut(.delete, modifiers: .command)
                    .disabled(checked.isEmpty || store.isRemoving || store.isBrowsing)
            }
        }
        .confirmationDialog(
            "Move \(checked.count) item\(checked.count == 1 ? "" : "s") (\(Format.bytes(checkedSize))) to the Trash?",
            isPresented: $confirming
        ) {
            Button("Move to Trash", role: .destructive) { Task { await store.removeBrowsed() } }
        } message: {
            Text("These are your own files. You can restore them until you empty the Trash.")
        }
    }

    private var detail: String {
        if let folder = place.folder { return (folder.url.path as NSString).abbreviatingWithTildeInPath }
        return place.category?.summary ?? ""
    }

    @ViewBuilder
    private var list: some View {
        if store.isBrowsing {
            Waiting(text: "Measuring…")
        } else if store.browseItems.isEmpty {
            Nothing(text: "Nothing here.")
        } else {
            let big = store.browseItems.filter { $0.size >= Self.small }
            let small = store.browseItems.filter { $0.size < Self.small }
            RowList {
                ForEach(big) { row($0) }
                if showingSmall || big.isEmpty {
                    ForEach(small) { row($0) }
                } else if !small.isEmpty {
                    Button("Show \(small.count) smaller item\(small.count == 1 ? "" : "s")") { showingSmall = true }
                        .buttonStyle(QuietButton())
                        .padding(.horizontal, Layout.rowInset)
                        .padding(.top, 8)
                }
            }
        }
    }

    private func row(_ item: StorageItem) -> some View {
        let owner = item.owner?.deletingPathExtension().lastPathComponent
        let isOwnName = owner == nil || item.title == owner || item.title == "\(owner ?? "").app"
        return FileRow(
            url: item.url, title: item.title,
            detail: item.note ?? (isOwnName ? nil : "Used by \(owner ?? "")"),
            warning: item.warning, size: item.size,
            isOn: item.lock != nil ? nil : Binding(
                get: { store.browseChecked.contains(item.id) },
                set: { if $0 { store.browseChecked.insert(item.id) } else { store.browseChecked.remove(item.id) } }
            ),
            // Some folders are only here to be opened, which needs no explaining.
            lock: item.note == nil && (item.locksContents || !item.canOpen) ? item.lock : nil
        ) {
            if let owner = item.owner {
                Button(item.category == .apps ? "Uninstall" : "Manage") { store.selection = .app(owner) }
                    .buttonStyle(QuietButton())
                    .padding(.vertical, -6)
            }
            if item.canOpen {
                Button("Open") { store.openFolder(item) }
                    .buttonStyle(QuietButton())
                    .padding(.vertical, -6)
                    .accessibilityLabel("Open \(item.title)")
            }
        }
        .onTapGesture(count: 2) { if item.canOpen { store.openFolder(item) } }
    }
}
