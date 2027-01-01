import StockageCore
import SwiftUI

struct CleanupView: View {
    @Environment(AppModel.self) private var model
    @State private var confirming = false

    var body: some View {
        let cleanup = model.cleanup
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 24) {
                    if !model.hasFullDiskAccess { FullDiskAccessBanner() }
                    ForEach(CleanupGroup.allCases) { group in
                        VStack(alignment: .leading, spacing: 8) {
                            Text(group.rawValue)
                                .font(.headline)
                                .foregroundStyle(.secondary)
                                .padding(.leading, 4)
                            let categories = cleanup.categories(in: group)
                            VStack(spacing: 0) {
                                ForEach(Array(categories.enumerated()), id: \.element.id) { index, category in
                                    if index > 0 { Divider().padding(.leading, 74) }
                                    CategoryRow(category: category)
                                }
                            }
                            .card()
                        }
                    }
                }
                .padding(24)
                .frame(maxWidth: 1000)
                .frame(maxWidth: .infinity)
            }
            Divider()
            bottomBar
        }
        .navigationTitle("Nettoyage")
        .toolbar {
            ToolbarItem {
                Button { model.analyzeCleanup() } label: {
                    Label("Rechercher à nouveau", systemImage: "arrow.clockwise")
                }
                .disabled(cleanup.isAnalyzing || cleanup.isCleaning)
                .help("Rechercher à nouveau les éléments à nettoyer")
            }
        }
        .confirmationDialog(confirmationTitle, isPresented: $confirming, titleVisibility: .visible) {
            if cleanup.selectionHasRemovableItems {
                Button("Mettre à la corbeille") { model.runCleanup(permanently: false) }
                Button("Supprimer définitivement", role: .destructive) { model.runCleanup(permanently: true) }
            } else {
                Button("Nettoyer", role: .destructive) { model.runCleanup(permanently: true) }
            }
            Button("Annuler", role: .cancel) {}
        } message: {
            Text(confirmationMessage)
        }
    }

    private var bottomBar: some View {
        let cleanup = model.cleanup
        return HStack(spacing: 14) {
            if cleanup.isAnalyzing {
                ProgressView().controlSize(.small)
                Text("Recherche en cours…").foregroundStyle(.secondary)
            } else {
                VStack(alignment: .leading, spacing: 1) {
                    Text(cleanup.selectedSize.bytes)
                        .font(.title2.weight(.bold))
                        .monospacedDigit()
                        .contentTransition(.numericText())
                    Text("\(cleanup.selectedCount) élément\(cleanup.selectedCount > 1 ? "s" : "") sélectionné\(cleanup.selectedCount > 1 ? "s" : "")")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            Spacer()
            if cleanup.isCleaning {
                ProgressView().controlSize(.small)
                Text("Nettoyage…").foregroundStyle(.secondary)
            }
            Button {
                confirming = true
            } label: {
                Text("Nettoyer…").frame(minWidth: 90)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
            .disabled(cleanup.selectedCount == 0 || cleanup.isCleaning || cleanup.isAnalyzing)
            .keyboardShortcut(.return, modifiers: .command)
        }
        .padding(.horizontal, 24)
        .padding(.vertical, 12)
        .animation(.default, value: cleanup.selectedSize)
    }

    private var confirmationTitle: String {
        let cleanup = model.cleanup
        return "Nettoyer \(cleanup.selectedCount) élément\(cleanup.selectedCount > 1 ? "s" : "") (\(cleanup.selectedSize.bytes)) ?"
    }

    private var confirmationMessage: String {
        let cleanup = model.cleanup
        var parts: [String] = []
        if cleanup.selectionHasRemovableItems {
            parts.append("Les fichiers mis à la corbeille restent récupérables, mais l'espace n'est libéré qu'une fois la corbeille vidée.")
        }
        if cleanup.selectionHasPermanentActions {
            parts.append("La corbeille, les simulateurs et leurs runtimes, les instantanés et Docker sont nettoyés définitivement.")
        }
        return parts.joined(separator: " ")
    }
}

private struct CategoryRow: View {
    @Environment(AppModel.self) private var model
    let category: CleanupCategory

    var body: some View {
        let cleanup = model.cleanup
        let state = cleanup.states[category.id] ?? .idle
        let items = state.items
        let isExpanded = cleanup.expanded.contains(category.id) && !items.isEmpty

        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 12) {
                Group {
                    if items.isEmpty {
                        Color.clear
                    } else {
                        Toggle(sources: items.map { binding(for: $0) }, isOn: \.self) { EmptyView() }
                            .toggleStyle(.checkbox)
                            .labelsHidden()
                    }
                }
                .frame(width: 18)

                IconSquare(symbol: category.symbol, color: Self.color(for: category.id))

                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 8) {
                        Text(category.title).fontWeight(.medium)
                        RiskBadge(risk: category.risk)
                    }
                    Text(category.explanation)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }

                Spacer(minLength: 12)

                trailing(state)

                Image(systemName: "chevron.right")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.tertiary)
                    .rotationEffect(.degrees(isExpanded ? 90 : 0))
                    .opacity(items.isEmpty ? 0 : 1)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 12)
            .contentShape(Rectangle())
            .onTapGesture {
                guard !items.isEmpty else { return }
                withAnimation(.snappy(duration: 0.25)) { cleanup.toggleExpanded(category) }
            }

            if isExpanded {
                VStack(spacing: 0) {
                    ForEach(items.prefix(300)) { item in
                        ItemRow(item: item, isSelected: binding(for: item))
                    }
                    if items.count > 300 {
                        let others = items.count - 300
                        Text("… et \(others) autre\(others > 1 ? "s" : "") élément\(others > 1 ? "s" : "")")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .padding(8)
                    }
                }
                .padding(.leading, 74)
                .padding(.trailing, 14)
                .padding(.bottom, 10)
            }
        }
    }

    @ViewBuilder
    private func trailing(_ state: CleanupModel.CategoryState) -> some View {
        switch state {
        case .idle, .scanning:
            ProgressView().controlSize(.small)
        case .unavailable(let reason):
            Text(reason)
                .font(.caption)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.trailing)
                .frame(maxWidth: 180, alignment: .trailing)
        case .ready(let items):
            if items.isEmpty {
                Label("Rien à nettoyer", systemImage: "checkmark.circle")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            } else {
                let total = model.cleanup.totalSize(of: category)
                VStack(alignment: .trailing, spacing: 1) {
                    let sizeKnown = items.contains { $0.size != nil }
                    Text(sizeKnown ? total.bytes : "Taille inconnue")
                        .font(sizeKnown ? .body.weight(.semibold) : .callout)
                        .foregroundStyle(sizeKnown ? .primary : .secondary)
                        .monospacedDigit()
                    Text("\(items.count) élément\(items.count > 1 ? "s" : "")")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
    }

    static func color(for id: String) -> Color {
        switch id {
        case "app-caches": .brown
        case "browser-caches": Color(red: 0.2, green: 0.55, blue: 0.95)
        case "container-caches": .mint
        case "logs": .gray
        case "mail-downloads": .blue
        case "snapshots": .teal
        case "trash": Color(white: 0.55)
        case "derived-data": .indigo
        case "device-support": .blue
        case "simulators", "simulator-runtimes": .purple
        case "dev-caches": .orange
        case "homebrew": Color(red: 0.85, green: 0.6, blue: 0.2)
        case "tool-versions": .gray
        case "project-deps": .green
        case "xcode-archives": .cyan
        case "docker": Color(red: 0.13, green: 0.47, blue: 0.85)
        case "installers": .pink
        case "old-downloads": .green
        case "incomplete-downloads": .yellow
        case "ios-backups": .red
        default: .accentColor
        }
    }

    private func binding(for item: CleanupItem) -> Binding<Bool> {
        let cleanup = model.cleanup
        return Binding(get: { cleanup.selection.contains(item.id) },
                       set: { cleanup.setSelected(item, $0) })
    }
}

private struct ItemRow: View {
    let item: CleanupItem
    @Binding var isSelected: Bool

    var body: some View {
        HStack(spacing: 10) {
            Toggle(isOn: $isSelected) { EmptyView() }
                .toggleStyle(.checkbox)
                .labelsHidden()
            VStack(alignment: .leading, spacing: 1) {
                Text(item.name).lineLimit(1).truncationMode(.middle)
                let subtitle = [item.detail, item.date.map { "Modifié \($0.formatted(.relative(presentation: .named)))" }]
                    .compactMap { $0 }
                    .joined(separator: " · ")
                if !subtitle.isEmpty {
                    Text(subtitle).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                }
            }
            Spacer()
            Text(item.size.map(\.bytes) ?? "—")
                .monospacedDigit()
                .foregroundStyle(.secondary)
            if let url = item.url {
                Button {
                    FileOps.reveal([url])
                } label: {
                    Image(systemName: "magnifyingglass")
                }
                .buttonStyle(.borderless)
                .help("Afficher dans le Finder")
            }
        }
        .padding(.vertical, 5)
        .contentShape(Rectangle())
        .onTapGesture { isSelected.toggle() }
    }
}

private struct RiskBadge: View {
    let risk: CleanupRisk

    var body: some View {
        Text(risk.label)
            .font(.caption2.weight(.semibold))
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .foregroundStyle(risk == .safe ? Color.green : Color.orange)
            .background((risk == .safe ? Color.green : Color.orange).opacity(0.14), in: Capsule())
    }
}
