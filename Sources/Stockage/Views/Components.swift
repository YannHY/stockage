import StockageCore
import SwiftUI

// MARK: - Surfaces

struct CardBackground: ViewModifier {
    func body(content: Content) -> some View {
        content
            .background {
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .fill(Color(nsColor: .controlBackgroundColor))
                    .shadow(color: .black.opacity(0.06), radius: 3, y: 1)
            }
            .overlay {
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .strokeBorder(Color.primary.opacity(0.06))
            }
    }
}

extension View {
    func card() -> some View { modifier(CardBackground()) }
}

/// Rounded colored square with a white symbol, like System Settings.
struct IconSquare: View {
    let symbol: String
    let color: Color
    var size: CGFloat = 30

    var body: some View {
        RoundedRectangle(cornerRadius: size * 0.27, style: .continuous)
            .fill(color.gradient)
            .frame(width: size, height: size)
            .overlay {
                Image(systemName: symbol)
                    .font(.system(size: size * 0.48, weight: .semibold))
                    .foregroundStyle(.white)
            }
    }
}

struct SectionTitle: View {
    let text: String
    init(_ text: String) { self.text = text }

    var body: some View {
        Text(text)
            .font(.headline)
            .padding(.leading, 6)
    }
}

/// A row inside a card list, with an inset separator below it.
struct CardRow<Leading: View, Trailing: View>: View {
    let title: String
    var subtitle: String?
    var showsDivider = true
    var action: (() -> Void)?
    @ViewBuilder let leading: () -> Leading
    @ViewBuilder let trailing: () -> Trailing
    @State private var isHovered = false

    var body: some View {
        Button {
            action?()
        } label: {
            HStack(spacing: 12) {
                leading()
                VStack(alignment: .leading, spacing: 1) {
                    Text(title).lineLimit(1).truncationMode(.middle)
                    if let subtitle {
                        Text(subtitle)
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                }
                Spacer(minLength: 8)
                trailing()
                Image(systemName: "chevron.right")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.tertiary)
                    .opacity(action == nil ? 0 : 1)
            }
            .padding(.horizontal, 16)
            .frame(minHeight: subtitle == nil ? 50 : 58)
            .background(isHovered && action != nil ? Color.primary.opacity(0.04) : .clear)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .overlay(alignment: .bottom) {
            if showsDivider { Divider().padding(.leading, 58) }
        }
    }
}

// MARK: - Bars and legends

struct SegmentedBar: View {
    struct Segment: Identifiable {
        let id: String
        let value: Double
        let color: Color
    }

    let segments: [Segment]
    var height: CGFloat = 18

    var body: some View {
        GeometryReader { geometry in
            let visible = segments.filter { $0.value > 0 }
            let total = max(visible.reduce(0) { $0 + $1.value }, 1)
            let gaps = CGFloat(max(visible.count - 1, 0)) * 2
            HStack(spacing: 2) {
                ForEach(visible) { segment in
                    Rectangle()
                        .fill(segment.color.gradient)
                        .frame(width: max(0, (geometry.size.width - gaps) * segment.value / total))
                }
            }
        }
        .frame(height: height)
        .clipShape(RoundedRectangle(cornerRadius: height / 3.5, style: .continuous))
    }
}

/// Wraps its children onto as many lines as needed.
struct FlowLayout: Layout {
    var spacing: CGFloat = 16
    var lineSpacing: CGFloat = 8

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? .infinity
        var x: CGFloat = 0, y: CGFloat = 0, lineHeight: CGFloat = 0, maxX: CGFloat = 0
        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if x > 0 && x + size.width > width {
                x = 0
                y += lineHeight + lineSpacing
                lineHeight = 0
            }
            x += size.width + spacing
            maxX = max(maxX, x - spacing)
            lineHeight = max(lineHeight, size.height)
        }
        return CGSize(width: maxX, height: y + lineHeight)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX, y = bounds.minY, lineHeight: CGFloat = 0
        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if x > bounds.minX && x + size.width > bounds.maxX {
                x = bounds.minX
                y += lineHeight + lineSpacing
                lineHeight = 0
            }
            subview.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(size))
            x += size.width + spacing
            lineHeight = max(lineHeight, size.height)
        }
    }
}

struct LegendItem: View {
    let title: String
    let color: Color

    var body: some View {
        HStack(spacing: 6) {
            Circle().fill(color).frame(width: 9, height: 9)
            Text(title)
        }
    }
}

// MARK: - Status

struct FullDiskAccessBanner: View {
    var body: some View {
        HStack(spacing: 14) {
            IconSquare(symbol: "lock.shield.fill", color: .orange, size: 34)
            VStack(alignment: .leading, spacing: 2) {
                Text("Accès complet au disque recommandé").font(.headline)
                Text("Sans lui, les conteneurs d'apps, Mail, Docker et les sauvegardes iPhone restent invisibles.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer()
            Button("Ouvrir Réglages") { Permissions.openFullDiskAccessSettings() }
        }
        .padding(16)
        .card()
    }
}

struct ScanProgressPanel: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        VStack(spacing: 14) {
            ProgressView().controlSize(.large)
            Text("Analyse du dossier personnel…").font(.title3.weight(.semibold))
            Text("\(model.progress.files.formatted()) fichiers · \(model.progress.bytes.bytes)")
                .monospacedDigit()
                .foregroundStyle(.secondary)
            Button("Annuler") { model.cancelScan() }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// Small inline status shown while a rescan runs over an existing tree.
struct ScanStatusChip: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        if model.isScanning {
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text("\(model.progress.files.formatted()) fichiers · \(model.progress.bytes.bytes)")
                    .monospacedDigit()
            }
            .font(.caption)
            .foregroundStyle(.secondary)
        } else if model.treeIsStale {
            Button {
                model.scanHome()
            } label: {
                Label("Réanalyser pour mettre à jour", systemImage: "arrow.clockwise")
            }
            .font(.caption)
            .controlSize(.small)
        }
    }
}

// MARK: - Files

struct FileIcon: View {
    let url: URL
    var size: CGFloat = 18

    var body: some View {
        Image(nsImage: IconCache.icon(forPath: url.cleanPath))
            .resizable()
            .frame(width: size, height: size)
    }
}

/// Shared context-menu actions for files and folders.
struct ItemActions: View {
    @Environment(AppModel.self) private var model
    let urls: [URL]

    var body: some View {
        if !urls.isEmpty {
            if urls.count == 1, let url = urls.first {
                if isBrowsableFolder(url) {
                    Button("Explorer") { model.explore(url) }
                }
                Button("Ouvrir") { FileOps.open(url) }
            }
            Button("Afficher dans le Finder") { FileOps.reveal(urls) }
            Button("Copier le chemin") { FileOps.copyPaths(urls) }
            Divider()
            Button("Mettre à la corbeille…", role: .destructive) { model.requestDeletion(urls) }
        }
    }

    private func isBrowsableFolder(_ url: URL) -> Bool {
        let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .isPackageKey])
        return values?.isDirectory == true && values?.isPackage != true
    }
}
