import StockageCore
import SwiftUI

struct ContentView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var model = model
        NavigationSplitView {
            Sidebar()
                .navigationSplitViewColumnWidth(min: 230, ideal: 250, max: 320)
        } detail: {
            switch model.section {
            case .overview: OverviewView()
            case .explorer: ExplorerView()
            case .largeFiles: LargeFilesView()
            case .cleanup: CleanupView()
            }
        }
        .alert(model.pendingDeletion?.title ?? "", isPresented: deletionBinding, presenting: model.pendingDeletion) { _ in
            Button("Annuler", role: .cancel) { model.pendingDeletion = nil }
            Button("Mettre à la corbeille", role: .destructive) { model.confirmDeletion() }
        } message: { request in
            Text(request.message)
        }
        .alert(model.message?.title ?? "", isPresented: messageBinding, presenting: model.message) { _ in
            Button("OK") { model.message = nil }
        } message: { message in
            Text(message.body)
        }
        .alert("Effacer tous les relevés ?", isPresented: $model.isConfirmingSnapshotErasure) {
            Button("Annuler", role: .cancel) {}
            Button("Effacer", role: .destructive) { model.eraseSnapshots() }
        } message: {
            Text("Stockage garde un relevé par jour pour montrer ce qui a grossi. Ces relevés restent sur ce Mac et ne contiennent que des noms et des tailles de dossiers. Vos dossiers ne sont pas touchés.")
        }
    }

    private var deletionBinding: Binding<Bool> {
        Binding(get: { model.pendingDeletion != nil },
                set: { if !$0 { model.pendingDeletion = nil } })
    }

    private var messageBinding: Binding<Bool> {
        Binding(get: { model.message != nil },
                set: { if !$0 { model.message = nil } })
    }
}

private struct Sidebar: View {
    @Environment(AppModel.self) private var model
    /// With macOS keyboard navigation on, the window otherwise hands its initial
    /// focus to the sidebar toggle in the toolbar, which keeps a focus ring.
    @FocusState private var listFocused: Bool

    var body: some View {
        @Bindable var model = model
        List(selection: $model.sidebarSelection) {
            Section {
                ForEach(SidebarItem.allCases) { item in
                    SidebarRow(title: item.title, symbol: item.symbol, detail: detail(for: item))
                        .tag(SidebarSelection.section(item))
                }
            }
            Section("Emplacements") {
                ForEach(model.volumes) { volume in
                    SidebarRow(title: volume.name, symbol: volume.isInternal ? "internaldrive" : "externaldrive",
                               detail: volume.available?.bytes)
                        .tag(SidebarSelection.place(volume.url))
                }
            }
            Section("Dossiers") {
                ForEach(model.places) { place in
                    SidebarRow(title: place.title, symbol: place.symbol, detail: model.size(of: place)?.bytes)
                        .tag(SidebarSelection.place(place.url))
                }
            }
        }
        .focused($listFocused)
        .defaultFocus($listFocused, true)
        .task { listFocused = true }
        .safeAreaInset(edge: .bottom) {
            SidebarFooter()
        }
    }

    private func detail(for item: SidebarItem) -> String? {
        guard item == .cleanup, !model.cleanup.isAnalyzing, model.cleanup.selectedSize > 0 else { return nil }
        return model.cleanup.selectedSize.bytes
    }
}

private struct SidebarRow: View {
    let title: String
    let symbol: String
    let detail: String?

    var body: some View {
        Label {
            HStack {
                Text(title).lineLimit(1)
                Spacer(minLength: 6)
                if let detail {
                    Text(detail)
                        .font(.callout)
                        .foregroundStyle(.tertiary)
                        .monospacedDigit()
                }
            }
        } icon: {
            Image(systemName: symbol)
        }
    }
}

private struct SidebarFooter: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        VStack(spacing: 0) {
            Divider()
            HStack(spacing: 8) {
                if model.isScanning {
                    ProgressView().controlSize(.mini)
                    Text("Analyse… \(model.progress.files.formatted()) fichiers").monospacedDigit().lineLimit(1)
                } else if model.explorer.pending > 0 {
                    ProgressView().controlSize(.mini)
                    Text("Mesure… \(model.explorer.pending) dossier\(model.explorer.pending > 1 ? "s" : "")").monospacedDigit()
                } else if let scan = model.lastScan {
                    TimelineView(.periodic(from: .now, by: 30)) { _ in
                        Text("Mesuré \(scan.date.formatted(.relative(presentation: .named)))")
                    }
                }
                Spacer()
            }
            .font(.callout)
            .foregroundStyle(.secondary)
            .padding(.horizontal, 18)
            .frame(height: 44)
        }
    }
}
