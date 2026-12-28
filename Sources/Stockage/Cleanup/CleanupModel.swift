import Observation
import StockageCore
import SwiftUI

@MainActor
@Observable
final class CleanupModel {
    enum CategoryState {
        case idle
        case scanning
        case ready([CleanupItem])
        case unavailable(String)

        var items: [CleanupItem] {
            if case .ready(let items) = self { return items }
            return []
        }
    }

    let categories = CleanupCatalog.all
    var states: [String: CategoryState] = [:]
    var selection: Set<String> = []
    var expanded: Set<String> = []
    var isCleaning = false

    @ObservationIgnored private var analysisTask: Task<Void, Never>?

    var isAnalyzing: Bool {
        states.values.contains { if case .scanning = $0 { return true } else { return false } }
    }

    func categories(in group: CleanupGroup) -> [CleanupCategory] {
        categories.filter { $0.group == group }
    }

    func items(of category: CleanupCategory) -> [CleanupItem] {
        states[category.id]?.items ?? []
    }

    func selectedItems(of category: CleanupCategory) -> [CleanupItem] {
        items(of: category).filter { selection.contains($0.id) }
    }

    var selectedCount: Int {
        categories.reduce(0) { $0 + selectedItems(of: $1).count }
    }

    var selectedSize: Int64 {
        categories.reduce(Int64(0)) { total, category in
            total + selectedItems(of: category).reduce(Int64(0)) { $0 + ($1.size ?? 0) }
        }
    }

    /// True when the selection includes an action that bypasses the Trash.
    var selectionHasPermanentActions: Bool {
        categories.contains { $0.action.isAlwaysPermanent && !selectedItems(of: $0).isEmpty }
    }

    var selectionHasRemovableItems: Bool {
        categories.contains { $0.action == .removeItems && !selectedItems(of: $0).isEmpty }
    }

    func totalSize(of category: CleanupCategory) -> Int64 {
        items(of: category).reduce(Int64(0)) { $0 + ($1.size ?? 0) }
    }

    func analyze(_ context: CleanupContext) {
        analysisTask?.cancel()
        selection = []
        for category in categories { states[category.id] = .scanning }
        let categories = self.categories
        analysisTask = Task { [weak self] in
            await withTaskGroup(of: (String, DiscoverResult).self) { group in
                for category in categories {
                    group.addTask {
                        let result = await Task.detached(priority: .utility) { category.discover(context) }.value
                        return (category.id, result)
                    }
                }
                for await (id, result) in group {
                    guard let self, !Task.isCancelled else { continue }
                    switch result {
                    case .items(let items):
                        self.states[id] = .ready(items)
                        self.selection.formUnion(items.filter(\.preselected).map(\.id))
                    case .unavailable(let reason):
                        self.states[id] = .unavailable(reason)
                    }
                }
            }
        }
    }

    func setSelected(_ item: CleanupItem, _ selected: Bool) {
        if selected { selection.insert(item.id) } else { selection.remove(item.id) }
    }

    func toggleExpanded(_ category: CleanupCategory) {
        if expanded.contains(category.id) { expanded.remove(category.id) } else { expanded.insert(category.id) }
    }

    func clean(permanently: Bool) async -> CleanupExecutor.Report {
        isCleaning = true
        defer { isCleaning = false }
        var report = CleanupExecutor.Report()
        for category in categories {
            let items = selectedItems(of: category)
            guard !items.isEmpty else { continue }
            let action = category.action
            let partial = await Task.detached(priority: .userInitiated) {
                CleanupExecutor.run(action, items: items, permanently: permanently)
            }.value
            report.merge(partial)
            if let current = states[category.id], case .ready(let all) = current {
                states[category.id] = .ready(all.filter { !partial.cleanedIDs.contains($0.id) })
            }
        }
        selection.subtract(report.cleanedIDs)
        return report
    }
}
