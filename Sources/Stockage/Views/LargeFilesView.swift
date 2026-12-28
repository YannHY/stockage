import SwiftUI

enum FileKindFilter: String, CaseIterable, Identifiable {
    case all = "Tous"
    case video = "Vidéos"
    case installer = "Images disque"
    case archive = "Archives"
    case media = "Photos et audio"
    case other = "Autres"
    var id: Self { self }

    private static let extensions: [FileKindFilter: Set<String>] = [
        .video: ["mov", "mp4", "m4v", "mkv", "avi", "webm", "mts", "braw", "r3d"],
        .installer: ["dmg", "iso", "pkg", "mpkg", "xip", "img", "ipsw", "sparseimage", "vmdk", "qcow2", "raw", "vdi"],
        .archive: ["zip", "tar", "gz", "tgz", "bz2", "xz", "7z", "rar", "zst"],
        .media: ["jpg", "jpeg", "png", "heic", "tif", "tiff", "psd", "cr2", "cr3", "nef", "arw", "dng",
                 "mp3", "wav", "aif", "aiff", "flac", "m4a", "caf"],
    ]

    func matches(_ name: String) -> Bool {
        let ext = (name as NSString).pathExtension.lowercased()
        switch self {
        case .all: return true
        case .other: return !Self.extensions.values.contains { $0.contains(ext) }
        default: return Self.extensions[self]?.contains(ext) ?? false
        }
    }
}

struct LargeFilesView: View {
    @Environment(AppModel.self) private var model
    @State private var threshold: Int64 = 100_000_000
    @State private var kind: FileKindFilter = .all
    @State private var search = ""
    @State private var selection = Set<FileNode.ID>()
    @State private var sortOrder = [KeyPathComparator(\FileNode.size, order: .reverse)]
    @State private var justCopied = false

    private let thresholds: [(Int64, String)] = [
        (50_000_000, "50 Mo"), (100_000_000, "100 Mo"), (500_000_000, "500 Mo"), (1_000_000_000, "1 Go"),
    ]

    var body: some View {
        let _ = model.revision
        let rows = filteredRows
        Group {
            if model.tree == nil {
                if model.isScanning { ScanProgressPanel() } else {
                    ContentUnavailableView("Aucune analyse", systemImage: "doc.text.magnifyingglass",
                                           description: Text("Analysez un dossier pour lister ses gros fichiers."))
                }
            } else {
                VStack(spacing: 0) {
                    filters
                    Divider()
                    table(rows)
                    Divider()
                    footer(rows)
                }
            }
        }
        .navigationTitle("Gros fichiers")
        .searchable(text: $search, placement: .toolbar, prompt: "Filtrer par nom")
    }

    private var filteredRows: [FileNode] {
        let all = model.tree?.files(minSize: threshold) ?? []
        return all
            .filter { kind.matches($0.name) }
            .filter { search.isEmpty || $0.name.localizedCaseInsensitiveContains(search) }
            .sorted(using: sortOrder)
    }

    private var filters: some View {
        HStack(spacing: 16) {
            Picker("Taille minimale", selection: $threshold) {
                ForEach(thresholds, id: \.0) { Text($0.1).tag($0.0) }
            }
            .pickerStyle(.segmented)
            .frame(maxWidth: 340)
            Picker("Type", selection: $kind) {
                ForEach(FileKindFilter.allCases) { Text($0.rawValue).tag($0) }
            }
            .frame(maxWidth: 220)
            Spacer()
            ScanStatusChip()
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
    }

    private func table(_ rows: [FileNode]) -> some View {
        Table(rows, selection: $selection, sortOrder: $sortOrder) {
            TableColumn("Nom", value: \.name) { node in
                HStack(spacing: 8) {
                    FileIcon(url: node.url, size: 18)
                    Text(node.name).lineLimit(1).truncationMode(.middle)
                }
            }
            .width(min: 200, ideal: 320)
            TableColumn("Taille", value: \.size) { node in
                Text(node.size.bytes).monospacedDigit()
            }
            .width(min: 70, ideal: 90, max: 120)
            TableColumn("Modifié", value: \.modifiedOrDistant) { node in
                Text(node.modified?.formatted(date: .abbreviated, time: .omitted) ?? "—")
                    .foregroundStyle(.secondary)
            }
            .width(min: 80, ideal: 110, max: 140)
            TableColumn("Emplacement") { node in
                Text(node.locationDescription)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
        }
        .contextMenu(forSelectionType: FileNode.ID.self) { ids in
            ItemActions(urls: nodes(for: ids, in: rows).map(\.url))
        } primaryAction: { ids in
            FileOps.reveal(nodes(for: ids, in: rows).map(\.url))
        }
        .onDeleteCommand { model.requestDeletion(nodes(for: selection, in: rows).map(\.url)) }
        .onCopyCommand {
            let selected = nodes(for: selection, in: rows)
            return selected.isEmpty ? [] : [NSItemProvider(object: report(selected) as NSString)]
        }
    }

    private func footer(_ rows: [FileNode]) -> some View {
        let selected = nodes(for: selection, in: rows)
        let total = rows.reduce(Int64(0)) { $0 + $1.size }
        let selectedTotal = selected.reduce(Int64(0)) { $0 + $1.size }
        return HStack {
            Text(selected.isEmpty
                 ? "\(rows.count.formatted()) fichiers · \(total.bytes)"
                 : "\(selected.count) sélectionné\(selected.count > 1 ? "s" : "") · \(selectedTotal.bytes)")
                .monospacedDigit()
                .foregroundStyle(.secondary)
            copyButton(selected.isEmpty ? rows : selected, isSelection: !selected.isEmpty)
            Spacer()
            Button("Afficher dans le Finder") { FileOps.reveal(selected.map(\.url)) }
                .disabled(selected.isEmpty)
            Button("Mettre à la corbeille…", role: .destructive) { model.requestDeletion(selected.map(\.url)) }
                .disabled(selected.isEmpty)
        }
        .padding(12)
    }

    private func copyButton(_ files: [FileNode], isSelection: Bool) -> some View {
        Button {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(report(files), forType: .string)
            justCopied = true
            Task {
                try? await Task.sleep(for: .seconds(1.5))
                justCopied = false
            }
        } label: {
            Label("Copier la liste", systemImage: justCopied ? "checkmark" : "doc.on.doc")
                .labelStyle(.iconOnly)
                .contentTransition(.symbolEffect(.replace))
        }
        .buttonStyle(.borderless)
        .disabled(files.isEmpty)
        .help(isSelection
              ? "Copier les fichiers sélectionnés en texte, pour demander à Claude ce qui peut être supprimé"
              : "Copier la liste en texte, pour demander à Claude ce qui peut être supprimé")
    }

    /// Plain-text listing to paste elsewhere: sizes, dates and full paths (home abbreviated to ~).
    private func report(_ files: [FileNode]) -> String {
        var lines = ["Taille | Modifié | Chemin"]
        for file in files {
            let date = file.modified?.formatted(.iso8601.year().month().day()) ?? "—"
            lines.append("\(file.size.bytes) | \(date) | \(file.path.abbreviatingHome)")
        }
        return lines.joined(separator: "\n")
    }

    private func nodes(for ids: Set<FileNode.ID>, in rows: [FileNode]) -> [FileNode] {
        rows.filter { ids.contains($0.id) }
    }
}
