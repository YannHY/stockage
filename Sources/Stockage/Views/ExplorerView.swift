import StockageCore
import SwiftUI

struct ExplorerView: View {
    @Environment(AppModel.self) private var model
    @State private var hovered: URL?

    var body: some View {
        @Bindable var explorer = model.explorer
        let items = explorer.visibleItems
        let colors = colorMap(items)

        HStack(spacing: 16) {
            treemapCard(items, colors: colors)
                .frame(minWidth: 380)
            listCard(items, colors: colors)
                .frame(minWidth: 320, idealWidth: 430, maxWidth: 520)
        }
        .padding(.horizontal, 20)
        .padding(.top, 14)
        .safeAreaInset(edge: .bottom, spacing: 0) {
            Breadcrumb(url: explorer.url, home: model.home)
        }
        .navigationTitle(explorer.title)
        .navigationSubtitle(subtitle)
        .searchable(text: $explorer.search, placement: .toolbar, prompt: "Filtrer")
        .toolbar {
            ToolbarItemGroup(placement: .navigation) {
                Button { explorer.goBack() } label: { Label("Précédent", systemImage: "chevron.left") }
                    .disabled(!explorer.canGoBack)
                    .help("Précédent")
                Button { explorer.goForward() } label: { Label("Suivant", systemImage: "chevron.right") }
                    .disabled(!explorer.canGoForward)
                    .help("Suivant")
            }
            ToolbarItem(placement: .primaryAction) {
                Button { model.requestDeletion(Array(explorer.selection)) } label: {
                    Label("Mettre à la corbeille", systemImage: "trash")
                }
                .disabled(explorer.selection.isEmpty)
                .help("Mettre la sélection à la corbeille")
            }
            if #available(macOS 26.0, *) {
                ToolbarSpacer(.fixed, placement: .primaryAction)
            }
            ToolbarItem(placement: .primaryAction) {
                Button { explorer.reload() } label: { Label("Mesurer à nouveau", systemImage: "arrow.clockwise") }
                    .help("Mesurer à nouveau ce dossier")
            }
        }
    }

    private var subtitle: String {
        let explorer = model.explorer
        if explorer.isListing { return "Lecture…" }
        let count = explorer.items.count
        let items = "\(count.formatted()) élément\(count > 1 ? "s" : "")"
        return explorer.pending > 0 ? "\(items) · mesure…" : "\(items) · \(explorer.totalSize.bytes)"
    }

    /// Same color for a tile and its list bar, by rank.
    private func colorMap(_ items: [ExplorerItem]) -> [URL: Color] {
        var map: [URL: Color] = [:]
        for (index, item) in items.filter({ ($0.size ?? 0) > 0 }).enumerated() {
            map[item.url] = TreemapPalette.color(at: index)
        }
        return map
    }

    private func open(_ url: URL) {
        let explorer = model.explorer
        guard let item = explorer.items.first(where: { $0.url == url }) else { return }
        if item.canEnter { explorer.go(to: url) } else { FileOps.reveal([url]) }
    }

    // MARK: Treemap

    @ViewBuilder
    private func treemapCard(_ items: [ExplorerItem], colors: [URL: Color]) -> some View {
        let explorer = model.explorer
        let entries = items.compactMap { item -> TreemapEntry? in
            guard let size = item.size, size > 0, let color = colors[item.url] else { return nil }
            return TreemapEntry(id: item.url, name: item.name, size: size, color: color)
        }
        Group {
            if let error = explorer.error {
                ContentUnavailableView("Lecture impossible", systemImage: "lock", description: Text(error))
            } else if explorer.isListing || (entries.isEmpty && explorer.pending > 0) {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if entries.isEmpty {
                ContentUnavailableView(explorer.search.isEmpty ? "Dossier vide" : "Aucun résultat",
                                       systemImage: "folder")
            } else {
                TreemapView(entries: entries, selection: explorer.selection, hovered: $hovered,
                            onSelect: { explorer.selection = [$0] }, onOpen: open)
                    .padding(8)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .card()
    }

    // MARK: List

    private func listCard(_ items: [ExplorerItem], colors: [URL: Color]) -> some View {
        @Bindable var explorer = model.explorer
        let largest = items.compactMap(\.size).max() ?? 0
        return Table(items, selection: $explorer.selection) {
            TableColumn("Nom") { item in
                HStack(spacing: 8) {
                    FileIcon(url: item.url, size: 18)
                    Text(item.name).lineLimit(1).truncationMode(.middle)
                }
                .onHover { inside in
                    if inside { hovered = item.url } else if hovered == item.url { hovered = nil }
                }
            }
            TableColumn("") { item in
                SizeBar(fraction: largest > 0 ? Double(item.size ?? 0) / Double(largest) : 0,
                        color: colors[item.url] ?? .secondary, isMeasuring: item.size == nil)
            }
            .width(90)
            TableColumn("Taille") { item in
                Group {
                    if let size = item.size {
                        Text(size.bytes)
                    } else {
                        ProgressView().controlSize(.mini)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .trailing)
                .monospacedDigit()
            }
            .width(76)
        }
        .alternatingRowBackgrounds(.disabled)
        .scrollContentBackground(.hidden)
        .contextMenu(forSelectionType: URL.self) { urls in
            ItemActions(urls: Array(urls))
        } primaryAction: { urls in
            if urls.count == 1, let url = urls.first { open(url) }
        }
        .onDeleteCommand { model.requestDeletion(Array(explorer.selection)) }
        .padding(.vertical, 6)
        .card()
    }
}

private struct SizeBar: View {
    let fraction: Double
    let color: Color
    let isMeasuring: Bool

    var body: some View {
        GeometryReader { geometry in
            Capsule().fill(Color.primary.opacity(0.08))
                .overlay(alignment: .leading) {
                    if !isMeasuring {
                        Capsule().fill(color.gradient)
                            .frame(width: max(4, geometry.size.width * fraction))
                    }
                }
        }
        .frame(height: 6)
    }
}

private struct Breadcrumb: View {
    @Environment(AppModel.self) private var model
    let url: URL
    let home: URL

    var body: some View {
        let crumbs = components
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                ForEach(Array(crumbs.enumerated()), id: \.offset) { index, crumb in
                    if index > 0 {
                        Image(systemName: "chevron.right").font(.caption2).foregroundStyle(.tertiary)
                    }
                    Button {
                        model.explorer.go(to: crumb.url)
                    } label: {
                        HStack(spacing: 4) {
                            if let symbol = crumb.symbol {
                                Image(systemName: symbol).foregroundStyle(Color.accentColor)
                            }
                            Text(crumb.title)
                                .fontWeight(index == crumbs.count - 1 ? .semibold : .regular)
                                .foregroundStyle(index == crumbs.count - 1 ? .primary : .secondary)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 24)
        }
        .font(.callout)
        .frame(height: 40)
    }

    private var components: [(title: String, url: URL, symbol: String?)] {
        let path = url.cleanPath
        let homePath = home.cleanPath
        var crumbs: [(String, URL, String?)] = []
        var base: URL
        var relative: [Substring]
        if path == homePath || path.hasPrefix(homePath + "/") {
            crumbs.append(("Départ", home, "house.fill"))
            base = home
            relative = path.dropFirst(homePath.count).split(separator: "/")
        } else {
            let root = URL(filePath: "/", directoryHint: .isDirectory)
            crumbs.append((model.volume?.name ?? "Macintosh HD", root, "internaldrive.fill"))
            base = root
            relative = path.split(separator: "/")
        }
        for component in relative {
            base = base.appending(path: String(component), directoryHint: .isDirectory)
            crumbs.append((String(component), base, nil))
        }
        return crumbs
    }
}
