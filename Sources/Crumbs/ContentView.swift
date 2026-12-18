import AppKit
import SwiftUI

struct ContentView: View {
    @Environment(Store.self) private var store
    @State private var isDropTargeted = false

    var body: some View {
        HStack(spacing: 0) {
            Sidebar()
                .frame(width: Layout.sidebar)
                .background(Color.sidebar)
            detail
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Color.canvas)
                .overlay {
                    if isDropTargeted {
                        RoundedRectangle(cornerRadius: 12)
                            .strokeBorder(Color.ink.opacity(0.5), style: StrokeStyle(lineWidth: 1.5, dash: [5, 5]))
                            .padding(12)
                            .allowsHitTesting(false)
                    }
                }
                .overlay(alignment: .bottom) {
                    if let banner = store.banner {
                        Banner(text: banner, failures: store.failures) { store.banner = nil }
                            .padding(.bottom, 76)
                            .transition(.move(edge: .bottom).combined(with: .opacity))
                    }
                }
        }
        .foregroundStyle(Color.ink)
        .tint(Color.ink)
        .ignoresSafeArea()
        .dropDestination(for: URL.self) { urls, _ in
            store.add(urls)
        } isTargeted: { isDropTargeted = $0 }
        .onChange(of: store.selection) {
            Task { await store.scanSelection() }
            if case .tool(let tool) = store.selection, store.tools[tool] == nil {
                Task { await store.scan(tool) }
            }
        }
        .animation(.snappy, value: store.banner)
    }

    @ViewBuilder
    private var detail: some View {
        if let app = store.selectedApp {
            AppDetailView(app: app)
        } else if store.selection == .overview {
            OverviewView()
        } else if store.selection == .storage {
            StorageView()
        } else if case .tool(let tool) = store.selection {
            ToolView(tool: tool).id(tool)
        } else {
            Nothing(text: "Choose an app, or drop one here.")
        }
    }
}

// MARK: - Sidebar

private struct Sidebar: View {
    @Environment(Store.self) private var store
    @FocusState private var searching: Bool
    @FocusState private var listFocused: Bool
    @State private var hasAccess = Files.hasFullDiskAccess

    private var order: [SidebarItem] {
        (store.search.isEmpty ? [.overview, .storage] + Tool.allCases.map(SidebarItem.tool) : []) + store.filteredApps.map { .app($0.id) }
    }

    var body: some View {
        @Bindable var store = store

        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass").font(.system(size: 12)).foregroundStyle(Color.quiet)
                    .accessibilityHidden(true)
                TextField("Search apps", text: $store.search)
                    .textFieldStyle(.plain)
                    .focused($searching)
                    .onExitCommand { store.search = "" }
            }
            .padding(.horizontal, 10)
            .frame(height: 32)
            .background(Color.hover, in: RoundedRectangle(cornerRadius: 8))
            .contentShape(Rectangle())
            .onTapGesture { searching = true }
            .padding(.horizontal, 12)
            .padding(.top, 48)
            .padding(.bottom, 12)
            .background {
                Button("Search") { searching = true }.keyboardShortcut("f").opacity(0).accessibilityHidden(true)
            }

            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(spacing: 1) {
                        if store.search.isEmpty {
                            SidebarRow(item: .overview, title: "Overview") { symbol("square.grid.2x2") }
                            SidebarRow(item: .storage, title: "Storage") { symbol("internaldrive") }
                            ForEach(Tool.allCases) { tool in
                                SidebarRow(item: .tool(tool), title: tool.rawValue) { symbol(tool.symbol) }
                            }
                        }
                        appsHeader
                        ForEach(store.filteredApps) { app in
                            SidebarRow(item: .app(app.id), title: app.name, note: note(app)) {
                                Image(nsImage: app.icon).resizable().frame(width: 20, height: 20)
                            }
                            .id(SidebarItem.app(app.id))
                        }
                    }
                    .padding(.horizontal, 8)
                    .padding(.bottom, 12)
                }
                .scrollIndicators(.never)
                .focusable()
                .focusEffectDisabled()
                .focused($listFocused)
                .onKeyPress(.downArrow) { move(1, proxy) }
                .onKeyPress(.upArrow) { move(-1, proxy) }
            }

            if !hasAccess {
                Button {
                    NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles")!)
                } label: {
                    HStack(spacing: 8) {
                        Circle().fill(Color.attention).frame(width: 6, height: 6)
                        Text("Turn on Full Disk Access")
                        Spacer()
                    }
                }
                .buttonStyle(QuietButton())
                .help("Crumbs can't see the Trash and some app data without it.")
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 20)
                .padding(.vertical, 12)
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            let now = Files.hasFullDiskAccess
            guard now != hasAccess else { return }
            hasAccess = now
            if store.storage != nil { Task { await store.measureStorage() } }
        }
        .onChange(of: store.sort) {
            if store.sort == .size { Task { await store.measureApps() } }
        }
    }

    private var appsHeader: some View {
        @Bindable var store = store
        return HStack {
            Text("Apps").font(.system(size: 11, weight: .medium)).foregroundStyle(Color.quiet)
            Spacer()
            Menu {
                Picker("Sort by", selection: $store.sort) {
                    ForEach(AppSort.allCases, id: \.self) { Text($0.rawValue) }
                }
                .pickerStyle(.inline)
            } label: {
                Image(systemName: "line.3.horizontal.decrease").font(.system(size: 11))
            }
            .menuStyle(.button)
            .buttonStyle(QuietButton())
            .menuIndicator(.hidden)
            .fixedSize()
            .help("Sort apps")
            .accessibilityLabel("Sort apps")
        }
        .padding(.horizontal, 12)
        .padding(.top, store.search.isEmpty ? 18 : 0)
        .padding(.bottom, 2)
    }

    private func symbol(_ name: String) -> some View {
        Image(systemName: name).font(.system(size: 14)).frame(width: 20, height: 20)
    }

    private func move(_ step: Int, _ proxy: ScrollViewProxy) -> KeyPress.Result {
        let order = order
        guard !order.isEmpty else { return .ignored }
        let current = store.selection.flatMap(order.firstIndex) ?? (step > 0 ? -1 : order.count)
        let next = order[min(max(current + step, 0), order.count - 1)]
        store.selection = next
        proxy.scrollTo(next)
        return .handled
    }

    private func note(_ app: InstalledApp) -> String? {
        switch store.sort {
        case .name: nil
        case .lastOpened: app.lastOpened.map(Format.ago) ?? "Unknown"
        case .size: store.appSizes[app.id].map(Format.bytes) ?? "…"
        }
    }
}

