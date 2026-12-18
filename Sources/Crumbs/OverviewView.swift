import SwiftUI

/// The opening screen. Everything Crumbs found is a crumb, sized by the space it takes.
struct OverviewView: View {
    @Environment(Store.self) private var store
    @State private var pile = Pile()
    /// The crumb under the pointer, or the row whose crumbs should stand out.
    @State private var crumb: Crumb?
    @State private var row: Tool?

    private var isLooking: Bool { Tool.allCases.contains { store.tools[$0]?.isScanning ?? true } }

    var body: some View {
        Group {
            if isLooking {
                Waiting(text: "Looking for crumbs…")
            } else {
                let crumbs = Crumb.all(in: store.tools)
                Screen {
                    header(crumbs)
                } content: {
                    VStack(spacing: 0) {
                        if !pile.crumbs.isEmpty { field }
                        RowList {
                            ForEach(findings(crumbs)) { finding in
                                FindingRow(finding: finding) { row = $0 ? finding.tool : (row == finding.tool ? nil : row) }
                            }
                        }
                    }
                } footer: {
                    Button("Look Again") { Task { await store.scanEverything(again: true) } }
                        .buttonStyle(QuietButton())
                        .disabled(store.isRemoving)
                    Spacer()
                }
                .onChange(of: crumbs.map(\.id), initial: true) { pile = Pile(crumbs) }
            }
        }
        .task { await store.scanEverything() }
    }

    private func header(_ crumbs: [Crumb]) -> some View {
        let safe = crumbs.filter(\.isSafe).reduce(0) { $0 + $1.size }
        let rest = crumbs.reduce(0) { $0 + $1.size } - safe
        return HStack(alignment: .firstTextBaseline, spacing: 10) {
            // Less than a megabyte isn't worth anyone's time.
            let isClean = safe + rest < 1_000_000
            Text(isClean ? "All clean" : Format.bytes(safe)).font(.system(size: 40, weight: .medium)).tracking(-0.8)
            Text(isClean ? "not a crumb left" : "safe to clear" + (rest > 0 ? ", and \(Format.bytes(rest)) to check first" : ""))
                .font(.system(size: 15)).foregroundStyle(Color.quiet)
        }
    }

    // MARK: The crumbs

    private var field: some View {
        VStack(spacing: 10) {
            CrumbField(physics: store.crumbs, pile: pile, highlighted: row, hovered: $crumb) { store.selection = .tool($0.tool) }
                .frame(height: 250)
                .accessibilityHidden(true)   // the rows below say the same thing

            Text(caption).foregroundStyle(Color.quiet).lineLimit(1).truncationMode(.middle)
        }
        .padding(.horizontal, Layout.margin)
        .padding(.bottom, 14)
    }

    private var caption: String {
        if let crumb { return "\(crumb.title), \(Format.bytes(crumb.size)) in \(crumb.tool.rawValue). \(crumb.safety.reason)." }
        return "Solid crumbs are safe to clear. Check the faint ones first."
    }

    // MARK: The rows

    private func findings(_ crumbs: [Crumb]) -> [Finding] {
        var list: [Finding] = []
        for tool in Tool.allCases {
            let found = crumbs.filter { $0.tool == tool }
            let total = found.reduce(0) { $0 + $1.size }
            let safe = found.filter(\.isSafe).reduce(0) { $0 + $1.size }
            guard total >= 1_000_000 else { continue }
            let detail = safe == total ? "All safe to clear" : safe > 0 ? "\(Format.bytes(safe)) safe to clear" : "Check these first"
            list.append(Finding(tool: tool, detail: detail, value: Format.bytes(total)) { store.selection = .tool(tool) })
        }

        let broken = (store.tools[.startup]?.items ?? []).filter(\.safety.isSafe).count
        if broken > 0 {
            list.append(Finding(tool: .startup, detail: "No longer work\(broken == 1 ? "s" : ""), because what \(broken == 1 ? "it starts" : "they start") is gone",
                                value: "\(broken)") { store.selection = .tool(.startup) })
        }
        let large = (store.tools[.large]?.items ?? []).filter { $0.size >= 100_000_000 }
        if !large.isEmpty {
            list.append(Finding(tool: .large, detail: "Your own files, so they aren't counted above",
                                value: Format.bytes(large.reduce(0) { $0 + $1.size })) {
                store.largeMinimum = 100_000_000
                store.largeAge = 0
                store.selection = .tool(.large)
            })
        }
        // Same order as the sidebar.
        return Tool.allCases.compactMap { tool in list.first { $0.tool == tool } }
    }
}

private struct Finding: Identifiable {
    var id: Tool { tool }
    let tool: Tool
    let detail: String
    let value: String
    let open: () -> Void
}

private struct FindingRow: View {
    let finding: Finding
    let onHover: (Bool) -> Void

    var body: some View {
        Button(action: finding.open) {
            HStack(spacing: 16) {
                Text(finding.tool.rawValue).frame(width: 130, alignment: .leading)
                Text(finding.detail).foregroundStyle(Color.quiet).lineLimit(1)
                Spacer(minLength: 0)
                Text(finding.value).monospacedDigit().foregroundStyle(Color.quiet)
                Image(systemName: "chevron.right").font(.system(size: 10, weight: .medium)).foregroundStyle(Color.quiet)
                    .accessibilityHidden(true)
            }
            .modifier(RowBackground())
        }
        .buttonStyle(.plain)
        .onHover(perform: onHover)
    }
}

// MARK: - Crumbs

