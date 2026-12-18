import AppKit
import SwiftUI

/// Crumbs is monochrome, apart from the Storage categories. Elsewhere colour means "have a look at this".
extension Color {
    static let sidebar = Color(light: 0xF5F5F5, dark: 0x161617)
    static let canvas = Color(light: 0xFFFFFF, dark: 0x1C1C1E)
    static let ink = Color(light: 0x1A1A1B, dark: 0xF2F2F2)
    static let quiet = Color(light: 0x6A6A6E, dark: 0x98989D)
    static let hover = Color(light: 0x000000, dark: 0xFFFFFF).opacity(0.05)
    static let selected = Color(light: 0x000000, dark: 0xFFFFFF).opacity(0.09)
    static let track = Color(light: 0x000000, dark: 0xFFFFFF).opacity(0.08)
    static let attention = Color(light: 0x9A5B00, dark: 0xE5A54B)

    init(light: Int, dark: Int) {
        self.init(nsColor: NSColor(name: nil) { appearance in
            let hex = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? dark : light
            return NSColor(
                srgbRed: CGFloat(hex >> 16 & 0xFF) / 255, green: CGFloat(hex >> 8 & 0xFF) / 255,
                blue: CGFloat(hex & 0xFF) / 255, alpha: 1
            )
        })
    }
}

enum Layout {
    static let sidebar: CGFloat = 248
    static let margin: CGFloat = 36
    /// Rows hang out by this much, so their text lines up with the title while the hover shape doesn't.
    static let rowInset: CGFloat = 12
}

// MARK: - Screen

/// Every screen: a title and total, a scrolling list, and a quiet row of actions.
struct Screen<Header: View, Content: View, Footer: View>: View {
    @ViewBuilder let header: Header
    @ViewBuilder let content: Content
    @ViewBuilder let footer: Footer

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
                .padding(.horizontal, Layout.margin)
                .padding(.top, 48)
                .padding(.bottom, 14)
            content.frame(maxWidth: .infinity, maxHeight: .infinity)
            HStack(spacing: 16) { footer }
                .frame(minHeight: 32)
                .padding(.horizontal, Layout.margin)
                .padding(.vertical, 18)
        }
    }
}

struct ScreenTitle: View {
    let title: String
    let detail: String
    /// Nil while it's still being worked out.
    let total: Int64?

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 24) {
            VStack(alignment: .leading, spacing: 6) {
                Text(title).font(.system(size: 22, weight: .semibold)).lineLimit(1)
                Text(detail).foregroundStyle(Color.quiet).lineLimit(2)
            }
            Spacer(minLength: 0)
            if let total {
                Text(Format.bytes(total)).font(.system(size: 22)).fixedSize()
            }
        }
    }
}

struct RowList<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) { content }
                .padding(.horizontal, Layout.margin - Layout.rowInset)
                .padding(.bottom, 12)
        }
        // A fixed scrollbar would push the right edge out of line with the title.
        .scrollIndicators(.never)
    }
}

struct Waiting: View {
    let text: String

