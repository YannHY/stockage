import StockageCore
import SwiftUI

struct OverviewView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let categories = model.categories
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                updateBanner
                if let volume = model.volume { diskCard(volume, categories: categories) }
                if !model.hasFullDiskAccess { FullDiskAccessBanner() }
                cleanupSuggestion
                folderHistory
                HStack(alignment: .top, spacing: 20) {
                    VStack(alignment: .leading, spacing: 10) {
                        SectionTitle("Catégories")
                        categoryList(categories)
                    }
                    VStack(alignment: .leading, spacing: 10) {
                        SectionTitle("Plus gros dossiers")
                        biggestFolders
                    }
                }
                footnote
            }
            .padding(.horizontal, 24)
            .padding(.vertical, 18)
            .frame(maxWidth: 1180)
            .frame(maxWidth: .infinity)
        }
        .navigationTitle("Vue d'ensemble")
        .navigationSubtitle(model.volume.map { "\($0.availableForImportantUsage.bytes) disponibles" } ?? "")
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button { model.refreshAll() } label: {
                    Label("Tout réanalyser", systemImage: "arrow.clockwise")
                }
                .help("Réanalyser le disque et les éléments à nettoyer")
            }
        }
    }

    // MARK: Update

    @ViewBuilder
    private var updateBanner: some View {
        if let version = model.updates.available, let current = model.updates.current {
            HStack(spacing: 14) {
                IconSquare(symbol: "arrow.down.circle.fill", color: .blue, size: 34)
                VStack(alignment: .leading, spacing: 1) {
                    Text("Stockage \(version.description) est disponible").font(.headline)
                    Text("Vous utilisez la version \(current.description).")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Link("Voir sur GitHub", destination: UpdateChecker.releasesPage)
                    .buttonStyle(.bordered)
            }
            .padding(16)
            .card()
        }
    }

    // MARK: Disk

    private func diskCard(_ volume: VolumeInfo, categories: [CategoryEntry]) -> some View {
        let measured = categories.filter { ($0.size ?? 0) > 0 }
        let measuredTotal = measured.reduce(Int64(0)) { $0 + ($1.size ?? 0) }
        // Until the scan finishes, the unmeasured part of the disk shows as one neutral segment.
        let unmeasured = categories.contains { $0.size == nil } ? max(0, volume.occupied - measuredTotal) : 0
        let segments = measured.map { SegmentedBar.Segment(id: $0.id, value: Double($0.size ?? 0), color: $0.color) }
            + [SegmentedBar.Segment(id: "pending", value: Double(unmeasured), color: Color.secondary.opacity(0.45)),
               SegmentedBar.Segment(id: "free", value: Double(volume.available), color: Color.primary.opacity(0.09))]
        return VStack(alignment: .leading, spacing: 18) {
            HStack(alignment: .center, spacing: 14) {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(LinearGradient(colors: [Color(white: 0.62), Color(white: 0.42)], startPoint: .top, endPoint: .bottom))
                    .frame(width: 50, height: 50)
                    .overlay {
                        Image(systemName: "internaldrive.fill").font(.system(size: 24)).foregroundStyle(.white)
                    }
                VStack(alignment: .leading, spacing: 3) {
                    Text(volume.name).font(.title2.weight(.semibold))
                    Text("\(volume.used.bytes) utilisés sur \(volume.total.bytes)")
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                }
                Spacer()
                VStack(alignment: .trailing, spacing: 0) {
                    Text(volume.availableForImportantUsage.bytes)
                        .font(.system(size: 30, weight: .bold, design: .rounded))
                        .monospacedDigit()
                        .contentTransition(.numericText())
                    Text("disponibles").foregroundStyle(.secondary)
                }
            }
            SegmentedBar(segments: segments, height: 30)
            FlowLayout(spacing: 18, lineSpacing: 8) {
                ForEach(measured) { LegendItem(title: $0.title, color: $0.color) }
                if unmeasured > 0 { LegendItem(title: "Analyse en cours…", color: Color.secondary.opacity(0.45)) }
                LegendItem(title: "Libre", color: Color.primary.opacity(0.18))
            }
            .font(.callout)
        }
        .padding(22)
        .card()
    }

    @ViewBuilder
    private var cleanupSuggestion: some View {
        let cleanup = model.cleanup
        if !cleanup.isAnalyzing, cleanup.safeSelectedSize > 1_000_000_000 {
            HStack(spacing: 14) {
                IconSquare(symbol: "sparkles", color: .pink, size: 34)
                VStack(alignment: .leading, spacing: 1) {
                    Text("\(cleanup.safeSelectedSize.bytes) récupérables sans risque").font(.headline)
                    Text("Caches, journaux et fichiers de développement régénérables.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button("Passer en revue") { model.section = .cleanup }
                    .buttonStyle(.borderedProminent)
            }
            .padding(16)
            .card()
        }
    }

    // MARK: History

    /// Hidden during a scan: what it shows is about to change.
    @ViewBuilder
    private var folderHistory: some View {
        if model.scanState == .done, let history = model.history {
            switch history {
            case .nothingToCompare:
                Text("Stockage pourra montrer ce qui a changé lors d'une prochaine analyse, à partir de demain.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(16)
                    .card()
            case .changes(let changes):
                VStack(alignment: .leading, spacing: 10) {
                    SectionTitle(changes.title)
                    changesCard(changes)
                }
            }
        }
    }

    /// Read-only on purpose: a folder that grew is not a folder to delete.
    private func changesCard(_ changes: FolderChanges) -> some View {
        VStack(spacing: 0) {
            CardRow(title: "Dossier personnel",
                    subtitle: changes.folders.isEmpty ? "Aucun dossier n'a beaucoup grossi." : nil,
                    showsDivider: !changes.folders.isEmpty) {
                IconSquare(symbol: "chart.line.uptrend.xyaxis", color: .teal)
            } trailing: {
                Text(changes.totalChange.signedBytes)
                    .fontWeight(.semibold)
                    .monospacedDigit()
            }
            ForEach(Array(changes.folders.enumerated()), id: \.element.path) { index, folder in
                let url = folder.path.isEmpty ? model.home : model.home.appending(path: folder.path, directoryHint: .isDirectory)
                CardRow(title: folder.path.isEmpty ? "Départ" : url.lastPathComponent,
                        subtitle: folder.path.isEmpty ? nil : url.deletingLastPathComponent().cleanPath.abbreviatingHome,
                        showsDivider: index < changes.folders.count - 1,
                        action: { showInExplorer(url) }) {
                    FileIcon(url: url, size: 30)
                } trailing: {
                    Text(folder.growth.signedBytes)
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                }
            }
        }
        .card()
    }

    /// A package, such as a photo library, is shown in its folder: its inner files are not to be browsed.
    private func showInExplorer(_ url: URL) {
        let isPackage = (try? url.resourceValues(forKeys: [.isPackageKey]))?.isPackage == true
        model.explore(isPackage ? url.deletingLastPathComponent() : url)
    }

    // MARK: Lists

    private func categoryList(_ categories: [CategoryEntry]) -> some View {
        VStack(spacing: 0) {
            ForEach(Array(categories.enumerated()), id: \.element.id) { index, category in
                CardRow(title: category.title, showsDivider: index < categories.count - 1,
                        action: category.url.map { url in { model.explore(url) } }) {
                    IconSquare(symbol: category.symbol, color: category.color)
                } trailing: {
                    Text(category.size?.bytes ?? "—")
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                }
            }
        }
        .card()
    }

    @ViewBuilder
    private var biggestFolders: some View {
        let folders = model.biggestFolders
        VStack(spacing: 0) {
            if folders.isEmpty {
                VStack(spacing: 10) {
                    if model.isScanning {
                        ProgressView()
                        Text("Analyse du dossier personnel…").font(.headline)
                        Text("\(model.progress.files.formatted()) fichiers · \(model.progress.bytes.bytes)")
                            .foregroundStyle(.secondary)
                            .monospacedDigit()
                    } else {
                        Text("Aucune analyse").foregroundStyle(.secondary)
                        Button("Analyser") { model.scanHome() }
                    }
                }
                .frame(maxWidth: .infinity, minHeight: 240)
            } else {
                ForEach(Array(folders.enumerated()), id: \.element.id) { index, folder in
                    CardRow(title: folder.name, subtitle: folder.location, showsDivider: index < folders.count - 1,
                            action: { model.explore(folder.url) }) {
                        FileIcon(url: folder.url, size: 30)
                    } trailing: {
                        Text(folder.size.bytes)
                            .foregroundStyle(.secondary)
                            .monospacedDigit()
                    }
                    .contextMenu { ItemActions(urls: [folder.url]) }
                }
            }
        }
        .card()
    }

    @ViewBuilder
    private var footnote: some View {
        if let volume = model.volume {
            Text("« Disponible » compte, comme le Finder, \(volume.purgeable.bytes) d'espace purgeable que macOS libère quand il en a besoin (instantanés Time Machine locaux, copies iCloud, caches). « Système et autres » est ce qui reste une fois retirés le dossier personnel, les applications et les runtimes de simulateurs : macOS, mémoire virtuelle, autres comptes et instantanés.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 6)
        }
    }
}

extension FolderChanges {
    /// "Depuis le 3 mars", "Depuis le 1er mars".
    var title: String {
        let french = Locale(identifier: "fr_FR")
        let day = Calendar(identifier: .gregorian).component(.day, from: since)
        return "Depuis le \(day == 1 ? "1er" : "\(day)") " + since.formatted(.dateTime.month(.wide).locale(french))
    }
}

extension Int64 {
    /// "+ 12,3 Go", "- 4 Go".
    var signedBytes: String {
        self == 0 ? bytes : (self > 0 ? "+ " : "- ") + Int64(clamping: magnitude).bytes
    }
}