struct Crumb: Identifiable, Hashable {
    let id: URL
    let title: String
    let size: Int64
    let tool: Tool
    let safety: Safety
    var isSafe: Bool { safety.isSafe }

    /// Everything the tools found, once each. Your own large files and startup items aren't crumbs.
    static func all(in tools: [Tool: ToolState]) -> [Crumb] {
        var seen = Set<String>()
        return Tool.allCases.filter { $0 != .large && $0 != .startup }.flatMap { tool in
            (tools[tool]?.items ?? []).filter { seen.insert($0.url.path).inserted }
                .map { Crumb(id: $0.id, title: $0.title, size: $0.size, tool: tool, safety: $0.safety) }
        }
    }
}

/// Crumbs packed into a loose, wide pile. Worked out once, then scaled to fit the window.
struct Pile {
    struct Placed: Identifiable {
        var id: URL { crumb.id }
        let crumb: Crumb
        let x: Double
        let y: Double
        let radius: Double
        /// Each crumb sits at its own angle, the same every time.
        var turn: Double {
            Double(crumb.id.path.unicodeScalars.reduce(0) { ($0 &* 31 &+ Int($1.value)) % 6_283 }) / 1_000
        }
    }

    private(set) var crumbs: [Placed] = []
    private(set) var middle = CGPoint.zero
    private var width = 1.0
    private var height = 1.0

    init() {}

    init(_ all: [Crumb]) {
        // Anything smaller would only be dust.
        let shown = all.filter { $0.size >= 1_000_000 }.sorted { $0.size > $1.size }.prefix(70)
        guard let largest = shown.first?.size else { return }
        for crumb in shown {
            // Area follows size, down to the smallest crumb you can still point at.
            let radius = max(100 * (Double(crumb.size) / Double(largest)).squareRoot(), 7)
            let spot = spot(for: radius)
            crumbs.append(Placed(crumb: crumb, x: spot.x, y: spot.y, radius: radius))
        }
        let left = crumbs.map { $0.x - $0.radius }.min()!, right = crumbs.map { $0.x + $0.radius }.max()!
        let top = crumbs.map { $0.y - $0.radius }.min()!, bottom = crumbs.map { $0.y + $0.radius }.max()!
        (width, height) = (right - left, bottom - top)
        middle = CGPoint(x: (left + right) / 2, y: (top + bottom) / 2)
    }

    func scale(toFit size: CGSize) -> Double {
        // A lone small crumb shouldn't fill the window.
        min((size.width - 16) / width, (size.height - 16) / height, 1)
    }

    /// The free spot nearest the middle that touches two crumbs already there.
    private func spot(for radius: Double) -> CGPoint {
        let gap = 9.0
        guard let first = crumbs.first else { return .zero }
        // Build around the weight of the pile so far, so it doesn't lean to one side.
        let weight = crumbs.reduce(0) { $0 + $1.radius * $1.radius }
        let centerX = crumbs.reduce(0) { $0 + $1.x * $1.radius * $1.radius } / weight
        let centerY = crumbs.reduce(0) { $0 + $1.y * $1.radius * $1.radius } / weight
        if crumbs.count == 1 { return CGPoint(x: first.radius + radius + gap, y: radius * 0.3) }
        var best: (point: CGPoint, cost: Double)?
        for i in crumbs.indices {
            for j in crumbs.indices where j > i {
                let (a, b) = (crumbs[i], crumbs[j])
                let (ra, rb) = (a.radius + radius + gap, b.radius + radius + gap)
                let (dx, dy) = (b.x - a.x, b.y - a.y)
                let distance = (dx * dx + dy * dy).squareRoot()
                guard distance > 0, distance < ra + rb, distance > abs(ra - rb) else { continue }
                let along = (ra * ra - rb * rb + distance * distance) / (2 * distance)
                let off = max(0, ra * ra - along * along).squareRoot()
                for side in [1.0, -1.0] {
                    let point = CGPoint(x: a.x + (along * dx - side * off * dy) / distance,
                                        y: a.y + (along * dy + side * off * dx) / distance)
                    // Sideways is cheaper, so the pile spreads to fill a wide space.
                    let (fromX, fromY) = (point.x - centerX, point.y - centerY)
                    let cost = fromX * fromX * 0.09 + fromY * fromY
                    guard cost < best?.cost ?? .infinity else { continue }
                    let isFree = crumbs.allSatisfy { other in
                        let (x, y) = (other.x - point.x, other.y - point.y)
                        let reach = other.radius + radius + gap - 0.01
                        return x * x + y * y >= reach * reach
                    }
                    if isFree { best = (point, cost) }
                }
            }
        }
        return best?.point ?? CGPoint(x: (crumbs.map { $0.x + $0.radius }.max() ?? 0) + radius + gap, y: 0)
    }
}

/// The soft three-cornered crumb from the app icon.
struct CrumbShape: Shape {
    let turn: Double

    func path(in rect: CGRect) -> Path {
        let softness = 0.085
        let radius = min(rect.width, rect.height) / 2 / (1 + softness)
        return Path { path in
            for step in 0..<72 {
                let angle = Double(step) / 72 * 2 * .pi
                let distance = radius * (1 + softness * cos(3 * (angle - turn)))
                let point = CGPoint(x: rect.midX + distance * cos(angle), y: rect.midY + distance * sin(angle))
                if step == 0 { path.move(to: point) } else { path.addLine(to: point) }
            }
            path.closeSubpath()
        }
    }
}