private struct SidebarRow<Icon: View>: View {
    @Environment(Store.self) private var store
    let item: SidebarItem
    let title: String
    var note: String?
    @ViewBuilder let icon: Icon
    @State private var hovering = false

    private var isSelected: Bool { store.selection == item }

    var body: some View {
        Button {
            // Choosing Storage again takes you back to the overview.
            if item == .storage, isSelected { store.browse = [] }
            store.selection = item
        } label: {
            HStack(spacing: 10) {
                icon.accessibilityHidden(true)
                Text(title).lineLimit(1)
                Spacer(minLength: 4)
                if let note {
                    Text(note).font(.system(size: 11)).foregroundStyle(Color.quiet).lineLimit(1).fixedSize()
                }
            }
            .padding(.horizontal, 12)
            .frame(height: 32)
            .background(isSelected ? Color.selected : hovering ? Color.hover : .clear, in: RoundedRectangle(cornerRadius: 8))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

// MARK: - Banner

private struct Banner: View {
    let text: String
    let failures: [Remover.Failure]
    let dismiss: () -> Void
    @State private var showingFailures = false

    var body: some View {
        HStack(spacing: 14) {
            if !failures.isEmpty { Circle().fill(Color.attention).frame(width: 6, height: 6) }
            Text(text)
            if !failures.isEmpty {
                Button("See Why") { showingFailures = true }
                    .buttonStyle(QuietButton())
                    .popover(isPresented: $showingFailures) { reasons }
            }
            Button("Open Trash") { NSWorkspace.shared.open(Files.home.appendingPathComponent(".Trash")) }
                .buttonStyle(QuietButton())
            Button(action: dismiss) { Image(systemName: "xmark").font(.system(size: 10, weight: .medium)) }
                .buttonStyle(QuietButton())
                .accessibilityLabel("Dismiss")
        }
        .padding(.horizontal, 18)
        .frame(minHeight: 42)
        .background(Color(light: 0xFFFFFF, dark: 0x2C2C2E), in: RoundedRectangle(cornerRadius: 12))
        .shadow(color: .black.opacity(0.18), radius: 16, y: 6)
        .padding(.horizontal, 24)
    }

    private var reasons: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                ForEach(failures) { failure in
                    VStack(alignment: .leading, spacing: 2) {
                        Text(failure.url.lastPathComponent).fontWeight(.medium)
                        Text(failure.reason).foregroundStyle(Color.quiet)
                        Button("Reveal in Finder") { NSWorkspace.shared.activateFileViewerSelecting([failure.url]) }
                            .buttonStyle(QuietButton())
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(18)
        }
        .frame(width: 380)
        .frame(maxHeight: 320)
    }
}