    var body: some View {
        VStack(spacing: 12) {
            ProgressView().controlSize(.small)
            Text(text).foregroundStyle(Color.quiet)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

struct Nothing: View {
    let text: String

    var body: some View {
        Text(text).foregroundStyle(Color.quiet).frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

// MARK: - Rows

struct SectionTitle<Trailing: View>: View {
    let title: String
    var size: Int64?
    @ViewBuilder var trailing: Trailing

    var body: some View {
        HStack(spacing: 8) {
            Text(title).fontWeight(.medium)
            if let size { Text(Format.bytes(size)).foregroundStyle(Color.quiet) }
            Spacer()
            trailing
        }
        .padding(.horizontal, Layout.rowInset)
        .padding(.top, 22)
        .padding(.bottom, 6)
    }
}

/// Hover shape shared by every row.
struct RowBackground: ViewModifier {
    @State private var hovering = false

    func body(content: Content) -> some View {
        content
            .padding(.horizontal, Layout.rowInset)
            .padding(.vertical, 8)
            .background(hovering ? Color.hover : .clear, in: RoundedRectangle(cornerRadius: 8))
            .contentShape(Rectangle())
            .onHover { hovering = $0 }
    }
}

/// A file or folder you can tick.
struct FileRow<Trailing: View>: View {
    let url: URL
    let title: String
    var detail: String?
    var warning: String?
    var size: Int64
    var admin = false
    /// Nil hides the checkbox.
    var isOn: Binding<Bool>?
    var lock: String?
    @ViewBuilder var trailing: Trailing

    var body: some View {
        HStack(spacing: 12) {
            if let isOn {
                Toggle(title, isOn: isOn).toggleStyle(InkCheckbox())
            } else {
                Image(systemName: "lock")
                    .opacity(lock == nil ? 0 : 1)
                    .font(.system(size: 10))
                    .foregroundStyle(Color.quiet)
                    .frame(width: 16)
                    .accessibilityLabel(lock ?? "")
                    .accessibilityHidden(lock == nil)
            }
            Image(nsImage: NSWorkspace.shared.icon(forFile: url.path)).resizable().frame(width: 20, height: 20)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).lineLimit(1).truncationMode(.middle)
                if let detail, !detail.isEmpty {
                    Text(detail).font(.system(size: 11)).foregroundStyle(Color.quiet).lineLimit(1).truncationMode(.middle)
                }
                if let warning {
                    Text(warning).font(.system(size: 11)).foregroundStyle(Color.attention).lineLimit(2)
                }
            }
            Spacer(minLength: 12)
            trailing
            if admin {
                Image(systemName: "key").font(.system(size: 11)).foregroundStyle(Color.quiet)
                    .help("Needs your password").accessibilityLabel("Needs your password")
            }
            Text(Format.bytes(size)).monospacedDigit().foregroundStyle(Color.quiet).fixedSize()
                .frame(minWidth: 60, alignment: .trailing)
        }
        .modifier(RowBackground())
        .help(lock ?? url.path)
        .contextMenu {
            Button("Reveal in Finder") { NSWorkspace.shared.activateFileViewerSelecting([url]) }
            Button("Copy Path") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(url.path, forType: .string)
            }
        }
    }
}

// MARK: - Controls

struct InkCheckbox: ToggleStyle {
    func makeBody(configuration: Configuration) -> some View {
        Button { configuration.isOn.toggle() } label: {
            ZStack {
                RoundedRectangle(cornerRadius: 4.5)
                    .fill(configuration.isOn ? Color.ink : .clear)
                RoundedRectangle(cornerRadius: 4.5)
                    .strokeBorder(configuration.isOn ? Color.clear : Color.quiet.opacity(0.7), lineWidth: 1)
                if configuration.isOn {
                    Image(systemName: "checkmark").font(.system(size: 9, weight: .bold)).foregroundStyle(Color.canvas)
                }
            }
            .frame(width: 16, height: 16)
            .padding(6)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .padding(-6)
        .accessibilityRepresentation { Toggle(isOn: configuration.$isOn) { configuration.label } }
    }
}

extension Safety {
    var color: Color {
        switch self {
        case .safe: Color(light: 0x35A447, dark: 0x5CC466)
        case .review: Color(light: 0xD9A800, dark: 0xE5A54B)
        case .careful: Color(light: 0xE2403C, dark: 0xEE5550)
        }
    }
}

/// How safe something is to remove. Always a word, so it never depends on colour alone.
struct SafetyLabel: View {
    let safety: Safety

    var body: some View {
        HStack(spacing: 6) {
            Circle().fill(safety.color).frame(width: 6, height: 6).accessibilityHidden(true)
            Text(safety.title).font(.system(size: 11)).foregroundStyle(Color.quiet)
        }
        .frame(width: 84, alignment: .leading)
        .help(safety.reason)
    }
}

struct PrimaryButton: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .fontWeight(.medium)
            .foregroundStyle(isEnabled ? Color.canvas : Color.quiet)
            .padding(.horizontal, 16)
            .frame(height: 32)
            .background(isEnabled ? Color.ink : Color.track, in: RoundedRectangle(cornerRadius: 8))
            .opacity(configuration.isPressed ? 0.8 : 1)
            .contentShape(Rectangle())
            .fixedSize()
    }
}

/// Plain text that brightens under the pointer.
struct QuietButton: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled
    @State private var hovering = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .foregroundStyle(hovering && isEnabled ? Color.ink : Color.quiet)
            .opacity(isEnabled ? (configuration.isPressed ? 0.7 : 1) : 0.5)
            .padding(.vertical, 6)
            .contentShape(Rectangle())
            .onHover { hovering = $0 }
            .fixedSize()
    }
}
